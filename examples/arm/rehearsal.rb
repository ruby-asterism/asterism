# Tries planned motions in MuJoCo before an arm makes them: the object
# "<node>/arm/rehearsal" (lib/rehearsal.rb has what it looks at).
#
#   ruby examples/arm/rehearsal.rb --router tcp/127.0.0.1:7447 [--node twin_rehearsal] [--mount vertical]
#
#   rehearsal.try({ "angles" => arm.state["angles"], "gripper" => 100 },
#                 [{ "t" => 2.0, "angles" => [...] }, { "t" => 2.0, "grip" => 25 }, ...],
#                 things: world.objects, touch: [["fingers", "box"], ["box", "desk"]])
#
# It moves no arm and asks none: who calls gives everything. A call takes up
# to a few seconds, and the next one waits: give the proxy a timeout of 30.
$LOAD_PATH.unshift(File.expand_path("../../lib", __dir__),
                   File.join(ENV["ASTERISM_ZENOH_DIR"] || File.expand_path("../../../asterism-zenoh", __dir__), "lib"))
require "asterism"
require "optparse"
require_relative "lib/rehearsal"

RubyVM::YJIT.enable if defined?(RubyVM::YJIT) && RubyVM::YJIT.respond_to?(:enable)

opt = { router: "tcp/127.0.0.1:7447", node: "twin_rehearsal", mount: "parallel" }
OptionParser.new do |o|
  o.on("--router LOC") { |v| opt[:router] = v }
  o.on("--node ID", "this node's ID (default twin_rehearsal)") { |v| opt[:node] = v }
  o.on("--mount WAY", Arm::Kinematics::MOUNTS.keys, "the arm's gripper: parallel (default), vertical") { |v| opt[:mount] = v }
end.parse!

# The rehearsal with a line in the log for each try.
class Stage
  def initialize(rehearsal) = @rehearsal = rehearsal

  def try(start, motion, **how)
    r = @rehearsal.try(start, motion, **how)
    Arm.log(format("%.1f s of motion, %d runs in %.2f s: %s", r["seconds"], r["runs"], r["took"], r["ok"] ? "ok" : r["why"]))
    r
  end
end

net = Asterism.connect(opt[:router], node: opt[:node], app: "arm")
net.expose("rehearsal", Stage.new(Arm::Rehearsal.new(mount: opt[:mount])),
           doc: "Tries a motion of the arm in MuJoCo; no arm moves.",
           methods: { try: { args: %w[start motion], doc: "start: angles, gripper (grip: what it was told). motion: a list of " \
                                                          "t with angles, grip and/or touch. things:, touch: pairs of names, off: degrees, " \
                                                          "max_speed:. Returns ok, or why, what, at, t." } })
Arm.log("#{opt[:node]}/arm/rehearsal on #{opt[:router]}")

running = true
trap("INT") { running = false }
trap("TERM") { running = false }
sleep 0.005 while running && net.poll
Arm.log("closing")
net.close
