# The arm's twin: MuJoCo (examples/mujoco/lib/mujoco.rb, through Fiddle) runs
# a myCobot 280 with its adaptive gripper on a desk, in real time, as the
# Asterism object "<node>/arm/body" (lib/arm_body.rb has the calls).
#
#   ruby examples/mujoco/fetch.rb && ruby examples/arm/fetch.rb     # once
#   ruby examples/arm/twin.rb --router tcp/127.0.0.1:7447 [--node twin] [--mount vertical]
#
# Of the simulation only (the real arm has no such object), "<node>/arm/world":
#   world.reset     the arm upright, the box back on its mark
#   world.reset([{"name" => "wall", "size" => [0.02, 0.2, 0.1], "pos" => [0.1, 0.1, 0.05]}, ...])
#                   the arm upright and these things on the desk instead (lib/scene.rb); [] for none
#   world.objects   [{"name" => "box", "pos" => [x, y, z], "quat" => [w, x, y, z], "size" => [x, y, z], ...}]
# and the same list 10 times a second on asterism/<node>/arm/world, for view.rb,
# ros.rb and motion.rb. Metres; size is the whole width (lib/scene.rb).
require_relative "lib/arm_node"
require_relative "lib/twin_drive"
require "optparse"

# The box of model/scene.xml.
BOX = { "name" => "box", "shape" => "box", "size" => [0.025, 0.025, 0.025], "pos" => [0.2, 0.0, 0.0125], "mass" => 0.02 }.freeze

class World
  METHODS = { reset: { args: %w[things], arity: -1, doc: "The arm upright, the box back on its mark, or the things given (a list as objects returns)." },
              objects: { args: [], doc: "The things: name, shape, size, pos, quat." } }.freeze

  def initialize(scene, drive, body)
    @scene = scene
    @drive = drive
    @body = body
  end

  def reset(things = [BOX])
    scene = Arm::Scene.new(things, mount: @scene.mount)
    @body.stop
    @drive.enter(scene)
    @scene.close
    @scene = scene
    true
  end

  def close = @scene.close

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

scene = Arm::Scene.new([BOX], mount: opt[:mount])
drive = Arm::TwinDrive.new(scene)
body = Arm::Body.new(drive, kinematics: Arm::Kinematics.new(mount: opt[:mount]), max_speed: opt[:max_speed], log: Arm.method(:log))
node = Arm::Node.new(opt[:router], opt[:node], body, state_hz: 50.0) # for a smooth picture in view.rb
world = World.new(scene, drive, body)
node.net.expose("world", world, methods: World::METHODS)
things = node.net.publish("world", desc: "the things on the desk (the simulation only)")

running = true
trap("INT") { running = false }
trap("TERM") { running = false }
t0 = Arm.monotonic
next_world = t0
told = nil
begin
  while running
    now = Arm.monotonic
    # The simulated clock follows the wall clock; after a stall it goes on
    # from there instead of racing.
    t0 = now - drive.clock - 0.1 if now - t0 - drive.clock > 0.1
    drive.control while drive.clock < now - t0
    break unless node.poll

    # Right after a state, so that who gets both has them of one moment.
    if now >= next_world && node.told != told
      told = node.told
      things.put(drive.objects)
      next_world = [next_world + 0.1, now].max
    end
    sleep 0.002
  end
ensure
  Arm.log("closing")
  node.close
  world.close
end
