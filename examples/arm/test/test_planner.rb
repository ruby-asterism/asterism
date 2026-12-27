# lib/planner.rb and lib/runner.rb with a solver, a rehearsal and an arm that
# answer as the test says. No network, no MuJoCo.
require "minitest/autorun"
require_relative "../lib/planner"
require_relative "../lib/runner"

module Answers
  Answer = Struct.new(:result) do
    def done? = true
    def value = result.is_a?(Exception) ? raise(result) : result
  end
end

class TestPlanner < Minitest::Test
  include Answers

  # As many ways as told; way n takes n + 1 seconds.
  class FakeSolver
    attr_accessor :count, :answer
    attr_reader :asked

    def initialize
      @count = 2
      @asked = []
    end

    def solve(start, goals, **)
      @asked << [start, goals]
      ways = Array.new(@count) do |n|
        ends = goals.each_index.map { |i| (n + 1.0) * (i + 1) / goals.size }
        { "motion" => [{ "t" => n + 1.0, "angles" => [n + 1.0] * 6 }], "ends" => ends }
      end
      Answers::Answer.new(@answer || { "ok" => true, "ways" => ways })
    end
  end

  # Holds unless the block says why not.
  class FakeRehearsal
    attr_reader :tried
    attr_accessor :judge

    def initialize = @tried = []

    def try(start, motion, things:, off:, **)
      @tried << [start, motion, off]
      why, t, gap = @judge&.call(motion, off)
      return Answers::Answer.new({ "ok" => false, "why" => why, "t" => t }) if why

      grip = motion.filter_map { |m| m["grip"] }.last
      ending = { "angles" => motion.last["angles"], "gripper" => grip || start["gripper"], "grip" => grip || 100, "things" => things, "held" => [] }
      Answers::Answer.new({ "ok" => true, "seconds" => motion.last["t"], "nearest" => { "gap" => gap || 0.1 }, "end" => ending, "moved" => {} })
    end
  end

  START = { "angles" => [0.0] * 6, "gripper" => 100.0, "grip" => 100.0, "held" => [] }.freeze
  A, B, C = [10, 20, 30].map { |a| { "angles" => [a] * 6 } }

  def setup
    @solver = FakeSolver.new
    @tries = FakeRehearsal.new
  end

  def plan(*goals)
    job = Arm::Planner.new(@solver, @tries).plan(START, Arm::Goals.check(goals, Arm::Scene::PARTS), [], speed: 30.0)
    50.times { job.step }
    job.result
  end

  def test_parts_end_after_the_grips
    r = plan(A, B.merge("touch" => [%w[fingers desk]]), { "grip" => 50 }, { "wait" => 1 }, C)
    assert r["ok"], r["why"]
    assert_equal [2, 1], @solver.asked.map { |_, goals| goals.size }
    assert_equal 50, @solver.asked[1][0]["gripper"]
    # 1 s, a grip of 0.5 + 0.5 s, 1 s of waiting, 1 s
    assert_in_delta 4.0, r["seconds"]
    assert_equal [0.0, 0.5, 1.0, 2.0, 3.0], r["motion"].filter_map { |m| m["t"] if m["touch"] }
    assert_equal [[1.0, 50.0]], r["motion"].filter_map { |m| [m["t"], m["grip"]] if m["grip"] }
    assert_equal [0, 0, 0, 0, 0.5], @tries.tried.map(&:last)
    assert_equal 5, r["took"]["tries"]
  end

  def test_the_shortest_that_has_room
    assert_in_delta 1.0, plan(A)["seconds"]
    @tries.judge = ->(motion, _) { [nil, nil, motion.last["t"] < 1.5 ? 0.006 : 0.03] }
    assert_in_delta 2.0, plan(A)["seconds"]
  end

  def test_the_next_best_when_one_fails_at_last
    @tries.judge = ->(motion, off) { ["a and b touch", 0.4] if off > 0 && motion.last["t"] < 1.5 }
    r = plan(A)
    assert r["ok"]
    assert_in_delta 2.0, r["seconds"]
  end

  # A failure in the first part is not looked for in the ways of the second.
  def test_goes_back_to_the_part_that_failed
    @solver.count = 4
    @tries.judge = ->(_, off) { ["a and b touch", 0.4] if off > 0 }
    r = plan(A, { "grip" => 50 }, B)
    assert_equal [false, 0], r.values_at("ok", "goal")
    assert_equal "a and b touch, 0.4 s after the start when the arm is a little off", r["why"].sub(/ when.*/, "") + " when the arm is a little off"
    assert_equal 4 + 4 * (4 + 1), r["took"]["tries"]
  end

  def test_reasons
    @solver.answer = { "ok" => false, "goal" => 1, "why" => "too far" }
    assert_equal [false, 1, "too far"], plan(A, B).values_at("ok", "goal", "why")
    assert_equal [false, 2, "too far"], plan({ "wait" => 1 }, A, B).values_at("ok", "goal", "why")
    @solver.answer = Arm::NotReady.new("nobody there")
    assert_equal [false, nil, "nobody there"], plan(A).values_at("ok", "goal", "why")
    setup
    @tries.judge = ->(*) { ["a and b touch", 0.9] }
    assert_equal [false, 1, "a and b touch, 0.9 s after the start"], plan(A, B).values_at("ok", "goal", "why")
  end
end

class TestRunner < Minitest::Test
  include Answers

  class FakeArm
    attr_accessor :result
    attr_reader :targets, :grips, :stopped

    def initialize
      @targets = []
      @grips = []
      @result = 7
    end

    def follow(angles, job)
      @targets << [angles, job]
      Answers::Answer.new(@result)
    end

    def grip(value)
      @grips << value
      Answers::Answer.new(8)
    end

    def stop = @stopped = true
  end

  MOTION = [{ "t" => 1.0, "angles" => [40.0] * 6 }, { "t" => 1.0, "grip" => 20 }, { "t" => 1.5, "angles" => [40.0] * 6 }].freeze

  def setup
    @arm = FakeArm.new
    @run = Arm::Runner.new(@arm, [0.0] * 6, MOTION)
    @now = 5.0
  end

  # The arm is where it is told, or off by some degrees.
  def go(seconds, off: 0.0)
    (seconds / 0.005).round.times do
      @run.heard(@run.target.map { |a| a + off }, @now)
      @run.step(@now)
      @now += 0.005
    end
  end

  def test_to_the_end
    go(0.55)
    assert_in_delta 20, @arm.targets.last[0][0], 2.0
    assert_equal [nil, 7], @arm.targets.map(&:last).uniq
    assert_empty @arm.grips
    go(1.5)
    assert @run.over?
    assert_nil @run.failure
    assert_equal [40.0] * 6, @arm.targets.last[0]
    assert_equal [20.0], @arm.grips
    refute @arm.stopped
  end

  def test_away_from_the_plan
    go(0.5, off: 3.0)
    refute @run.over?
    go(0.1, off: -30.0)
    assert_match(/away from the plan/, @run.failure)
    assert @arm.stopped
  end

  # Somebody else has the arm then: it is not told to stop.
  def test_refused
    go(0.3)
    @arm.result = Arm::NotFollowing.new("job 7 has ended: stop was called")
    go(0.1)
    assert_equal "job 7 has ended: stop was called", @run.failure
    refute @arm.stopped
  end

  def test_an_arm_that_tells_nothing
    @run = Arm::Runner.new(@arm, [0.0] * 6, [{ "t" => 3.0, "angles" => [0.0] * 6 }])
    go(0.3)
    200.times { @run.step(@now += 0.005) }
    assert_match(/does not tell/, @run.failure)
    assert @arm.stopped
  end
end
