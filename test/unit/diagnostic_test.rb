# frozen_string_literal: true

require "minitest/autorun"
require_relative "../../lib/spinel_bake"

class DiagnosticTest < Minitest::Test
  LIB = File.expand_path("../../lib", __dir__)

  def test_every_code_used_has_an_explanation
    used = Dir["#{LIB}/**/*.rb", "#{LIB}/**/*.c"].flat_map { |f| File.read(f).scan(/"(SB0\d{3})"/).flatten }.uniq
    refute_empty used
    used.each { |c| assert SpinelBake::Diagnostic.explain(c), "#{c} has no explanation" }
  end

  def test_the_spec_lists_every_code
    spec = File.read(File.expand_path("../../docs/spec.md", __dir__))
    SpinelBake::Diagnostic::CODES.each do |c, h|
      assert_includes spec, "| #{c} | #{h[:title].gsub('|', '\|')} |"
    end
  end

  def test_codes_are_by_kind
    SpinelBake::Diagnostic::CODES.each_key { |c| assert_match(/\ASB0[1-5]\d\d\z/, c) }
  end

  def test_format
    e = SpinelBake::Error.new("Conf::TABLE: stage 0 read /etc/hostname, which is not an input",
                              code: "SB0201", file: "lib/conf.rb", line: 7)
    assert_equal "lib/conf.rb:7: error[SB0201]: Conf::TABLE: stage 0 read /etc/hostname, which is not an input\n" \
                 "  hint: add it to [bake] inputs of spin.toml, or compute it at run time", e.message
    assert_equal({ "severity" => "error", "code" => "SB0201", "file" => "lib/conf.rb", "line" => 7,
                   "message" => e.text, "hint" => e.hint }, e.to_h)
  end

  def test_plain_error
    assert_equal "boom", SpinelBake::Error.new("boom").message
  end
end
