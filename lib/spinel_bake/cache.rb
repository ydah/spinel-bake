# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"

module SpinelBake
  # The results of stage 0, by the hash of a manifest of everything that
  # makes them (docs/spec.md, section 9). An entry is a directory
  # cache/v2/KEY: manifest.json, N.marshal and N.frozen for each constant,
  # and guard.log. It is put in place by one rename, and a bake of a key
  # that another bake is computing waits for it.
  class Cache
    FORMAT = 2

    def initialize(work)
      @work = work
      @root = File.join(work, "cache", "v#{FORMAT}")
    end

    def self.key(manifest) = Digest::SHA256.hexdigest(JSON.generate(manifest))
    def entry(key) = File.join(@root, key)

    # The entry of `manifest`: the one in the cache, or the directory the
    # block fills, moved into the cache. Yields when it is missing, and
    # returns [entry, hit].
    def fetch(manifest, last_name)
      key = Cache.key(manifest)
      dir = entry(key)
      hit = true
      Cache.locked(@work, "cache-#{key}") do
        unless File.directory?(dir)
          hit = false
          filled = yield
          File.write(File.join(filled, "manifest.json"), JSON.pretty_generate(manifest) + "\n")
          FileUtils.mkdir_p(@root)
          FileUtils.rm_rf(dir)
          File.rename(filled, dir)
        end
      end
      remember(last_name, manifest)
      [dir, hit]
    end

    # The manifest of the last bake of `name` (an entry file), to tell what
    # changed on a miss.
    def last(name)
      path = last_path(name)
      File.file?(path) ? JSON.parse(File.read(path)) : nil
    end

    # The names of the parts of the manifest that differ, such as
    # `inputs data/kana.tsv` or `toolchain spinel`.
    def self.diff(old, new)
      (old.keys | new.keys).flat_map do |k|
        a = old[k]
        b = new[k]
        next [] if a == b
        a.is_a?(Hash) && b.is_a?(Hash) ? diff(a, b).map { |s| "#{k} #{s}" } : [k]
      end
    end

    # The entries: [key, manifest, bytes, mtime].
    def entries
      Dir.glob(File.join(@root, "*", "manifest.json")).map do |m|
        d = File.dirname(m)
        bytes = Dir.glob(File.join(d, "*")).sum { |f| File.size(f) }
        [File.basename(d), JSON.parse(File.read(m)), bytes, File.mtime(m)]
      end.sort_by { |e| -e[3].to_f }
    end

    # Removes the entries but the newest `keep` of each entry file, the
    # caches of older formats, and the directories that failed runs left.
    # Returns the paths removed.
    def prune(keep: 1)
      gone = []
      entries.group_by { |_, m, _, _| m["entry"] }.each_value do |list|
        list.drop(keep).each do |key, _, _, _|
          Cache.locked(@work, "cache-#{key}") { FileUtils.rm_rf(entry(key)) }
          gone << entry(key)
        end
      end
      Dir.glob(File.join(@work, "cache", "*")).each do |d|
        next if d == @root || !File.directory?(d)
        FileUtils.rm_rf(d)
        gone << d
      end
      # ponytail: a run directory an hour old is taken as left by a failed
      # run; a lock per run if bakes get that long.
      Dir.glob(File.join(@work, "run", "*")).each do |d|
        next if File.mtime(d) > Time.now - 3600
        FileUtils.rm_rf(d)
        gone << d
      end
      gone
    end

    def self.locked(work, name)
      dir = File.join(work, ".lock")
      FileUtils.mkdir_p(dir)
      File.open(File.join(dir, name), File::RDWR | File::CREAT, 0o644) do |f|
        f.flock(File::LOCK_EX)
        yield
      end
    end

    private

    def last_path(name) = File.join(@root, "last", "#{Digest::SHA256.hexdigest(name)[0, 16]}.json")

    def remember(name, manifest)
      path = last_path(name)
      FileUtils.mkdir_p(File.dirname(path))
      tmp = "#{path}.#{Process.pid}.tmp"
      File.write(tmp, JSON.generate(manifest))
      File.rename(tmp, path)
    end
  end
end
