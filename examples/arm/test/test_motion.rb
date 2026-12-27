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
    def things = [{ "name" => "cup" }]
    def check_touch(names) = (names - ["cup"]).empty? ? names : raise(Arm::BadRequest, "no")
  end

  LEFT = [0.0, 0.1, 0.0].freeze

  def setup
    @arm = FakeArm.new
    @hand = FakeHand.new
    @m = Arm::Motion.new(@arm, @hand, @ahead = FakeAhead.new, name: "test")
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
