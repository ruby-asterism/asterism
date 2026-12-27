# Forward kinematics of the myCobot 280 in plain Ruby: where the flange and
# the point between the fingertips are for six joint angles (degrees), and
# how low the arm reaches. Metres; the base stands on z = 0, x is forward.
#
#   Arm::Kinematics.new.tool([0, 0, 0, 0, 0, 0])    # => [x, y, z]
#   Arm::Kinematics.new.lowest([0, 90, 0, 0, 0, 0]) # => height of the lowest point
#
# The joint placements are those of model/arm.xml (the maker's numbers); each
# joint turns about its own z axis. test/test_kinematics.rb compares them
# with MuJoCo's.
module Arm
  class Kinematics
    H = Math.sqrt(0.5)
    # [position, quaternion w x y z] of each joint in the link before it
    PLACES = [
      [[0.0, 0.0, 0.15756], [1.0, 0.0, 0.0, 0.0]],
      [[0.0, 0.0, -0.001], [0.5, 0.5, 0.5, -0.5]],
      [[-0.1104, 0.0, 0.0], [1.0, 0.0, 0.0, 0.0]],
      [[-0.096, 0.0, 0.06462], [H, 0.0, 0.0, -H]],
      [[0.0, -0.07318, 0.0], [0.5, 0.5, -0.5, 0.5]],
      [[0.0, 0.0456, 0.0], [H, -H, 0.0, 0.0]]
    ].freeze
    # From the flange to the point between the fingertips.
    TOOL_LENGTH = 0.1
    # The fingertips reach this much farther than that point.
    TIP = 0.01

    # The rotation matrix (rows) of a unit quaternion.
    def self.matrix(q)
      w, x, y, z = q
      [[1 - 2 * (y * y + z * z), 2 * (x * y - w * z), 2 * (x * z + w * y)],
       [2 * (x * y + w * z), 1 - 2 * (x * x + z * z), 2 * (y * z - w * x)],
       [2 * (x * z - w * y), 2 * (y * z + w * x), 1 - 2 * (x * x + y * y)]]
    end

    FRAMES = PLACES.map { |pos, quat| [pos, matrix(quat)] }.freeze

    attr_reader :tool_length

    def initialize(tool_length: TOOL_LENGTH)
      @tool_length = tool_length
      # Points that stand for the arm's outside when its height is checked:
      # [link (0 to 5), point in the link, radius around it].
      tip = tool_length + TIP
      @outside = [
        [1, [-0.1104, 0.0, 0.0575], 0.034], # the elbow
        [2, [0.0, 0.0, 0.0], 0.030],
        [2, [-0.096, 0.0, 0.01], 0.030],    # the wrist
        [3, [0.0, -0.01, -0.007], 0.030],
        [4, [0.0, 0.0, -0.015], 0.030],
        [4, [0.0, 0.025, 0.0], 0.022]
      ]
      # The gripper: the corners of the palm, and of the open fingers.
      [-1, 1].each do |sx|
        [-1, 1].each do |sy|
          @outside << [5, [sx * 0.035, sy * 0.018, 0.042], 0.0]
          @outside << [5, [sx * 0.0325, sy * 0.009, tip], 0.0]
        end
      end
    end

    # The six links' frames: [[position, rotation matrix], ...].
    def frames(angles)
      p = [0.0, 0.0, 0.0]
      r = [[1.0, 0.0, 0.0], [0.0, 1.0, 0.0], [0.0, 0.0, 1.0]]
      angles.each_with_index.map do |deg, i|
        pos, rot = FRAMES[i]
        p = at([p, r], pos)
        a = deg * Math::PI / 180.0
        c = Math.cos(a)
        s = Math.sin(a)
        r = times(r, times(rot, [[c, -s, 0.0], [s, c, 0.0], [0.0, 0.0, 1.0]]))
        [p, r]
      end
    end

    def flange(angles) = frames(angles).last[0]

    # The point between the fingertips.
    def tool(angles) = at(frames(angles).last, [0.0, 0.0, @tool_length])

    # The height of the lowest point of the moving arm (upper arm to fingers).
    def lowest(angles)
      f = frames(angles)
      @outside.map { |link, point, radius| at(f[link], point)[2] - radius }.min
    end

    private

    def at(frame, v)
      p, r = frame
      [0, 1, 2].map { |i| p[i] + r[i][0] * v[0] + r[i][1] * v[1] + r[i][2] * v[2] }
    end

    def times(a, b)
      a.map { |row| [0, 1, 2].map { |j| row[0] * b[0][j] + row[1] * b[1][j] + row[2] * b[2][j] } }
    end
  end
end
