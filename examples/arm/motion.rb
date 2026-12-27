# Moves an arm's hand: the object "<arm>_motion/arm/motion" (lib/motion.rb has
# the calls), steered in real time or to goals by a motion that was planned and
# tried first. It asks the arm's body, twin.rb's or another's, to follow the
# targets it makes 50 times a second.
#
#   ruby examples/arm/motion.rb --router tcp/127.0.0.1:7447 --arm twin [--node twin_motion] [--mount vertical]
#
# It keeps the arm from itself, the desk and the things on it (lib/ahead.rb).
# What is there it reads from the topic asterism/<arm>/arm/world; an arm
# without that topic has to be told by set_scene.
#
# Plans need two more programs: <arm>_ros/arm/solver (ros.rb with MoveIt) for
# the ways and <arm>_rehearsal/arm/rehearsal (rehearsal.rb) to try them. Without
# them the hand is steered all the same and a plan fails with the reason.
#
# The state goes 10 times a second to the topic asterism/<node>/arm/motion, the
# way of the hand that is planned, once a second, to asterism/<node>/arm/plan.
# To stop the arm call its body's stop, not this program: the arm stops
# whatever becomes of this one.
$LOAD_PATH.unshift(File.expand_path("../../lib", __dir__),
                   File.join(ENV["ASTERISM_ZENOH_DIR"] || File.expand_path("../../../asterism-zenoh", __dir__), "lib"))
require "asterism"
require "optparse"
require_relative "lib/motion"

# The arm's body on the network, as lib/motion.rb wants it.
class RemoteArm
  # A future whose value is one entry of the answer.
  Part = Struct.new(:future, :key) do
    def done? = future.done?
    def value = future.value[key]
  end

  def initialize(net, node) = @body = net["#{node}/arm/body", timeout: 1.0].async
  def angles = Part.new(@body.state, "angles")
  def follow(angles, job) = job ? @body.follow(angles, job: job) : @body.follow(angles)
  def grip(value) = @body.grip(value)
  def stop = @body.stop
end

opt = { router: "tcp/127.0.0.1:7447", arm: "twin", node: nil, mount: "parallel" }
OptionParser.new do |o|
  o.on("--router LOC") { |v| opt[:router] = v }
  o.on("--arm NODE", "the arm's node ID (default twin)") { |v| opt[:arm] = v }
  o.on("--node ID", "this node's ID (default <arm>_motion)") { |v| opt[:node] = v }
  o.on("--mount WAY", Arm::Kinematics::MOUNTS.keys, "as given to the arm: parallel (default), vertical") { |v| opt[:mount] = v }
end.parse!
opt[:node] ||= "#{opt[:arm]}_motion"

ahead = Arm::Ahead.new(mount: opt[:mount])
hand = Arm::Hand.new(mount: opt[:mount], ahead: ahead)
net = Asterism.connect(opt[:router], node: opt[:node], app: "arm")
planner = Arm::Planner.new(net["#{opt[:arm]}_ros/arm/solver", timeout: 60].async,
                           net["#{opt[:arm]}_rehearsal/arm/rehearsal", timeout: 60].async, mount: opt[:mount])
motion = Arm::Motion.new(RemoteArm.new(net, opt[:arm]), hand, ahead, name: opt[:arm], planner: planner, log: Arm.method(:log))
net.expose("motion", motion, methods: Arm::Motion::METHODS, caller: :from, doc: "Moves the hand of #{opt[:arm]}/arm/body: see info.")
topic = net.publish("motion", type: :state, desc: "what motion.state returns", ts: true)
planned = net.publish("plan", type: :state, desc: "the way of the hand that is planned or run: a list of [x, y, z] in metres")
net.subscribe("#{opt[:arm]}/arm/state") { |s| motion.seen(s["angles"], s["gripper"], s["job"]) }
net.subscribe("#{opt[:arm]}/arm/world") { |things| motion.saw(things) }
Arm.log("#{opt[:node]}/arm/motion on #{opt[:router]}, for #{opt[:arm]}/arm/body")

running = true
trap("INT") { running = false }
trap("TERM") { running = false }
next_state = Arm.monotonic
line = nil
next_line = next_state
begin
  while running && net.poll
    now = Arm.monotonic
    motion.halt("the connection to the router is lost") if net.reconnecting?
    motion.tick(now)
    if now >= next_state
      topic.put(motion.state) unless net.reconnecting?
      next_state = [next_state + 0.1, now].max
    end
    if (motion.line != line || now >= next_line) && !net.reconnecting?
      planned.put(line = motion.line)
      next_line = now + 1.0
    end
    sleep 0.001
  end
ensure
  Arm.log("closing")
  net.close
  hand.close
  ahead.close
end
