# lib/rehearsal.rb: motions tried in MuJoCo (skipped when it is not fetched).
# Five that hit something, five that do not. No network.
require "minitest/autorun"
require_relative "fetched"
require_relative "../lib/rehearsal"

class TestRehearsal < Minitest::Test
  include Fetched
  UP = [0.0] * 6
  OVER = [17.97, -15.19, -82.25, 7.44, 0.0, 17.97].freeze # script.rb's postures
  AT_IT = [17.97, -34.19, -105.51, 49.7, 0.0, 17.97].freeze
  BOX = { "name" => "box", "size" => [0.025] * 3, "pos" => [0.2, 0.0, 0.0125], "mass" => 0.02 }.freeze
  HELD = [%w[fingers box], %w[box desk]].freeze

  def setup
    need_mujoco
    @r = Arm::Rehearsal.new
  end

  def turned(angles, by) = [angles[0] + by, *angles[1..]]
  def at(time, angles) = { "t" => time, "angles" => angles }
  def grip(time, value) = { "t" => time, "grip" => value }
  def start(angles, gripper = 100, **more) = { "angles" => angles, "gripper" => gripper, **more }
  def post(pos, size = [0.03, 0.03, 0.2], **more)
    { "name" => "post", "shape" => "cylinder", "size" => size, "pos" => pos, "moves" => false, **more }
  end

  # The box taken from its mark and lifted.
  TAKE = [[1.5, AT_IT], [2.8, AT_IT], [4.0, OVER]].map { |t, a| { "t" => t, "angles" => a } }.insert(1, { "t" => 1.6, "grip" => 25 }).freeze

  def refused(what, *args, **how)
    r = @r.try(*args, **how)
    refute r["ok"], r.inspect
    assert_equal what.sort, r["what"].sort, r.inspect
    assert_kind_of String, r["why"]
    assert_equal 3, r["at"].size
    r
  end

  def passed(*args, **how)
    r = @r.try(*args, **how)
    assert r["ok"], r.inspect
    assert_equal 9, r["runs"] unless how[:off]
    r
  end

  # ---------------------------------------------------- it hits something

  def test_no_the_desk
    r = refused(%w[arm desk], start(OVER), [at(1.0, [17.97, -50.0, -105.0, 65.0, 0.0, 17.97])])
    assert_operator r["t"], :<, 1.0
  end

  def test_no_a_thing
    r = refused(%w[fingers post], start(OVER), [at(2.0, turned(OVER, 80))], things: [post([0.03, 0.2, 0.1])])
    assert_operator r["t"], :<, 2.0
    assert_operator Math.hypot(r["at"][0] - 0.03, r["at"][1] - 0.2), :<, 0.021
  end

  def test_no_itself
    refused(%w[base fingers], start(OVER), [at(2.0, [17.97, 20.0, -149.0, -60.0, 0.0, 17.97])])
  end

  # The hand passes over the wall, what it holds does not.
  def test_no_what_it_holds
    wall = { "name" => "wall", "size" => [0.02, 0.2, 0.083], "pos" => [0.0, 0.2, 0.0415], "moves" => false }
    way = [*TAKE, at(6.0, turned(OVER, 90))]
    passed(start(OVER), [at(2.0, turned(OVER, 90))], things: [wall], off: 0)
    r = refused(%w[box wall], start(OVER), way, things: [BOX, wall], touch: HELD, off: 0)
    assert_operator r["t"], :>, 4.0
  end

  # A post beside where the fingers come to rest: 3 mm away, then 7 mm.
  def test_no_nearer_than_5_mm
    scene = Arm::Scene.new([post([0.2, 0.08, 0.1])])
    scene.put_arm(OVER, 100.0)
    scene.data.place
    gap = scene.pairs.select { |p| p.name == %w[fingers post] }.map { |p| scene.gap(p, 0.3) }.min
    scene.close
    way = [at(1.0, OVER), at(1.5, OVER)]
    r = refused(%w[fingers post], start(turned(OVER, -30)), way, things: [post([0.2, 0.083 - gap, 0.1])], off: 0)
    assert_operator r["gap"], :>, 0.0
    assert_match(/mm apart/, r["why"])
    r = passed(start(turned(OVER, -30)), way, things: [post([0.2, 0.087 - gap, 0.1])], off: 0)
    assert_in_delta 0.007, r["nearest"]["gap"], 0.0005
  end

  # ---------------------------------------------------- it does not

  def test_yes_nothing_there
    r = passed(start(UP, 0), [at(1.5, OVER), at(3.0, turned(OVER, 90)), at(4.5, UP)])
    assert_operator r["arrived"]["angles"], :<, 0.1
    assert_operator r["arrived"]["tool"], :<, 0.0005
    assert_empty r["moved"]
  end

  def test_yes_past_a_post
    passed(start(OVER), [at(2.0, turned(OVER, 80))], things: [post([-0.02, 0.27, 0.1])])
  end

  def test_yes_carried_over
    over, down = [OVER, AT_IT].map { |a| turned(a, 90) }
    way = [*TAKE, at(6.0, over), at(7.2, down), grip(7.4, 100), at(8.4, down), at(9.4, over)]
    r = passed(start(OVER), way, things: [BOX], touch: HELD)
    r["moved"]["box"]["pos"].zip([0.0, 0.2, 0.0125]).each { |a, b| assert_in_delta b, a, 0.003 }
  end

  def test_yes_five_things
    five = Array.new(5) { |i| { "name" => "thing#{i}", "size" => [0.03] * 3, "pos" => [0.3, -0.2 + 0.1 * i, 0.015] } }
    r = passed(start(OVER), [at(2.0, turned(OVER, 80)), at(4.0, turned(OVER, -80))], things: five)
    r["moved"].each_value { |m| assert_operator m["by_most"], :<, 0.0005 }
  end

  # A cup pushed along: who may touch what is named.
  def test_yes_pushing_what_may_be_touched
    cup = { "name" => "cup", "shape" => "cylinder", "size" => [0.04, 0.04, 0.05], "pos" => [0.17, 0.10, 0.025] }
    way = [at(1.5, turned(AT_IT, 30))]
    refused(%w[cup fingers], start(AT_IT, 0), way, things: [cup])
    r = passed(start(AT_IT, 0), way, things: [cup], touch: [%w[fingers cup], %w[cup desk]])
    assert_operator r["moved"]["cup"]["by"], :>, 0.005
  end

  # ---------------------------------------------------- the rest

  # Named for a part of the motion: the fingers come to the box, close, let it
  # go and part from it; coming back is not named any more.
  def test_touch_for_a_part
    named = { "t" => 0.0, "touch" => HELD }
    motion = [named, at(1.0, AT_IT), grip(1.0, 25), grip(2.0, 100), at(3.0, AT_IT), { "t" => 3.0, "touch" => [%w[box desk]] }, at(4.0, OVER)]
    passed(start(OVER), motion, things: [BOX])
    refused(%w[fingers box], start(OVER), [named, at(1.0, AT_IT), { "t" => 1.0, "touch" => [%w[box desk]] }, grip(1.0, 25), at(3.0, AT_IT)],
            things: [BOX])
  end

  # Where a try ends another begins.
  def test_the_end
    r = passed(start(OVER), TAKE, things: [BOX], touch: HELD, off: 0)["end"]
    assert_equal [["box"], 25.0], r.values_at("held", "grip")
    assert_in_delta 0.0125 + 0.076, r["things"][0]["pos"][2], 0.004
    assert_operator r["gripper"], :>, 30
    on = passed(r.slice("angles", "gripper", "grip"), [at(2.0, turned(OVER, 90))], things: r["things"], touch: [%w[fingers box]], off: 0)["end"]
    assert_equal ["box"], on["held"]
    assert_in_delta 0.2, on["things"][0]["pos"][1], 0.004
  end

  # What passes as planned but not with the joints a little off.
  def test_off
    way = [at(1.0, AT_IT)]
    assert passed(start(OVER, 0), way, off: 0)["nearest"]["gap"] < 0.008
    r = refused(%w[desk fingers], start(OVER, 0), way, off: 2)
    assert_equal [2.0], r["off"].map(&:abs).uniq
    assert_operator r["runs"], :>, 1
  end

  def test_fell_off_the_desk
    ball = { "name" => "ball", "shape" => "sphere", "size" => [0.04] * 3, "pos" => [0.51, 0.0, 0.03] }
    r = refused(%w[ball desk], start(UP), [at(2.0, UP)], things: [ball], touch: [%w[ball desk]])
    assert_match(/fell/, r["why"])
  end

  def test_too_fast
    r = @r.try(start(OVER), [at(0.1, turned(OVER, 80))])
    assert_equal [false, ["joint1"], 0.0], r.values_at("ok", "what", "t")
  end

  def test_bad_requests
    [[start(UP), []], [start(UP), [at(1.0, [0] * 5)]], [start(UP), [{ "t" => 1.0 }]], [start(UP), [at(2.0, UP), at(1.0, UP)]],
     [{}, [at(1.0, UP)]], [start(UP), [grip(0.1, "x")]]].each { |a| assert_raises(Arm::BadRequest, a.inspect) { @r.try(*a) } }
    assert_raises(Arm::OutOfRange) { @r.try(start(UP), [at(1.0, [170.0, *UP[1..]])]) }
    assert_raises(Arm::BadRequest) { @r.try(start(UP), [at(1.0, UP)], touch: [%w[fingers cup]]) }
  end

  # The scene made of a list is the one of model/scene.xml.
  def test_the_model_is_the_scenes
    mesh = File.expand_path("../vendor/mycobot_ros/stl/gripper_base.stl", __dir__)
    skip "the meshes are not fetched" unless File.exist?(mesh)
    file = MuJoCo::Model.load_xml(MuJoCo::Lib.open, File.expand_path("../model/scene.xml", __dir__))
    a = MuJoCo::Data.new(file).reset
    scene = Arm::Scene.new([BOX])
    b = scene.data.reset
    [a, b].each { |d| d.write(:ctrl, 0, [0.3, -0.4, -0.5, 0.2, 0.1, 0.6, 0.1]) }
    [a, b].each { |d| d.step(300) }
    a.read(:qpos, 0, file.nq).zip(b.read(:qpos, 0, file.nq)).each { |x, y| assert_in_delta x, y, 1e-6 }
  end
end
