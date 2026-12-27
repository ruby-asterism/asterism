# One script for both arms: takes the box from its mark, carries it over and
# puts it down on the other mark. Only the node's name differs:
#
#   ruby examples/arm/script.rb --router tcp/127.0.0.1:7447 --arm twin
#   ruby examples/arm/script.rb --router tcp/127.0.0.1:7447 --arm desk
#
# The postures are for a 25 mm box whose middle is 200 mm in front of the
# arm's axis, and a place 200 mm to its left (model/scene.xml has both
# marks), with the adaptive gripper mounted along the flange (the point
# between the fingertips 105 mm from it, lib/kinematics.rb).
$LOAD_PATH.unshift(File.expand_path("../../lib", __dir__),
                   File.join(ENV["ASTERISM_ZENOH_DIR"] || File.expand_path("../../../asterism-zenoh", __dir__), "lib"))
require "asterism"
require "optparse"

UP      = [0, 0, 0, 0, 0, 0].freeze
#          joint1  joint2  joint3   joint4 joint5 joint6
OVER_IT = [17.97, -15.19, -82.25,   7.44, 0,     17.97].freeze  # 100 mm over the desk
AT_IT   = [17.97, -34.19, -105.51, 49.7,  0,     17.97].freeze  # the fingers around it
TURN    = 90 # degrees of joint 1 from the box to the place
OPEN    = 100
HOLD    = 25 # narrower than the box: the fingers keep pressing

opt = { router: "tcp/127.0.0.1:7447", arm: "twin", speed: 30, name: "arm_script" }
OptionParser.new do |o|
  o.on("--router LOC") { |v| opt[:router] = v }
  o.on("--arm NODE", "the arm's node ID: twin, desk (default twin)") { |v| opt[:arm] = v }
  o.on("--speed N", Float, "1 to 100 (default 30)") { |v| opt[:speed] = v }
  o.on("--name NODE", "this node's ID (default arm_script)") { |v| opt[:name] = v }
end.parse!

net = Asterism.connect(opt[:router], node: opt[:name], app: "script")
arm = net["#{opt[:arm]}/arm/body"]

# Waits for the job; another end than "done" ends the script.
finish = lambda do |what, id|
  t = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  s = arm.state
  until s["job"]["done"]
    sleep 0.05
    s = arm.state
  end
  job = s["job"]
  raise "job #{id} was replaced by job #{job['id']}" unless job["id"] == id
  raise "#{what}: #{job['status']} (#{job['why']})" unless job["status"] == "done"

  puts format("%-16s job %-3d %5.2f s  angles %s  gripper %s", what, id,
              Process.clock_gettime(Process::CLOCK_MONOTONIC) - t, s["angles"].inspect, s["gripper"])
end
move = ->(what, angles) { finish.(what, arm.move(angles, speed: opt[:speed])) }
grip = ->(what, value) { finish.(what, arm.grip(value)) }
turned = ->(angles) { [angles[0] + TURN, *angles[1..]] }

begin
  puts "#{opt[:arm]}: #{arm.info['kind']}, speed at most #{arm.info['max_speed']}"
  grip.("open", OPEN)
  move.("over the box", OVER_IT)
  move.("down to it", AT_IT)
  grip.("hold", HOLD)
  move.("up", OVER_IT)
  move.("across", turned.(OVER_IT))
  move.("down", turned.(AT_IT))
  grip.("let go", OPEN)
  move.("away", turned.(OVER_IT))
  move.("home", UP)
rescue Asterism::Error, RuntimeError => e
  abort "#{e.class}: #{e.message}"
rescue Interrupt
  arm.stop
  abort "stopped"
ensure
  net.close
end
