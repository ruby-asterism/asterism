# Carries the box from its mark to the other one, with motion.rb's plan and
# run alone: places of the hand, what may touch, the gripper. No angles.
# THE ARM MOVES; the simulated one, as the real one cannot follow a plan yet.
#
#   ./sim.sh start --plan
#   ruby carry.rb                       # from in front of the arm to its left
#   ruby carry.rb 0 0.2 0.2 0           # from x y to x y (metres), here back again
#
# For a 25 mm cube that stands on the desk.
require_relative "lib/pilot"

from, to = (ARGV.empty? ? [0.2, 0.0, 0.0, 0.2] : ARGV.map { |a| Float(a) }).each_slice(2).to_a
abort "carry.rb [FROM_X FROM_Y TO_X TO_Y]" unless [from, to].all? { |p| p&.size == 2 }

DOWN = [0, 0, -1]
OVER = 0.10    # m: the point between the fingertips over the desk, on the way
AT = 0.026     # and around the box
HOLD = 25      # narrower than the box: the fingers keep pressing
box = [%w[fingers box], %w[box desk]]

Arm::Pilot.open do |pilot|
  plan = pilot.go([
    { grip: 100 },
    { pos: [*from, OVER], fingers: DOWN },
    { pos: [*from, AT], straight: true, touch: box },
    { grip: HOLD, touch: box },
    { pos: [*from, OVER], straight: true, touch: box },
    { pos: [*to, OVER], fingers: DOWN, touch: box },
    { pos: [*to, AT], straight: true, touch: box },
    { grip: 100, touch: box },
    { pos: [*to, OVER], straight: true, touch: box }
  ])
  # An arm that does not see the things tells nothing of them.
  if (moved = plan.dig("moved", "box"))
    x, y, = moved["pos"]
    puts format("the box is %.1f mm from where it was to go", Math.hypot(x - to[0], y - to[1]) * 1000)
  end
end
