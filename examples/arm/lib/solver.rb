# Finds ways for the hand: from a posture over one goal or several (lib/goals.rb,
# those with pos or angles) to the last, round the things and the arm itself.
# Geometry only; whether a way holds is tried by the rehearsal. What is asked
# of a planner (ros.rb asks MoveIt):
#
#   show(angles, gripper, things, held, touch)  what there is, and which names may touch
#   reach([pos, quat], near)   angles that bring the hand there, or nil
#   close(angles)              the pairs of names that come too near
#   way(from, to, seconds)     a list of angles, or nil
#   line(from, [pos, quat], free:)  the same for a straight way of the hand, and the share of it that goes
#
# Several ways are followed at once from goal to goal (KEEP), as the posture
# that is best for one goal may leave no way to the next.
require_relative "goals"
require_relative "pace"

module Arm
  class Solver
    # The start of the way is not where a goal can be reached from, or there
    # is no way: goal says which.
    class NoWay < Error
      attr_reader :goal

      def initialize(goal, why)
        @goal = goal
        super(why)
      end
    end

    KEEP = 4            # ways followed at once
    LOOKED = 12         # postures of a goal looked at for one that touches nothing
    MORE = 60           # turns of the hand tried besides, when it may be turned any way and those tried are not enough
    REACH = 0.44        # m from the shoulder, no posture comes farther
    SHOULDER = [0.0, 0.0, 0.1566].freeze
    SEARCH = 0.5        # s for one way round things
    ASIDE = [2.0, 5.0, 10.0].freeze # degrees a joint may turn to come away from something
    SAME = 1.0          # degrees: two postures nearer than this are one
    # Bent, the fingers down (joint 1 towards the goal): a second place to look for a posture from.
    BENT = [17.97, -15.19, -82.25, 7.44, 0.0, 17.97].freeze
    DEG = 180.0 / Math::PI

    Trail = Struct.new(:points, :ends, :long)

    def initialize(planner, kinematics: Kinematics.new)
      @planner = planner
      @kin = kinematics
    end

    # start: "angles", "gripper", "held" (names of things). Returns the ways,
    # the shortest first: [{ "motion" => [{ "t", "angles" }, ...], "ends" => [the time of each goal] }, ...]
    def solve(start, goals, things: [], speed: 30.0)
      @things = Scene.check(things)
      @gripper = start["gripper"].to_f
      @held = start["held"] || []
      @from = start["angles"].map(&:to_f)
      @shown = nil
      names = Scene::PARTS + @things.map { |t| t["name"] }
      goals = Goals.check(goals, names)
      raise BadRequest, "a gripper or a wait has no way" if goals.any? { |g| g["grip"] || g["wait"] }

      trails = [Trail.new([@from], [], 0.0)]
      goals.each_with_index do |goal, i|
        found, why = on(trails, goal)
        raise NoWay.new(i, why) if found.empty?

        trails = found.min_by(KEEP, &:long)
      end
      trails.map { |t| timed(t, speed) }
    end

    private

    def timed(trail, speed)
      points, times, places = Pace.new(speed).along(trail.points)
      list = points.zip(times).drop(1).map { |a, t| { "t" => t.round(4), "angles" => a.map { |x| x.round(3) } } }
      { "motion" => list, "ends" => trail.ends.map { |n| times[places[n]].round(4) } }
    end

    # The trails led on to the goal, and why not when there are none.
    def on(trails, goal)
      return straight(trails, goal) if goal["straight"]

      show(trails[0].points.last, goal["touch"])
      targets, why = goal["angles"] ? posture(goal["angles"]) : postures(trails, goal)
      found = []
      trails.each do |trail|
        at = trail.points.last
        show(at, goal["touch"])
        out = @planner.close(at).empty? ? [] : [away(at)]
        near = targets.sort_by { |a| long(at, a) }
        near.cycle.first([near.size, KEEP].max).each do |to| # another time another way round
          break if found.size >= 2 * KEEP
          next found << led(trail, [to]) if Pace.far(at, to) < 0.01
          # Nothing near is free: as when something is held, or the hand is boxed in.
          if out == [nil]
            show(at, goal["touch"], near: true)
            out = []
          end
          way = @planner.way(out.last || at, to, SEARCH) or next
          found << led(trail, out + way)
          out = [away(at)] if out.any?
        end
      end
      found = found.sort_by(&:long).slice_when { |a, b| b.long - a.long > 0.1 }.map(&:first)
      why ||= "no way there was found round what is in between"
      [found, why]
    end

    # A posture beside one where something is too near, from which a way can be
    # looked for; nil: none. What lies between the two the rehearsal looks at.
    def away(at)
      ASIDE.each do |far|
        20.times do
          a = at.map { |x| x + (2 * rand - 1) * far }
          return a if Body::JOINTS.zip(a).all? { |(_, lo, hi), x| x.between?(lo, hi) } && @planner.close(a).empty?
        end
      end
      nil
    end

    def led(trail, way)
      way = way.drop(1) if Pace.far(way[0], trail.points.last) < 0.01 && way.size > 1
      points = trail.points + way
      Trail.new(points, trail.ends + [points.size - 1], trail.long + [trail.points.last, *way].each_cons(2).sum { |a, b| long(a, b) })
    end

    # The joint that turns most counts, and a little all the others.
    def long(a, b)
      turns = a.zip(b).map { |x, y| (x - y).abs }
      turns.max + 0.1 * turns.sum
    end

    # near: what is too near at the start may stay so, or there would be no
    # way out; the rehearsal looks at it.
    def show(at, touch, near: false)
      if near
        show(at, touch)
        close = @planner.close(at)
        touch = (touch + close).uniq unless close.empty?
      end
      return if touch == @shown

      @planner.show(@from, @gripper, @things, @held, touch)
      @shown = touch
    end

    def posture(angles)
      close = @planner.close(angles)
      close.empty? ? [[angles], nil] : [[], "there #{names(close)} come too near each other"]
    end

    def names(pairs) = pairs.first(2).map { |p| p.join(" and ") }.join(", ")

    # Postures with the hand at the goal that touch nothing.
    def postures(trails, goal)
      far = Math.sqrt(goal["pos"].zip(SHOULDER).sum { |a, b| (a - b)**2 })
      return [[], TOO_FAR] if far > REACH

      seeds = [trails[0].points.last, [Math.atan2(goal["pos"][1], goal["pos"][0]) * DEG + BENT[0], *BENT.drop(1)]]
      seeds[1][0] -= 360.0 if seeds[1][0] > 180.0
      found = turns(trails, goal).product(seeds).filter_map { |turn, seed| reach(goal["pos"], turn, seed) }
      found = found.each_with_object([]) { |a, list| list << a if list.none? { |b| Pace.far(a, b) < SAME } }
      met = Hash.new(0)
      free = found.sort_by { |a| trails.map { |t| long(t.points.last, a) }.min }.first(LOOKED).select { |a| free?(a, met) }
      unless goal["fingers"]
        MORE.times do |i|
          break if free.size >= KEEP / 2

          a = reach(goal["pos"], anyhow, seeds[i % 2]) or next
          met[:reached] += 1
          free << a if free?(a, met)
        end
      end
      return [free.first(KEEP), nil] if free.any?
      return [[], goal["fingers"] ? "#{TOO_FAR} turned like this" : TOO_FAR] if found.empty? && met.empty?

      often = met.except(:reached).sort_by { |pair, n| [-n, pair] }.map(&:first)
      [[], "there #{names(often)} come too near each other"]
    end

    TOO_FAR = "the hand does not reach that far"

    def reach(pos, turn, near)
      a = @planner.reach([pos, turn], near)
      a if a && Body::JOINTS.zip(a).all? { |(_, lo, hi), x| x.between?(lo, hi) }
    end

    # met: counts what is too near.
    def free?(angles, met)
      close = @planner.close(angles)
      close.each { |pair| met[pair] += 1 }
      close.empty?
    end

    # A unit quaternion, every turn as likely as any other.
    def anyhow
      a, b, c = Array.new(3) { rand }
      [Math.sqrt(1 - a) * Math.sin(2 * Math::PI * b), Math.sqrt(1 - a) * Math.cos(2 * Math::PI * b),
       Math.sqrt(a) * Math.sin(2 * Math::PI * c), Math.sqrt(a) * Math.cos(2 * Math::PI * c)]
    end

    # The hand's turns to try, as quaternions.
    def turns(trails, goal)
      list = if goal["open"] then [1, -1].map { |s| matrix(goal["open"].map { |x| x * s }, goal["fingers"]) }
             elsif goal["fingers"] then [towards(@kin.hand(trails[0].points.last)[1], goal["fingers"]), *rolls(goal["fingers"], 8)]
             else any(trails, goal["pos"])
             end
      list.map { |m| Kinematics.quaternion(m) }
    end

    # As it is turned now, the same turned about the arm's axis with the goal,
    # and the fingers down, slanting outwards and level.
    def any(trails, pos)
      out = Math.atan2(pos[1], pos[0])
      now = trails.map { |t| @kin.hand(t.points.last) }
      same = now.flat_map { |at, turn| [turn, about([0.0, 0.0, 1.0], out - Math.atan2(at[1], at[0]), turn)] }
      slants = [90, 60, 30, 0].flat_map do |deg|
        c = Math.cos(deg / DEG)
        rolls([Math.cos(out) * c, Math.sin(out) * c, -Math.sin(deg / DEG)], 4)
      end
      same + slants
    end

    # The fingers that way, opening level and turned on from there.
    def rolls(fingers, count)
      side = Math.hypot(fingers[0], fingers[1]) > 1e-3 ? [-fingers[1], fingers[0], 0.0] : [0.0, 1.0, 0.0]
      side = Goals.unit(side, "open")
      first = matrix(side, fingers)
      (0...count).map { |i| about(fingers, 2 * Math::PI * i / count, first) }
    end

    # The turn with the fingers that way that is nearest to a turn.
    def towards(turn, fingers)
      now = turn.map { |row| row[1] }
      axis = cross(now, fingers)
      sine = Math.sqrt(axis.sum { |x| x * x })
      cosine = now.zip(fingers).sum { |a, b| a * b }
      return turn if sine < 1e-6 && cosine.positive?

      axis = sine < 1e-6 ? turn.map { |row| row[0] } : axis.map { |x| x / sine }
      about(axis, Math.atan2(sine, cosine), turn)
    end

    def cross(a, b) = [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]]

    # Rows; the columns are what the hand opens along, the fingers' way and the third.
    def matrix(open, fingers) = [open, fingers, cross(open, fingers)].transpose

    def about(axis, angle, turn)
      s = Math.sin(angle / 2)
      by = Kinematics.matrix([Math.cos(angle / 2), *axis.map { |x| x * s }])
      by.map { |row| (0..2).map { |j| (0..2).sum { |k| row[k] * turn[k][j] } } }
    end

    def straight(trails, goal)
      found = []
      why = nil
      trails.each do |trail|
        at = trail.points.last
        turn = @kin.hand(at)[1]
        turn = nearest(at, goal) if goal["fingers"]
        place = [goal["pos"], Kinematics.quaternion(turn)]
        show(at, goal["touch"], near: true)
        way, share = @planner.line(at, place)
        if share > 0.999 then found << led(trail, way)
        else why ||= short(at, place, share)
        end
      end
      [found, why]
    end

    def nearest(at, goal)
      now = @kin.hand(at)[1]
      return towards(now, goal["fingers"]) unless goal["open"]

      side = now.map { |row| row[0] }.zip(goal["open"]).sum { |a, b| a * b }.negative? ? -1 : 1
      matrix(goal["open"].map { |x| x * side }, goal["fingers"])
    end

    # Why a straight way ends early.
    def short(at, place, share)
      way, = @planner.line(at, place, free: true)
      close = way.lazy.map { |a| @planner.close(a) }.find(&:any?)
      part = format("the straight way there goes for %.0f %%", share * 100)
      close ? "#{part}: then #{names(close)} come too near each other" : "#{part}: then the arm is stretched out or would turn over"
    end
  end
end
