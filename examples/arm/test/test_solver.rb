# lib/solver.rb with a planner that answers as the test says. No MoveIt.
require "minitest/autorun"
require_relative "../lib/solver"

class TestSolver < Minitest::Test
  # Reaches everything within 0.3 m, by a posture that tells the place.
  class FakePlanner
    attr_reader :shown, :asked
    attr_accessor :walls, :closed, :share

    def initialize
      @shown = []
      @asked = []
      @walls = {}   # rounded angles => pairs that are too near
      @closed = []  # goals without a way
      @share = 1.0
    end

    def show(*what) = @shown << what

    def reach(place, near)
      pos, turn = place
      @asked << place
      return if Math.sqrt(pos.sum { |x| x * x }) > 0.3

      [*pos.map { |x| (x * 100).round(3) }, near[3].round, (turn[0] * 50).round(2), 0.0]
    end

    def close(angles) = @walls[angles.map(&:round)] || []
    def way(from, to, _) = @closed.include?(to.map(&:round)) ? nil : [from, to]
    def line(from, place, free: false) = [[from, [*place[0].map { |x| x * 100 }, 0, 0, 0]], free ? 1.0 : @share]
  end

  UP = { "angles" => [0.0] * 6, "gripper" => 100 }.freeze
  DOWN = [0, 0, -1].freeze

  def setup
    @p = FakePlanner.new
    @s = Arm::Solver.new(@p)
  end

  def no_way(goals, **how) = assert_raises(Arm::Solver::NoWay) { @s.solve(UP, goals, **how) }

  def test_ways_over_goals
    ways = @s.solve(UP, [{ "pos" => [0.2, 0, 0.1] }, { "angles" => [30, 0, 0, 0, 0, 0] }])
    assert_operator ways.size, :>, 1
    ways.each do |w|
      assert_equal [30, 0, 0, 0, 0, 0], w["motion"].last["angles"]
      assert_equal w["motion"].last["t"], w["ends"].last
      at = w["motion"].find { |m| m["t"] >= w["ends"][0] }
      assert_equal [20, 0, 10], at["angles"].first(3)
    end
    assert_equal ways.map { |w| w["ends"].last }.min, ways[0]["ends"].last
  end

  def test_the_turn_asked_for
    @s.solve(UP, [{ "pos" => [0.2, 0, 0.1], "fingers" => DOWN }])
    turns = @p.asked.map { |_, q| Arm::Kinematics.matrix(q) }.uniq
    assert_operator turns.size, :>=, 8
    turns.each { |m| assert_in_delta(-1, m[2][1]) }
    @p.asked.clear
    @s.solve(UP, [{ "pos" => [0.2, 0, 0.1], "fingers" => DOWN, "open" => [0, 1, 0] }])
    turns = @p.asked.map { |_, q| Arm::Kinematics.matrix(q) }
    turns.each { |m| assert_in_delta 1, m[1][0].abs }
  end

  def test_reasons
    e = no_way([{ "pos" => [0.2, 0, 0.1] }, { "pos" => [0.9, 0, 0] }])
    assert_equal [1, "the hand does not reach that far"], [e.goal, e.message]

    @p.walls.default = [%w[cup fingers]]
    e = no_way([{ "pos" => [0.2, 0, 0.1] }])
    assert_equal "there cup and fingers come too near each other", e.message
    e = no_way([{ "angles" => [30, 0, 0, 0, 0, 0] }])
    assert_equal "there cup and fingers come too near each other", e.message

    setup
    @p.closed = [[30, 0, 0, 0, 0, 0]]
    assert_match(/no way there/, no_way([{ "angles" => [30, 0, 0, 0, 0, 0] }]).message)
  end

  def test_straight
    ways = @s.solve(UP, [{ "pos" => [0.2, 0, 0.1], "straight" => true }])
    assert_equal 1, ways.size
    assert_empty @p.asked
    @p.share = 0.4
    @p.walls = { [20, 0, 10, 0, 0, 0] => [%w[desk fingers]] }
    e = no_way([{ "pos" => [0.2, 0, 0.1], "straight" => true }])
    assert_equal "the straight way there goes for 40 %: then desk and fingers come too near each other", e.message
    @p.walls = {}
    assert_match(/stretched/, no_way([{ "pos" => [0.2, 0, 0.1], "straight" => true }]).message)
  end

  CUP = { "name" => "cup", "size" => [0.05] * 3, "pos" => [0.1, 0, 0.1] }.freeze
  GOALS = [{ "angles" => [30, 0, 0, 0, 0, 0] }, { "angles" => [40, 0, 0, 0, 0, 0], "touch" => [%w[fingers cup]] }].freeze

  # What is too near at the start: first a little away from it, then as ever.
  def test_near_at_the_start
    @p.walls = { [0] * 6 => [%w[cup gripper]] }
    ways = @s.solve(UP, GOALS, things: [CUP])
    assert_equal [[], [%w[cup fingers]]], @p.shown.map(&:last)
    assert_operator ways[0]["motion"][1]["angles"].drop(1).map(&:abs).max, :>, 0
  end

  # Too near all around, as something that is held: it may stay so.
  def test_near_all_around
    @p.walls = Hash.new { |_, a| [%w[cup gripper]] - @p.shown.last.last if a[0] < 20 }
    @s.solve(UP, GOALS, things: [CUP])
    assert_equal [[], [%w[cup gripper]], [%w[cup fingers]]], @p.shown.map(&:last)
  end
end
