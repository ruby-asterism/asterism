# Shows an arm to ROS 2: the one place where the two worlds meet. It is an
# application on the Asterism network and, on the same Zenoh session, the
# ROS 2 node "arm_bridge" (rmw_zenoh), so nothing translates between them but
# the few lines here.
#
#   ruby examples/arm/ros.rb --router tcp/127.0.0.1:7447 --arm twin
#
#   Asterism                          ROS 2
#   asterism/<arm>/arm/state    ->    /joint_states  sensor_msgs/JointState
#   asterism/<arm>/arm/world    ->    /arm_markers   visualization_msgs/MarkerArray
#
# One way only: nothing in ROS 2 moves the arm. Every message is made from a
# state that came, so when the arm goes away so do they, and when it is back
# they go on.
require_relative "lib/kinematics"

# What ROS 2 is told, as Hashes of the messages' fields. ROS 2 wants radians,
# the joints' names of the maker's URDF, and x y z w for a rotation.
module ArmInROS
  JOINTS = %w[joint2_to_joint1 joint3_to_joint2 joint4_to_joint3 joint5_to_joint4 joint6_to_joint5 joint6output_to_joint6].freeze
  GRIPPER = "gripper_controller"   # the URDF's other finger joints follow it
  CLOSED = -0.7                    # rad, that joint at 0 and at 100
  OPEN = 0.15
  FRAME = "g_base"                 # the arm's base: x forward, z = 0 on the desk
  CUBE, SPHERE, LINE_STRIP = 1, 2, 4 # visualization_msgs/Marker
  LIFETIME = { sec: 1 }.freeze     # a marker nobody renews goes away

  module_function

  # state: what <arm>/arm/state brings; ms: when the arm sent it.
  def joint_state(state, ms)
    names = JOINTS
    angles = state["angles"].map { |deg| deg * Math::PI / 180 }
    if state["gripper"]
      names += [GRIPPER]
      angles += [CLOSED + (OPEN - CLOSED) * state["gripper"] / 100.0]
    end
    { header: { stamp: { sec: ms / 1000, nanosec: ms % 1000 * 1_000_000 } }, name: names, position: angles }
  end

  # things: what <arm>/arm/world brings (none for an arm that has no such
  # topic); hand: the point between the fingertips; trail: where it was.
  def markers(things, hand, trail)
    list = [marker("desk", CUBE, [0.8, 0.8, 0.04], [0.72, 0.58, 0.42], at: [0.1, 0, -0.0205]), # model/scene.xml's
            marker("hand", SPHERE, [0.01] * 3, [1.0, 0.2, 0.1], at: hand)]
    list << marker("trail", LINE_STRIP, [0.002, 0, 0], [0.1, 0.5, 1.0], points: trail.map { |p| xyz(p) }) if trail.size > 1
    things.each { |t| list << marker(t["name"], CUBE, t["size"], [0.9, 0.35, 0.2], at: t["pos"], turned: t["quat"]) }
    { markers: list }
  end

  def marker(name, type, size, color, at: [0, 0, 0], turned: [1, 0, 0, 0], points: [])
    w, x, y, z = turned
    { header: { frame_id: FRAME }, ns: name, type: type, scale: xyz(size),
      color: { r: color[0], g: color[1], b: color[2], a: 1.0 },
      pose: { position: xyz(at), orientation: { x: x, y: y, z: z, w: w } }, points: points, lifetime: LIFETIME }
  end

  def xyz(v) = { x: v[0], y: v[1], z: v[2] }
end

return unless $PROGRAM_NAME == __FILE__

$LOAD_PATH.unshift(File.expand_path("../../lib", __dir__),
                   File.join(ENV["ASTERISM_ZENOH_DIR"] || File.expand_path("../../../asterism-zenoh", __dir__), "lib"))
require "asterism"
require "optparse"

STEP = 0.002  # m the hand moves before the trail gets another point
TRAIL = 400   # points kept

opt = { router: "tcp/127.0.0.1:7447", arm: "twin", node: nil }
OptionParser.new do |o|
  o.on("--router LOC") { |v| opt[:router] = v }
  o.on("--arm NODE", "the arm's node ID (default twin)") { |v| opt[:arm] = v }
  o.on("--node ID", "this node's Asterism ID (default <arm>_ros)") { |v| opt[:node] = v }
end.parse!

%w[INT TERM].each { |s| trap(s) { raise Interrupt } } # ends net.run; a shell's "&" (sim.sh) has INT ignored

Asterism.connect(opt[:router], node: opt[:node] || "#{opt[:arm]}_ros", app: "arm") do |net|
  ros = Asterism::ROS::Connection.new(net.zenoh).node("arm_bridge")
  joint_states = ros.publisher("/joint_states", "sensor_msgs/msg/JointState")
  markers = ros.publisher("/arm_markers", "visualization_msgs/msg/MarkerArray")

  kinematics = Arm::Kinematics.new
  things = []
  hand = nil
  trail = []
  net.subscribe("#{opt[:arm]}/arm/world") { |list| things = list }
  net.subscribe("#{opt[:arm]}/arm/state") do |state, info|
    next unless state["angles"] # the arm has not been read yet

    joint_states << ArmInROS.joint_state(state, info.time)
    hand = kinematics.tool(state["angles"])
    trail << hand if trail.empty? || trail.last.zip(hand).sum { |a, b| (a - b)**2 } > STEP**2
    trail.shift if trail.size > TRAIL
  end
  ros.every(0.1) do
    markers << ArmInROS.markers(things, hand, trail) if hand
    hand = nil # shown again only when the arm is heard again
  end

  puts "arm_bridge on #{opt[:router]}, for #{opt[:arm]}/arm"
  $stdout.flush
  net.run
end
