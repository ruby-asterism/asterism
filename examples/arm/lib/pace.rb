# When an arm is where on a way: a list of postures in, times out. The fastest
# joint takes up and leaves its speed evenly and keeps it in between; where the
# way bends the arm slows down, as much as the bend is sharp, but does not stop.
# The way itself stays as it is.
#
#   points, times = Arm::Pace.new(30).along([[0, 0, ...], [10, 0, ...], ...]) # speed 1 to 100
#   times[k]: seconds; points: those given and more between them
require_relative "arm_body"

module Arm
  class Pace
    FASTER = 300.0      # degrees/s2, the fastest joint
    BEND = 10.0         # degrees/s by which a joint's speed may change at once
    FINE = 1.0          # degrees between two points

    def initialize(speed) = @most = FULL_SPEED * speed / 100.0

    # [points, times, where each of the given points is among them]
    def along(way)
      points, places = finer(way)
      return [points, [0.0], places] if points.size == 1

      far = points.each_cons(2).map { |a, b| Pace.far(a, b) }
      speeds = [0.0, *bends(points, far), 0.0]
      far.each_with_index { |d, i| speeds[i + 1] = [speeds[i + 1], Math.sqrt(speeds[i]**2 + 2 * FASTER * d)].min }
      far.each_with_index.reverse_each { |d, i| speeds[i] = [speeds[i], Math.sqrt(speeds[i + 1]**2 + 2 * FASTER * d)].min }
      t = 0.0
      times = far.each_with_index.map do |d, i|
        # Two rests with nothing between them: up and down again on the way.
        t += speeds[i] + speeds[i + 1] > 0 ? 2 * d / (speeds[i] + speeds[i + 1]) : 2 * Math.sqrt(d / FASTER)
      end
      [points, [0.0, *times], places]
    end

    # The way of the joint that turns most, degrees.
    def self.far(a, b) = a.zip(b).map { |x, y| (x - y).abs }.max

    private

    def finer(way)
      points = [way[0]]
      places = [0]
      way.each_cons(2) do |a, b|
        far = Pace.far(a, b)
        n = (far / FINE).ceil
        (1..n).each { |i| points << a.zip(b).map { |x, y| x + (y - x) * i / n } } if far > 1e-3
        places << points.size - 1
      end
      [points, places]
    end

    # The most at each point between the ends.
    def bends(points, far)
      ways = points.each_cons(2).zip(far).map { |(a, b), d| a.zip(b).map { |x, y| (y - x) / d } }
      ways.each_cons(2).map do |a, b|
        turn = Pace.far(a, b)
        turn * @most > BEND ? BEND / turn : @most
      end
    end
  end
end
