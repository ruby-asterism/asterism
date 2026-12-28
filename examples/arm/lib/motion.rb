# The object of motion.rb: the arm's hand steered by a person, and motions
# planned to goals. jog takes a velocity again and again, tick makes a new
# target of it 50 times a second and gives it to the arm's body (follow,
# lib/arm_body.rb). plan makes a motion (lib/planner.rb), run gives it to the
# body (lib/runner.rb). Nothing here waits: while a plan is made the hand can
# be steered. No network here: the arm is given as an object whose calls
# return futures (done?, value).
#
# Not thread safe: everything runs on the main loop.
require_relative "hand"
require_relative "ahead"
require_relative "planner"
require_relative "runner"

module Arm
  # Somebody else is steering.
  class Busy < Error; end

  class Motion
    METHODS = {
      jog: { args: %w[velocity], doc: "Moves the hand at velocity: [forward, left, up] in m/s, seen from the arm's base. Call it " \
                                      "again and again (30 times a second); it stops 0.3 s after the last call. touch: names of " \
                                      "things that the fingers may touch. Returns the state." },
      plan: { args: %w[goals], doc: "Plans a motion over goals (lib/goals.rb), tries it in MuJoCo and moves nothing. speed: 1 to 100 " \
                                    "(30). Returns the plan's number at once; state's plan tells when it is ready, or why not." },
      run: { args: %w[id], doc: "Makes the motion of a plan that is ready. Refused when the arm or a thing is not where it was. " \
                                "Returns the number at once." },
      go: { args: %w[goals], doc: "plan, and run as soon as it is ready." },
      state: { args: [], doc: "What it does and why it does not: status, why, by, velocity, tool, held, plan." },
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
    SPEED = 30.0          # of 100, a planned motion's when none is asked for
    TURNED = 1.5          # degrees a joint may have turned since the plan was made,
    WIDTH = 5.0           # of 100 the gripper,
    MOVED = 0.003         # and m a thing
    SEEN_LATER = 0.4      # s after a motion until the things are looked at

    # arm: angles, follow(angles, job) -> futures; ahead: the same as the
    # hand's; name: what info tells; planner: a Planner, or nil.
    def initialize(arm, hand, ahead, name:, planner: nil, log: ->(_) {})
      @arm = arm
      @hand = hand
      @ahead = ahead
      @touch = []
      @told = false
      @planner = planner
      @plan = nil
      @number = 0
      @runner = nil
      @gripper = nil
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

      take_over(from) if @runner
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

    def plan(goals, from:, speed: SPEED, go: false)
      raise NotReady, "motion.rb was started without a planner" unless @planner

      goals = Goals.check(goals, Scene::PARTS + @ahead.things.map { |t| t["name"] })
      speed = Scene.numbers([speed], 1, "speed")[0]
      raise OutOfRange, "speed #{speed}: 1 to 100" unless speed.between?(1, 100)
      raise Busy, "#{@plan.by} is planning" if @plan&.status == "planning" && @plan.by != from

      still!
      raise NotReady, "the arm has not told where it is" unless @seen && @gripper

      @number += 1
      @look_at = nil # the things of the motion before: nobody asks for them any more
      start = { "angles" => @seen, "gripper" => @gripper, "grip" => pressed, "held" => @ahead.held }
      @plan = Plan.new(id: @number, by: from, go: go, status: "planning", start: start, things: @ahead.things,
                       job: @planner.plan(start, goals, @ahead.things, speed: speed))
      @log.call("plan #{@number}: #{goals.size} goals of #{from}")
      @number
    end

    def go(goals, from:, speed: SPEED) = plan(goals, from: from, speed: speed, go: true)

    def run(id, from:)
      raise BadRequest, "there is no plan #{id.inspect[0, 20]}, the newest is #{@plan&.id.inspect}" unless @plan && @plan.id == id
      raise NotReady, "plan #{id} is #{@plan.status}#{@plan.why && ": #{@plan.why}"}" unless @plan.status == "ready"

      still!
      changed = changed(@plan) and raise NotReady, "#{changed}: plan again"
      @runner = Runner.new(@arm, @plan.start["angles"], @plan.result["motion"])
      @runner.heard(@seen, Arm.monotonic)
      @plan.status = "running"
      @log.call("plan #{id}: #{from} runs it")
      id
    end

    # (The network layer names the caller to every method: from:, unused here.)
    def state(**)
      status = if @runner then "running"
               elsif @why then "stopped"
               elsif @blocked then "blocked"
               elsif @by && @wish != ZERO then "moving"
               else "idle"
               end
      { "status" => status, "why" => @why || @blocked || @limit, "by" => @by,
        "velocity" => @velocity.map { |v| v.round(4) }, "tool" => @seen && @hand.at(@seen).map { |x| x.round(4) },
        "held" => @ahead.held, "plan" => @plan&.told(@runner) }
    end

    # The way of the hand that is planned or run, for who draws it: metres.
    def line = %w[ready running].include?(@plan&.status) ? @plan.result["line"] : []

    def scene(**) = @ahead.things

    def set_scene(things, **)
      raise Error, "the arm tells itself what is on its desk" if @told

      @ahead.see(things, @seen, nil)
      true
    end

    def info(**)
      { "arm" => @name, "max_speed" => Hand::MAX_SPEED, "ready" => READY, "features" => @planner ? %w[jog plan] : %w[jog] }
    end

    # ------------------------------------------------------------ the owner's side

    # The arm's angles, gripper and job as its state topic tells them.
    def seen(angles, gripper = nil, job = nil)
      @seen = angles
      @gripper = gripper if gripper
      @working = job ? !job["done"] : false
      @grip = job["target"] if job && job["kind"] == "grip"
      @runner&.heard(angles, Arm.monotonic) if angles
      @ahead.see(nil, angles, gripper)
    end

    # The things as the arm's world topic tells them; an arm without it is
    # told of them by set_scene.
    def saw(things)
      @told = true
      @ahead.see(things, @seen, nil)
      look_at_things if @look_at && Arm.monotonic > @look_at
    end

    # Call it often; now: monotonic seconds.
    def tick(now)
      listen(now)
      go_on_planning
      go_on_running(now)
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
      end_run(why) if @runner
    end

    # One plan: what it is made of, and what became of it.
    Plan = Struct.new(:id, :by, :go, :status, :why, :goal, :start, :things, :job, :result, :after, keyword_init: true) do
      def told(runner)
        r = result || {}
        { "id" => id, "by" => by, "status" => status, "why" => why, "goal" => goal, "seconds" => r["seconds"],
          "at" => status == "running" ? runner&.at&.round(2) : nil, "nearest" => r["nearest"], "took" => r["took"] }.merge(after || {})
      end
    end

    private

    # ------------------------------------------------------------ plans

    # What the gripper was told when it holds something, else where it is.
    def pressed = @ahead.held.any? && @grip ? @grip : @gripper

    # Nothing moves the arm.
    def still!
      raise Busy, "#{@by} is steering the arm" if @by || @velocity != ZERO
      raise Busy, "plan #{@plan.id} is running" if @runner
      raise Busy, "the arm is moving" if @working
    end

    # What is not as it was when the plan was made, or nil.
    def changed(plan)
      far, i = @seen.zip(plan.start["angles"]).map { |a, b| (a - b).abs }.each_with_index.max
      return format("%s has turned %.1f degrees since", Body::JOINTS[i][0], far) if far > TURNED
      return "the gripper has moved since" if (@gripper - plan.start["gripper"]).abs > WIDTH

      now = @ahead.things
      return "other things are there than when it was planned" if now.map { |t| t["name"] } != plan.things.map { |t| t["name"] }

      moved = now.zip(plan.things).find { |a, b| a.except("pos", "quat") != b.except("pos", "quat") || Motion.apart(a, b) > MOVED }
      moved && "#{moved[0]['name']} has moved since"
    end

    def self.apart(a, b) = Math.sqrt(a["pos"].zip(b["pos"]).sum { |x, y| (x - y)**2 })

    def go_on_planning
      return unless @plan&.status == "planning"

      @plan.job.step
      return unless @plan.job.done?

      @plan.result = @plan.job.result
      @plan.status = @plan.result["ok"] ? "ready" : "failed"
      @plan.why, @plan.goal = @plan.result.values_at("why", "goal")
      @log.call("plan #{@plan.id}: #{@plan.status} #{@plan.why} (#{@plan.result["took"]["all"]} s)")
      run(@plan.id, from: @plan.by) if @plan.go && @plan.status == "ready"
    rescue Error => e
      @plan.status = "refused"
      @plan.why = e.message
    end

    def go_on_running(now)
      return unless @runner

      @runner.step(now)
      end_run(@runner.failure) if @runner.over?
    end

    def end_run(why)
      @runner.leave(why) if why
      @runner = nil
      @plan.status = why ? "stopped" : "done"
      @plan.why = why
      @log.call("plan #{@plan.id}: #{@plan.status} #{why}")
      return if why

      # Where the things are is seen a little later, when the arm tells it.
      @look_at = Arm.monotonic + SEEN_LATER if @told
      @ahead.see(@plan.result["end"]["things"], @seen, nil) unless @told
      @plan.status = "arriving" if @told
      arrived
    end

    # How far from the plan the hand is.
    def arrived
      goal = @plan.result["end"]["angles"]
      off = @hand.at(@seen).zip(@hand.at(goal))
      @plan.after = { "off" => { "tool" => Math.sqrt(off.sum { |a, b| (a - b)**2 }).round(5),
                                 "angles" => @seen.zip(goal).map { |a, b| (a - b).abs }.max.round(3) } }
    end

    # And how far each thing.
    def look_at_things
      @look_at = nil
      arrived
      want = @plan.result["end"]["things"].to_h { |t| [t["name"], t] }
      @plan.after["moved"] = @ahead.things.select { |t| want[t["name"]] }.to_h do |t|
        [t["name"], { "pos" => t["pos"], "planned" => want[t["name"]]["pos"], "off" => Motion.apart(t, want[t["name"]]).round(5) }]
      end
      @plan.status = "done"
    end

    # A jog while a plan runs: the hand goes on from where it is, as fast as
    # it is, and turns to what the stick says.
    def take_over(from)
      runner = @runner
      end_run("#{from} steers")
      return if runner.job.nil?

      @log.call("#{from} steers")
      @by = from
      @why = nil
      @angles = runner.target
      @job = runner.job
      @sent = runner.sent
      @hand.hold(@angles)
      way = @hand.at(@angles).zip(@hand.at(runner.before)).map { |a, b| (a - b) / Runner::PERIOD }
      fast = Math.sqrt(way.sum { |x| x * x })
      @velocity = fast > Hand::MAX_SPEED ? way.map { |x| x * Hand::MAX_SPEED / fast } : way
      @next = Arm.monotonic
    end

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
