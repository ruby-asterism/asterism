# Shows an arm to ROS 2 and asks MoveIt for ways: the one place where the two
# worlds meet. It is an application on the Asterism network and, on the same
# Zenoh session, the ROS 2 node "arm_bridge" (rmw_zenoh), so nothing translates
# between them but the few lines here. A second process of it has the object
# "<arm>_ros/arm/solver" (lib/solver.rb) and the ROS 2 node "arm_solver".
#
#   ruby examples/arm/ros.rb --router tcp/127.0.0.1:7447 --arm twin
#
#   Asterism                          ROS 2
#   asterism/<arm>/arm/state    ->    /joint_states  sensor_msgs/JointState
#   asterism/<arm>/arm/world, asterism/<arm>_motion/arm/plan
#                               ->    /arm_markers   visualization_msgs/MarkerArray
#   solver.solve                ->    MoveIt's services (class MoveIt)
#   its answer: ways            <-
#
# Nothing in ROS 2 moves the arm. Every message is made from a
# state that came, so when the arm goes away so do they, and when it is back
# they go on.
require_relative "lib/solver"

# What ROS 2 is told, as Hashes of the messages' fields. ROS 2 wants radians,
# the joints' names of the maker's URDF, and x y z w for a rotation.
module ArmInROS
  JOINTS = %w[joint2_to_joint1 joint3_to_joint2 joint4_to_joint3 joint5_to_joint4 joint6_to_joint5 joint6output_to_joint6].freeze
  GRIPPER = "gripper_controller"   # the URDF's other finger joints follow it
  CLOSED = -0.7                    # rad, that joint at 0 and at 100
  OPEN = 0.15
  FRAME = "g_base"                 # the arm's base: x forward, z = 0 on the desk
  CUBE, SPHERE, CYLINDER, LINE_STRIP = 1, 2, 3, 4 # visualization_msgs/Marker
  SHAPES = { "box" => CUBE, "sphere" => SPHERE, "cylinder" => CYLINDER }.freeze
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
  # topic); hand: the point between the fingertips; trail: where it was;
  # planned: where it is to go.
  def markers(things, hand, trail, planned = [])
    list = [marker("desk", CUBE, [0.8, 0.8, 0.04], [0.72, 0.58, 0.42], at: [0.1, 0, -0.0205]), # model/scene.xml's
            marker("hand", SPHERE, [0.01] * 3, [1.0, 0.2, 0.1], at: hand)]
    list << marker("trail", LINE_STRIP, [0.002, 0, 0], [0.1, 0.5, 1.0], points: trail.map { |p| xyz(p) }) if trail.size > 1
    list << marker("planned", LINE_STRIP, [0.003, 0, 0], [1.0, 0.8, 0.0], points: planned.map { |p| xyz(p) }) if planned.size > 1
    things.each { |t| list << marker(t["name"], SHAPES.fetch(t["shape"] || "box"), t["size"], [0.9, 0.35, 0.2], at: t["pos"], turned: t["quat"]) }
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

# MoveIt's services as the solver (lib/solver.rb) asks them: degrees, the names
# of lib/scene.rb, places of the point between the fingertips. It plans on its
# own picture of the arm; nothing it answers moves anything.
class MoveIt
  GROUP = "arm"
  TIP = "tool"
  LINKS = { "base" => %w[joint1], "link1" => %w[joint2], "link2" => %w[joint3], "link3" => %w[joint4],
            "link4" => %w[joint5], "link5" => %w[joint6], "gripper" => %w[gripper_base],
            "fingers" => %w[gripper_left1 gripper_left2 gripper_left3 gripper_right1 gripper_right2 gripper_right3] }.freeze
  PARTS = LINKS.flat_map { |part, links| links.map { |l| [l, part] } }.to_h.freeze
  DESK = { "name" => "desk", "shape" => "box", "size" => [0.8, 0.8, 0.04], "pos" => [0.1, 0.0, -0.02], "quat" => [1, 0, 0, 0] }.freeze
  SUCCESS = 1          # moveit_msgs/MoveItErrorCodes
  REVOLUTE_JUMP = 0.2  # rad between two points of a straight way: more is another posture of the arm
  LINE_STEP = 0.003    # m between them
  SERVICES = { apply_planning_scene: "ApplyPlanningScene", compute_ik: "GetPositionIK", check_state_validity: "GetStateValidity",
               plan_kinematic_path: "GetMotionPlan", compute_cartesian_path: "GetCartesianPath" }.freeze

  def initialize(node)
    @clients = SERVICES.to_h { |name, type| [name, node.client("/#{name}", "moveit_msgs/srv/#{type}")] }
  end

  # The things, those in held going with the hand from start on, and the
  # pairs of names that may touch.
  def show(start, gripper, things, held, touch)
    @gripper = gripper
    fixed, taken = things.partition { |t| !held.include?(t["name"]) }
    names = LINKS.values.flatten + ["desk", *things.map { |t| t["name"] }]
    free = [*Arm::Scene::TOGETHER, *touch].to_h { |pair| [pair.sort, true] }
    part = names.to_h { |n| [n, PARTS[n] || n] }
    rows = names.map { |a| { enabled: names.map { |b| a == b || free.key?([part[a], part[b]].sort) } } }
    ask(:apply_planning_scene,
        scene: { robot_model_name: "firefighter",
                 robot_state: state(start).merge(is_diff: false, attached_collision_objects: attached(start, taken)),
                 allowed_collision_matrix: { entry_names: names, entry_values: rows },
                 world: { collision_objects: [DESK, *fixed].map { |t| object(t, ArmInROS::FRAME, t["pos"], t["quat"]) } } })
  end

  # Angles that bring the hand to place [pos, quat], looked for from the
  # angles near on; nil: none found. Not looked at: what the arm would touch.
  def reach(place, near)
    r = ask(:compute_ik, ik_request: { group_name: GROUP, ik_link_name: TIP, robot_state: state(near),
                                       pose_stamped: { header: { frame_id: ArmInROS::FRAME }, pose: pose(*place) },
                                       timeout: { nanosec: 10_000_000 } })
    r.error_code.val == SUCCESS ? degrees(r.solution.joint_state.name, r.solution.joint_state.position) : nil
  end

  # The pairs of names that are too near each other at these angles.
  def close(angles)
    r = ask(:check_state_validity, robot_state: state(angles), group_name: GROUP)
    r.contacts.map { |c| [c.contact_body_1, c.contact_body_2].map { |n| PARTS[n] || n }.sort }.uniq
  end

  # A way round everything: a list of angles, or nil when none was found in time.
  def way(start, goal, seconds)
    joints = ArmInROS::JOINTS.zip(goal).map do |name, deg|
      { joint_name: name, position: deg * Math::PI / 180, tolerance_above: 0.0001, tolerance_below: 0.0001, weight: 1.0 }
    end
    r = ask(:plan_kinematic_path, 3.0 + seconds,
            motion_plan_request: { group_name: GROUP, start_state: state(start), goal_constraints: [{ joint_constraints: joints }],
                                   num_planning_attempts: 1, allowed_planning_time: seconds,
                                   max_velocity_scaling_factor: 1.0, max_acceleration_scaling_factor: 1.0 }).motion_plan_response
    r.error_code.val == SUCCESS ? points(r.trajectory) : nil
  end

  # The straight way of the hand to place: [a list of angles, the share of the
  # way that they are]. free: whatever it touches.
  def line(start, place, free: false)
    r = ask(:compute_cartesian_path, 5.0, header: { frame_id: ArmInROS::FRAME }, start_state: state(start), group_name: GROUP,
                                          link_name: TIP, waypoints: [pose(*place)], max_step: LINE_STEP,
                                          revolute_jump_threshold: REVOLUTE_JUMP, avoid_collisions: !free)
    [points(r.solution), r.fraction]
  end

  private

  def ask(name, seconds = 3.0, **fields)
    @clients[name].call(request: fields, timeout: seconds)
  rescue Asterism::ROS::TimeoutError
    raise Arm::NotReady, "MoveIt does not answer (sim.sh start --plan or --rviz starts it)"
  end

  # is_diff: what the arm holds stays as show said.
  def state(angles)
    joints = ArmInROS.joint_state({ "angles" => angles, "gripper" => @gripper }, 0)
    { joint_state: joints.merge(header: { frame_id: ArmInROS::FRAME }), is_diff: true }
  end

  def pose(pos, quat)
    w, x, y, z = quat
    { position: ArmInROS.xyz(pos), orientation: { x: x, y: y, z: z, w: w } }
  end

  def object(thing, frame, pos, quat)
    x, y, z = thing["size"]
    shape = { "box" => { type: 1, dimensions: [x, y, z] }, "sphere" => { type: 2, dimensions: [x / 2] },
              "cylinder" => { type: 3, dimensions: [z, x / 2] } }.fetch(thing["shape"] || "box")
    { header: { frame_id: frame }, id: thing["name"], operation: 0, pose: pose([0, 0, 0], [1, 0, 0, 0]),
      primitives: [shape], primitive_poses: [pose(pos, quat)] }
  end

  # The things in the frame of the hand (its origin moved to the point tool).
  def attached(angles, things)
    return [] if things.empty?

    at, turn = Arm::Kinematics.new.hand(angles)
    back = turn.transpose
    things.map do |t|
      off = t["pos"].zip(at).map { |a, b| a - b }
      pos = back.map { |row| row.zip(off).sum { |a, b| a * b } }
      own = Arm::Kinematics.matrix(t["quat"])
      quat = Arm::Kinematics.quaternion(back.map { |row| (0..2).map { |j| (0..2).sum { |k| row[k] * own[k][j] } } })
      { link_name: TIP, object: object(t, TIP, pos, quat), touch_links: LINKS["fingers"] + LINKS["gripper"] }
    end
  end

  def points(trajectory)
    names = trajectory.joint_trajectory.joint_names
    trajectory.joint_trajectory.points.map { |p| degrees(names, p.positions) }
  end

  def degrees(names, positions)
    by = names.zip(positions).to_h
    ArmInROS::JOINTS.map { |n| by.fetch(n) * 180 / Math::PI }
  end
end

# <node>/arm/solver: lib/solver.rb on the network. A goal without a way is an
# answer, not an error.
class SolverObject
  METHODS = { solve: { args: %w[start goals], doc: "Ways for the hand over goals (pos or angles, lib/goals.rb) from start: angles, " \
                                                   "gripper, held. things:, speed:. Moves nothing. Returns ok and ways, each motion " \
                                                   "(t, angles) and ends (the time of each goal), or goal and why." } }.freeze

  def initialize(solver) = @solver = solver

  def solve(start, goals, **how)
    began = Arm.monotonic
    { "ok" => true, "ways" => @solver.solve(start, goals, **how) }
  rescue Arm::Solver::NoWay => e
    { "ok" => false, "goal" => e.goal, "why" => e.message }
  ensure
    Arm.log(format("%d goals solved in %.2f s", goals.is_a?(Array) ? goals.size : 1, Arm.monotonic - began))
  end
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
opt[:node] ||= "#{opt[:arm]}_ros"

%w[INT TERM].each { |s| trap(s) { raise Interrupt } } # ends net.run; a shell's "&" (sim.sh) has INT ignored

# The solver works for a second or more at a time, and what ROS 2 is shown must
# not wait for it: a process, a node and a session of its own.
solver = fork do
  Process.setproctitle("ros.rb solver")
  Asterism::ROS::TYPE_PATH << File.expand_path("msgs", __dir__) # MoveIt's types, which the gem does not have
  Asterism.connect(opt[:router], node: opt[:node], app: "arm") do |net|
    moveit = MoveIt.new(Asterism::ROS::Connection.new(net.zenoh).node("arm_solver"))
    net.expose("solver", SolverObject.new(Arm::Solver.new(moveit)), methods: SolverObject::METHODS,
                                                                    doc: "Finds ways for the arm's hand; no arm moves.")
    Arm.log("#{opt[:node]}/arm/solver on #{opt[:router]}")
    net.run
  end
end

begin
  Asterism.connect(opt[:router], node: "#{opt[:node]}_show", app: "arm") do |net|
    ros = Asterism::ROS::Connection.new(net.zenoh).node("arm_bridge")
    joint_states = ros.publisher("/joint_states", "sensor_msgs/msg/JointState")
    markers = ros.publisher("/arm_markers", "visualization_msgs/msg/MarkerArray")

    kinematics = Arm::Kinematics.new
    things = []
    hand = nil
    trail = []
    planned = []
    net.subscribe("#{opt[:arm]}/arm/world") { |list| things = list }
    net.subscribe("#{opt[:arm]}_motion/arm/plan") { |line| planned = line }
    net.subscribe("#{opt[:arm]}/arm/state") do |state, info|
      next unless state["angles"] # the arm has not been read yet

      joint_states << ArmInROS.joint_state(state, info.time)
      hand = kinematics.tool(state["angles"])
      trail << hand if trail.empty? || trail.last.zip(hand).sum { |a, b| (a - b)**2 } > STEP**2
      trail.shift if trail.size > TRAIL
    end
    ros.every(0.1) do
      markers << ArmInROS.markers(things, hand, trail, planned) if hand
      hand = nil # shown again only when the arm is heard again
    end

    puts "arm_bridge on #{opt[:router]}, for #{opt[:arm]}/arm"
    $stdout.flush
    net.run
  end
ensure
  Process.kill("TERM", solver)
  Process.wait(solver)
end
