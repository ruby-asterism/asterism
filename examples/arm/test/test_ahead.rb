# lib/scene.rb and lib/ahead.rb with lib/hand.rb: the arm steered into itself,
# the desk and things (skipped when MuJoCo is not fetched). No network.
require "minitest/autorun"
require_relative "fetched"
require_relative "../lib/motion"

class TestAhead < Minitest::Test
  include Fetched
  DT = 0.02
  READY = Arm::Motion::READY
  AT_IT = [17.97, -34.19, -105.51, 49.7, 0.0, 17.97].freeze # script.rb's, the fingers around its box
  BOX = { "name" => "box", "size" => [0.025] * 3, "pos" => [0.2, 0.0, 0.0125] }.freeze
  # Bent, turned, high, low, near, far, over the base's side, the hand level
  FROM = [
    READY, AT_IT, [0.0, 0.0, -90.0, 0.0, 0.0, 0.0], [90.0, -15.0, -82.0, 7.0, 0.0, 90.0],
    [-90.0, -15.0, -82.0, 7.0, 0.0, 0.0], [0.0, 30.0, -120.0, 0.0, 0.0, 0.0], [45.0, -40.0, -60.0, 10.0, 0.0, 45.0],
    [150.0, -20.0, -80.0, 10.0, 0.0, 0.0], [0.0, 20.0, -100.0, 80.0, 0.0, 0.0], [0.0, -10.0, -100.0, 20.0, 40.0, 0.0],
    [-30.0, 10.0, -130.0, 30.0, -30.0, 60.0], [60.0, -30.0, -90.0, 60.0, 20.0, 0.0]
  ].freeze

  def setup = need_mujoco

  def with(things = [], gripper: 100.0, from: READY)
    ahead = Arm::Ahead.new
    ahead.see(things, from, gripper)
    hand = Arm::Hand.new(ahead: ahead)
    hand.hold(from)
    yield ahead, hand
  ensure
    hand&.close
    ahead&.close
  end

  # Steers on until the hand stops: [the last step, the smallest gap on the way].
  def push(ahead, hand, from, velocity, touch: [])
    q = from
    least = [1.0, nil]
    1500.times do
      s = hand.step(q, velocity, DT, touch: touch)
      return [s, least] if s.velocity == [0.0, 0.0, 0.0]

      q = s.angles
      least = [least, ahead.nearest(q, touch: touch)].min_by(&:first)
    end
    flunk "never stopped"
  end

  # Pulled back on and on: never nearer to the base, or to itself.
  def test_pulled_back
    least = with do |ahead, hand|
      FROM.product([0.02, 0.05, 0.1, 0.15]).map do |from, speed|
        hand.hold(from)
        back = from[0] * Math::PI / 180 - 0.35 # away from where the arm points
        _, gap = push(ahead, hand, from, [-speed * Math.cos(back), -speed * Math.sin(back), 0.0])
        assert_operator gap[0], :>, Arm::Ahead::GAP - Arm::Ahead::GRAIN, "#{from.inspect} at #{speed}: #{gap[1].inspect}"
        gap
      end.min_by(&:first)
    end
    puts format("48 pulls back: %s at least %.1f mm apart", least[1].join(" and "), least[0] * 1000)
  end

  def test_a_thing_in_the_way
    post = { "name" => "post", "shape" => "cylinder", "size" => [0.03, 0.03, 0.2], "pos" => [0.2, 0.12, 0.1], "moves" => false }
    with([post]) do |ahead, hand|
      s, gap = push(ahead, hand, READY, [0.0, 0.1, 0.0])
      assert_includes s.limit, "post"
      assert_in_delta 0.0055, gap[0], 0.0008
      assert_operator hand.step(s.angles, [0.0, -0.1, 0.0], DT).velocity[1], :<, -0.09, "the way back is free"
    end
  end

  def test_touch_is_for_the_fingers_and_what_is_named
    with([BOX], gripper: 0.0) do |ahead, hand|
      s, = push(ahead, hand, READY, [0.0, 0.0, -0.05])
      assert_equal "fingers and box come together", s.limit
      s, = push(ahead, hand, READY, [0.0, 0.0, -0.05], touch: ["box"])
      assert_equal "the desk is under the arm", s.limit
      assert_raises(Arm::BadRequest) { ahead.check_touch(["cup"]) }
      assert_raises(Arm::BadRequest) { ahead.check_touch("box") }
    end
  end

  # Between the fingers the box goes along, and is kept from other things.
  def test_what_is_held
    wall = { "name" => "wall", "size" => [0.2, 0.02, 0.05], "pos" => [0.2, 0.08, 0.025], "moves" => false }
    with([BOX, wall], gripper: 41.3, from: AT_IT) do |ahead, hand|
      assert_equal ["box"], ahead.held
      hand.hold(AT_IT)
      s = hand.step(AT_IT, [0.0, 0.0, 0.05], DT)
      assert_nil s.limit, "it lifts off the desk freely"
      s, = push(ahead, hand, AT_IT, [0.0, 0.05, 0.0])
      assert_match(/wall/, s.limit)
      ahead.see([BOX, wall], AT_IT, 100.0)
      assert_empty ahead.held
    end
  end

  def test_lists_of_things
    [nil, [1], [{ "name" => "a b" }], [BOX.merge("size" => [1, 2])], [BOX, BOX], [BOX.merge("name" => "desk")],
     [BOX.merge("shape" => "cone")], [BOX.merge("shape" => "cylinder", "size" => [0.1, 0.2, 0.1])],
     [BOX.merge("pos" => [0, 0, Float::NAN])]].each do |list|
      assert_raises(Arm::BadRequest, list.inspect) { Arm::Scene.check(list) }
    end
  end

  # The names of the pairs that are never looked at, as in the README.
  def test_every_other_pair_is_looked_at
    scene = Arm::Scene.new
    seen = scene.pairs.map { |p| p.name.sort }.uniq
    all = Arm::Scene::PARTS.combination(2).map(&:sort)
    assert_equal Arm::Scene::TOGETHER.map(&:sort).reject { |a, b| a == b }.sort, (all - seen).sort
  ensure
    scene&.close
  end
end
