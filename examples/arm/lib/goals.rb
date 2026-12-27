# What motion.rb's plan and go take: where the hand is to go, one after the
# other, as a list of Hashes (or one):
#
#   { "pos" => [x, y, z] }         the point between the fingertips there (metres), any way that is free
#     "fingers" => [0, 0, -1]      where the fingers point; when not given: any way
#     "open" => [0, 1, 0]          and along what they open; when not given: any way
#     "straight" => true           on a straight line; when "fingers" is not given the hand stays turned as it is
#   { "angles" => [six degrees] }  this posture
#   { "grip" => 0 to 100 }         the gripper
#   { "wait" => seconds }
#
# With each of them "touch" => [["fingers", "cup"], ...]: the pairs that may
# touch on the way there (names as lib/rehearsal.rb has them).
require_relative "scene"

module Arm
  module Goals
    MOST = 200
    KINDS = %w[pos angles grip wait].freeze
    MORE = { "pos" => %w[fingers open straight touch], "angles" => %w[touch], "grip" => %w[touch], "wait" => %w[touch] }.freeze
    LONGEST_WAIT = 30.0

    module_function

    # The list, checked and filled in. names: what there is to touch.
    def check(goals, names)
      goals = [goals] if goals.is_a?(Hash)
      ok = goals.is_a?(Array) && goals.size.between?(1, MOST) && goals.all?(Hash)
      raise BadRequest, "the goals are a list of 1 to #{MOST} Hashes" unless ok

      goals.each_with_index.map do |g, i|
        goal(g.transform_keys(&:to_s), names)
      rescue Error => e
        raise e.class, "goal #{i}: #{e.message}"
      end
    end

    def goal(g, names)
      kind = KINDS & g.keys
      raise BadRequest, "one of #{KINDS.join(', ')}, not #{kind.empty? ? 'none' : kind.join(' and ')}" unless kind.size == 1

      kind = kind[0]
      other = g.keys - [kind] - MORE[kind]
      raise BadRequest, "#{kind} takes no #{other.join(', ')}" unless other.empty?

      { kind => send(kind, g), "touch" => touch(g["touch"] || [], names) }.merge(kind == "pos" ? turned(g) : {})
    end

    def pos(g) = Scene.numbers(g["pos"], 3, "pos")

    def angles(g)
      Scene.numbers(g["angles"], 6, "angles").each_with_index do |x, i|
        name, lo, hi = Body::JOINTS[i]
        raise OutOfRange, "#{name} #{x} degrees: #{lo} to #{hi}" unless x.between?(lo, hi)
      end
    end

    def grip(g)
      value = Scene.numbers([g["grip"]], 1, "grip")[0]
      value.between?(0, 100) ? value : raise(OutOfRange, "gripper #{value}: 0 (closed) to 100 (open)")
    end

    def wait(g)
      s = Scene.numbers([g["wait"]], 1, "wait")[0]
      s.between?(0, LONGEST_WAIT) ? s : raise(OutOfRange, "wait #{s}: 0 to #{LONGEST_WAIT.to_i} s")
    end

    def touch(pairs, names)
      ok = pairs.is_a?(Array) && pairs.all? { |p| p.is_a?(Array) && p.size == 2 && (p - names).empty? }
      ok ? pairs.map(&:sort) : raise(BadRequest, "touch is a list of pairs of #{names.join(', ')}")
    end

    # Unit vectors, the one at right angles to the other.
    def turned(g)
      raise BadRequest, "straight takes true or false" unless [nil, true, false].include?(g["straight"])
      raise BadRequest, "open goes with fingers" if g["open"] && !g["fingers"]

      fingers = g["fingers"] && unit(Scene.numbers(g["fingers"], 3, "fingers"), "fingers")
      open = g["open"] && Scene.numbers(g["open"], 3, "open")
      if open
        along = open.zip(fingers).sum { |a, b| a * b }
        open = unit(open.zip(fingers).map { |a, b| a - along * b }, "open (at right angles to fingers)")
      end
      { "straight" => g["straight"] == true, "fingers" => fingers, "open" => open }
    end

    def unit(v, what)
      long = Math.sqrt(v.sum { |x| x * x })
      long > 1e-3 ? v.map { |x| x / long } : raise(BadRequest, "#{what} is no direction")
    end
  end
end
