# From goals (lib/goals.rb) to a motion that was tried: asks the solver for
# ways and the rehearsal whether they hold, both somewhere else on the
# network, and never waits: step goes on when an answer is there.
#
#   job = Arm::Planner.new(solver, rehearsal, max_speed: 100).plan(start, goals, things, speed: 30)
#   job.step until job.done?      # often, between other things
#   job.result                    # { "ok" => true, "motion" => [...], ... } or { "ok" => false, "why", "goal" }
#
# The goals are cut after each grip or wait: what the fingers do to a thing is
# not computed but taken from the rehearsal, and the next part starts from
# there. Each way is tried once as planned; of those that hold the best one
# goes on. At last the whole motion is tried with the joints off by a little.
# When something fails on the way the next best is taken, for LONGEST at most.
require_relative "goals"
require_relative "rehearsal"

module Arm
  class Planner
    LONGEST = 30.0      # s after which nothing more is tried
    GRIP_SPEED = 100.0  # gripper units per second at the speed the body takes when none is given
    GRIP_REST = 0.5     # s more: the fingers press
    ROOM = 0.02         # m: a gap from here on is as good as any larger one
    ROOM_WORTH = 100.0  # s per metre that is missing to it
    LINE_STEP = 0.1     # s between two points of the line shown

    # solver: solve(...), rehearsal: try(...) -> futures (done?, value).
    def initialize(solver, rehearsal, max_speed: 100.0, mount: "parallel")
      @solver = solver
      @rehearsal = rehearsal
      @max_speed = max_speed
      @kin = Kinematics.new(mount: mount)
    end

    # start: angles, gripper, grip (what it was told), held. goals: checked.
    def plan(start, goals, things, speed:)
      Job.new(@solver, @rehearsal, @kin, @max_speed, start, goals, things, speed)
    end

    # The less the better: seconds, and more where a gap is small.
    def self.price(tried)
      missing = [ROOM - tried.fetch("nearest")["gap"], 0.0].max
      tried["seconds"] + ROOM_WORTH * missing
    end

    class Job
      Part = Struct.new(:first, :goals, :rest)
      Way = Struct.new(:motion, :seconds, :ends, :tried)

      attr_reader :result

      def initialize(solver, rehearsal, kin, max_speed, start, goals, things, speed)
        @solver = solver
        @rehearsal = rehearsal
        @kin = kin
        @max_speed = max_speed
        @start = start
        @things = things
        @speed = speed
        @parts = cut(goals)
        @began = Arm.monotonic
        @took = { "solver" => 0.0, "rehearsal" => 0.0 }
        @tries = 0
        @why = nil
        @fiber = Fiber.new { work }
      end

      def done? = !@result.nil?

      def step
        return if done? || (@waiting && !@waiting.done?)

        @waiting = nil
        @fiber.resume
      end

      private

      # Moves, then grips and waits; again and again.
      def cut(goals)
        n = 0
        goals.slice_when { |a, b| still?(a) && !still?(b) }.map do |list|
          moves, rest = list.partition { |g| !still?(g) }
          Part.new(n, moves, rest).tap { n += list.size }
        end
      end

      def still?(goal) = goal.key?("grip") || goal.key?("wait")

      def work
        found = search(0, @start.merge("things" => @things), [])
        @result = found || failed
      rescue StandardError => e
        note(nil, e.respond_to?(:remote_message) ? e.remote_message : e.message)
        @result = failed
      end

      def failed
        { "ok" => false, "goal" => @why[0], "why" => @why[1], "took" => took }
      end

      def took = @took.merge("all" => Arm.monotonic - @began).transform_values { |x| x.round(3) }.merge("tries" => @tries)

      def ask(kind, future)
        t = Arm.monotonic
        @waiting = future
        Fiber.yield until future.done?
        future.value
      ensure
        @took[kind] += Arm.monotonic - t
      end

      # The reason that came farthest is told.
      def note(goal, why)
        @why = [goal, why] if @why.nil? || goal.nil? || goal >= @why[0].to_i
      end

      def search(i, state, done)
        return whole(done) if i == @parts.size

        @failed = i
        ways = ways(@parts[i], state) or return nil
        hold = ways.filter_map do |way|
          r = try(state, way.motion, 0)
          way.tried = r
          r["ok"] ? way : (refused(r, @parts[i], way) && nil)
        end
        hold.sort_by { |way| Planner.price(way.tried) }.each do |way|
          found = search(i + 1, way.tried["end"], done + [way])
          return found if found
          # Another way of this part changes nothing in one before it.
          return nil if @failed < i || Arm.monotonic - @began > LONGEST
        end
        nil
      end

      def ways(part, state)
        found = [{ "motion" => [], "ends" => [] }]
        if part.goals.any?
          answer = ask("solver", @solver.solve(state.slice("angles", "gripper", "held"), part.goals,
                                               things: state["things"], speed: @speed))
          unless answer["ok"]
            note(part.first + answer["goal"], answer["why"])
            return
          end
          found = answer["ways"]
        end
        found.map { |w| with_rest(part, w, state) }
      end

      # The solver's way as the rehearsal takes it: with what may touch from
      # when on, and the grips and waits after it.
      def with_rest(part, way, state)
        motion = way["motion"].dup
        ends = way["ends"].dup
        t = motion.empty? ? 0.0 : motion.last["t"]
        touch = [[0.0, part.goals.first&.fetch("touch")], *ends.each_cons(2).with_index.map { |(e, _), i| [e, part.goals[i + 1]["touch"]] }]
        width = state["gripper"]
        part.rest.each do |g|
          touch << [t, g["touch"]]
          motion << { "t" => t, "grip" => g["grip"] } if g["grip"]
          t += g["wait"] || ((g["grip"] - width).abs / GRIP_SPEED) + GRIP_REST
          width = g["grip"] || width
          ends << t
        end
        motion += touch.filter_map { |at, pairs| { "t" => at, "touch" => pairs } if pairs }
        last = way["motion"].last || state
        motion << { "t" => [t, Track::PERIOD].max, "angles" => last["angles"] }
        Way.new(motion.sort_by.with_index { |m, i| [m["t"], m["touch"] ? 0 : 1, i] }, [t, Track::PERIOD].max, ends)
      end

      def try(state, motion, off)
        @tries += 1
        ask("rehearsal", @rehearsal.try(state.slice("angles", "gripper", "grip"), motion,
                                        things: state["things"], off: off, max_speed: @max_speed))
      end

      # Notes why; returns the goal.
      def refused(tried, part, way)
        n = way.ends.index { |e| e >= tried["t"].to_f } || way.ends.size - 1
        off = tried["off"]&.any?(&:nonzero?) ? " when the arm is a little off" : ""
        note(part.first + n, format("%s, %.1f s after the start%s", tried["why"], tried["t"].to_f, off))
        part.first + n
      end

      # All parts as one motion, from the real start.
      def whole(done)
        t = 0.0
        motion = []
        ends = []
        done.each do |way|
          motion += way.motion.map { |m| m.merge("t" => (m["t"] + t).round(4)) }
          ends += way.ends.map { |e| e + t }
          t += way.seconds
        end
        tried = try(@start.merge("things" => @things), motion, Rehearsal::OFF)
        unless tried["ok"]
          n = refused(tried, Part.new(0), Way.new(motion, t, ends))
          @failed = @parts.rindex { |part| part.first <= n }
          return
        end

        { "ok" => true, "motion" => motion, "seconds" => t.round(2), "end" => tried["end"], "nearest" => tried["nearest"],
          "moved" => tried["moved"], "line" => line(motion), "took" => took }
      end

      def line(motion)
        track = Track.new(@start["angles"], motion)
        (0..(track.seconds / LINE_STEP).ceil).map { |i| @kin.tool(track.at(i * LINE_STEP)).map { |x| x.round(4) } }.uniq
      end
    end
  end
end
