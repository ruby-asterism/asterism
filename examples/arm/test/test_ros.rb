# ros.rb: the messages made of an arm's state, and the arm of the maker's URDF
# (what ROS 2 shows) against lib/kinematics.rb (skipped when it is not
# fetched). No network, no ROS 2.
require "minitest/autorun"
require "rexml/document"
require_relative "../ros"

class TestRos < Minitest::Test
  URDF = File.expand_path("../vendor/mycobot_ros/mycobot_description/urdf/mycobot_280_jn/" \
                          "mycobot_280_jn_adaptive_gripper_parallel.urdf", __dir__)
  LAUNCH = File.expand_path("../ros2/arm.launch.py", __dir__)
  STATE = { "angles" => [90, 0, -45, 0, 0, 180], "gripper" => 100.0 }.freeze

  def test_joint_state
    m = ArmInROS.joint_state(STATE, 1_700_000_000_123)
    assert_equal({ sec: 1_700_000_000, nanosec: 123_000_000 }, m[:header][:stamp])
    assert_equal 7, m[:name].size
    assert_equal 7, m[:position].size
    assert_in_delta Math::PI / 2, m[:position][0]
    assert_in_delta(-Math::PI / 4, m[:position][2])
    assert_in_delta 0.15, m[:position][6]
    assert_in_delta(-0.7, ArmInROS.joint_state(STATE.merge("gripper" => 0), 0)[:position][6])
  end

  def test_a_gripper_not_read_yet_is_left_out
    m = ArmInROS.joint_state(STATE.merge("gripper" => nil), 0)
    assert_equal ArmInROS::JOINTS, m[:name]
    assert_equal 6, m[:position].size
  end

  def test_markers
    hand = [0.1, 0.2, 0.3]
    names = ->(m) { m[:markers].map { |x| x[:ns] } }
    # An arm without a world, before its hand moved; a line needs two points.
    assert_equal %w[desk hand], names.(ArmInROS.markers([], hand, [hand]))
    box = { "name" => "box", "pos" => [0.2, 0, 0.0125], "quat" => [0.5, 0.1, 0.2, 0.3], "size" => [0.025] * 3 }
    m = ArmInROS.markers([box], hand, [[0, 0, 0], hand])
    assert_equal %w[desk hand trail box], names.(m)
    assert_equal({ x: 0.1, y: 0.2, z: 0.3, w: 0.5 }, m[:markers].last[:pose][:orientation])
    assert_equal 2, m[:markers][2][:points].size
    assert_equal %w[desk hand planned], names.(ArmInROS.markers([], hand, [hand], [hand, [0, 0, 0]]))
  end

  # MoveIt leaves out the same pairs as MuJoCo's side.
  def test_the_pairs_that_are_never_looked_at
    srdf = REXML::Document.new(File.read(File.expand_path("../ros2/arm.srdf", __dir__))).root
    out = srdf.get_elements("disable_collisions").map { |e| %w[link1 link2].map { |k| e.attributes[k] }.sort }
    want = Arm::Scene::TOGETHER.reject { |pair| pair.include?("desk") }.flat_map do |a, b|
      (MoveIt::LINKS[a].product(MoveIt::LINKS[b]) - MoveIt::LINKS[a].map { |x| [x, x] }).map(&:sort)
    end
    assert_equal want.uniq.sort, out.sort
  end

  def test_the_shapes_have_their_links
    links = File.read(LAUNCH)[/^LINKS = \{(.*?)\}/m, 1].scan(/"(\w+)": "(\w+)"/).to_h
    assert_equal Arm::Scene::BODIES.except("world").to_h { |body, part| [links[body], part] }, MoveIt::PARTS
  end

  def test_the_urdf_is_the_same_arm
    skip "examples/arm/fetch.rb has not run" unless File.exist?(URDF)

    robot = REXML::Document.new(File.read(URDF)).root
    joints = robot.get_elements("joint").to_h { |j| [j.attributes["name"], j] }
    [*ArmInROS::JOINTS, ArmInROS::GRIPPER].each { |n| assert joints.key?(n), n }
    limit = joints[ArmInROS::GRIPPER].elements["limit"]
    assert_equal [ArmInROS::CLOSED, ArmInROS::OPEN], %w[lower upper].map { |k| limit.attributes[k].to_f }

    tool = File.read(LAUNCH)[/^TOOL = \{(.*)\}/, 1]
    point = tool[/"xyz": "(.*?)"/, 1].split.map(&:to_f)
    [[0] * 6, [30, -20, -60, 20, 15, 40], [-80, -40, -50, 30, -60, -120], [140, 25, 40, -50, 80, 90],
     [-150, -60, 70, -90, 120, -170]].each do |angles|
      message = ArmInROS.joint_state({ "angles" => angles }, 0)
      at = place(joints.values, tool[/"parent": "(.*?)"/, 1], message[:name].zip(message[:position]).to_h, point)
      off = Math.sqrt(at.zip(Arm::Kinematics.new.tool(angles)).sum { |a, b| (a - b)**2 })
      assert_operator off, :<, 0.0001, angles.inspect
    end
  end

  private

  # A point of a link as the base sees it, from the link up to the base.
  def place(joints, link, turns, point)
    while (j = joints.find { |x| x.elements["child"].attributes["link"] == link })
      origin = j.elements["origin"].attributes
      roll, pitch, yaw = origin["rpy"].split.map(&:to_f)
      point = turn(point, 2, turns.fetch(j.attributes["name"], 0.0)) # every joint's axis is z
      point = turn(turn(turn(point, 0, roll), 1, pitch), 2, yaw)
      point = point.zip(origin["xyz"].split.map(&:to_f)).map(&:sum)
      link = j.elements["parent"].attributes["link"]
    end
    assert_equal ArmInROS::FRAME, link
    point
  end

  def turn(point, axis, angle)
    a, b = [1, 2, 0].rotate(axis)[0], [2, 0, 1].rotate(axis)[0]
    p = point.dup
    p[a] = point[a] * Math.cos(angle) - point[b] * Math.sin(angle)
    p[b] = point[a] * Math.sin(angle) + point[b] * Math.cos(angle)
    p
  end
end
