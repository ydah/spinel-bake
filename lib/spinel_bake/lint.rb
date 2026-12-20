# frozen_string_literal: true

module SpinelBake
  # The static check of the files of stage 0. The guard stops a read of
  # the build machine when stage 0 runs it; this check only warns of the
  # names it sees, since a method that stage 0 does not call reads nothing.
  # ARGV and $0 stop the bake before stage 0: their values in stage 0 have
  # nothing to do with the ones of the program.
  module Lint
    CONSTS = { ENV: "ENV", ARGV: "ARGV", Random: "Random" }.freeze
    GVARS = { "$0": "$0", "$PROGRAM_NAME": "$PROGRAM_NAME", "$*": "$*" }.freeze
    ARGS = %w[ARGV $0 $PROGRAM_NAME $*].freeze

    def self.check(src, files, consts, allow, reporter)
      files.each do |file|
        hits(src.tree(file).value, allow).each do |node, what|
          c = consts.find do |k|
            k.file == file && k.node.location.start_offset <= node.location.start_offset &&
              node.location.end_offset <= k.node.location.end_offset
          end
          who = c ? c.name : "a file of stage 0"
          if ARGS.include?(what)
            raise Error.new("#{who} reads #{what} at build time", code: "SB0206",
                                                                   file: src.rel(file), line: node.location.start_line)
          end
          reporter.warn("SB0213", "#{who} names #{what}", file: src.rel(file), line: node.location.start_line)
        end
      end
    end

    # The reads of the build machine that `root` names: [node, what].
    def self.hits(root, allow)
      hits = []
      ok = {}.compare_by_identity
      Sources.walk(root) do |n|
        next if ok[n]
        case n
        when Prism::CallNode
          r = n.receiver
          rname = r.is_a?(Prism::ConstantReadNode) ? r.name : nil
          if rname == :ENV && %i[[] fetch key?].include?(n.name)
            arg = n.arguments&.arguments&.first
            ok[r] = true if arg.is_a?(Prism::StringNode) && allow.include?("ENV:#{arg.unescaped}")
          elsif rname == :Dir && %i[pwd getwd home].include?(n.name)
            hits << [n, "Dir.#{n.name}"]
          elsif rname == :Time && n.name == :now
            hits << [n, "Time.now"] unless allow.include?("time")
          elsif (r.nil? || rname == :Kernel) && %i[rand srand].include?(n.name)
            hits << [n, n.name.to_s] unless allow.include?("random")
          end
        when Prism::ConstantReadNode
          what = CONSTS[n.name] or next
          next if what == "Random" && allow.include?("random")
          hits << [n, what]
        when Prism::GlobalVariableReadNode
          what = GVARS[n.name] and hits << [n, what]
        end
      end
      hits.sort_by { |n, _| n.location.start_offset }
    end
  end
end
