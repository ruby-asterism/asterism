# lib/motion.rb: who steers, the pauses, the stops, with an arm and a hand
# that answer as the test says. No network, no MuJoCo.
require "minitest/autorun"
require_relative "../lib/motion"

class TestMotion < Minitest::Test
  Answer = Struct.new(:ready, :result) do
    def done? = ready
    def value = result.is_a?(Exception) ? raise(result) : result
  end

  class FakeArm
    attr_accessor :result, :silent
    attr_reader :targets

    def initialize
      @targets = []
      @result = 7
    end

    def angles = Answer.new(true, [0.0] * 6)

    def follow(angles, job)
      @targets << [angles, job]
      Answer.new(!@silent, @result)
    end

    def stop = Answer.new(true, true)
  end

  # The first three joints are the place, in metres.
  class FakeHand
    attr_accessor :wall
    attr_reader :touch

    def hold(_) = nil
    def at(angles) = angles.first(3)

    def step(angles, velocity, dt, touch: [])
      @touch = touch
      return Arm::Hand::Step.new(angles, [0.0] * 3, "a wall") if @wall && velocity != [0.0] * 3

      Arm::Hand::Step.new(angles.zip(velocity + [0.0] * 3).map { |a, v| a + v * dt }, velocity, nil)
    end
  end

  # Knows of a cup.
  class FakeAhead
    attr_reader :seen

    def see(*what) = @seen = what
    def held = []
    def things = [{ "name" => "cup", "pos" => @cup || [0.2, 0.0, 0.0] }]
    def put(pos) = @cup = pos
    def check_touch(names) = (names - ["cup"]).empty? ? names : raise(Arm::BadRequest, "no")
  end

  # A plan that is ready after some steps: over to the left by 0.1 m and half a second.
  class FakePlanner
    attr_accessor :result
    attr_reader :start, :goals, :speed

    Job = Struct.new(:result, :steps) do
      def step = self.steps -= 1
      def done? = steps <= 0
    end

    def plan(start, goals, things, speed:)
      @start, @goals, @speed = start, goals, speed
      to = [0.0, 0.1, 0.0, 0.0, 0.0, 0.0]
      Job.new(@result || { "ok" => true, "motion" => [{ "t" => 0.5, "angles" => to }], "seconds" => 0.5, "line" => [[0, 0, 0]],
                           "end" => { "angles" => to, "things" => things }, "took" => { "all" => 1 } }, 20)
    end
  end

  LEFT = [0.0, 0.1, 0.0].freeze

  def setup
    @arm = FakeArm.new
    @hand = FakeHand.new
    @m = Arm::Motion.new(@arm, @hand, @ahead = FakeAhead.new, name: "test", planner: @planner = FakePlanner.new)
    @now = 10.0
  end

  # Time goes on, with a jog every 30 ms when a velocity is given.
  def go(seconds, velocity = nil, from: "pad")
    n = (seconds / 0.002).round
    n.times do |i|
      @m.jog(velocity, from: from) if velocity && (i % 15).zero?
      @m.tick(@now)
      @now += 0.002
    end
  end

  def status = @m.state.values_at("status", "why")

  def test_bad_velocities
    [nil, 1, [1, 2], [1, 2, "3"], [0, 0, Float::NAN]].each { |v| assert_raises(Arm::BadRequest) { @m.jog(v, from: "pad") } }
  end

  def test_takes_up_the_speed_and_leaves_it
    go(1.0, LEFT)
    assert_equal ["moving", nil], status
    ys = @arm.targets.map { |a, _| a[1] }
    steps = ys.each_cons(2).map { |a, b| b - a }
    assert_in_delta 0.1 * 0.02, steps.last, 1e-9
    assert_operator steps.each_cons(2).map { |a, b| (b - a).abs }.max, :<=, Arm::Motion::FASTER * 0.02 * 0.02 + 1e-9
    assert_equal 50, @arm.targets.size
    assert_equal [nil, 7], @arm.targets.map(&:last).uniq
    go(0.1, [0, 0, 0])
    ys = @arm.targets.last(2).map { |a, _| a[1] }
    assert_equal ys[0], ys[1]
    assert_equal ["idle", nil], status
  end

  def test_too_fast_is_the_limit
    go(0.5, [3.0, 0, 4.0])
    x, _, z = @m.state["velocity"]
    assert_in_delta 0.09, x
    assert_in_delta 0.12, z
  end

  def test_silence
    go(0.5, LEFT)
    go(0.26)
    assert_equal "moving", status[0]
    go(0.08)
    n = @arm.targets.size
    go(0.2)
    assert_equal n, @arm.targets.size
    assert_equal ["idle", nil, nil], @m.state.values_at("status", "why", "by")
  end

  def test_one_at_a_time
    go(0.1, LEFT)
    e = assert_raises(Arm::Busy) { @m.jog(LEFT, from: "other") }
    assert_includes e.message, "pad"
    go(0.32)
    @m.jog(LEFT, from: "other")
    assert_equal "other", @m.state["by"]
  end

  def test_looking_does_not_take_the_arm
    @m.jog([0, 0, 0], from: "pad")
    assert_nil @m.state["by"]
  end

  def test_after_a_stop_a_held_stick_does_nothing
    go(0.3, LEFT)
    @arm.result = Arm::NotFollowing.new("job 7 has ended: stop was called")
    go(0.1, LEFT)
    n = @arm.targets.size
    @arm.result = 8
    go(0.5, LEFT)
    assert_equal n, @arm.targets.size
    assert_equal ["stopped", "job 7 has ended: stop was called"], status
    go(0.05, [0, 0, 0])
    go(0.2, LEFT)
    assert_equal "moving", status[0]
    assert_equal 8, @arm.targets.last[1]
  end

  def test_an_arm_that_does_not_answer
    go(0.3, LEFT)
    @arm.silent = true
    n = @arm.targets.size
    go(0.5, LEFT)
    assert_equal Arm::Motion::ON_THE_WAY, @arm.targets.size - n
    assert_equal ["stopped", "the arm does not answer"], status
  end

  def test_touch_goes_to_the_hand
    go(0.05, LEFT)
    assert_equal [], @hand.touch
    @m.jog(LEFT, from: "pad", touch: ["cup"])
    go(0.05)
    assert_equal ["cup"], @hand.touch
    assert_raises(Arm::BadRequest) { @m.jog(LEFT, from: "pad", touch: ["mug"]) }
  end

  def test_who_tells_of_the_things
    @m.seen([0.0] * 6, 40.0)
    assert_equal [nil, [0.0] * 6, 40.0], @ahead.seen
    assert @m.set_scene([], from: "pad")
    @m.saw([])
    assert_raises(Arm::Error) { @m.set_scene([], from: "pad") }
  end

  # ------------------------------------------------------------ plans

  # The arm is where it was told last; the runner looks at the real clock, so
  # the test's time is that too.
  def live(seconds, velocity = nil)
    ending = Arm.monotonic + seconds
    while (now = Arm.monotonic) < ending
      @m.seen(@arm.targets.last&.first || [0.0] * 6, 100.0)
      @m.jog(velocity, from: "pad") if velocity
      @m.tick(now)
      sleep 0.002
    end
  end

  def plan = @m.state["plan"]

  def test_plan_then_run
    @m.seen([0.0] * 6, 100.0)
    id = @m.plan({ "pos" => [0.1, 0, 0] }, from: "app", speed: 50)
    assert_equal ["planning", 50.0, 1], [plan["status"], @planner.speed, @planner.goals.size]
    assert_raises(Arm::NotReady) { @m.run(id, from: "app") }
    assert_raises(Arm::Busy) { @m.plan({ "wait" => 1 }, from: "other") }
    live(0.1)
    assert_equal ["ready", [[0, 0, 0]]], [plan["status"], @m.line]
    assert_empty @arm.targets
    assert_raises(Arm::BadRequest) { @m.run(id + 1, from: "app") }
    @m.run(id, from: "app")
    assert_equal "running", @m.state["status"]
    assert_raises(Arm::Busy) { @m.plan({ "wait" => 1 }, from: "app") }
    live(1.0)
    assert_equal ["done", nil], plan.values_at("status", "why")
    assert_equal [0.1, 0.0], [@arm.targets.last[0][1], plan["off"]["tool"]]
    assert_empty @m.line
  end

  # The next motion is asked for before the things of the last one were looked at.
  def test_the_next_plan_soon_after_the_last
    @m.seen([0.0] * 6, 100.0)
    @m.saw([])
    @m.go({ "wait" => 1 }, from: "app")
    ending = Arm.monotonic + 3
    live(0.02) until plan["status"] == "arriving" || Arm.monotonic > ending
    assert_equal "arriving", plan["status"]
    @m.plan({ "wait" => 1 }, from: "app")
    sleep Arm::Motion::SEEN_LATER + 0.05
    @m.saw([])
    assert_equal [2, "planning"], plan.values_at("id", "status")
  end

  def test_run_looks_for_what_changed
    { [[0.0, 2.0, 0.0, 0.0, 0.0, 0.0], 100.0, nil] => /joint2 has turned 2.0/, [[0.0] * 6, 50.0, nil] => /gripper has moved/,
      [[0.0] * 6, 100.0, [0.2, 0.01, 0.0]] => /cup has moved/ }.each do |(angles, gripper, cup), why|
      setup
      @m.seen([0.0] * 6, 100.0)
      id = @m.plan({ "wait" => 1 }, from: "app")
      live(0.1)
      @m.seen(angles, gripper)
      @ahead.put(cup) if cup
      assert_match why, assert_raises(Arm::NotReady) { @m.run(id, from: "app") }.message
    end
    assert_empty @arm.targets
  end

  def test_not_while_the_arm_moves
    @m.seen([0.0] * 6, 100.0, { "kind" => "move", "done" => false })
    assert_raises(Arm::Busy) { @m.plan({ "wait" => 1 }, from: "app") }
    @m.seen([0.0] * 6, 100.0, { "kind" => "move", "done" => true })
    @m.jog(LEFT, from: "pad")
    assert_raises(Arm::Busy) { @m.plan({ "wait" => 1 }, from: "app") }
  end

  def test_go_runs_it_or_tells_why_not
    @m.seen([0.0] * 6, 100.0)
    @m.go({ "wait" => 1 }, from: "app")
    live(1.2)
    assert_equal "done", plan["status"]
    @planner.result = { "ok" => false, "goal" => 0, "why" => "too far", "took" => { "all" => 1 } }
    n = @arm.targets.size
    @m.go({ "wait" => 1 }, from: "app")
    live(0.2)
    assert_equal ["failed", "too far", 0], plan.values_at("status", "why", "goal")
    assert_equal n, @arm.targets.size
  end

  # Without a halt between: the same job, on from the last target.
  def test_a_jog_takes_over
    @m.seen([0.0] * 6, 100.0)
    @m.go({ "wait" => 1 }, from: "app")
    live(0.3)
    @m.jog([0, 0, 0], from: "pad") # a stick at rest does not
    assert_equal "running", plan["status"]
    at = @arm.targets.last[0][1]
    live(0.2, [0.1, 0.0, 0.0])
    assert_equal ["stopped", "pad steers"], plan.values_at("status", "why")
    assert_equal "moving", status[0]
    assert_equal [nil, 7], @arm.targets.map(&:last).uniq
    assert_operator @arm.targets.last[0][0], :>, 0.0
    assert_in_delta at, @arm.targets.last[0][1], 0.02
  end

  def test_a_stop_ends_the_run
    @m.seen([0.0] * 6, 100.0)
    @m.go({ "wait" => 1 }, from: "app")
    live(0.3)
    @arm.result = Arm::NotFollowing.new("job 7 has ended: stop was called")
    live(0.1)
    assert_equal ["stopped", "job 7 has ended: stop was called"], plan.values_at("status", "why")
  end

  def test_blocked_and_on_again
    go(0.3, LEFT)
    @hand.wall = true
    go(0.1, LEFT)
    assert_equal ["blocked", "a wall"], status
    @hand.wall = false
    go(0.1, LEFT)
    assert_equal ["moving", nil], status
  end
end
