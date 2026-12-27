# Draws in the air: the hand goes along a figure that stands in front of the
# arm, without a stop, with motion.rb's plan and run alone. THE ARM MOVES; the
# simulated one, as the real one cannot follow a plan yet.
#
#   ./sim.sh start --plan            # with --rviz the trail of the hand stays to be seen
#   ruby draw.rb [star|circle|square] [speed 1 to 100]
require_relative "lib/pilot"

FIGURES = {
  "star" => (0..5).map { |i| 90 + 144 * i },
  "circle" => (0..36).map { |i| 90 + 10 * i },
  "square" => (0..4).map { |i| 45 + 90 * i }
}.freeze
AWAY = 0.28    # m in front of the arm
HIGH = 0.16    # m over the desk, the middle
SIZE = 0.05    # m from the middle to the corners

figure = FIGURES[ARGV[0] || "star"] or abort "draw.rb [#{FIGURES.keys.join('|')}] [speed]"
points = figure.map do |deg|
  a = deg * Math::PI / 180
  [AWAY, SIZE * Math.cos(a), HIGH + SIZE * Math.sin(a)]
end

Arm::Pilot.open do |pilot|
  first, *rest = points
  pilot.go([{ pos: first, fingers: [1, 0, -1] }, *rest.map { |p| { pos: p, straight: true } }], speed: (ARGV[1] || 30).to_f)
end
