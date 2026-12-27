# The arm's twin: MuJoCo (examples/mujoco/lib/mujoco.rb, through Fiddle) runs
# a myCobot 280 with its adaptive gripper on a desk, in real time, as the
# Asterism object "<node>/arm/body" (lib/arm_body.rb has the calls).
#
#   ruby examples/mujoco/fetch.rb && ruby examples/arm/fetch.rb     # once
#   ruby examples/arm/twin.rb --router tcp/127.0.0.1:7447 [--node twin] [--mount vertical]
#
# Of the simulation only (the real arm has no such object), "<node>/arm/world":
#   world.reset     the arm upright, the box back on its mark
#   world.objects   [{"name" => "box", "pos" => [x, y, z], "quat" => [w, x, y, z], "size" => [x, y, z]}]
# and the same list 10 times a second on asterism/<node>/arm/world, for view.rb
# and ros.rb. Metres; size is the whole width.
require_relative "lib/arm_node"
require_relative "../mujoco/lib/mujoco"
require "optparse"

# The simulated arm as a drive (see lib/arm_body.rb).
class TwinDrive
  STEPS = 5           # physics steps per control period (2 ms x 5 = 100 Hz)
  CLOSED = -0.7       # rad, the gripper's joint at 0 and at 100 (the URDF's range)
  OPEN = 0.15
  # The gripper's six hinges and which way each turns with the motor's.
  LINKAGE = { "gripper" => 1, "left2" => 1, "left1" => -1, "right3" => -1, "right2" => -1, "right1" => 1 }.freeze
  FOLLOW_LAG = 0.03   # s: a followed target is approached by a share of the way, which rounds its steps off
  SERVO_LAG = 0.06    # s: (kv + damping) / kp of model/arm.xml's joints. While following, the servos are told
                      # this much ahead, or the arm would come behind and run on after the last target
  GRIP_FULL = 200.0   # gripper units per second at speed 100 (provisional)
  JOINTS = %w[joint1 joint2 joint3 joint4 joint5 joint6].freeze
  BOX = [0.025, 0.025, 0.025].freeze # m, the box of model/scene.xml
  STILL = ([0.0] * 6).freeze
  DEG = 180.0 / Math::PI

  attr_reader :reading, :angles, :gripper
  alias gripper_reading reading # both are read at once

  def initialize(path, mount: "parallel")
    @lib = MuJoCo::Lib.open
    @model = MuJoCo::Model.load_xml(@lib, path)
    turn_gripper(mount)
    @data = MuJoCo::Data.new(@model)
    @q = JOINTS.map { |n| @model.read(:jnt_qposadr, @model.id(:joint, n))[0] }
    @act = JOINTS.map { |n| @model.id(:actuator, n) }
    @linkage = LINKAGE.map { |n, way| [@model.read(:jnt_qposadr, @model.id(:joint, n))[0], way] }
    @grip_act = @model.id(:actuator, "gripper")
    @tool = @model.id(:site, "tool")
    @box = @model.read(:jnt_qposadr, @model.id(:joint, "box"))[0]
    @steps = 0
    @reading = 0
    reset
  end

  def kind = "twin"
  def features = %w[move grip stop follow]
  def problem = nil
  def error = nil
  def power = true

  # Simulated seconds since the start, through resets (paces the main loop).
  def clock = @steps * @model.timestep

  def reset
    @data.reset
    @linkage.each { |i, way| @data.write(:qpos, i, way * CLOSED) }
    @data.forward
    @way = nil
    @chase = nil
    @at = [0.0] * 6      # where the servos are told to be, degrees
    @grip_at = 0.0
    @grip_to = 0.0
    @grip_step = 0.0
    read
  end

  # All joints start and arrive together, slow at both ends; the fastest one
  # peaks at the speed.
  def move(angles, speed)
    far = angles.zip(@at).map { |a, b| (a - b).abs }.max
    seconds = 1.5 * far / (Arm::FULL_SPEED * speed / 100.0)
    @chase = nil
    @way = { from: @at, to: angles, seconds: [seconds, 0.1].max, t: 0.0 }
  end

  def follow(angles, speed)
    @way = nil
    @chase = { to: angles, step: Arm::FULL_SPEED * speed / 100.0 * STEPS * @model.timestep }
  end

  def grip(value, speed)
    @grip_to = value
    @grip_step = GRIP_FULL * speed / 100.0 * STEPS * @model.timestep
  end

  def halt(gripper)
    @way = nil
    @chase = nil
    @grip_to = @grip_at = @gripper if gripper
  end

  # One control period.
  def control
    dt = STEPS * @model.timestep
    if @way
      @way[:t] += dt
      s = [@way[:t] / @way[:seconds], 1.0].min
      s = s * s * (3.0 - 2.0 * s)
      @at = @way[:from].zip(@way[:to]).map { |a, b| a + (b - a) * s }
      @way = nil if s >= 1.0
    end
    lead = @chase ? chase(dt) : STILL
    @grip_at += (@grip_to - @grip_at).clamp(-@grip_step, @grip_step)
    @at.each_with_index { |a, i| @data.write(:ctrl, @act[i], (a + lead[i]) / DEG) }
    @data.write(:ctrl, @grip_act, CLOSED + (OPEN - CLOSED) * @grip_at / 100.0)
    @data.step(STEPS)
    @steps += STEPS
    read
  end

  def objects
    v = @data.read(:qpos, @box, 7)
    [{ "name" => "box", "pos" => v[0, 3].map { |x| x.round(4) }, "quat" => v[3, 4].map { |x| x.round(4) }, "size" => BOX }]
  end

  # The simulator's own position of the point between the fingertips.
  def tool = @data.read(:site_xpos, 3 * @tool, 3)

  def close
    @data.close
    @model.close
  end

  private

  # The model has the gripper as in the parallel URDF.
  def turn_gripper(mount)
    body = @model.id(:body, "gripper")
    pos, quat = Arm::Kinematics.mount(mount)
    pos.each_with_index { |v, i| @model.write(:body_pos, 3 * body + i, v) }
    quat.each_with_index { |v, i| @model.write(:body_quat, 4 * body + i, v) }
  end

  # Towards the followed target; the joints keep their proportions when the
  # fastest one is held to its limit. Returns how far ahead the servos are told.
  def chase(dt)
    way = @chase[:to].zip(@at).map { |a, b| (a - b) * (1.0 - Math.exp(-dt / FOLLOW_LAG)) }
    far = way.map(&:abs).max
    way.map! { |d| d * @chase[:step] / far } if far > @chase[:step]
    @at = @at.zip(way).map { |a, d| a + d }
    way.map { |d| d / dt * SERVO_LAG }
  end

  def read
    @angles = @q.map { |i| @data.read(:qpos, i)[0] * DEG }
    @gripper = ((@data.read(:qpos, @linkage[0][0])[0] - CLOSED) / (OPEN - CLOSED) * 100.0).clamp(0.0, 100.0)
    @reading += 1
  end
end

class World
  def initialize(drive, body)
    @drive = drive
    @body = body
  end

  def reset
    @body.stop
    @drive.reset
    true
  end

  def objects = @drive.objects
end

return unless $PROGRAM_NAME == __FILE__

opt = { router: "tcp/127.0.0.1:7447", node: "twin", max_speed: 100.0, mount: "parallel" }
OptionParser.new do |o|
  o.on("--router LOC") { |v| opt[:router] = v }
  o.on("--node ID", "Asterism node ID (default twin)") { |v| opt[:node] = v }
  o.on("--max-speed N", Float, "the highest speed taken (default 100; the real arm's is 40)") { |v| opt[:max_speed] = v }
  o.on("--mount WAY", Arm::Kinematics::MOUNTS.keys, "the gripper's fingers along the flange's axis (parallel, default)",
       "or across it (vertical)") { |v| opt[:mount] = v }
end.parse!

drive = TwinDrive.new(File.expand_path("model/scene.xml", __dir__), mount: opt[:mount])
body = Arm::Body.new(drive, kinematics: Arm::Kinematics.new(mount: opt[:mount]), max_speed: opt[:max_speed], log: Arm.method(:log))
node = Arm::Node.new(opt[:router], opt[:node], body, state_hz: 50.0) # for a smooth picture in view.rb
node.net.expose("world", World.new(drive, body), methods: { reset: 0, objects: 0 })
things = node.net.publish("world", desc: "the things on the desk (the simulation only)")

running = true
trap("INT") { running = false }
trap("TERM") { running = false }
t0 = Arm.monotonic
next_world = t0
begin
  while running
    now = Arm.monotonic
    # The simulated clock follows the wall clock; after a stall it goes on
    # from there instead of racing.
    t0 = now - drive.clock - 0.1 if now - t0 - drive.clock > 0.1
    drive.control while drive.clock < now - t0
    break unless node.poll

    if now >= next_world
      things.put(drive.objects)
      next_world = [next_world + 0.1, now].max
    end
    sleep 0.002
  end
ensure
  Arm.log("closing")
  node.close
  drive.close
end
