# frozen_string_literal: true

require "minitest/autorun"
require "prism"
require_relative "../../lib/spinel_bake"

class EmitTest < Minitest::Test
  eval(SpinelBake::Stage0::FROZEN_WALK)

  Const = Struct.new(:name)

  def value(v) = SpinelBake::Stage0::Value.new(Marshal.dump(v), __spinel_bake_frozen(v, +"", {}))

  # The plan of `v`, and the value its code makes under CRuby, which must
  # be `v` with the same frozen? flags.
  def round(v, mode: "auto")
    plan = SpinelBake::Emit::Planner.new(mode: mode).plan(Const.new("X"), value(v), "")
    assert Prism.parse("X = #{plan.code}").success?, plan.code
    got = eval(plan.code)
    assert_equal Marshal.dump(v), Marshal.dump(got)
    assert_equal __spinel_bake_frozen(v, +"", {}), __spinel_bake_frozen(got, +"", {})
    plan
  end

  def test_small_values_are_literals
    [1, -2**62, 1.5, Float::INFINITY, "é", "\xff".b, :s, nil, (1..3), [1, [2]], { "a" => [1.5] },
     ["a".dup, "b"].freeze, Hash.new(7).merge!("k" => 1)].each do |v|
      assert_equal :literal, round(v).form, v.inspect
    end
  end

  def test_big_values_are_packed
    n = SpinelBake::Emit::LITERAL_MAX_ITEMS
    {
      ints: Array.new(n) { |i| i * i - 2**40 }.freeze,
      floats: Array.new(n) { |i| i / 3.0 },
      strs: Array.new(n) { |i| "w#{i}é".freeze }.freeze,
      str_int: Array.new(n) { |i| ["k#{i}", i] }.to_h.freeze,
      str_str: Array.new(n) { |i| ["k#{i}", +"v#{i}"] }.to_h
    }.each do |kind, v|
      plan = round(v)
      assert_equal [:packed, kind], [plan.form, plan.kind]
    end
  end

  def test_big_values_of_other_shapes_stay_literals
    v = Array.new(SpinelBake::Emit::LITERAL_MAX_ITEMS) { |i| i.even? ? i : "s" }
    assert_equal :literal, round(v).form
  end

  def test_shared_objects_stay_shared
    a = [1, 2]
    plan = round([a, a, { "k" => a }])
    got = eval(plan.code)
    assert_same got[0], got[1]
    assert_same got[0], got[2]["k"]
  end

  # Fuzz seed 69: CRuby shares the object of `{}.freeze`.
  def test_empty_frozen_containers_stay_apart
    got = eval(round([{}.dup.freeze, {}.dup.freeze, [].dup.freeze, [].dup.freeze]).code)
    refute_same got[0], got[1]
    refute_same got[2], got[3]
  end

  def test_a_cycle_is_marshal
    a = [1]
    a << a
    a.freeze
    plan = SpinelBake::Emit::Planner.new(mode: "auto").plan(Const.new("X"), value(a), "")
    assert_equal :marshal, plan.form
    got = eval(plan.code)
    assert_same got, got[1]
    assert got.frozen?
  end

  def test_modes
    a = [1]
    a << a
    e = assert_raises(SpinelBake::Error) { round(a, mode: "literal") }
    assert_equal "SB0302", e.code
    e = assert_raises(SpinelBake::Error) { round([1, "a"], mode: "packed") }
    assert_equal "SB0307", e.code
    assert_equal :packed, round([1, 2], mode: "packed").form
    assert_equal :marshal, round([1, 2], mode: "marshal").form
  end

  def test_wasm32
    planner = SpinelBake::Emit::Planner.new(mode: "auto", wasm32: true)
    e = assert_raises(SpinelBake::Error) { planner.plan(Const.new("X"), value([2**31]), "") }
    assert_equal "SB0306", e.code
    assert_includes planner.plan(Const.new("X"), value(Array.new(5000) { |i| i }), "").code, "l<*"
  end

  def test_locals_are_named_for_the_constant
    planner = SpinelBake::Emit::Planner.new(mode: "packed")
    codes = 2.times.map { planner.plan(Const.new("X"), value(%w[a b]), "").code }
    refute_equal codes[0][/__bake\d+_/], codes[1][/__bake\d+_/]
  end
end
