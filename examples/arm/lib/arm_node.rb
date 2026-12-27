# Puts a body (lib/arm_body.rb) on the Asterism network: the object
# "<node>/arm/body" and the state (state_hz times a second) on the topic
# asterism/<node>/arm/state. Shared by twin.rb and real.rb; the caller runs
# the loop and calls poll.
$LOAD_PATH.unshift(File.expand_path("../../../lib", __dir__),
                   File.join(ENV["ASTERISM_ZENOH_DIR"] || File.expand_path("../../../../asterism-zenoh", __dir__), "lib"))
require "asterism"
require_relative "arm_body"

module Arm
  class Node
    # told: when the state was sent last (monotonic seconds).
    attr_reader :net, :told

    def initialize(router, node, body, state_hz: 10.0)
      @period = 1.0 / state_hz
      @body = body
      @net = Asterism.connect(router, node: node, app: "arm")
      @net.expose("body", body, doc: "A myCobot 280 arm, simulated or real: see info.", methods: Body::METHODS)
      @topic = @net.publish("state", type: :state, desc: "what body.state returns", ts: true)
      @next_state = Arm.monotonic
      @away = false
      Arm.log("#{node}/arm/body on #{router}; state on asterism/#{node}/arm/state")
    end

    # Answers the calls that came, looks at the job, sends the state. Stops
    # the arm when the router goes away. false: the connection is over.
    def poll
      ok = @net.poll
      away = !ok || @net.reconnecting?
      @body.halt("the connection to the router is lost") if away && !@away
      Arm.log("the router is back") if @away && !away
      @away = away
      now = Arm.monotonic
      @body.tick(now)
      if ok && now >= @next_state
        @topic.put(@body.state) unless away
        @told = now
        @next_state = [@next_state + @period, now].max
      end
      ok
    end

    def close = @net.close
  end
end
