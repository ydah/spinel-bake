# frozen_string_literal: true

module SpinelBake
  # The marks and the rule of a file of definitions (docs/spec.md, sections 2 and 3).
  module Marks
    MARK = /\A#\s*spinel:\s*bake\s*\z/
    # A comment that starts as the mark: `# spinel: bake mode=x` and the
    # like are errors, so that a form of a later version is not missed.
    LIKE_MARK = /\A#\s*spinel:\s*bake/

    # Calls that a file of definitions may make at the top level.
    DEF_CALLS = %i[require require_relative attr attr_reader attr_writer attr_accessor
                   include extend prepend private public protected module_function
                   private_constant public_constant alias_method define_method
                   private_class_method public_class_method].freeze

    # The constants of `file` with the mark on the line before.
    def self.marked(src, file)
      res = src.tree(file)
      marks = res.comments.select { |c| c.location.slice.strip.match?(LIKE_MARK) }
      return [] if marks.empty?
      if (bad = marks.find { |c| !c.location.slice.strip.match?(MARK) })
        raise Error.new("`#{bad.location.slice.strip}` is not the mark `# spinel: bake`",
                        code: "SB0106", file: src.rel(file), line: bad.location.start_line)
      end
      if (t = marks.find(&:trailing?))
        raise Error.new("`# spinel: bake` must be on a line of its own",
                        code: "SB0102", file: src.rel(file), line: t.location.start_line)
      end
      by_line = src.top_consts(file).to_h { |c| [c.line, c] }
      marks.map { |c| c.location.start_line }.map do |l|
        by_line[l + 1] or
          raise Error.new("`# spinel: bake` must come right before a constant assignment",
                          code: "SB0103", file: src.rel(file), line: l + 1)
      end
    end

    # A file with a baked constant holds definitions only.
    def self.check_definitions(src, file)
      bad = first_non_def(stmts(src.tree(file).value.statements))
      return unless bad
      raise Error.new("not a definition", code: "SB0104", file: src.rel(file), line: bad.location.start_line)
    end

    def self.stmts(node)
      return [] if node.nil?
      node.is_a?(Prism::StatementsNode) ? node.body : [node]
    end

    def self.first_non_def(list)
      list.each do |s|
        case s
        when Prism::ClassNode, Prism::ModuleNode, Prism::SingletonClassNode
          bad = first_non_def(stmts(s.body)) and return bad
        when Prism::DefNode, Prism::ConstantWriteNode, Prism::ConstantPathWriteNode, Prism::AliasMethodNode
          next
        when Prism::CallNode
          return s unless s.receiver.nil? && DEF_CALLS.include?(s.name)
        else
          return s
        end
      end
      nil
    end
  end
end
