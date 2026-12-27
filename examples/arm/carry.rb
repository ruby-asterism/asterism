# Carries a block 90 degrees to the left with the real arm, and stops at the
# first thing that is not as it should be. THE ARM MOVES; README.md "Before the
# real arm" first.
#
#   ruby carry.rb over  [speed]   opens the gripper and stops over the place
#   (stand the block between the fingers, take your hands away)
#   ruby carry.rb carry [speed]   takes it, carries it, puts it down, goes up straight
#
# For a block 25 mm thick (that is between the fingers) and 50 mm tall, 200 mm
# in front of the arm. ARM_NODE=twin moves the simulated arm.
$LOAD_PATH.unshift(File.expand_path("../../lib", __dir__),
                   File.join(ENV["ASTERISM_ZENOH_DIR"] || File.expand_path("../../../asterism-zenoh", __dir__), "lib"))
require "asterism"
require_relative "lib/posture"
$stdout.sync = true
NODE = ENV.fetch("ARM_NODE", "desk")
PHASE = ARGV[0]
SPEED = (ARGV[1] || 15).to_f
abort "carry.rb over|carry [speed 5 to 20]" unless %w[over carry].include?(PHASE) && SPEED.between?(5, 20)
K = Arm::Kinematics.new
NEAR = [17.97, -34.19, -105.51, 49.7, 0.0, 17.97].freeze # the hand down, the fingers open to the sides
OVER, GRASP, HIGH = [0.090, 0.040, 0.120].map { |z| Arm::Posture.new(K).at([0.2, 0.0, z], NEAR) }
# How far from the angles sent one real arm came to rest, before and after the
# turn. Another arm needs its own: compare "off" in the lines printed.
OFF1, OFF2 = if NODE == "twin" then [[0.0] * 6] * 2
             else [[0.9, -0.6, -0.5, -1.9, -0.8, -0.8], [-0.8, -0.6, -0.5, -1.9, -0.8, -0.8]] end
less = ->(q, o) { q.zip(o).map { |x, y| (x - y).round(2) } }
UP = [0.0] * 6
HELD = 11.5 # told to close to 10, the fingers rest over this with the block between them (seen: 13 to 18)
turned = ->(a) { [a[0] + 90, *a[1..]] }
def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
net = Asterism.connect(ENV.fetch("ARM_ROUTER", "tcp/127.0.0.1:7447"), node: "arm_carry", app: "carry")
$arm = net["#{NODE}/arm/body"]
def run(what, goal)
  from = $arm.state["angles"]; t = now; low = 999
  goal.is_a?(Array) ? $arm.move(goal, speed: SPEED) : $arm.grip(goal, speed: 30)
  loop do
    s = $arm.state; a = s["angles"]
    why = if a.nil? then "no angles"
          elsif s["error"] then s["error"]
          elsif s["power"] == false then "power off"
          elsif now - t > 20 then "time"
          else
            to = goal.is_a?(Array) ? goal : from
            low = [low, K.lowest(a) * 1000].min
            i = (0..5).find { |n| lo, hi = [from[n], to[n]].minmax; a[n] < lo - 3 || a[n] > hi + 3 }
            i ? "joint#{i + 1} at #{a[i]}" : (low < 15 ? "too low: #{low.round} mm" : nil)
          end
    if why then $arm.stop; raise "STOPPED #{what}: #{why}" end
    if s["job"]["done"]
      raise "#{what}: #{s['job']['status']} #{s['job']['why']}" unless s["job"]["status"] == "done"
      break
    end
    sleep 0.03
  end
  s = $arm.state; a = s["angles"]
  off = goal.is_a?(Array) ? a.zip(goal).map { |x, y| (x - y).round(1) } : nil
  puts format("%-8s %5.2f s  %p  off %p  lowest %d mm  gripper %s", what, now - t, a, off, low.round, s["gripper"])
end
begin
  s = $arm.state; p s
  raise "not ready: nothing sent" unless s["angles"] && s["power"] != false && !s["error"]
  first = less.(OVER, OFF1)
  raise "not over the block: nothing sent" if PHASE == "carry" && [OVER, HIGH].none? { |q| s["angles"].zip(q).all? { |x, y| (x - y).abs < 3 } }
  low = (0..40).map { |i| K.lowest(s["angles"].zip(first).map { |x, y| x + (y - x) * i / 40.0 }) * 1000 }.min
  raise "the way there is low (#{low.round} mm): nothing sent" if low < 55
  unless PHASE == "carry"
    run("open", 100.0); run("over", less.(OVER, OFF1))
  end
  unless PHASE == "over"
    run("over", less.(OVER, OFF1)) if PHASE == "carry"
    run("down", less.(GRASP, OFF1)); run("hold", 10.0)
    sleep 1 # the fingers may still be closing
    if $arm.state["gripper"] < HELD
      run("open", 100.0); run("up", less.(HIGH, OFF1)); raise "nothing between the fingers: opened and went up"
    end
    run("up", less.(HIGH, OFF1))
    if $arm.state["gripper"] < HELD
      raise "the block is gone from the hand: stopped there"
    end
    run("across", less.(turned.(HIGH), OFF2)); run("down 2", less.(turned.(GRASP), OFF2))
    run("let go", 100.0)
    raise "the fingers did not open: stopped there" if $arm.state["gripper"] < 90
    run("away", less.(turned.(HIGH), OFF2)); run("home", UP)
  end
  puts "ALL DONE"
rescue Exception => e
  $arm.stop rescue nil; puts "#{e.class}: #{e.message}"
end
net.close
