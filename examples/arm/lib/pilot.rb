# For a script that moves the hand to goals and waits: motion.rb's go, until
# it is over.
#
#   Arm::Pilot.open("twin") do |pilot|
#     pilot.go([{ pos: [0.2, 0, 0.1] }, { pos: [0, 0.2, 0.1] }])
#   end
#
# ARM_ROUTER and ARM_NODE say which arm when the script does not. Ctrl-C
# stops the arm.
$LOAD_PATH.unshift(File.expand_path("../../../lib", __dir__),
                   File.join(ENV["ASTERISM_ZENOH_DIR"] || File.expand_path("../../../../asterism-zenoh", __dir__), "lib"))
require "asterism"

module Arm
  class Pilot
    # The motion was not made, or not to its end.
    class Failed < StandardError; end

    def self.open(arm = nil, name: File.basename($PROGRAM_NAME, ".rb"))
      net = Asterism.connect(ENV.fetch("ARM_ROUTER", "tcp/127.0.0.1:7447"), node: "arm_#{name}", app: name)
      pilot = new(net, arm || ENV.fetch("ARM_NODE", "twin"))
      yield pilot
    rescue Interrupt
      pilot&.stop
      abort "stopped"
    rescue Asterism::Error, Failed => e
      abort e.respond_to?(:remote_message) ? e.remote_message : e.message
    ensure
      net&.close
    end

    attr_reader :motion

    def initialize(net, arm)
      @motion = net["#{arm}_motion/arm/motion"]
      @body = net["#{arm}/arm/body"]
    end

    # Plans the way over the goals (lib/goals.rb), then moves. Tells both,
    # returns what became of it (state's plan).
    def go(goals, speed: 30)
      id = @motion.plan(goals, speed: speed)
      plan = wait(id, "planning")
      raise Failed, "not moved: #{"goal #{plan['goal']}: " if plan['goal']}#{plan['why']}" unless plan["status"] == "ready"

      puts format("planned and tried in %.1f s: %.1f s of motion", plan["took"]["all"], plan["seconds"])
      @motion.run(id)
      plan = wait(id, "running", "arriving")
      raise Failed, "stopped on the way: #{plan['why']}" unless plan["status"] == "done"

      puts format("done, the hand %.1f mm from the plan", plan["off"]["tool"] * 1000)
      plan
    end

    def stop = @body.stop

    private

    def wait(id, *while_it_is)
      loop do
        plan = @motion.state["plan"]
        raise Failed, "somebody else has planned meanwhile" unless plan["id"] == id
        return plan unless while_it_is.include?(plan["status"])

        sleep 0.05
      end
    end
  end
end
