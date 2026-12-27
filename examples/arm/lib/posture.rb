# Joint angles for a place of the point between the fingertips, found by
# steps from a posture near it (lib/kinematics.rb has only the other way).
require "matrix"
require_relative "kinematics"

module Arm
  class Posture
    def initialize(kinematics) = @kin = kinematics

    # The angles that bring the point to place (metres), the hand turned as in
    # the posture near. nil when the steps do not get there.
    def at(place, near)
      hand = look(near)[1]
      goal = Vector[*place]
      q = near.map(&:to_f)
      60.times do
        e = off(q, goal, hand)
        return q.map { |a| a.round(2) } if e.norm < 0.01

        slopes = (0..5).map { |i| (off(q.each_with_index.map { |a, n| n == i ? a + 0.01 : a }, goal, hand) - e) / 0.01 }
        j = Matrix.columns(slopes)
        step = (j.transpose * j + Matrix.identity(6) * 1e-4).inverse * j.transpose * -e
        q = q.zip(step.to_a).map { |a, d| a + d.clamp(-5, 5) }
      end
      nil
    end

    private

    def look(q) = [Vector[*@kin.tool(q)], Matrix[*@kin.frames(q).last[1]]]

    # Millimetres and degrees still to go.
    def off(q, goal, hand)
      point, turn = look(q)
      way = (goal - point) * 1000
      twist = (0..2).map { |i| turn.column(i).cross_product(hand.column(i)) }.reduce(:+) * (90 / Math::PI)
      Vector[*way, *twist]
    end
  end
end
