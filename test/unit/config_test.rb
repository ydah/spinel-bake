# frozen_string_literal: true

require "minitest/autorun"
require_relative "../../lib/spinel_bake"

class ConfigTest < Minitest::Test
  def parse(text) = SpinelBake::Config.parse(text)

  def error(text)
    e = assert_raises(SpinelBake::Config::ParseError) { parse(text) }
    assert_equal "SB0401", e.code
    [e.line, e.column, e.text].compact.join(":")
  end

  def test_defaults
    assert_equal({ inputs: [], allow: [], mode: "auto", package: false }, parse(""))
    assert_equal({ inputs: [], allow: [], mode: "auto", package: true }, parse("[package]\nname = \"x\"\n"))
  end

  def test_array
    assert_equal ["data/*.tsv"], parse("[bake]\ninputs = [\"data/*.tsv\"]\n")[:inputs]
  end

  def test_glob_class
    assert_equal ["data/[ab]*.tsv"], parse("[bake]\ninputs = [\"data/[ab]*.tsv\"]\n")[:inputs]
  end

  def test_multiline_with_comment
    toml = "[bake]\ninputs = [\n  \"a\", # a ] here\n  'b',\n]\n"
    assert_equal %w[a b], parse(toml)[:inputs]
  end

  def test_not_an_array
    assert_equal "2:10:`inputs` is an array of strings, such as inputs = [\"a\"]",
                 error("[bake]\ninputs = \"data/*\"\n")
  end

  def test_unknown_key
    assert_match(/\A2:1:unknown key `allows` in \[bake\]/, error("[bake]\nallows = [\"time\"]\n"))
  end

  def test_escape
    assert_equal ["a\"b", "c"], parse("[bake]\ninputs = [\"a\\\"b\", \"c\"]\n")[:inputs]
    assert_equal ["\u3042"], parse("[bake]\ninputs = [\"\\u3042\"]\n")[:inputs]
  end

  def test_other_tables
    toml = "[package]\nname = \"x\"\n[bake]\nallow = [\"time\"] # ok\n[[build]]\ncmd = [1]\n"
    assert_equal ["time"], parse(toml)[:allow]
  end

  def test_errors
    assert_match(/twice/, error("[bake]\ninputs = []\ninputs = []\n"))
    assert_match(/not ENV:NAME/, error("[bake]\nallow = [\"env\"]\n"))
    assert_match(/mode/, error("[bake]\nmode = \"fast\"\n"))
    assert_match(/does not end/, error("[bake]\ninputs = [\"a]\n"))
    assert_match(/one key = value/, error("[bake]\ninputs = [] x\n"))
    assert_match(/subtables/, error("[bake.const]\n"))
    assert_match(/2:15:expected , or \]/, error("[bake]\ninputs = [\"a\" \"b\"]\n"))
  end
end
