# Prints the arm's angles, gripper, power and error. Nothing moves.
$LOAD_PATH.unshift(File.expand_path("../../lib", __dir__),
                   File.join(ENV["ASTERISM_ZENOH_DIR"] || File.expand_path("../../../asterism-zenoh", __dir__), "lib"))
require "asterism"
net = Asterism.connect(ENV.fetch("ARM_ROUTER", "tcp/127.0.0.1:7447"), node: "arm_state", app: "state")
net[ENV.fetch("ARM_NODE", "desk") + "/arm/body"].state.each { |k, v| puts "#{k}: #{v.inspect}" }
net.close
