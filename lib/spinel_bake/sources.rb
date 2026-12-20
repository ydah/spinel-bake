# frozen_string_literal: true

require "prism"
require "pathname"

module SpinelBake
  # A constant assignment outside methods: its full name, its file and its
  # Prism node.
  Const = Struct.new(:name, :file, :node) do
    def line = node.location.start_line
  end

  # The Ruby files of a project, each parsed once, and the graph of their
  # require_relative.
  class Sources
    attr_reader :root

    def initialize(root)
      @root = root
      @trees = {}
    end

    def rel(path) = Pathname(path).relative_path_from(@root).to_s

    def tree(file)
      @trees[file] ||= begin
        res = Prism.parse_file(file)
        unless res.success?
          e = res.errors.first
          raise Error.new(e.message, code: "SB0107", file: rel(file), line: e.location.start_line)
        end
        res
      end
    end

    def self.walk(node, &blk)
      yield node
      node.compact_child_nodes.each { |c| walk(c, &blk) }
    end

    # The files that `file` loads with require_relative of a string
    # literal, depth first, each after the files it loads, and `file` last.
    def load_order(file, seen = {}, out = [])
      return out if seen[file]
      seen[file] = true
      Sources.walk(tree(file).value) do |n|
        next unless n.is_a?(Prism::CallNode) && n.name == :require_relative && n.receiver.nil?
        arg = n.arguments&.arguments&.first
        next unless arg.is_a?(Prism::StringNode)
        dep = File.expand_path(arg.unescaped, File.dirname(file))
        dep += ".rb" unless dep.end_with?(".rb")
        load_order(dep, seen, out) if File.file?(dep)
      end
      out << file
    end

    # The constant assignments of `file` outside methods, blocks and
    # singleton classes, but those under a path such as `self::`, which has
    # no name before it runs.
    def top_consts(file, node = tree(file).value, nest = [], out = [])
      case node
      when Prism::ModuleNode, Prism::ClassNode
        nest += [node.constant_path.full_name]
        top_consts(file, node.body, nest, out) if node.body
        return out
      when Prism::DefNode, Prism::BlockNode, Prism::LambdaNode, Prism::SingletonClassNode
        return out
      when Prism::ConstantWriteNode
        out << Const.new((nest + [node.name.to_s]).join("::"), file, node)
      when Prism::ConstantPathWriteNode
        out << Const.new((nest + [node.target.full_name]).join("::"), file, node)
      end
      node.compact_child_nodes.each { |c| top_consts(file, c, nest, out) }
      out
    rescue Prism::ConstantPathNode::DynamicPartsInConstantPathError
      out
    end
  end
end
