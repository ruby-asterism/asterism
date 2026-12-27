# A planned motion tried in MuJoCo before an arm makes it: with forces, with
# the servos of the simulated arm (lib/twin_drive.rb), faster than real time.
# No network here; rehearsal.rb puts it on one.
#
#   Arm::Rehearsal.new.try({ "angles" => [...], "gripper" => 100 },
#                          [{ "t" => 1.0, "angles" => [...] }, { "t" => 1.0, "grip" => 25 }],
#                          things: [...], touch: [["fingers", "cup"], ["cup", "desk"]])
#   # => { "ok" => false, "why" => "...", "what" => [...], "at" => [...], "t" => 0.84, ... }
#
# It fails when two shapes come nearer than GAP and nobody named the pair in
# touch, by touch: for all of it or by an entry { "t", "touch" } from there
# on. Two that are nearer than that at the start, or when they are no longer named,
# may stay as they are or part; once parted they count like all others. The motion is made once as
# planned and, since a real arm does not come exactly where it is told, again
# with the joints off by a little: there nothing may touch, but GAP is not
# asked for.
require_relative "twin_drive"

module Arm
  # A motion: angles at times (seconds from its start), straight lines in
  # joint angles between them, and what the gripper is told on the way. Who
  # makes the motion with a body calls at every PERIOD and gives it to follow.
  class Track
    PERIOD = 0.02       # s between two targets
    LONGEST = 60.0      # s
    MOST = 5000         # entries

    attr_reader :seconds, :grips, :touches

    # start: the angles at 0; motion: [{ "t" with "angles", "grip" and/or "touch" }, ...]
    def initialize(start, motion)
      ok = motion.is_a?(Array) && motion.size.between?(1, MOST) && motion.all?(Hash)
      raise BadRequest, "the motion is a list of 1 to #{MOST} Hashes" unless ok

      @points = [[0.0, angles(start)]]
      @grips = []
      @touches = []
      last = 0.0
      motion.each do |m|
        t = Scene.numbers([m["t"]], 1, "t")[0]
        raise BadRequest, "t #{t}: from 0 to #{LONGEST.to_i} s, in order" unless t.between?(last, LONGEST)
        raise BadRequest, "at #{t} s: neither angles nor grip nor touch" unless m["angles"] || m["grip"] || m["touch"]

        last = t
        @points << [t, angles(m["angles"])] if m["angles"]
        @grips << [t, Track.grip(m["grip"])] if m["grip"]
        @touches << [t, m["touch"]] if m["touch"]
      end
      @seconds = last
      @times = @points.map(&:first)
    end

    def self.grip(value)
      value = Scene.numbers([value], 1, "grip")[0]
      value.between?(0, 100) ? value : raise(OutOfRange, "gripper #{value}: 0 (closed) to 100 (open)")
    end

    # The target at t.
    def at(t)
      after = @times.bsearch_index { |x| x > t }
      return last unless after

      (t0, a), (t1, b) = @points[after - 1, 2]

      a.zip(b).map { |x, y| x + (y - x) * (t - t0) / (t1 - t0) }
    end

    def last = @points.last[1]

    # The first joint that would have to turn faster: [t, its name, degrees
    # per second], or nil.
    def too_fast(limit)
      @points.each_cons(2) do |(t0, a), (t1, b)|
        far, i = a.zip(b).map { |x, y| (x - y).abs }.each_with_index.max
        return [t0, Body::JOINTS[i][0], far / (t1 - t0)] if far > limit * (t1 - t0) + 0.01
      end
      nil
    end

    private

    def angles(list)
      Scene.numbers(list, 6, "angles").each_with_index do |x, i|
        name, lo, hi = Body::JOINTS[i]
        raise OutOfRange, "#{name} #{x} degrees: #{lo} to #{hi}" unless x.between?(lo, hi)
      end.map(&:to_f)
    end
  end

  class Rehearsal
    GAP = 0.005         # m, as planned
    GRAIN = 0.0005      # m: a gap that was smaller from the start may shrink by this (things settle)
    OFF = 0.5           # degrees that each joint is off in the further runs
    MOST_OFF = 5.0
    RAMP = 0.5          # s in which they come to be off
    # Joints 2, 3 and 4 bend the arm in one plane and make its height and
    # reach: all their eight signs. Joints 1, 5 and 6 go with products of them.
    SIGNS = [1, -1].product([1, -1], [1, -1]).map { |a, b, c| [a * b, a, b, c, a * c, b * c] }.freeze
    REST = 0.5          # s after the motion: the arm settles, what fell is down
    NEARER = 0.03       # m that two shapes may come nearer in a control period (3 m/s)
    FAR = 0.3           # m: farther is not told
    ARRIVED = 1.0       # degrees
    HELD = 0.001        # m: a thing this near both pads is held
    BELOW = -0.05       # m: a thing whose middle is lower is not on the desk any more

    def initialize(mount: "parallel")
      @mount = mount
      @kin = Kinematics.new(mount: mount)
    end

    # start: "angles", "gripper" (0 to 100) and, when it holds something,
    # "grip": what it was told. off: degrees; 0: only as planned.
    def try(start, motion, things: [], touch: [], off: OFF, max_speed: 100.0)
      began = Arm.monotonic
      raise BadRequest, "start takes angles and gripper" unless start.is_a?(Hash)

      off, max_speed = Scene.numbers([off, max_speed], 2, "off and max_speed")
      raise OutOfRange, "off #{off}: 0 to #{MOST_OFF}" unless off.between?(0.0, MOST_OFF)
      raise OutOfRange, "max_speed #{max_speed}: 1 to 100" unless max_speed.between?(1, 100)

      @track = Track.new(start["angles"], motion)
      gripper = Track.grip(start["gripper"])
      @start = [start["angles"].map(&:to_f), gripper, Track.grip(start["grip"] || gripper)]
      @max_speed = max_speed
      scene = Scene.new(things, mount: @mount)
      begin
        @scene = scene
        @pairs = pairs(touch)
        @later = @track.touches.map { |t, list| [t, pairs(list)] }
        result = answer(before || runs(off))
      ensure
        scene.close
      end
      result.merge("seconds" => @track.seconds, "took" => (Arm.monotonic - began).round(3))
    end

    private

    Failure = Struct.new(:why, :what, :at, :t, :gap)
    Run = Struct.new(:off, :failure, :nearest, :arrived, :places, :ending)

    # The pairs to look at: not those named in touch, not two that never move.
    def pairs(touch)
      names = Scene::PARTS + @scene.things.map { |t| t["name"] }
      ok = touch.is_a?(Array) && touch.all? { |p| p.is_a?(Array) && p.size == 2 && (p - names).empty? }
      raise BadRequest, "touch is a list of pairs of #{names.join(', ')}" unless ok

      still = ["desk", "base", *@scene.things.reject { |t| t["moves"] }.map { |t| t["name"] }]
      touch = touch.map(&:sort)
      @scene.pairs.reject { |p| touch.include?(p.name.sort) || (p.name - still).empty? }
    end

    # What needs no simulation: speeds, and the height as the body checks it.
    def before
      t, joint, speed = @track.too_fast(FULL_SPEED * @max_speed / 100.0)
      if joint
        why = format("%s would have to turn at %.0f degrees per second", joint, speed)
        return [Run.new(nil, Failure.new(why, [joint], nil, t, nil))]
      end

      (0..(@track.seconds / 0.05).ceil).each do |i|
        t = [i * 0.05, @track.seconds].min
        angles = @track.at(t)
        low = @kin.lowest(angles)
        next if low >= Body::CLEARANCE || t.zero?

        why = format("the arm would reach %.0f mm over the desk, at least %.0f mm", low * 1000, Body::CLEARANCE * 1000)
        return [Run.new(nil, Failure.new(why, %w[arm desk], @kin.tool(angles), t, low))]
      end
      nil
    end

    # As planned, then off to each side; the first failure ends it.
    def runs(off)
      done = [run([0.0] * 6, GAP)]
      return done if off.zero?

      SIGNS.each do |signs|
        break if done.last.failure

        done << run(signs.map { |s| s * off }, 0.0)
      end
      done
    end

    def run(off, least)
      drive = TwinDrive.new(@scene)
      drive.reset(@start[0], @start[1], grip: @start[2])
      grips = @track.grips.dup
      later = @later.dup
      watch = Watch.new(@scene, @pairs, least)
      failure = watch.look(0)
      period = TwinDrive::STEPS * @scene.model.timestep
      each = (Track::PERIOD / period).round
      last = ((@track.seconds + REST) / period).ceil
      n = 0
      while n < last && failure.nil?
        t = n * period
        if (n % each).zero?
          share = [t / RAMP, 1.0].min
          drive.follow(@track.at(t).zip(off).map { |a, o| a + o * share }, @max_speed)
        end
        watch.pairs = later.shift[1] while later.any? && later[0][0] <= t + 1e-9
        drive.grip(grips.shift[1], 50.0) while grips.any? && grips[0][0] <= t + 1e-9
        drive.control
        n += 1
        failure = watch.look(n)
      end
      failure.t = [n * period, @track.seconds].min.round(3) if failure
      goal = @track.last.zip(off).map { |a, o| a + o }
      far = drive.angles.zip(goal).map { |a, b| (a - b).abs }.max
      failure ||= Failure.new(format("the arm ends %.1f degrees away", far), ["arm"], drive.tool, @track.seconds, nil) if far > ARRIVED
      arrived = { "angles" => far.round(3), "tool" => distance(drive.tool, @kin.tool(@track.last)).round(5) }
      Run.new(off, failure, watch.nearest, arrived, drive.objects.map { |o| o["pos"] }, ending(drive))
    end

    # Where all is after a run: another try can start from there.
    def ending(drive)
      things = drive.objects
      { "angles" => drive.angles.map { |a| a.round(3) }, "gripper" => drive.gripper.round(2),
        "grip" => @track.grips.any? ? @track.grips.last[1] : @start[2], "things" => things,
        "held" => things.each_index.select { |i| @scene.between_pads?(i, HELD) }.map { |i| things[i]["name"] } }
    end

    # The gaps of one run. A pair is measured again only when it can have
    # come near enough to matter.
    class Watch
      attr_reader :nearest # [metres, names, control period]

      def initialize(scene, pairs, least)
        @scene = scene
        @least = least
        @pairs = []
        self.pairs = pairs
        @nearest = [FAR, nil, 0]
        @falls = scene.things.each_index.select { |i| scene.things[i]["moves"] }
      end

      # Others to look at from now on.
      def pairs=(pairs)
        before = @pairs.each_with_index.to_h { |p, i| [p, [@limits[i], @due[i]]] }
        states = pairs.map { |p| before[p] || [(gap = @scene.gap(p, FAR)) < GAP ? [@least, gap - GRAIN].min : nil, 0] }
        @pairs = pairs
        @limits = states.map(&:first)
        @due = states.map(&:last)
      end

      def look(n)
        i = -1
        while (i += 1) < @pairs.size
          next if @due[i] > n

          pair = @pairs[i]
          gap = @scene.gap(pair, FAR)
          @limits[i] = nil if gap >= GAP # parted
          return touched(pair, gap) if gap < (@limits[i] || @least)

          @nearest = [gap, pair.name, n] if gap < @nearest[0] && @limits[i].nil?
          room = gap - [GAP, @nearest[0]].max
          @due[i] = n + [(room / NEARER).floor, 1].max
        end
        fallen
      end

      private

      def touched(pair, gap)
        one, other = @scene.data.nearest
        why = gap.positive? ? format("%s and %s are %.1f mm apart", *pair.name, gap * 1000) : "#{pair.name.join(' and ')} touch"
        Failure.new(why, pair.name, one.zip(other).map { |a, b| (a + b) / 2 }, nil, gap)
      end

      def fallen
        i = @falls.find { |k| @scene.place(k)[0][2] < BELOW } or return
        name = @scene.things[i]["name"]
        Failure.new("#{name} fell off the desk", [name, "desk"], @scene.place(i)[0], nil, nil)
      end
    end

    def answer(runs)
      bad = runs.last.failure ? runs.last : nil
      plan = runs[0]
      said = { "ok" => bad.nil?, "runs" => runs.size }
      if bad
        f = bad.failure
        said.merge!("why" => f.why, "what" => f.what, "at" => f.at&.map { |x| x.round(4) }, "t" => f.t, "gap" => f.gap&.round(5),
                    "off" => bad.off)
      end
      return said unless plan.nearest && !plan.failure # the rest tells of a whole run

      said["nearest"] = near(plan)
      runs -= [bad]
      said["nearest_off"] = near(runs.drop(1).min_by { |r| r.nearest[0] }) if runs.size > 1
      said["arrived"] = plan.arrived
      said["end"] = plan.ending
      said["moved"] = @scene.things.each_with_index.to_h do |thing, i|
        ways = runs.map { |r| distance(r.places[i], thing["pos"]).round(5) }
        [thing["name"], { "pos" => plan.places[i], "by" => ways[0], "by_most" => ways.max }]
      end
      said
    end

    def near(run)
      gap, what, n = run.nearest
      { "gap" => gap.round(5), "what" => what, "t" => (n * TwinDrive::STEPS * @scene.model.timestep).round(3) }
    end

    def distance(a, b) = Math.sqrt(a.zip(b).sum { |x, y| (x - y)**2 })
  end
end
