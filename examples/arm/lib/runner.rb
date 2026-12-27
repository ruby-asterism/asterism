# Gives a motion that was planned (lib/planner.rb) to the arm's body, target
# after target (follow), and looks at the arm all the while. No network here.
#
#   run = Arm::Runner.new(arm, start, motion)
#   run.step(now) until run.over?      # often; run.heard(angles, now) with each state of the arm
#   run.failure                        # why it ended early, or nil
#
# arm: follow(angles, job), grip(value), stop -> futures (done?, value).
require_relative "rehearsal"

module Arm
  class Runner
    PERIOD = Track::PERIOD
    LATE = 0.35         # s that the arm may be behind the plan
    APART = 5.0         # degrees that a joint may be away from it
    SILENCE = 0.25      # s without an answer, and
    DEAF = 0.5          # s without a state of the arm: it is taken for gone
    ON_THE_WAY = 4      # targets not answered yet: no more are sent
    ARRIVED = 1.0       # degrees
    SETTLE = 0.3        # s at the end before the arm is looked at,
    GIVE_UP = 2.0       # and after which it has to be there

    attr_reader :failure, :target, :before, :job, :sent

    def initialize(arm, start, motion)
      @arm = arm
      @track = Track.new(start, motion)
      @grips = @track.grips.dup
      @target = @before = @track.at(0.0)
      @sent = []
      @asked = []
      @next = nil
      @over = false
    end

    def over? = @over
    def seconds = @track.seconds
    def at = @began && @now ? (@now - @began).clamp(0.0, seconds) : 0.0

    # What the arm says of itself.
    def heard(angles, now)
      @angles = angles
      @heard = now
    end

    def step(now)
      return if @over

      @now = now
      answers(now)
      return if @over || now < (@next ||= now)

      @heard ||= now
      return fail_with("the arm does not tell where it is", halt: true) if now - @heard > DEAF

      # The first answer brings the job's number and starts the clock.
      return send_target(now) if @job.nil? && @sent.empty?
      return if @job.nil? || @sent.size >= ON_THE_WAY

      follow(now)
    rescue StandardError => e
      fail_with(reason(e))
    end

    # Ends it from outside. The arm stops by itself when no more comes, or
    # takes the targets of who goes on.
    def leave(why) = fail_with(why)

    private

    def send_target(now)
      @sent << [now, @arm.follow(@target, @job)]
      @next = [@next + PERIOD, now + PERIOD / 2].max
    end

    def follow(now)
      @began ||= now
      t = now - @began
      why = apart(t)
      return fail_with(why, halt: true) if why
      return if t > seconds + SETTLE && ended(t)

      @asked << @arm.grip(@grips.shift[1]) while @grips.any? && @grips[0][0] <= t
      @before = @target
      @target = @track.at([t, seconds].min)
      send_target(now)
    end

    # The arm against where the plan has been a moment ago up to now.
    def apart(t)
      return unless @angles

      off = (0..7).map { |i| @track.at([t - LATE * i / 7, 0.0].max.clamp(0.0, seconds)).zip(@angles).map { |a, b| (a - b).abs } }.min_by(&:max)
      return if off.max <= APART

      i = off.index(off.max)
      format("%s is %.1f degrees away from the plan", Body::JOINTS[i][0], off[i])
    end

    def ended(t)
      off = @track.last.zip(@angles || @track.last).map { |a, b| (a - b).abs }.max
      return @over = true if off <= ARRIVED
      return false if t < seconds + GIVE_UP

      fail_with(format("the arm ends %.1f degrees away", off), halt: true)
    end

    def answers(now)
      while @sent.any? && @sent[0][1].done?
        id = @sent.shift[1].value
        @job ||= id
      end
      @asked.shift.value while @asked.any? && @asked[0].done?
      fail_with("the arm does not answer", halt: true) if @sent.any? && now - @sent[0][0] > SILENCE
    end

    # halt: the arm may still go on. Not when the body refused: then somebody
    # else has it.
    def fail_with(why, halt: false)
      return if @over

      @over = true
      @failure = why
      @arm.stop if halt
    rescue StandardError
      nil # not to be reached: the body stops by itself
    end

    def reason(error) = error.respond_to?(:remote_message) ? error.remote_message : error.message
  end
end
