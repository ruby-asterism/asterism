# lib/hand.rb: small steps of the hand, by MuJoCo's Jacobian (skipped when
# MuJoCo or the meshes are not fetched). No network, no simulation.
require "minitest/autorun"
require_relative "../lib/motion"

class TestHand < Minitest::Test
  DT = 0.02
  READY = Arm::Motion::READY
  K = Arm::Kinematics.new

  def setup
    mesh = File.expand_path("../vendor/mycobot_ros/stl/gripper_base.stl", __dir__)
    skip "MuJoCo or the meshes are not fetched" unless File.exist?(mesh) && File.exist?(ENV["MUJOCO_LIB"] || MuJoCo::Lib::VENDOR)
    @hand = Arm::Hand.new
    @hand.hold(READY)
  end

  def teardown = @hand&.close

  # Goes on in one direction until the hand stops; yields each step.
  def push(from, velocity)
    q = from
    500.times do
      s = @hand.step(q, velocity, DT)
      yield s, q if block_given?
      return s if s.velocity == [0.0, 0.0, 0.0]

      q = s.angles
    end
    flunk "never stopped"
  end

  def test_the_jacobian_is_the_slope
    q = READY.dup
    go = @hand.step(q, [0.03, -0.02, 0.01], DT)
    moved = K.tool(go.angles).zip(K.tool(q)).map { |a, b| (a - b) / DT }
    [0.03, -0.02, 0.01].zip(moved).each { |a, b| assert_in_delta a, b, 0.0002 }
    assert_nil go.limit
  end

  def test_round_and_round
    q = READY
    turned = 0.0
    600.times do |i|
      a = i * DT * 2 * Math::PI / 4
      s = @hand.step(q, [0.08 * Math.cos(a), 0.08 * Math.sin(a), 0.0], DT)
      assert_nil s.limit
      q = s.angles
      turned = [turned, @hand.turned(q)].max
    end
    off = K.tool(q).zip(K.tool(READY)).map { |a, b| (a - b).abs * 1000 }.max
    puts format("three circles: back within %.2f mm, the hand turned %.3f degrees at most", off, turned)
    assert_operator off, :<, 1.0
    assert_operator turned, :<, 0.2
  end

  # Into every limit at full speed: no racing joints, not into the desk, a
  # stop with a reason, and the way back is free.
  def test_limits
    { [0.15, 0, 0] => /stretched/, [-0.15, 0, 0] => /stretched/, [0, 0.15, 0] => /stretched/, [0, -0.15, 0] => /stretched/,
      [0, 0, 0.15] => /stretched/, [0, 0, -0.15] => /desk/, [-0.1, 0, -0.1] => /joint3/ }.each do |v, why|
      last = push(READY, v) do |s, q|
        rate = s.angles.zip(q).map { |a, b| (a - b).abs / DT }.max
        assert_operator rate, :<, Arm::Hand::JOINT_SPEED * 1.15, v.inspect
        assert_operator K.lowest(s.angles), :>, Arm::Body::CLEARANCE, v.inspect
        s.angles.each_with_index { |a, i| assert a.between?(*Arm::Body::JOINTS[i].last(2)), v.inspect }
      end
      assert_match why, last.limit, v.inspect
      back = v.map { |x| -x / 5.0 }
      s = @hand.step(last.angles, back, DT)
      assert_operator s.velocity.zip(back).sum { |a, b| a * b }, :>, 0, "no way back from #{v}"
    end
  end

  def test_upright_there_is_no_way_down
    @hand.hold([0.0] * 6)
    s = @hand.step([0.0] * 6, [0.0, 0.0, -0.05], DT)
    assert_equal [[0.0] * 6, "the arm is stretched out"], [s.angles, s.limit]
  end
end
