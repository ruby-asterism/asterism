# The arm in MuJoCo, on the desk of a scene (lib/scene.rb).
require_relative "scene"

module Arm
  # The simulated arm as a drive (see lib/arm_body.rb): how its servos take a
  # target, and MuJoCo with forces. twin.rb runs it in real time, the
  # rehearsal (lib/rehearsal.rb) as fast as it goes.
  class TwinDrive
    STEPS = 5           # physics steps per control period (2 ms x 5 = 100 Hz)
    FOLLOW_LAG = 0.03   # s: a followed target is approached by a share of the way, which rounds its steps off
    SERVO_LAG = 0.06    # s: (kv + damping) / kp of model/arm.xml's joints. While following, the servos are told
                        # this much ahead, or the arm would come behind and run on after the last target
    GRIP_FULL = 200.0   # gripper units per second at speed 100 (provisional)
    CLOSED = Scene::CLOSED
    OPEN = Scene::OPEN
    STILL = ([0.0] * 6).freeze
    DEG = 180.0 / Math::PI

    attr_reader :reading, :angles, :gripper
    alias gripper_reading reading # both are read at once

    def initialize(scene)
      @steps = 0
      @reading = 0
      enter(scene)
    end

    # Another scene, the arm upright in it; the old one is the caller's to close.
    def enter(scene)
      @scene = scene
      @model = scene.model
      @data = scene.data
      @q = [*Body::JOINTS.map(&:first), "gripper"].map { |n| @model.read(:jnt_qposadr, @model.id(:joint, n))[0] }
      # The actuators are these seven, in this order (model/arm.xml).
      raise "the model's actuators have changed" unless @model.id(:actuator, "joint1").zero? && @model.id(:actuator, "gripper") == 6
      @tool = @model.id(:site, "tool")
      reset
    end

    def kind = "twin"
    def features = %w[move grip stop follow]
    def problem = nil
    def error = nil
    def power = true

    # Simulated seconds since the start, through resets (paces the main loop).
    def clock = @steps * @model.timestep

    # The things on their places, the arm at rest at angles. grip: what the
    # gripper was told, when it holds something and is wider than that.
    def reset(angles = [0.0] * 6, gripper = 0.0, grip: gripper)
      @data.reset
      @scene.put_arm(angles, gripper)
      @data.forward
      @way = nil
      @chase = nil
      @at = angles.map(&:to_f) # where the servos are told to be, degrees
      @grip_at = grip.to_f
      @grip_to = grip.to_f
      @grip_step = 0.0
      read
    end

    # All joints start and arrive together, slow at both ends; the fastest one
    # peaks at the speed.
    def move(angles, speed)
      far = angles.zip(@at).map { |a, b| (a - b).abs }.max
      seconds = 1.5 * far / (Arm::FULL_SPEED * speed / 100.0)
      @chase = nil
      @way = { from: @at, to: angles, seconds: [seconds, 0.1].max, t: 0.0 }
    end

    def follow(angles, speed)
      @way = nil
      @chase = { to: angles, step: Arm::FULL_SPEED * speed / 100.0 * STEPS * @model.timestep }
    end

    def grip(value, speed)
      @grip_to = value
      @grip_step = GRIP_FULL * speed / 100.0 * STEPS * @model.timestep
    end

    def halt(gripper)
      @way = nil
      @chase = nil
      @grip_to = @grip_at = @gripper if gripper
    end

    # One control period.
    def control
      dt = STEPS * @model.timestep
      if @way
        @way[:t] += dt
        s = [@way[:t] / @way[:seconds], 1.0].min
        s = s * s * (3.0 - 2.0 * s)
        @at = @way[:from].zip(@way[:to]).map { |a, b| a + (b - a) * s }
        @way = nil if s >= 1.0
      end
      lead = @chase ? chase(dt) : STILL
      @grip_at += (@grip_to - @grip_at).clamp(-@grip_step, @grip_step)
      @data.write(:ctrl, 0, [*@at.zip(lead).map { |a, l| (a + l) / DEG }, CLOSED + (OPEN - CLOSED) * @grip_at / 100.0])
      @data.step(STEPS)
      @steps += STEPS
      read
    end

    # The things as a list for Scene, where they are now.
    def objects
      @scene.things.each_with_index.map do |thing, i|
        pos, quat = @scene.place(i)
        thing.merge("pos" => pos.map { |x| x.round(4) }, "quat" => quat.map { |x| x.round(4) })
      end
    end

    # The simulator's own position of the point between the fingertips.
    def tool = @data.read(:site_xpos, 3 * @tool, 3)

    private

    # Towards the followed target; the joints keep their proportions when the
    # fastest one is held to its limit. Returns how far ahead the servos are told.
    def chase(dt)
      way = @chase[:to].zip(@at).map { |a, b| (a - b) * (1.0 - Math.exp(-dt / FOLLOW_LAG)) }
      far = way.map(&:abs).max
      way.map! { |d| d * @chase[:step] / far } if far > @chase[:step]
      @at = @at.zip(way).map { |a, d| a + d }
      way.map { |d| d / dt * SERVO_LAG }
    end

    def read
      *joints, turn = @data.read(:qpos, 0, @q.max + 1).values_at(*@q)
      @angles = joints.map { |a| a * DEG }
      @gripper = ((turn - CLOSED) / (OPEN - CLOSED) * 100.0).clamp(0.0, 100.0)
      @reading += 1
    end
  end
end
