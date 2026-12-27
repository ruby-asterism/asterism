# lib/kinematics.rb against known postures, and against MuJoCo's own
# positions of model/scene.xml (skipped when MuJoCo or the meshes are not
# fetched). No network.
require "minitest/autorun"
require_relative "../lib/kinematics"

class TestKinematics < Minitest::Test
  K = Arm::Kinematics.new
  SCENE = File.expand_path("../model/scene.xml", __dir__)
  MESH = File.expand_path("../vendor/mycobot_mujoco/meshes_mujoco/joint7.stl", __dir__)
  MUJOCO = File.expand_path("../../mujoco/lib/mujoco.rb", __dir__)

  def near(want, got, by = 1e-6)
    want.zip(got).each { |w, g| assert_in_delta w, g, by }
  end

  def test_upright
    near [0.0456, -0.06462, 0.15656 + 0.1104 + 0.096 + 0.07318], K.flange([0] * 6)
    near [0.1456, -0.06462, 0.43614], K.tool([0] * 6)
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
    # The fingers of the script's lowest posture: 12 mm over the desk.
    assert_in_delta 0.012, K.lowest([18.85, -34.63, -111.6, 56.23, 0, 18.85]), 0.0005
  end

  def test_agrees_with_mujoco
    skip "MuJoCo or the meshes are not fetched" unless File.exist?(MESH)
    require MUJOCO
    skip "MuJoCo is not fetched" unless File.exist?(ENV["MUJOCO_LIB"] || MuJoCo::Lib::VENDOR)

    model = MuJoCo::Model.load_xml(MuJoCo::Lib.open, SCENE)
    data = MuJoCo::Data.new(model)
    q = (1..6).map { |i| model.read(:jnt_qposadr, model.id(:joint, "joint#{i}"))[0] }
    site = model.id(:site, "tool")
    rng = Random.new(1)
    worst = 0.0
    200.times do
      a = [168, 120, 150, 145, 155, 180].map { |r| rng.rand(-r.to_f..r.to_f) }
      a.each_with_index { |deg, i| data.write(:qpos, q[i], deg * Math::PI / 180) }
      data.forward
      d = K.tool(a).zip(data.read(:site_xpos, 3 * site, 3)).sum { |u, v| (u - v)**2 }**0.5
      worst = [worst, d].max
    end
    puts format("tool position against MuJoCo, 200 postures: %.6f mm at most", worst * 1000)
    assert_operator worst, :<, 0.001
  end
end
