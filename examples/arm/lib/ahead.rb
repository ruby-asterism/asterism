# Looks a little ahead of a hand that is steered: the postures of the next
# half second are put into MuJoCo, one after the other, and the gaps between
# the shapes are measured (lib/scene.rb). Nothing is simulated: no forces.
#
#   ahead = Arm::Ahead.new
#   ahead.see(things, angles, gripper)             # what is on the desk, now
#   share, why = ahead.share(angles, rates)        # degrees, degrees per second
#   ahead.refused(from, to)                        # the last look at one step
#
# Looked at: the arm's parts with each other, with the desk and with things,
# and a thing between the fingers with everything but the hand. A gap that
# grows, or stays, holds nothing back.
require_relative "scene"

module Arm
  class Ahead
    AT = [0.02, 0.1, 0.2, 0.35, 0.5].freeze # s, the postures looked at
    GAP = 0.005         # m: nothing is brought nearer than this
    GRAIN = 0.0005      # m: how much nearer than that a step may end by its bend
    BRAKE = 0.25        # s: the time in which the gap that is left would be used up
    LEVEL = 0.0005      # m/s: a gap that closes slower than this stays
    FAR = 0.15          # m: no two parts get this much nearer in half a second at the speeds of lib/hand.rb
    TAKEN = 0.001       # m: this near both pads a thing goes with the hand,
    LOST = 0.004        # and up to here it still does

    attr_reader :things

    def initialize(mount: "parallel", things: [])
      @mount = mount
      @gripper = 100.0  # until somebody tells: open, the wider one
      @things = nil
      @held = {}        # a thing's index => its place in the hand's frame
      build(Scene.check(things))
    end

    # The things as they are now (nil: as before), with the arm's angles and
    # gripper of the same moment.
    def see(things, angles, gripper)
      @gripper = gripper if gripper
      return unless things

      things = Scene.check(things)
      if things.map { |t| t.except("pos", "quat") } == @things.map { |t| t.except("pos", "quat") } && things.none? { |t| !t["moves"] }
        things.each_with_index { |t, i| @scene.put_thing(i, t["pos"], t["quat"]) }
        @things = things
      elsif things != @things
        build(things)
      end
      take(angles) if angles
    end

    # What the fingers may touch: names of things that are there.
    def check_touch(touch)
      names = @things.map { |t| t["name"] }
      ok = touch.is_a?(Array) && (touch - names).empty?
      raise BadRequest, "touch takes names of things that are there: #{names.empty? ? 'there are none' : names.join(', ')}" unless ok

      touch.uniq.sort
    end

    # How much of the joints' speeds may be had (0 to 1), and what holds it
    # back, or nil.
    def share(angles, rates, touch: [])
      place(angles)
      near = watched(touch).filter_map do |pair|
        gap = @scene.gap(pair, FAR)
        [pair, gap] if gap < FAR
      end
      least = 1.0
      why = nil
      AT.each do |t|
        place(angles.zip(rates).map { |a, r| a + r * t })
        near.each do |pair, gap|
          closing = (gap - @scene.gap(pair, FAR)) / t
          next if closing < LEVEL

          s = [gap - GAP, 0.0].max / BRAKE / closing
          least, why = s, tell(pair) if s < least
        end
      end
      [least, why]
    end

    # Why the step must not be made, or nil: it ends too near something, and
    # nearer than it began.
    def refused(from, to, touch: [])
      place(to)
      close = watched(touch).filter_map do |pair|
        gap = @scene.gap(pair, GAP)
        [pair, gap] if gap < GAP - GRAIN
      end
      return if close.empty?

      place(from)
      pair, = close.find { |p, gap| gap < @scene.gap(p, GAP) - 1e-6 }
      pair && tell(pair)
    end

    # The smallest gap there is now: [metres, [one, other]].
    def nearest(angles, touch: [])
      place(angles)
      watched(touch).map { |p| [@scene.gap(p, FAR), p.name] }.min_by(&:first)
    end

    # The names of what goes with the hand.
    def held = @held.keys.map { |i| @things[i]["name"] }

    def close = @scene.close

    private

    def build(things)
      @scene&.close
      @scene = Scene.new(things, mount: @mount)
      @things = @scene.things
      @watched = {}
      @held = {}
      list_pads
    end

    def list_pads
      @pads = %w[pad_l pad_r].map { |n| @scene.model.id(:geom, n) }
      @touching = @things.map do |t|
        @scene.pairs.select { |p| p.name.last == t["name"] && @pads.intersect?([p.one, p.other]) }
      end
    end

    # A thing between the two pads, touching both, goes with the hand.
    def take(angles)
      @scene.put_arm(angles, @gripper)
      @scene.data.place
      held = @things.each_index.select do |i|
        @things[i]["moves"] && @touching[i].all? { |p| @scene.gap(p, 0.01) < (@held[i] ? LOST : TAKEN) }
      end
      @watched = {} if held != @held.keys
      pos, quat = @scene.hand
      back = Turn.back(quat)
      @held = held.to_h do |i|
        p, q = @scene.place(i)
        [i, [Turn.turn(back, p.zip(pos).map { |a, b| a - b }), Turn.times(back, q)]]
      end
    end

    # The arm there, and what it holds with it.
    def place(angles)
      @scene.put_arm(angles, @gripper)
      @scene.data.place
      return if @held.empty?

      pos, quat = @scene.hand
      @held.each do |i, (p, q)|
        @scene.put_thing(i, Turn.turn(quat, p).zip(pos).map { |a, b| a + b }, Turn.times(quat, q))
      end
      @scene.data.place
    end

    # The pairs that a move of the arm can bring together.
    def watched(touch)
      @watched[touch] ||= begin
        held = self.held
        @scene.pairs.select do |p|
          next false if p.name[0] == "fingers" && touch.include?(p.name[1])

          things = p.name - Scene::PARTS
          if (things & held).empty? then (p.name - things - ["desk"]).any? # a part of the arm that moves
          else (things - held).any? || !%w[gripper fingers].include?(p.name[0])
          end
        end
      end
    end

    def tell(pair) = "#{pair.name[0]} and #{pair.name[1]} come together"

    # Unit quaternions, w x y z.
    module Turn
      module_function

      def back(q) = [q[0], -q[1], -q[2], -q[3]]

      def times(a, b)
        [a[0] * b[0] - a[1] * b[1] - a[2] * b[2] - a[3] * b[3], a[0] * b[1] + a[1] * b[0] + a[2] * b[3] - a[3] * b[2],
         a[0] * b[2] - a[1] * b[3] + a[2] * b[0] + a[3] * b[1], a[0] * b[3] + a[1] * b[2] - a[2] * b[1] + a[3] * b[0]]
      end

      def turn(q, v) = times(times(q, [0.0, *v]), back(q)).last(3)
    end
  end
end
