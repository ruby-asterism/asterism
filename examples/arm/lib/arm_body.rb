# The arm as one Asterism object, "<node>/arm/body": the calls, the jobs, the
# checks and the state. What really moves is a drive given to it: the
# simulator (twin.rb) or the serial line (lib/mycobot.rb). Both get only
# targets that passed the checks here, so a script finds the same answers on
# either.
#
# A drive answers:
#   kind                 "twin" / "real"
#   features             ["move", "grip", "stop", ...]
#   problem              why it cannot move now (a String), or nil
#   angles, gripper      the last readings: six degrees, 0 (closed) to 100
#                        (open); nil before the first
#   reading              a number that grows with each new reading of the angles
#   gripper_reading      the same for the gripper
#   power                true / false (the servos hold / are released), nil: not known
#   error                what the arm itself reports (a String), or nil
#   move(angles, speed)  go there; the way between is the drive's
#   grip(value, speed)
#   follow(angles, speed)  go towards there from where it is, no joint faster
#                        than speed; called again and again without a halt
#                        between. Only with "follow" among the features
#   halt(gripper)        stop where it is now; the fingers too when gripper is true
#   free(on)             release the servos / hold again
#
# Not thread safe: everything runs on the main loop (lib/arm_node.rb).
require_relative "kinematics"

module Arm
  class Error < StandardError; end
  # Not a call that can be understood: a wrong number of angles, NaN, text.
  class BadRequest < Error; end
  # An angle or a value outside its range.
  class OutOfRange < Error; end
  # The arm would touch the desk, there or on the way.
  class TooLow < Error; end
  # The arm cannot move now (no link, released).
  class NotReady < Error; end
  # This body has no such function.
  class NotSupported < Error; end
  # follow was called for a job that has ended (stop, move, too long a pause).
  class NotFollowing < Error; end

  # Degrees per second of the fastest joint at speed 100, for the twin, the
  # stand-in arm and the time a job may take. A provisional value: the real
  # arm has not been measured.
  FULL_SPEED = 160.0

  def self.monotonic = Process.clock_gettime(Process::CLOCK_MONOTONIC)

  def self.log(text)
    puts "#{Time.now.strftime('%H:%M:%S.%L')} #{text}"
    $stdout.flush
  end

  class Body
    # Degrees: the smaller of the maker's model and the documented range,
    # rounded inwards.
    JOINTS = [
      ["joint1", -167.9, 167.9], ["joint2", -119.9, 119.9], ["joint3", -149.9, 149.9],
      ["joint4", -144.9, 144.9], ["joint5", -155.0, 160.0], ["joint6", -179.9, 179.9]
    ].freeze
    METHODS = {
      move: { args: %w[angles], doc: "Moves the six joints to angles (degrees); speed: 1 to 100. Returns the job's number." },
      grip: { args: %w[value], doc: "Opens or closes the gripper: 0 closed, 100 open; speed: 1 to 100. Returns the job's number." },
      follow: { args: %w[angles], doc: "Follows a target that keeps changing: the first call returns a job's number, the next " \
                                       "ones give it as job:. Ends 0.3 s after the last call. Only with \"follow\" in info's features." },
      stop: { args: [], doc: "Stops the motion where it is." },
      free: { args: %w[on], doc: "true releases the servos (the arm falls), false holds again. The real arm only." },
      state: { args: [], doc: "The angles, the gripper, the job, the power and the error." },
      info: { args: [], doc: "What this body is: kind, joint ranges, speed limit, functions." }
    }.freeze
    CLEARANCE = 0.005     # m: nothing of the arm goes lower over the desk
    PATH_STEP = 3.0       # degrees between the points checked on the way
    STILL = 0.5           # s without a turn: the arm is at rest. Longer than the real arm takes to begin (0.3 s)
    STILL_TURN = 0.3      # degrees that are no turn
    FOLLOW_PAUSE = 0.3    # s without a new target: the arm stops following
    GRIP_TOLERANCE = 2.0  # of 100
    GRIP_STILL = 0.5      # s between readings without a change: the fingers are at rest (on something)
    GRIP_BEGIN = 2.0      # s given to fingers that have not moved: those that press on something begin late

    attr_reader :max_speed

    # tolerance: an arm at rest with each joint this near its target (degrees)
    # has arrived.
    def initialize(drive, max_speed:, tolerance: 1.0, kinematics: Kinematics.new, log: ->(_) {})
      @drive = drive
      @max_speed = max_speed
      @tolerance = tolerance
      @kin = kinematics
      @log = log
      @number = 0
      @job = nil
      @follow = nil
    end

    # ------------------------------------------------------------ the calls

    def move(angles, speed: 30)
      angles = check_angles(angles)
      speed = check_speed(speed)
      ready!
      check_height(angles)
      start("move", angles, speed)
      @drive.move(angles, speed)
      way = angles.zip(@drive.angles).map { |a, b| (a - b).abs }.max
      @job[:limit] = 5.0 + 3.0 * way / (FULL_SPEED * speed / 100.0)
      @job[:id]
    end

    def grip(value, speed: 50)
      value = number(value, "the gripper value")
      raise OutOfRange, "gripper #{value}: 0 (closed) to 100 (open)" unless value.between?(0, 100)

      speed = check_speed(speed)
      ready!
      raise NotReady, "the gripper does not answer" if @drive.gripper.nil?

      start("grip", value, speed)
      @drive.grip(value, speed)
      @job[:limit] = 10.0
      @job[:id]
    end

    # A target that keeps changing (a hand steered by a person): the arm goes
    # towards the newest one and does not halt between them. The first call
    # begins and returns a number; the next ones give it as job:, so that a
    # target still on its way cannot start the arm again after a stop.
    # Without a new target for FOLLOW_PAUSE it stops. It ends a move; the
    # gripper goes on, and grip may be called meanwhile.
    def follow(angles, job: nil)
      raise NotSupported, "the #{@drive.kind} arm cannot follow a target" unless @drive.features.include?("follow")
      raise NotFollowing, "job #{job.inspect[0, 40]} #{follow_end(job)}" if job && !(following? && @follow[:id] == job)

      angles = check_angles(angles)
      ready!
      check_height(angles)
      begin_follow unless job
      @drive.follow(angles, @max_speed.to_f)
      @follow[:fresh] = true
      @follow[:id]
    end

    def stop
      gripping = running? && @job[:kind] == "grip"
      finish("stopped") if running?
      end_follow("stopped", "stop was called") if following?
      @drive.halt(gripping)
      true
    end

    def free(on)
      raise BadRequest, "free takes true or false" unless [true, false].include?(on)
      raise NotSupported, "the #{@drive.kind} has no servos to release" unless @drive.features.include?("free")

      stop
      @log.call(on ? "servos released" : "servos hold")
      @drive.free(on)
      true
    end

    def state
      a = @drive.angles
      g = @drive.gripper
      { "angles" => a&.map { |x| x.round(2) }, "gripper" => g&.round(1), "job" => job, "follow" => follow_state,
        "power" => @drive.power,
        "error" => @drive.error || @drive.problem }
    end

    def info
      { "kind" => @drive.kind, "joints" => JOINTS.map { |n, lo, hi| { "name" => n, "min" => lo, "max" => hi } },
        "max_speed" => @max_speed, "features" => @drive.features, "tool_length" => @kin.tool_length }
    end

    # ------------------------------------------------------------ the owner's side

    # Looks at the running job; now: monotonic seconds. Call it often.
    def tick(now)
      watch_follow(now) if following?
      return unless running?

      why = @drive.problem || @drive.error
      return fail_job(why) if why

      @job[:start] ||= now
      arrived = @job[:kind] == "move" ? there?(now) : gripped?(now)
      return finish("done") if arrived

      fail_job(late) if now - @job[:start] > @job[:limit]
    end

    # The network went away (or the program ends): whatever moves stops, and
    # nothing starts again by itself.
    def halt(why)
      @log.call("halt: #{why}")
      gripping = running? && @job[:kind] == "grip"
      finish("stopped", why) if running?
      end_follow("stopped", why) if following?
      @drive.halt(gripping)
    rescue NotReady => e
      @log.call(e.message)
    end

    private

    def number(x, what)
      ok = (x.is_a?(Integer) || x.is_a?(Float)) && x.to_f.finite?
      raise BadRequest, "#{what} is not a number: #{x.inspect[0, 40]}" unless ok

      x.to_f
    end

    def check_angles(list)
      unless list.is_a?(Array) && list.size == JOINTS.size
        got = list.is_a?(Array) ? "#{list.size} values" : list.class.to_s
        raise BadRequest, "move takes an array of #{JOINTS.size} angles, got #{got}"
      end
      list.each_with_index.map do |x, i|
        name, lo, hi = JOINTS[i]
        x = number(x, name)
        raise OutOfRange, "#{name} #{x} degrees: #{lo} to #{hi}" unless x.between?(lo, hi)

        x
      end
    end

    # A speed over this body's limit is taken as the limit (told in the job).
    def check_speed(x)
      x = number(x, "speed")
      raise OutOfRange, "speed #{x}: 1 to 100" unless x.between?(1, 100)

      [x, @max_speed.to_f].min
    end

    def ready!
      why = @drive.problem
      raise NotReady, why if why
      raise NotReady, "the servos are released: free(false) first" if @drive.power == false
    end

    # The target, and the straight way there in joint angles, keep the arm
    # over the desk. An arm that is already lower may move up from there.
    def check_height(target)
      low = @kin.lowest(target)
      raise TooLow, format("the arm would reach %.0f mm over the desk, at least %.0f mm", low * 1000, CLEARANCE * 1000) if low < CLEARANCE

      from = @drive.angles
      limit = [CLEARANCE, @kin.lowest(from) - 0.001].min
      steps = (from.zip(target).map { |a, b| (a - b).abs }.max / PATH_STEP).ceil
      (1...steps).each do |i|
        low = @kin.lowest(from.zip(target).map { |a, b| a + (b - a) * i / steps })
        next if low >= limit

        raise TooLow, format("on the way the arm would reach %.0f mm over the desk, at least %.0f mm: go over a " \
                             "higher posture", low * 1000, CLEARANCE * 1000)
      end
    end

    # ------------------------------------------------------------ jobs

    def running? = @job && @job[:status] == "running"

    def start(kind, target, speed)
      if kind == "move" && following?
        end_follow("canceled", "a move was called")
        @drive.halt(false)
      end
      if running?
        gripping = @job[:kind] == "grip"
        finish("canceled")
        # The drive halts the arm and the fingers together: not while the arm
        # follows. The new grip takes the old one's place without it.
        @drive.halt(gripping) unless following?
      end
      @number += 1
      @job = { id: @number, kind: kind, target: target, speed: speed, status: "running", why: nil,
               reading: kind == "grip" ? @drive.gripper_reading : @drive.reading }
      @log.call("job #{@number}: #{kind} #{target.inspect} at #{speed}")
    end

    def finish(status, why = nil)
      @job[:status] = status
      @job[:why] = why
      @log.call("job #{@job[:id]}: #{status}#{why ? " (#{why})" : ''}")
    end

    def fail_job(why)
      gripping = @job[:kind] == "grip"
      finish("failed", why)
      end_follow("stopped", why) if following?
      @drive.halt(gripping)
    rescue NotReady
      nil # the link is gone: the bridge stops the arm
    end

    def job
      return { "id" => 0, "kind" => nil, "status" => "none", "done" => true } unless @job

      { "id" => @job[:id], "kind" => @job[:kind], "target" => @job[:target], "speed" => @job[:speed],
        "status" => @job[:status], "done" => !running?, "why" => @job[:why] }
    end

    # ------------------------------------------------------------ following

    def following? = @follow && @follow[:status] == "running"

    def begin_follow
      if running? && @job[:kind] == "move"
        finish("canceled")
        @drive.halt(false)
      end
      end_follow("canceled", "another follow began") if following?
      @number += 1
      @follow = { id: @number, status: "running", why: nil, last: nil }
      @log.call("job #{@number}: follow")
    end

    def end_follow(status, why)
      @follow[:status] = status
      @follow[:why] = why
      @log.call("job #{@follow[:id]}: #{status} (#{why})")
    end

    def watch_follow(now)
      why = @drive.problem || @drive.error
      if @follow[:fresh] || @follow[:last].nil?
        @follow[:last] = now
        @follow[:fresh] = false
      end
      why ||= "no new target for #{FOLLOW_PAUSE} s" if now - @follow[:last] > FOLLOW_PAUSE
      return unless why

      end_follow("stopped", why)
      @drive.halt(false)
    rescue NotReady
      nil # the link is gone: the bridge stops the arm
    end

    def follow_end(id)
      return "is not a job that follows" unless @follow && @follow[:id] == id

      "has ended: #{@follow[:why]}"
    end

    def follow_state
      return nil unless @follow

      { "id" => @follow[:id], "status" => @follow[:status], "done" => !following?, "why" => @follow[:why] }
    end

    # Arrived: at rest near the target. Near alone is not enough: an arm that
    # passes by is still turning, and one that is told to go a degree has not
    # begun. Only readings taken after the start count.
    def there?(now)
      return false if @drive.reading == @job[:reading]

      @job[:reading] = @drive.reading
      a = @drive.angles
      if @job[:last].nil? || a.zip(@job[:last]).any? { |x, y| (x - y).abs > STILL_TURN }
        @job[:last] = a
        @job[:since] = now
      end
      off.max <= @tolerance && now - @job[:since] >= STILL
    end

    # At the value, or at rest before it (the fingers hold something). Only
    # readings taken after the start count: a value that stays because the
    # answers are lost is not a gripper at rest.
    def gripped?(now)
      return false if @drive.gripper_reading == @job[:reading]

      @job[:reading] = @drive.gripper_reading
      g = @drive.gripper
      return false if g.nil?

      if @job[:last].nil? || (g - @job[:last]).abs > 1.0
        @job[:moved] = !@job[:last].nil?
        @job[:last] = g
        @job[:since] = now
      end
      return true if (g - @job[:target]).abs <= GRIP_TOLERANCE

      now - @job[:since] >= (@job[:moved] ? GRIP_STILL : GRIP_BEGIN)
    end

    def off = @job[:target].zip(@drive.angles).map { |a, b| (a - b).abs }

    def late
      return "the gripper did not come to rest in time" if @job[:kind] == "grip"

      i = off.each_with_index.max[1]
      format("did not arrive in time: %s is %.1f degrees away", JOINTS[i][0], off[i])
    end
  end
end
