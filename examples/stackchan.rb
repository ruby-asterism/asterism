# An M5Stack StackChan running Family mruby (fmruby-core), from CRuby: its
# face, a balloon and the LEDs, then a word whenever somebody pets its head.
#
#   ruby examples/stackchan.rb --router tcp/192.0.2.2:7447
#        [--robot fmruby-aaaaaa] [--serve 60] [--look]
#
# The robot is on the network when its /home/asterism/config.toml names the
# router. It is the object <node>/stackchan/robot; its methods are the paths of
# the robot's HTTP API with the same limits:
#
#   face(name)                  neutral happy sad angry sleepy doubt love
#   look(yaw, pitch, speed)     degrees; nil leaves an axis as it is
#   gesture(name)               nod shake tilt home
#   led(r, g, b, pattern)       pattern: blink or breathe; led(off: true)
#   say(text, duration_ms)      a balloon (no voice)
#   volume(percent)  beep(freq_hz, duration_ms)  status
#
# What it refuses is an Asterism::RemoteError with the reason. A hand on the
# head is a value on <node>/stackchan/touch, one when it comes and one when it
# goes: {"type" => "touch" or "release", "zone" => "front", "middle" or "back",
# "uptime_ms" => ...}.
#
# The head moves only with --look.
#
# This repository's lib, and asterism-zenoh's next to it (ASTERISM_ZENOH_DIR
# overrides; an installed asterism-zenoh gem works too).
$LOAD_PATH.unshift(File.expand_path("../lib", __dir__),
                   File.join(ENV["ASTERISM_ZENOH_DIR"] || File.expand_path("../../asterism-zenoh", __dir__), "lib"))
require "asterism"
require "optparse"

opt = { router: "tcp/127.0.0.1:7447", node: "cruby", robot: nil, serve: 60 }
OptionParser.new do |o|
  o.on("--router LOC") { |v| opt[:router] = v }
  o.on("--node ID") { |v| opt[:node] = v }
  o.on("--robot ID", "the robot's node (default: the first one there)") { |v| opt[:robot] = v }
  o.on("--serve SECONDS", Float) { |v| opt[:serve] = v }
  o.on("--look", "turn the head too") { opt[:look] = true }
end.parse!

$stdout.sync = true

Asterism.connect(opt[:router], node: opt[:node], app: "stackchan_friend") do |net|
  path = "#{opt[:robot] || '*'}/stackchan/robot"
  robot = nil
  50.times do
    net.poll
    break if (robot = net.each(path).first)
    sleep 0.1
  end
  abort "no #{path} on #{opt[:router]}" unless robot
  node = robot.asterism_path.split("/")[0]
  puts "#{node}: #{robot.status}"

  robot.face("happy")
  robot.led(0, 40, 40, "breathe")
  robot.say("Hello from CRuby", 3000)
  if opt[:look]
    robot.look(-20, 40)
    sleep 1
    robot.gesture("home")
  end
  begin
    robot.face("laugh")
  rescue Asterism::RemoteError => e
    puts "refused: #{e.message}"
  end

  # A block of subscribe only notes what came; the calls are made outside it.
  touches = []
  net.subscribe("#{node}/stackchan/touch") { |v| touches << v }
  puts "pet its head (#{opt[:serve].to_i} s, Ctrl-C ends)"
  t_end = Time.now + opt[:serve]
  while Time.now < t_end && net.poll
    while (t = touches.shift)
      puts "#{t['type']} #{t['zone']}"
      robot.say(t["type"] == "touch" ? "That is nice!" : "Again?", 2000)
    end
    sleep 0.02
  end
  robot.led(off: true)
  robot.face("neutral")
rescue Interrupt
  nil
end
