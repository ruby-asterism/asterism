# The real myCobot 280 as the Asterism object "<node>/arm/body", the same
# calls as the twin's (lib/arm_body.rb). bridge.rb, a process of its own on the
# arm's computer, passes the serial line on over TCP; this program runs there
# too, or on a PC.
#
#   ruby examples/arm/real.rb --router tcp/127.0.0.1:7447 --bridge 192.0.2.10:9000 [--node desk]
#   ruby examples/arm/real.rb --router tcp/127.0.0.1:7447 --serial /dev/ttyTHS1 --baud 1000000
#
# READ README.md "Before the real arm" FIRST. Starting this program only
# reads; the arm moves when somebody calls. It is told to stop when the
# router or the line to the arm is lost, and when this program ends.
require_relative "lib/arm_node"
require_relative "lib/mycobot"
require "optparse"

opt = { router: "tcp/127.0.0.1:7447", node: "desk", address: nil, baud: 1_000_000, max_speed: 40.0, tolerance: 3.0,
        tool: Arm::Kinematics::TOOL_LENGTH }
OptionParser.new do |o|
  o.on("--router LOC") { |v| opt[:router] = v }
  o.on("--node ID", "Asterism node ID (default desk)") { |v| opt[:node] = v }
  o.on("--bridge HOST:PORT", "bridge.rb on the arm's computer") do |v|
    host, _, port = v.rpartition(":")
    abort "--bridge takes HOST:PORT" if host.empty? || port !~ /\A\d+\z/
    opt[:address] = [host, port.to_i]
  end
  o.on("--serial DEVICE", "the arm's serial port on this machine, instead of --bridge") { |v| opt[:address] = v }
  o.on("--baud N", Integer, "with --serial (default 1000000; some versions 115200)") { |v| opt[:baud] = v }
  o.on("--max-speed N", Float, "the highest speed taken (default 40)") { |v| opt[:max_speed] = v }
  o.on("--tolerance DEG", Float, "an arm at rest this near its target has arrived (default 3.0)") { |v| opt[:tolerance] = v }
  o.on("--tool METRES", Float, "from the flange to the point between the fingertips (default 0.105)") { |v| opt[:tool] = v }
end.parse!
abort "real.rb: --bridge HOST:PORT or --serial DEVICE" unless opt[:address]
abort "real.rb: --max-speed 1 to 100" unless opt[:max_speed].between?(1, 100)

log = Arm.method(:log)
drive = MyCobot::Drive.new(opt[:address], baud: opt[:baud], log: log)
body = Arm::Body.new(drive, max_speed: opt[:max_speed], tolerance: opt[:tolerance],
                            kinematics: Arm::Kinematics.new(tool_length: opt[:tool]), log: log)
node = Arm::Node.new(opt[:router], opt[:node], body)

running = true
trap("INT") { running = false }
trap("TERM") { running = false }
begin
  while running
    drive.pump(Arm.monotonic)
    break unless node.poll

    sleep 0.003
  end
ensure
  body.halt("closing")
  node.close
  drive.close
end
