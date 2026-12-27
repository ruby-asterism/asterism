# The arm's hand steered by a person, as the object of motion.rb: jog takes
# a velocity again and again, tick makes a new target of it 50 times a second
# and gives it to the arm's body (follow, lib/arm_body.rb). No network here:
# the arm is given as an object whose calls return futures (done?, value).
#
# Not thread safe: everything runs on the main loop.
require_relative "hand"
require_relative "ahead"

module Arm
  # Somebody else is steering.
  class Busy < Error; end

  class Motion
    METHODS = {
      jog: { args: %w[velocity], doc: "Moves the hand at velocity: [forward, left, up] in m/s, seen from the arm's base. Call it " \
                                      "again and again (30 times a second); it stops 0.3 s after the last call. touch: names of " \
                                      "things that the fingers may touch. Returns the state." },
      state: { args: [], doc: "What it does and why it does not: status, why, by, velocity, tool, held." },
      scene: { args: [], doc: "The things it knows of, which the arm keeps away from: name, shape, size, pos, quat." },
      set_scene: { args: %w[things], doc: "Tells it what is on the desk (a list as scene returns), when the arm does not tell." },
      info: { args: [], doc: "The arm it moves, the highest speed, a posture to begin from." }
    }.freeze
    PERIOD = 0.02         # s between two targets
    PAUSE = 0.3           # s without a jog: the hand stops and somebody else may steer
    FASTER = 1.0          # m/s2: how the hand takes up a speed
    SLOWER = 3.0          # and leaves it
    ON_THE_WAY = 4        # targets not answered yet: no more are sent
    SILENCE = 0.25        # s without an answer: the arm is taken for gone
    # Bent, the fingers down, 100 mm over the desk: every direction is free.
    READY = [17.97, -15.19, -82.25, 7.44, 0.0, 17.97].freeze

    # arm: angles, follow(angles, job) -> futures; ahead: the same as the
    # hand's; name: what info tells.
    def initialize(arm, hand, ahead, name:, log: ->(_) {})
      @arm = arm
      @hand = hand
      @ahead = ahead
      @touch = []
      @told = false
      @name = name
      @log = log
      @by = nil
      @heard = nil
      @wish = ZERO
      @why = nil
      @blocked = nil
      @seen = nil
      @next = nil
      let_go
    end

    ZERO = [0.0, 0.0, 0.0].freeze

    # ------------------------------------------------------------ the calls

    # After a stop (or an arm that refuses) the hand rests until a jog of
    # zero came or nobody jogged for PAUSE: a stick still held does not start
    # it again.
    def jog(velocity, from:, touch: [])
      velocity = check(velocity)
      touch = @ahead.check_touch(touch)
      raise Busy, "#{@by} is steering the arm" if @by && @by != from
      return state if @by.nil? && velocity == ZERO

      if @by.nil?
        @by = from
        @why = nil
        @log.call("#{from} steers")
      end
      @fresh = true
      @wish = velocity
      @touch = touch
      @why = nil if velocity == ZERO
      begin_session if @angles.nil? && @asked.nil? && @why.nil? && velocity != ZERO
      state
    end

    # (The network layer names the caller to every method: from:, unused here.)
    def state(**)
      status = if @why then "stopped"
               elsif @blocked then "blocked"
               elsif @by && @wish != ZERO then "moving"
               else "idle"
               end
      { "status" => status, "why" => @why || @blocked || @limit, "by" => @by,
        "velocity" => @velocity.map { |v| v.round(4) }, "tool" => @seen && @hand.at(@seen).map { |x| x.round(4) },
        "held" => @ahead.held }
    end

    def scene(**) = @ahead.things

    def set_scene(things, **)
      raise Error, "the arm tells itself what is on its desk" if @told

      @ahead.see(things, @seen, nil)
      true
    end

    def info(**)
      { "arm" => @name, "max_speed" => Hand::MAX_SPEED, "ready" => READY, "features" => %w[jog] }
    end

    # ------------------------------------------------------------ the owner's side

    # The arm's angles and gripper as its state topic tells them.
    def seen(angles, gripper = nil)
      @seen = angles
      @ahead.see(nil, angles, gripper)
    end

    # The things as the arm's world topic tells them; an arm without it is
    # told of them by set_scene.
    def saw(things)
      @told = true
      @ahead.see(things, @seen, nil)
    end

    # Call it often; now: monotonic seconds.
    def tick(now)
      listen(now)
      take_angles(now) if @asked
      return if @angles.nil?

      take_answers(now)
      return if @angles.nil? || now < @next

      @next = [@next + PERIOD, now + PERIOD / 2].max
      advance(now)
    end

    # The connection went away: nothing is sent any more.
    def halt(why)
      stop_with(why) if @angles || @asked
    end

    private

    def check(v)
      ok = v.is_a?(Array) && v.size == 3 && v.all? { |x| (x.is_a?(Integer) || x.is_a?(Float)) && x.to_f.finite? }
      raise BadRequest, "jog takes [forward, left, up] in m/s" unless ok

      v = v.map(&:to_f)
      speed = Math.sqrt(v.sum { |x| x * x })
      return ZERO if speed < 0.001

      speed > Hand::MAX_SPEED ? v.map { |x| x * Hand::MAX_SPEED / speed } : v
    end

    def listen(now)
      @heard = now if @fresh || @heard.nil?
      @fresh = false
      return unless @by && now - @heard > PAUSE

      @log.call("#{@by} is silent: free")
      @by = nil
      @wish = ZERO
      @why = nil
    end

    # Where the arm is, then the first target.
    def begin_session
      @asked = @arm.angles
    rescue StandardError => e
      stop_with(reason(e))
    end

    def take_angles(now)
      return unless @asked.done?

      angles = @asked.value
      @asked = nil
      raise NotReady, "the arm does not know its angles" unless angles

      @angles = angles
      @hand.hold(angles)
      @next = now
    rescue StandardError => e
      stop_with(reason(e))
    end

    # The body's answers, oldest first: the job's number, or why not.
    def take_answers(now)
      while @sent.any? && @sent[0][1].done?
        id = @sent.shift[1].value
        @job ||= id
      end
      stop_with("the arm does not answer") if @sent.any? && now - @sent[0][0] > SILENCE
    rescue StandardError => e
      stop_with(reason(e))
    end

    def advance(now)
      # The first target's answer brings the job's number: nothing before it.
      return if (@job.nil? && @sent.any?) || @sent.size >= ON_THE_WAY
      return let_go if @by.nil? && @velocity == ZERO

      s = @hand.step(@angles, towards(@wish), PERIOD, touch: @touch)
      @angles = s.angles
      @velocity = s.velocity
      @limit = s.limit
      blocked = s.limit if s.velocity == ZERO && @wish != ZERO
      @log.call("blocked: #{blocked}") if blocked && blocked != @blocked
      @blocked = blocked
      @sent << [now, @arm.follow(@angles, @job)]
    rescue StandardError => e
      stop_with(reason(e))
    end

    # The next velocity on the way from the present one to the one asked for.
    def towards(wish)
      change = wish.zip(@velocity).map { |a, b| a - b }
      far = Math.sqrt(change.sum { |x| x * x })
      slower = wish.sum { |x| x * x } < @velocity.sum { |x| x * x }
      most = (slower ? SLOWER : FASTER) * PERIOD
      return wish if far <= most

      @velocity.zip(change).map { |v, c| v + c * most / far }
    end

    # What the body said, without the class of its error.
    def reason(error) = error.respond_to?(:remote_message) ? error.remote_message : error.message

    def stop_with(why)
      @log.call("stopped: #{why}")
      let_go
      @why = why
    end

    # The body stops by itself when no target comes (or has already).
    def let_go
      @angles = nil
      @asked = nil
      @job = nil
      @sent = []
      @velocity = ZERO
      @blocked = nil
      @limit = nil
    end
  end
end
