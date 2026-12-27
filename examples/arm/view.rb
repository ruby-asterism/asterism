# Shows an arm in MuJoCo's viewer from its state topic, so it works for the
# twin and for the real arm alike: subscribes asterism/<node>/arm/state (and
# .../arm/world, which only the twin sends) and what motion.rb plans, and hands
# each state as a line of JSON to view.py, which draws.
#
#   ruby examples/arm/view.rb --router tcp/127.0.0.1:7447 --arm twin             # a window
#   ruby examples/arm/view.rb --router tcp/127.0.0.1:7447 --arm twin --png a.png # one picture, no display
#
# view.py needs Python with the mujoco package (pip install mujoco, in a
# virtual environment); --python names that Python.
$LOAD_PATH.unshift(File.expand_path("../../lib", __dir__),
                   File.join(ENV["ASTERISM_ZENOH_DIR"] || File.expand_path("../../../asterism-zenoh", __dir__), "lib"))
require "asterism"
require "json"
require "optparse"
require_relative "lib/kinematics"

opt = { router: "tcp/127.0.0.1:7447", arm: "twin", python: "python3", png: nil, name: "arm_view", mount: "parallel" }
OptionParser.new do |o|
  o.on("--router LOC") { |v| opt[:router] = v }
  o.on("--arm NODE", "the arm's node ID (default twin)") { |v| opt[:arm] = v }
  o.on("--png FILE", "write one picture and end") { |v| opt[:png] = v }
  o.on("--python PATH", "the Python that has mujoco (default python3)") { |v| opt[:python] = v }
  o.on("--mount WAY", Arm::Kinematics::MOUNTS.keys, "how the gripper sits: parallel (default), vertical") { |v| opt[:mount] = v }
  o.on("--name NODE", "this node's ID (default arm_view)") { |v| opt[:name] = v }
end.parse!

command = [opt[:python], File.expand_path("view.py", __dir__),
           "--mount=#{Arm::Kinematics.mount(opt[:mount]).join(',')}"]
command += ["--png", opt[:png]] if opt[:png]
view = IO.popen(command, "w")
net = Asterism.connect(opt[:router], node: opt[:name], app: "view")
things = nil
planned = nil
sent = false
first = nil
net.subscribe("#{opt[:arm]}/arm/world") { |v| things = v }
net.subscribe("#{opt[:arm]}_motion/arm/plan") { |v| planned = v }
net.subscribe("#{opt[:arm]}/arm/state") do |s|
  next if s["angles"].nil? || (opt[:png] && sent)

  # The things and the planned way come on topics of their own, the way once
  # a second: a picture waits for them a little.
  first ||= Process.clock_gettime(Process::CLOCK_MONOTONIC)
  next if opt[:png] && (things.nil? || planned.nil?) && Process.clock_gettime(Process::CLOCK_MONOTONIC) - first < 1.2

  view.puts JSON.generate(s.merge("world" => things, "planned" => planned))
  view.flush
  sent = true
end
start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
trap("INT") { raise Interrupt } # a shell's "&" (sim.sh) has it ignored
begin
  while net.poll
    break if Process.waitpid(view.pid, Process::WNOHANG)

    late = Process.clock_gettime(Process::CLOCK_MONOTONIC) - start > 10
    abort "nothing on asterism/#{opt[:arm]}/arm/state within 10 s" if late && !sent
    sleep 0.005
  end
rescue Interrupt, Errno::EPIPE
  nil
ensure
  net.close
  view.close
end
