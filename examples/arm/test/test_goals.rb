# lib/goals.rb: what is taken for a goal.
require "minitest/autorun"
require_relative "../lib/goals"

class TestGoals < Minitest::Test
  NAMES = Arm::Scene::PARTS + ["cup"]

  def check(*goals) = Arm::Goals.check(goals, NAMES)

  def test_goals
    g = check({ pos: [0.2, 0, 0.1], fingers: [0, 0, -2], open: [0, 1, 1], touch: [%w[fingers cup]] }, { "wait" => 1 })
    assert_equal({ "pos" => [0.2, 0, 0.1], "touch" => [%w[cup fingers]], "straight" => false, "fingers" => [0, 0, -1],
                   "open" => [0, 1, 0] }, g[0])
    assert_equal({ "wait" => 1.0, "touch" => [] }, g[1])
    assert_equal 1, Arm::Goals.check({ "grip" => 30 }, NAMES).size
    assert_equal g, Arm::Goals.check(g, NAMES) # what is checked passes again
  end

  def test_refused
    nan = Float::NAN
    [{}, { pos: [1, 2] }, { pos: [0, 0, nan] }, { pos: [0, 0, 0], grip: 3 }, { grip: 3, straight: true }, { pos: [0, 0, 0], opne: 1 },
     { pos: [0, 0, 0], fingers: [0, 0, 0] }, { pos: [0, 0, 0], open: [0, 1, 0] }, { pos: [0, 0, 0], fingers: [0, 0, 1], open: [0, 0, 1] },
     { pos: [0, 0, 0], straight: 1 }, { wait: 1, touch: ["cup"] }, { wait: 1, touch: [%w[cup mug]] }].each do |g|
      e = assert_raises(Arm::BadRequest, g.inspect) { check({ wait: 0 }, g) }
      assert_match(/\Agoal 1: /, e.message)
    end
    [{ grip: 101 }, { angles: [0, 0, 0, 0, 0, 200] }, { wait: 31 }].each { |g| assert_raises(Arm::OutOfRange) { check(g) } }
    [[], nil, 3, [3]].each { |g| assert_raises(Arm::BadRequest) { Arm::Goals.check(g, NAMES) } }
  end
end
