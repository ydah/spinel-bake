# frozen_string_literal: true

require "fileutils"
require "pathname"
require "tmpdir"

module SpinelBake
  # The copy of the project that stage 0 runs on: the Ruby files it loads
  # and the input files, at the same relative paths, under a directory of
  # a random name. A file that is not an input is not there, a path built
  # from __dir__ names the copy, and the files cannot change under stage 0.
  # The copies of the Ruby files mark the start and the end of each
  # constant assignment for the guard.
  class Snapshot
    # The time of each file of the copy: File.mtime of an input gives the
    # same value in each bake.
    MTIME = Time.utc(2000, 1, 1)

    attr_reader :dir, :base

    # files: the Ruby files of stage 0; inputs: the input files; slots: the
    # constants the guard can name, by their number.
    def initialize(parent, base:, files:, inputs:, slots:, src:)
      @base = base
      @dir = File.realpath(Dir.mktmpdir("snap-", parent))
      ids = slots.each_with_index.to_h { |c, i| [c.node, i] }.compare_by_identity
      files.each { |f| write(path(f), marked(f, src, ids)) }
      inputs.each do |f|
        FileUtils.mkdir_p(File.dirname(path(f)))
        FileUtils.cp(f, path(f))
      end
      Dir.glob("**/*", File::FNM_DOTMATCH, base: @dir).each do |r|
        File.utime(MTIME, MTIME, File.join(@dir, r)) unless r.end_with?("/.") || r == "."
      end
      File.utime(MTIME, MTIME, @dir)
    end

    def path(file) = File.expand_path(Pathname(file).relative_path_from(@base).to_s, @dir)

    private

    def write(dst, src)
      FileUtils.mkdir_p(File.dirname(dst))
      File.binwrite(dst, src)
    end

    # The source of `file` with `File.exist?` of a magic path before and
    # after each constant assignment that is a statement of its own. The
    # markers stay on the lines of the assignment: the line numbers do not
    # move.
    def marked(file, src, ids)
      text = File.binread(file)
      statement_consts(src.tree(file).value).select { |n| ids.key?(n) }
                                             .sort_by { |n| -n.location.start_offset }.each do |n|
        loc = n.location
        text.insert(loc.end_offset, "; File.exist?(#{"#{Guard::MAGIC}end".inspect})")
        text.insert(loc.start_offset, "File.exist?(#{"#{Guard::MAGIC}const/#{ids[n]}".inspect}); ")
      end
      text
    end

    # The constant assignments that are statements of the top level or of
    # the body of a class or a module: a marker around one inside a
    # modifier `if` would change what runs.
    def statement_consts(node, out = [])
      body = node.respond_to?(:statements) ? node.statements : node.body
      Marks.stmts(body).each do |s|
        case s
        when Prism::ConstantWriteNode, Prism::ConstantPathWriteNode then out << s
        when Prism::ClassNode, Prism::ModuleNode then statement_consts(s, out)
        end
      end
      out
    end
  end
end
