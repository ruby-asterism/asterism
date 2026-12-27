# The arm on its desk with any things on it, as a MuJoCo model, and how far
# its shapes are apart. The things are given as a list, the arm's world topic
# has the same form:
#
#   [{ "name" => "cup", "shape" => "cylinder", "size" => [0.06, 0.06, 0.09], "pos" => [0.2, 0.1, 0.045] }]
#
#   name    up to 32 of A-Z a-z 0-9 _ -, not one of PARTS
#   shape   "box" (when not given), "cylinder" (stands along its z), "sphere"
#   size    the whole widths along x, y, z in metres
#   pos     its middle, in metres; quat (w, x, y, z), when not given: upright
#   moves   false: fixed where it is (when not given: true)
#   mass    kg; when not given: that of water
#
# The model is that of model/scene.xml without its box and its meshes (they
# are only to look at).
require "tmpdir"
require_relative "arm_body"
require_relative "../../mujoco/lib/mujoco"

module Arm
  class Scene
    # The names for parts of the arm and what it stands on. "fingers": the
    # two pads and the links that carry them.
    PARTS = %w[desk base link1 link2 link3 link4 link5 gripper fingers].freeze
    BODIES = { "world" => "desk", "base" => "base", "link1" => "link1", "link2" => "link2", "link3" => "link3",
               "link4" => "link4", "link5" => "link5", "gripper" => "gripper", "left3" => "fingers", "left1" => "fingers",
               "left2" => "fingers", "right3" => "fingers", "right1" => "fingers", "right2" => "fingers" }.freeze
    # Pairs of the arm that are never looked at: neighbours, whose shapes
    # overlap at the joint between them.
    TOGETHER = [%w[desk base], %w[desk link1], %w[base link1], %w[link1 link2], %w[link2 link3], %w[link3 link4],
                %w[link4 link5], %w[link5 gripper], %w[gripper fingers], %w[fingers fingers]].freeze
    CLOSED = -0.7       # rad, the gripper's joint at 0 and at 100 (the URDF's range)
    OPEN = 0.15
    # The gripper's six hinges and which way each turns with the motor's.
    LINKAGE = { "gripper" => 1, "left2" => 1, "left1" => -1, "right3" => -1, "right2" => -1, "right1" => 1 }.freeze
    SHAPES = %w[box cylinder sphere].freeze
    MOST = 40           # things
    DEG = 180.0 / Math::PI

    # Two geoms that may come together; name: the parts or things they are.
    Pair = Struct.new(:one, :other, :name)

    attr_reader :model, :data, :things, :pairs, :mount

    # The list, checked and with everything filled in.
    def self.check(things)
      raise BadRequest, "the things are not a list of at most #{MOST}" unless things.is_a?(Array) && things.size <= MOST

      done = things.map { |t| check_thing(t) }
      names = done.map { |t| t["name"] }
      twice = names.find { |n| names.count(n) > 1 || PARTS.include?(n) }
      raise BadRequest, "two things or a part of the arm are named #{twice}" if twice

      done
    end

    def self.check_thing(thing)
      raise BadRequest, "a thing is not a Hash: #{thing.inspect[0, 40]}" unless thing.is_a?(Hash)

      name = thing["name"]
      raise BadRequest, "no name for a thing: #{name.inspect[0, 40]}" unless name.is_a?(String) && name.match?(/\A[\w-]{1,32}\z/)

      shape = thing["shape"] || "box"
      raise BadRequest, "#{name}: the shape is one of #{SHAPES.join(', ')}" unless SHAPES.include?(shape)

      size = numbers(thing["size"], 3, "#{name}: size")
      raise BadRequest, "#{name}: a size between 1 mm and 2 m" unless size.all? { |x| x.between?(0.001, 2.0) }

      round = { "box" => 1, "cylinder" => 2, "sphere" => 3 }[shape]
      raise BadRequest, "#{name}: a #{shape} is as wide in x as in y" unless size.first(round).uniq.size == 1

      quat = numbers(thing["quat"] || [1.0, 0.0, 0.0, 0.0], 4, "#{name}: quat")
      long = Math.sqrt(quat.sum { |x| x * x })
      raise BadRequest, "#{name}: quat is no turn" if long < 0.5

      mass = thing["mass"] && numbers([thing["mass"]], 1, "#{name}: mass")[0]
      raise BadRequest, "#{name}: a mass over 0" if mass && mass <= 0.0

      { "name" => name, "shape" => shape, "size" => size, "pos" => numbers(thing["pos"], 3, "#{name}: pos"),
        "quat" => quat.map { |x| x / long }, "moves" => thing["moves"] != false, "mass" => mass }
    end

    def self.numbers(list, count, what)
      ok = list.is_a?(Array) && list.size == count && list.all? { |x| (x.is_a?(Integer) || x.is_a?(Float)) && x.to_f.finite? }
      ok ? list.map(&:to_f) : raise(BadRequest, "#{what} takes #{count} numbers")
    end

    def initialize(things = [], mount: "parallel")
      @things = Scene.check(things)
      @mount = mount
      @model = load
      body = @model.id(:body, "gripper")
      pos, quat = Kinematics.mount(mount)
      @model.write(:body_pos, 3 * body, pos)
      @model.write(:body_quat, 4 * body, quat)
      @data = MuJoCo::Data.new(@model)
      @q = Body::JOINTS.map { |name, _, _| qpos(name) }
      @linkage = LINKAGE.map { |name, way| [qpos(name), way] }
      @places = @things.map { |t| t["moves"] ? qpos(t["name"]) : nil }
      @hand = body
      list_pairs
      pads = %w[pad_l pad_r].map { |n| @model.id(:geom, n) }
      @on_pads = @things.map { |t| @pairs.select { |p| p.name.last == t["name"] && pads.intersect?([p.one, p.other]) } }
    end

    def put_arm(angles, gripper)
      angles.each_with_index { |a, i| @data.write(:qpos, @q[i], a / DEG) }
      turn = CLOSED + (OPEN - CLOSED) * gripper / 100.0
      @linkage.each { |i, way| @data.write(:qpos, i, way * turn) }
    end

    def put_thing(index, pos, quat)
      at = @places[index] or return
      @data.write(:qpos, at, [*pos, *quat])
    end

    # Where a thing is: [pos, quat].
    def place(index)
      at = @places[index]
      return @things[index].values_at("pos", "quat") unless at

      v = @data.read(:qpos, at, 7)
      [v[0, 3], v[3, 4]]
    end

    # The gripper's frame, after place (or a step): [pos, quat].
    def hand = [@data.read(:xpos, 3 * @hand, 3), @data.read(:xquat, 4 * @hand, 4)]

    # Metres between the two of a pair, most when more.
    def gap(pair, most) = @data.distance(pair.one, pair.other, most)

    # Whether a thing is this near (metres) to both fingers.
    def between_pads?(index, within) = @on_pads[index].all? { |p| gap(p, 0.01) < within }

    def close
      @data.close
      @model.close
    end

    private

    def qpos(joint) = @model.read(:jnt_qposadr, @model.id(:joint, joint))[0]

    # MuJoCo reads files only: the model is written to a directory that goes
    # away with this call.
    def load
      dir = File.expand_path("../model", __dir__)
      arm = File.read(File.join(dir, "arm.xml")).lines.reject { |l| l.match?(/<mesh |class="visual" .*mesh=/) }.join
      scene = File.read(File.join(dir, "scene.xml")).sub(%r{ *<body name="box".*?</body>\n}m) { @things.map { |t| xml(t) }.join }
      Dir.mktmpdir("arm_scene") do |tmp|
        File.write(File.join(tmp, "arm.xml"), arm)
        File.write(File.join(tmp, "scene.xml"), scene)
        return MuJoCo::Model.load_xml(MuJoCo::Lib.open, File.join(tmp, "scene.xml"))
      end
    end

    def xml(thing)
      x, y, z = thing["size"].map { |v| v / 2 }
      size = { "box" => [x, y, z], "cylinder" => [x, z], "sphere" => [x] }[thing["shape"]]
      mass = thing["mass"] ? %(mass="#{thing['mass']}") : %(density="1000")
      <<-XML
    <body name="#{thing['name']}" pos="#{thing['pos'].join(' ')}" quat="#{thing['quat'].join(' ')}">
      #{%(<freejoint name="#{thing['name']}"/>) if thing['moves']}
      <geom type="#{thing['shape']}" size="#{size.join(' ')}" #{mass} friction="1 0.01 0.001" condim="4"/>
    </body>
      XML
    end

    def list_pairs
      names = BODIES.to_h { |body, part| [body == "world" ? 0 : @model.id(:body, body), part] }
      @things.each { |t| names[@model.id(:body, t["name"])] = t["name"] }
      desk = @model.id(:geom, "desk")
      geoms = @model.read(:geom_bodyid, 0, @model.ngeom).each_with_index
                    .filter_map { |body, geom| [geom, names.fetch(body)] unless body.zero? && geom != desk }
      @pairs = geoms.combination(2).filter_map do |(a, one), (b, other)|
        next if one == other || TOGETHER.include?([one, other]) || TOGETHER.include?([other, one])

        # Parts of the arm come first, the desk last.
        name = [one, other].sort_by { |n| PARTS.index(n) || PARTS.size }
        name = name.rotate if name[0] == "desk"
        Pair.new(a, b, name.freeze)
      end
    end
  end
end
