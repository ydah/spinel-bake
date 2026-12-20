# frozen_string_literal: true

require "fileutils"

module SpinelBake
  # The baked tree: a copy of the project without the input files, with
  # the source of each value in place of the right side of its mark.
  module Tree
    # Copies `from` to `to` but the top directories `skip` and the files
    # for which the block is true.
    def self.copy(from, to, skip)
      Dir.glob("**/*", File::FNM_DOTMATCH, base: from).sort.each do |r|
        next if r.end_with?("/.") || r == "."
        next if skip.any? { |s| r == s || r.start_with?("#{s}/") }
        src = File.join(from, r)
        next if File.directory?(src) || (block_given? && yield(r))
        FileUtils.mkdir_p(File.dirname(File.join(to, r)))
        FileUtils.cp(src, File.join(to, r))
      end
    end

    # Replaces the right side of each constant of `sources` (Const => Ruby
    # source) in the text of its file, and writes it under `to`.
    def self.write(src, to, sources)
      sources.group_by { |c, _| c.file }.each do |file, list|
        text = File.binread(file)
        list.sort_by { |c, _| -c.node.value.location.start_offset }.each do |c, code|
          v = c.node.value.location
          # The body of a heredoc comes after the line of the value: it goes too.
          tail = heredoc_end(c.node.value)
          text[text.index("\n", v.end_offset) + 1...tail] = "" if tail > v.end_offset
          text[v.start_offset, v.length] = code.b
        end
        File.binwrite(File.join(to, src.rel(file)), text)
      end
    end

    def self.heredoc_end(node)
      ends = [0]
      Sources.walk(node) { |n| ends << n.closing_loc.end_offset if n.respond_to?(:heredoc?) && n.heredoc? }
      ends.max
    end
  end
end
