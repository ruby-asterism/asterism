# Forward kinematics of the myCobot 280 in plain Ruby: where the flange and
# the point between the fingertips are for six joint angles (degrees), and
# how low the arm reaches. Metres; the base stands on z = 0, x is forward.
#
#   Arm::Kinematics.new.tool([0, 0, 0, 0, 0, 0])    # => [x, y, z]
#   Arm::Kinematics.new.lowest([0, 90, 0, 0, 0, 0]) # => height of the lowest point
#
# The joint placements are those of model/arm.xml (the maker's numbers); each
# joint turns about its own z axis. The gripper is the maker's adaptive one,
# mounted in one of two directions. test/test_kinematics.rb compares them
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
    # How the gripper sits on the flange, [position, rotation about the axis]:
    # "parallel" with the fingers along the flange's axis, "vertical" with
    # them across it (the maker's two URDFs). In the gripper's own frame the
    # fingers point along y and open along x, the motor's housing is at +z.
    MOUNTS = {
      "parallel" => [[0.0, 0.0, 0.034], [:x, 1.579]].freeze, # the URDF's number, 0.47 degrees over a right angle
      "vertical" => [[0.0, 0.0, 0.0139], [:z, Math::PI]].freeze
    }.freeze
    # From the flange, in the fingers' direction, to the point between the
    # fingertips: 10 mm behind the tips when the gripper is half open.
    TOOL_LENGTHS = { "parallel" => 0.105, "vertical" => 0.071 }.freeze
    TOOL_LENGTH = TOOL_LENGTHS["parallel"]
    # That point in the gripper's frame: not on the middle plane of the body.
    TOOL = [-0.0006, 0.071, -0.0082].freeze
    # The linkage pushes the fingers forward as it closes: this much farther
    # than the point do the tips reach, open and closed.
    TIP_OPEN = -0.0005
    TIP_CLOSED = 0.0176

    # The rotation matrix (rows) of a unit quaternion.
    def self.matrix(q)
      w, x, y, z = q
      [[1 - 2 * (y * y + z * z), 2 * (x * y - w * z), 2 * (x * z + w * y)],
       [2 * (x * y + w * z), 1 - 2 * (x * x + z * z), 2 * (y * z - w * x)],
       [2 * (x * z - w * y), 2 * (y * z + w * x), 1 - 2 * (x * x + y * y)]]
    end

    # The unit quaternion of a rotation matrix (rows).
    def self.quaternion(m)
      # Four ways to it; the one with the largest divisor.
      trace = [m[0][0] + m[1][1] + m[2][2], m[0][0] - m[1][1] - m[2][2], m[1][1] - m[0][0] - m[2][2], m[2][2] - m[0][0] - m[1][1]]
      i = trace.each_with_index.max[1]
      s = 2 * Math.sqrt(1.0 + trace[i])
      a, b, c = [m[2][1] - m[1][2], m[0][2] - m[2][0], m[1][0] - m[0][1]].map { |x| x / s }
      d, e, f = [m[0][1] + m[1][0], m[0][2] + m[2][0], m[1][2] + m[2][1]].map { |x| x / s }
      [[s / 4, a, b, c], [a, s / 4, d, e], [b, d, s / 4, f], [c, e, f, s / 4]][i]
    end

    FRAMES = PLACES.map { |pos, quat| [pos, matrix(quat)] }.freeze

    # [position, quaternion] of the gripper on the flange.
    def self.mount(name)
      pos, (axis, angle) = MOUNTS.fetch(name) { raise ArgumentError, "mount #{name}: #{MOUNTS.keys.join(' or ')}" }
      c = Math.cos(angle / 2)
      s = Math.sin(angle / 2)
      [pos, axis == :x ? [c, s, 0.0, 0.0] : [c, 0.0, 0.0, s]]
    end

    attr_reader :tool_length

    def initialize(tool_length: nil, mount: "parallel")
      pos, quat = Kinematics.mount(mount)
      place = [pos, Kinematics.matrix(quat)]
      @grip = place[1]
      @tool_length = tool_length || TOOL_LENGTHS[mount]
      reach = TOOL[1] + @tool_length - TOOL_LENGTHS[mount]
      @tool = at(place, [TOOL[0], reach, TOOL[2]])
      # Points that stand for the arm's outside when its height is checked:
      # [link (0 to 5), point in the link, radius around it].
      @outside = [
        [1, [-0.1104, 0.0, 0.0575], 0.034], # the elbow
        [2, [0.0, 0.0, 0.0], 0.030],
        [2, [-0.096, 0.0, 0.01], 0.030],    # the wrist
        [3, [0.0, -0.01, -0.007], 0.030],
        [4, [0.0, 0.0, -0.015], 0.030],
        [4, [0.0, 0.025, 0.0], 0.022]
      ]
      # The gripper: the corners of its body, of the fingers wide open and of
      # the closed ones, since it may do either at any time.
      corners = [[0.029, [-0.0323, 0.0299], [-0.0132, 0.0378]],
                 [0.049, [0.013, reach + TIP_OPEN], [-0.0185, 0.0021]],
                 [0.029, [0.013, reach + TIP_CLOSED], [-0.0185, 0.0021]]]
      corners.each do |x, ys, zs|
        [-x, x].product(ys, zs) { |p| @outside << [5, at(place, p), 0.0] }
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
    def tool(angles) = at(frames(angles).last, @tool)

    # That point and how the hand is turned, a rotation matrix (rows) of the
    # gripper's own frame.
    def hand(angles)
      flange = frames(angles).last
      [at(flange, @tool), times(flange[1], @grip)]
    end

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
