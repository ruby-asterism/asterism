# lib/kinematics.rb against known postures, and against MuJoCo's own
# positions of model/scene.xml (skipped when MuJoCo or the meshes are not
# fetched). No network.
require "minitest/autorun"
require_relative "../lib/kinematics"

class TestKinematics < Minitest::Test
  K = Arm::Kinematics.new
  SCENE = File.expand_path("../model/scene.xml", __dir__)
  MESH = File.expand_path("../vendor/mycobot_ros/stl/gripper_base.stl", __dir__)
  MUJOCO = File.expand_path("../../mujoco/lib/mujoco.rb", __dir__)

  def near(want, got, by = 1e-6)
    want.zip(got).each { |w, g| assert_in_delta w, g, by }
  end

  def test_upright
    near [0.0456, -0.06462, 0.15656 + 0.1104 + 0.096 + 0.07318], K.flange([0] * 6)
    # The flange points forward; the tool's x and y on it are up to 8 mm.
    x, y, z = K.tool([0] * 6)
    near [0.0456 + 0.105], [x], 0.0002
    assert_operator Math.hypot(y + 0.06462, z - 0.43614), :<, 0.009
    # Across the flange instead: the point is beside it.
    x, y, z = Arm::Kinematics.new(mount: "vertical").tool([0] * 6)
    near [0.0456 + 0.0139 - 0.0082], [x]
    near [0.071], [Math.hypot(y + 0.06462, z - 0.43614)], 0.0001
  end

  def test_tool_length
    x = K.tool([0] * 6)[0]
    near [x + 0.02], [Arm::Kinematics.new(tool_length: 0.125).tool([0] * 6)[0]], 1e-5
    assert_equal [0.105, 0.071], %w[parallel vertical].map { |m| Arm::Kinematics.new(mount: m).tool_length }
    assert_raises(ArgumentError) { Arm::Kinematics.new(mount: "sideways") }
  end

  def test_joint1_turns_the_whole_arm
    x, y, z = K.tool([10, -20, -60, 30, 5, 0])
    x2, y2, z2 = K.tool([100, -20, -60, 30, 5, 0])
    near [-y, x, z], [x2, y2, z2]
  end

  def test_lowest
    assert_operator K.lowest([0] * 6), :>, 0.1
    assert_operator K.lowest([0, -110, 0, 0, 0, 0]), :<, 0.1
    assert_operator K.lowest([0, -119, -40, 0, 0, 0]), :<, 0.0
    # The script's lowest posture: closed fingertips would be 6 mm over the desk.
    assert_in_delta 0.0063, K.lowest([17.97, -34.19, -105.51, 49.7, 0, 17.97]), 0.0005
  end

  LINKAGE = { "gripper" => 1, "left2" => 1, "left1" => -1, "right3" => -1, "right2" => -1, "right1" => 1 }.freeze

  def model
    skip "MuJoCo or the meshes are not fetched" unless File.exist?(MESH)
    require MUJOCO
    skip "MuJoCo is not fetched" unless File.exist?(ENV["MUJOCO_LIB"] || MuJoCo::Lib::VENDOR)

    MuJoCo::Model.load_xml(MuJoCo::Lib.open, SCENE)
  end

  def pose(model, data, name, angle)
    data.write(:qpos, model.read(:jnt_qposadr, model.id(:joint, name))[0], angle)
  end

  def test_agrees_with_mujoco
    Arm::Kinematics::MOUNTS.each_key do |mount|
      m = model
      body = m.id(:body, "gripper")
      pos, quat = Arm::Kinematics.mount(mount)
      pos.each_with_index { |v, i| m.write(:body_pos, 3 * body + i, v) }
      quat.each_with_index { |v, i| m.write(:body_quat, 4 * body + i, v) }
      data = MuJoCo::Data.new(m)
      site = m.id(:site, "tool")
      k = Arm::Kinematics.new(mount: mount)
      rng = Random.new(1)
      worst = 200.times.map do
        a = [168, 120, 150, 145, 155, 180].map { |r| rng.rand(-r.to_f..r.to_f) }
        a.each_with_index { |deg, i| pose(m, data, "joint#{i + 1}", deg * Math::PI / 180) }
        data.forward
        k.tool(a).zip(data.read(:site_xpos, 3 * site, 3)).sum { |u, v| (u - v)**2 }**0.5
      end.max
      puts format("tool position against MuJoCo, %s, 200 postures: %.6f mm at most", mount, worst * 1000)
      assert_operator worst, :<, 0.001
    end
  end

  # The distance between the fingers' inner faces over the gripper's range
  # (the angles of twin.rb), and how far forward the tips are.
  def test_the_gripper_opens_steadily
    m = model
    data = MuJoCo::Data.new(m)
    pads = %w[pad_l pad_r].map { |n| m.id(:geom, n) }
    half = m.read(:geom_size, 3 * pads[0], 3)
    site = m.id(:site, "tool")
    gaps, tips = (0..100).step(10).map do |v|
      LINKAGE.each { |n, way| pose(m, data, n, way * (-0.7 + 0.85 * v / 100)) }
      data.forward
      l, r = pads.map { |g| data.read(:geom_xpos, 3 * g, 3) }
      # The arm is upright: the fingers point along x.
      width = (r[1] - l[1]).abs - 2 * half[0]
      [width, [l[0], r[0]].max + half[1] - data.read(:site_xpos, 3 * site, 3)[0]]
    end.transpose
    puts format("finger gap at 0 / 50 / 100: %.1f / %.1f / %.1f mm", *gaps.values_at(0, 5, 10).map { |g| g * 1000 })
    assert_equal gaps.sort, gaps
    near [0.0060, 0.0435], [gaps.first, gaps.last], 0.0002
    # What the height check takes for the tips.
    near [Arm::Kinematics::TIP_CLOSED, Arm::Kinematics::TIP_OPEN], [tips.first, tips.last], 0.0005
  end
end
