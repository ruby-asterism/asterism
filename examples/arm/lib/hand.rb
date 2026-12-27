# Moves the point between the fingertips by small steps: a speed of the hand
# in, the next joint angles out, the hand turned as it was at hold. MuJoCo
# gives the hand's place and its Jacobian (mj_jacSite); nothing is simulated.
#
#   hand = Arm::Hand.new
#   hand.hold(angles)                         # keep the hand turned as here
#   s = hand.step(angles, [0.05, 0, 0], 0.02) # metres per second, seconds
#   s.angles; s.velocity; s.limit             # degrees; what it can do of it; what holds it back, or nil
#
# A step is only ever made slower, never bent: near the end of a joint's
# range, near the desk and where the arm is nearly stretched out (the joints
# would have to race for a slow hand) it slows down to nothing. The way back
# from there is free.
require_relative "arm_body"
require_relative "../../mujoco/lib/mujoco"

module Arm
  class Hand
    Step = Data.define(:angles, :velocity, :limit)

    MAX_SPEED = 0.15      # m/s, the hand
    JOINT_SPEED = 90.0    # degrees per second, the fastest joint
    BRAKE = 0.25          # s: the time in which what is left before a limit would be used up
    RANGE_MARGIN = 1.0    # degrees kept from the ends of the joints' ranges
    FLOOR = Body::CLEARANCE + 0.001 # m: nothing of the arm is brought lower
    LEVEL = 0.0005        # m/s: a way down slower than this is a level one
    REACH_SLOW = 0.01     # how much of the speed asked for the joints cannot give (0 to 1; it grows
    REACH_END = 0.05      # near a stretched arm): from the first on slower, to a stop at the second
    REACH_NONE = 0.5      # and from here on there is no way back either
    TURN_BACK = 5.0       # 1/s: how fast a turn of the hand is corrected
    TURN_ARM = 0.1        # m: a radian counts as this much of a way in the solution
    DAMPING = 0.003       # m: keeps the solution finite where there is none
    DEG = 180.0 / Math::PI

    def initialize(mount: "parallel", scene: File.expand_path("../model/scene.xml", __dir__))
      @model = MuJoCo::Model.load_xml(MuJoCo::Lib.open, scene)
      body = @model.id(:body, "gripper")
      pos, quat = Kinematics.mount(mount)
      pos.each_with_index { |v, i| @model.write(:body_pos, 3 * body + i, v) }
      quat.each_with_index { |v, i| @model.write(:body_quat, 4 * body + i, v) }
      @data = MuJoCo::Data.new(@model)
      joints = Body::JOINTS.map { |name, _, _| @model.id(:joint, name) }
      @q = joints.map { |j| @model.read(:jnt_qposadr, j)[0] }
      @dof = joints.map { |j| @model.read(:jnt_dofadr, j)[0] }
      @site = @model.id(:site, "tool")
      @kin = Kinematics.new(mount: mount)
      @turn = nil
    end

    # Where the point between the fingertips is (metres).
    def at(angles)
      place(angles)
      @data.read(:site_xpos, 3 * @site, 3)
    end

    # The hand keeps the turn it has at these angles.
    def hold(angles)
      place(angles)
      @turn = turn
    end

    # How far the hand is turned away from hold's, in degrees.
    def turned(angles)
      place(angles)
      Math.sqrt(twist.sum { |x| x * x }) * DEG
    end

    def step(angles, velocity, dt)
      speed = length(velocity)
      still = [0.0, 0.0, 0.0]
      return Step.new(angles, still, nil) if speed.zero?

      go, back = solve(angles, velocity)
      share = 1.0
      limit = nil
      slower = lambda do |s, why|
        next if s >= share

        share = s
        limit = why
      end
      rate = go.map(&:abs).max
      slower.(JOINT_SPEED / rate, "the joints cannot turn faster") if rate > JOINT_SPEED
      slower.(reach(angles, go, rate, velocity), "the arm is stretched out")
      go.each_with_index do |r, i|
        name, lo, hi = Body::JOINTS[i]
        next if r.zero?

        room = (r.positive? ? hi - angles[i] : angles[i] - lo) - RANGE_MARGIN
        slower.([room, 0.0].max / BRAKE / r.abs, "#{name} is at the end of its range")
      end
      height = @kin.lowest(angles)
      down = (height - @kin.lowest(moved(angles, go, dt))) / dt
      slower.([height - FLOOR, 0.0].max / BRAKE / down, "the desk is under the arm") if down > LEVEL

      return Step.new(angles, still, limit) if limit && share * speed < 0.002

      # The joints' speeds of the middle of the step: with those of its
      # beginning a hand going round in circles sinks.
      done = velocity.map { |v| v * share }
      go, = solve(moved(angles, go, share * dt / 2), done)
      to = moved(angles, go.zip(back).map { |g, b| g + b }, dt)
      why = refused(to, height)
      return Step.new(angles, still, why) if why

      Step.new(to, done, limit)
    end

    def close
      @data.close
      @model.close
    end

    private

    def length(v) = Math.sqrt(v.sum { |x| x * x })
    def moved(angles, rates, dt) = angles.zip(rates).map { |a, r| a + r * dt }

    def place(angles)
      angles.each_with_index { |a, i| @data.write(:qpos, @q[i], a / DEG) }
      @data.place
    end

    # The hand's rotation matrix, by columns.
    def turn = @data.read(:site_xmat, 9 * @site, 9).each_slice(3).to_a.transpose

    # The small rotation (radians, about x, y, z) back to hold's turn.
    def twist
      sum = [0.0, 0.0, 0.0]
      turn.zip(@turn) do |a, b|
        sum[0] += a[1] * b[2] - a[2] * b[1]
        sum[1] += a[2] * b[0] - a[0] * b[2]
        sum[2] += a[0] * b[1] - a[1] * b[0]
      end
      sum.map { |x| x / 2 }
    end

    # The joints' speeds (degrees per second) for the hand's velocity, and
    # those that turn it back to hold's turn.
    def solve(angles, velocity)
      place(angles)
      rows = @data.jac_site(@site).map { |row| row.values_at(*@dof) }
      @jac = rows.each_with_index.map { |row, i| i < 3 ? row : row.map { |x| x * TURN_ARM } }
      square = Array.new(6) do |i|
        Array.new(6) { |j| dot(@jac[i], @jac[j]) + (i == j ? DAMPING * DAMPING : 0.0) }
      end
      go = [*velocity, 0.0, 0.0, 0.0]
      back = [0.0, 0.0, 0.0, *twist.map { |x| x * TURN_BACK * TURN_ARM }]
      eliminate(square, [go, back]).map do |y|
        Array.new(6) { |i| (0..5).sum { |k| @jac[k][i] * y[k] } * DEG }
      end
    end

    def dot(a, b) = a[0] * b[0] + a[1] * b[1] + a[2] * b[2] + a[3] * b[3] + a[4] * b[4] + a[5] * b[5]

    # Solves the symmetric, positive system for each of the right sides.
    def eliminate(m, sides)
      m.each_with_index do |row, i|
        (i + 1..5).each do |k|
          f = m[k][i] / row[i]
          next if f.zero?

          (i..5).each { |j| m[k][j] -= f * row[j] }
          sides.each { |b| b[k] -= f * b[i] }
        end
      end
      sides.map do |b|
        x = Array.new(6, 0.0)
        5.downto(0) { |i| x[i] = (b[i] - (i + 1..5).sum { |j| m[i][j] * x[j] }) / m[i][i] }
        x
      end
    end

    # The share of the speed left near a stretched arm: less on the way into
    # it, all of it on the way back.
    def reach(angles, go, rate, velocity)
      now, got = missing(go, velocity)
      return 1.0 if now < REACH_SLOW
      return 0.0 if now > REACH_NONE

      ahead, = missing(solve(moved(angles, go, 0.5 / rate), got)[0], got)
      return 1.0 if ahead <= now

      ((REACH_END - now) / (REACH_END - REACH_SLOW)).clamp(0.0, 1.0) * MAX_SPEED / length(velocity)
    end

    # The part of the velocity that the joints' speeds do not give, and the
    # velocity they give.
    def missing(rates, velocity)
      got = @jac.map { |row| dot(row, rates) / DEG }
      off = got.first(3).zip(velocity).map { |a, b| a - b }
      [length([*off, *got.last(3)]) / length(velocity), got.first(3)]
    end

    # The last look, as the body will look: nothing refused is ever sent.
    def refused(angles, height)
      low = @kin.lowest(angles)
      return "the desk is under the arm" if low < Body::CLEARANCE + 0.0003 && low < height

      i = angles.each_with_index.find_index { |a, n| !a.between?(Body::JOINTS[n][1], Body::JOINTS[n][2]) }
      i && "#{Body::JOINTS[i][0]} is at the end of its range"
    end
  end
end
