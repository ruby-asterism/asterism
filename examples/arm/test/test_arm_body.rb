# lib/arm_body.rb: the checks, the jobs and the state, with a drive that
# moves as the test says. No network.
require "minitest/autorun"
require_relative "../lib/arm_body"

class TestArmBody < Minitest::Test
  class Drive
    attr_accessor :angles, :gripper, :reading, :gripper_reading, :problem, :error, :power, :features
    attr_reader :calls

    def initialize
      @angles = [0.0] * 6
      @gripper = 0.0
      @reading = 0
      @gripper_reading = 0
      @power = true
      @features = %w[move grip stop free]
      @calls = []
    end

    def kind = "test"
    def move(angles, speed) = @calls << [:move, angles, speed]
    def grip(value, speed) = @calls << [:grip, value, speed]
    def follow(angles, speed) = @calls << [:follow, angles, speed]
    def halt(gripper) = @calls << [:halt, gripper]
    def free(on) = @calls << [:free, on]

    def read_gripper(value)
      @gripper = value
      @gripper_reading += 1
    end

    def read(angles)
      @angles = angles
      @reading += 1
    end
  end

  def setup
    @d = Drive.new
    @b = Arm::Body.new(@d, max_speed: 40)
  end

  A = [10.0, 0.0, 0.0, 0.0, 0.0, 0.0].freeze

  def status = @b.state["job"]["status"]

  def test_bad_requests
    [nil, 5, "x", [0] * 5, [0] * 7, [0, 0, 0, 0, 0, nil], [0, 0, 0, 0, 0, "1"], [Float::NAN, 0, 0, 0, 0, 0],
     [0, Float::INFINITY, 0, 0, 0, 0]].each { |a| assert_raises(Arm::BadRequest, a.inspect) { @b.move(a) } }
    assert_raises(Arm::BadRequest) { @b.move(A, speed: Float::NAN) }
    assert_raises(Arm::BadRequest) { @b.grip("open") }
    assert_raises(Arm::BadRequest) { @b.free(1) }
    assert_raises(Arm::OutOfRange) { @b.move(A, speed: 0) }
    assert_raises(Arm::OutOfRange) { @b.move(A, speed: 101) }
    assert_raises(Arm::OutOfRange) { @b.grip(100.5) }
    assert_empty @d.calls
    assert_equal "none", status
  end

  def test_ranges
    Arm::Body::JOINTS.each_with_index do |(name, lo, hi), i|
      [lo - 0.1, hi + 0.1].each do |x|
        a = [0.0] * 6
        a[i] = x
        e = assert_raises(Arm::OutOfRange) { @b.move(a) }
        assert_includes e.message, name
      end
    end
    assert_empty @d.calls
  end

  def test_too_low_there_and_on_the_way
    e = assert_raises(Arm::TooLow) { @b.move([0, -119, -40, 0, 0, 0]) }
    assert_includes e.message, "mm over the desk"
    # Both ends are fine, but the straight way swings under the desk.
    @d.angles = [0.0, -60.0, -60.0, -60.0, 0.0, 0.0]
    bad = nil
    (-119..119).step(7) do |j2|
      (-149..149).step(7) do |j3|
        to = [0.0, j2.to_f, j3.to_f, 0.0, 0.0, 0.0]
        next if Arm::Kinematics.new.lowest(to) < 0.02 || Arm::Kinematics.new.lowest(@d.angles) < 0.02

        begin
          @b.move(to)
        rescue Arm::TooLow => e
          bad = e.message
        end
        break if bad
      end
      break if bad
    end
    assert_match(/on the way/, bad)
  end

  def test_an_arm_below_may_come_up
    @d.angles = [0.0, -119.0, -40.0, 0.0, 0.0, 0.0]
    @b.move([0] * 6)
    assert_equal :move, @d.calls.last[0]
  end

  def test_a_move_ends_at_rest_near_the_target
    @b.move(A)
    # Passing by: near, but still turning
    [[1.0, 9.2], [1.1, 9.9], [1.2, 10.8]].each do |t, x|
      @d.read([x, 0.0, 0.0, 0.0, 0.0, 0.0])
      @b.tick(t)
    end
    @b.tick(3.0) # no new reading
    assert_equal "running", status
    @d.read([10.9, 0.0, 0.0, 0.0, 0.0, 0.0])
    @b.tick(1.6)
    assert_equal "running", status
    @d.read([10.9, 0.0, 0.0, 0.0, 0.0, 0.0])
    @b.tick(1.75)
    assert_equal "done", status
  end

  def test_a_small_move_is_not_done_before_it_begins
    @b.move([0.8, 0.0, 0.0, 0.0, 0.0, 0.0])
    [1.0, 1.3].each do |t|
      @d.read([0.0] * 6)
      @b.tick(t)
    end
    assert_equal "running", status
  end

  def test_the_tolerance
    b = Arm::Body.new(@d, max_speed: 40, tolerance: 3.0)
    b.move(A)
    [1.0, 1.6].each do |t|
      @d.read([7.9, 0.0, 0.0, 0.0, 0.0, 0.0])
      b.tick(t)
    end
    assert_equal "done", b.state["job"]["status"]
  end

  def test_the_speed_limit
    @b.move(A, speed: 90)
    assert_equal [:move, A, 40.0], @d.calls.last
    assert_equal 40.0, @b.state["job"]["speed"]
  end

  def test_a_new_job_cancels_the_old_one
    seen = []
    b = Arm::Body.new(@d, max_speed: 40, log: ->(t) { seen << t })
    b.move(A)
    assert_equal 2, b.grip(50)
    assert_includes seen, "job 1: canceled"
    assert_equal [[:halt, false], [:grip, 50.0, 40.0]], @d.calls.last(2)
    b.move(A)
    assert_equal [:halt, true], @d.calls[-2]
  end

  def test_a_refused_call_leaves_the_job_running
    @b.move(A)
    assert_raises(Arm::OutOfRange) { @b.move([999, 0, 0, 0, 0, 0]) }
    assert_equal "running", status
  end

  def test_stop
    @b.move(A)
    assert_equal true, @b.stop
    assert_equal "stopped", status
    assert_equal [:halt, false], @d.calls.last
  end

  def test_grip_on_something
    @b.grip(20)
    [[1.0, 60.0], [1.2, 53.0], [1.4, 53.1], [1.6, 53.0]].each do |t, g|
      @d.read_gripper(g)
      @b.tick(t)
    end
    assert_equal "running", status
    @d.read_gripper(53.0)
    @b.tick(1.8)
    assert_equal "done", status
  end

  def test_letting_go_is_not_done_before_the_fingers_begin
    @d.gripper = 41.0
    @b.grip(100)
    [[1.0, 41.0], [1.6, 41.0], [1.9, 45.0]].each do |t, g|
      @d.read_gripper(g)
      @b.tick(t)
    end
    assert_equal "running", status
    @d.read_gripper(99.0)
    @b.tick(2.5)
    assert_equal "done", status
  end

  def test_lost_gripper_answers_are_not_rest
    @b.grip(100)
    @d.read_gripper(29.0)
    @b.tick(1.0)
    [1.3, 1.6, 2.5].each { |t| @b.tick(t) } # no answer came
    assert_equal "running", status
    @d.read_gripper(100.0)
    @b.tick(2.6)
    assert_equal "done", status
  end

  def test_a_gripper_that_never_answers_again
    @b.grip(100)
    @b.tick(1.0)
    @b.tick(12.0)
    assert_equal "failed", status
    assert_match(/gripper/, @b.state["job"]["why"])
  end

  def test_too_late
    @b.move(A)
    @b.tick(1.0)
    @b.tick(30.0)
    assert_equal "failed", status
    assert_match(/joint1 is 10.0 degrees away/, @b.state["job"]["why"])
    assert_equal [:halt, false], @d.calls.last
  end

  def test_no_link
    @d.problem = "no link"
    assert_raises(Arm::NotReady) { @b.move(A) }
    assert_equal "no link", @b.state["error"]
    @d.problem = nil
    @b.move(A)
    @d.problem = "gone"
    @b.tick(1.0)
    assert_equal %w[failed gone], @b.state["job"].values_at("status", "why")
  end

  def test_the_router_gone
    @b.move(A)
    @b.halt("no router")
    assert_equal %w[stopped] + ["no router"], @b.state["job"].values_at("status", "why")
    assert_equal [:halt, false], @d.calls.last
  end

  def following
    @d.features = %w[move grip stop follow]
    @b.follow(A)
  end

  def follow_state = @b.state["follow"].values_at("status", "why")

  def test_follow_goes_on_without_a_halt
    assert_nil @b.state["follow"]
    id = following
    assert_equal id, @b.follow([11.0, 0, 0, 0, 0, 0], job: id)
    assert_equal [[:follow, A, 40.0], [:follow, [11.0, 0.0, 0.0, 0.0, 0.0, 0.0], 40.0]], @d.calls
    assert_equal ["running", nil], follow_state
    assert_equal "none", status
  end

  def test_follow_is_not_for_every_arm
    @d.features = %w[move grip stop free]
    assert_raises(Arm::NotSupported) { @b.follow(A) }
  end

  def test_follow_ends_when_no_target_comes
    id = following
    @b.tick(1.0)
    @b.tick(1.25)
    @b.follow(A, job: id)
    @b.tick(1.3)
    @b.tick(1.55)
    assert_equal ["running", nil], follow_state
    @b.tick(1.65)
    assert_equal ["stopped", "no new target for 0.3 s"], follow_state
    assert_equal [:halt, false], @d.calls.last
    e = assert_raises(Arm::NotFollowing) { @b.follow(A, job: id) }
    assert_includes e.message, "no new target"
  end

  def test_a_late_target_does_not_start_the_arm_after_a_stop
    id = following
    @b.stop
    n = @d.calls.size
    assert_raises(Arm::NotFollowing) { @b.follow(A, job: id) }
    assert_raises(Arm::NotFollowing) { @b.follow(A, job: 99) }
    assert_equal n, @d.calls.size
    assert_equal id + 1, @b.follow(A)
  end

  def test_follow_checks_its_targets
    id = following
    assert_raises(Arm::OutOfRange) { @b.follow([999, 0, 0, 0, 0, 0], job: id) }
    assert_raises(Arm::TooLow) { @b.follow([0, -119, -40, 0, 0, 0], job: id) }
    assert_raises(Arm::BadRequest) { @b.follow([0] * 5, job: id) }
    assert_equal 1, @d.calls.size
    assert_equal "running", follow_state[0]
  end

  def test_follow_and_the_gripper
    id = following
    @b.grip(50)
    @b.grip(20) # takes the place of the first without a halt, which would stop the arm
    @b.follow(A, job: id)
    assert_equal %i[follow grip grip follow], @d.calls.map(&:first)
    assert_equal %w[running running], [status, follow_state[0]]
    @b.follow(A) # another follow leaves the grip too
    assert_equal "running", status
    @b.stop
    assert_equal %w[stopped stopped], [status, follow_state[0]]
    assert_equal [:halt, true], @d.calls.last
  end

  def test_follow_and_move_end_each_other
    @d.features = %w[move grip stop follow]
    @b.move(A)
    id = @b.follow(A)
    assert_equal "canceled", status
    @b.move(A)
    assert_equal ["canceled", "a move was called"], follow_state
    assert_equal %i[move halt follow halt move], @d.calls.map(&:first)
    assert_raises(Arm::NotFollowing) { @b.follow(A, job: id) }
  end

  def test_follow_and_the_router_gone
    following
    @b.halt("no router")
    assert_equal ["stopped", "no router"], follow_state
    @b.follow(A)
    @d.problem = "gone"
    @b.tick(1.0)
    assert_equal %w[stopped gone], follow_state
  end

  def test_free
    @b.move(A)
    @b.free(true)
    assert_equal "stopped", status
    @d.power = false
    assert_raises(Arm::NotReady) { @b.move(A) }
    @d.features = %w[move grip stop]
    assert_raises(Arm::NotSupported) { @b.free(true) }
  end
end
