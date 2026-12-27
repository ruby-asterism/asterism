# A stand-in for the real arm, to try real.rb and bridge.rb without one: it
# answers the serial commands real.rb uses and moves its angles over time.
#
#   ruby examples/arm/fake_arm.rb --listen 127.0.0.1:9000    # as bridge.rb with an arm behind it
#   ruby examples/arm/fake_arm.rb --pty                      # a serial port for bridge.rb --serial;
#                                                            # prints its name
#   --noise   cuts the answers into pieces and puts stray bytes between them
#
# Its behaviour is what pymycobot's source says, but for one thing seen on a
# real arm: a frame that comes less than BUSY after the one before is lost.
require_relative "lib/mycobot"
require "optparse"
require "pty"
require "io/console"
require "io/wait"

class FakeArm
  GRIP_FULL = 200.0 # gripper units per second at speed 100

  BUSY = 0.02       # s

  attr_reader :angles, :lost

  def initialize(log: ->(_) {})
    @log = log
    @angles = [0.0] * 6
    @target = @angles
    @step = [0.0] * 6   # degrees per second
    @grip = 0.0
    @grip_to = 0.0
    @grip_speed = 0.0
    @released = false
    @at = nil
    @heard = nil
    @lost = 0
  end

  def moving? = @angles != @target

  # Moves on to the time now (seconds).
  def run(now)
    dt = @at ? now - @at : 0.0
    @at = now
    @angles = @angles.each_with_index.map { |a, i| toward(a, @target[i], @step[i] * dt) }
    @grip = toward(@grip, @grip_to, @grip_speed * dt)
  end

  # The answer to one frame, as bytes, or nil. run tells the time first.
  def answer(command, data)
    if @heard && @at && @at - @heard < BUSY
      @lost += 1
      @log.call(format("LOST: command 0x%02X came too soon", command))
      return nil
    end
    @heard = @at
    case command
    when MyCobot::GET_ANGLES then reply(command, MyCobot.int16s(@angles.map { |a| (a * 100).round }))
    when MyCobot::GET_GRIPPER then reply(command, [@grip.round])
    when MyCobot::GET_ERROR then reply(command, [0])
    when MyCobot::IS_POWER_ON then reply(command, [1])
    when MyCobot::SEND_ANGLES
      move(data) unless @released
      reply(command, [1])
    when MyCobot::SET_GRIPPER
      @grip_to = data[0].to_f
      @grip_speed = GRIP_FULL * data[1] / 100.0
      @log.call("gripper to #{data[0]} at #{data[1]}")
      reply(command, [1])
    when MyCobot::STOP
      @log.call("STOP #{moving? ? 'while moving' : 'at rest'}, angles #{@angles.map { |a| a.round(1) }.inspect}")
      @target = @angles
      reply(command, [1])
    when MyCobot::RELEASE_ALL_SERVOS
      @log.call("servos released")
      @released = true
      @target = @angles
      reply(command, [1])
    when MyCobot::FOCUS_SERVO
      @log.call("servos hold")
      @released = false
      reply(command, [1])
    when MyCobot::POWER_ON, MyCobot::CLEAR_ERROR then reply(command, [1])
    else
      @log.call(format("command 0x%02X is not known here", command))
      nil
    end
  end

  private

  def reply(command, data) = MyCobot.frame(command, data)

  def toward(from, to, step) = (to - from).abs <= step ? to : from + (to > from ? step : -step)

  # All joints arrive together; the fastest one at the speed.
  def move(data)
    @target = MyCobot.angles(data[0, 12])
    seconds = @angles.zip(@target).map { |a, b| (a - b).abs }.max / (Arm::FULL_SPEED * data[12] / 100.0)
    @step = @angles.zip(@target).map { |a, b| seconds.zero? ? 0.0 : (a - b).abs / seconds }
    @log.call("move to #{@target.inspect} at #{data[12]}")
  end
end

return unless $PROGRAM_NAME == __FILE__

opt = { listen: nil, pty: false, noise: false }
OptionParser.new do |o|
  o.on("--listen HOST:PORT") { |v| opt[:listen] = v }
  o.on("--pty", "a pseudo terminal instead of TCP") { opt[:pty] = true }
  o.on("--noise") { opt[:noise] = true }
end.parse!
abort "fake_arm.rb: --listen HOST:PORT or --pty" unless opt[:listen] || opt[:pty]

arm = FakeArm.new(log: Arm.method(:log))
rng = Random.new(1)
send_out = lambda do |io, bytes|
  unless opt[:noise]
    io.write(bytes)
    next
  end
  bytes = [0xFE, 0x05, 0xFE, 0xFE, 0x20][0, rng.rand(0..5)].pack("C*") + bytes if rng.rand < 0.2
  cut = rng.rand(0..bytes.bytesize)
  io.write(bytes.byteslice(0, cut))
  sleep 0.002
  io.write(bytes.byteslice(cut..))
end
talk = lambda do |io|
  parser = MyCobot::Parser.new
  loop do
    arm.run(Arm.monotonic)
    next unless io.wait_readable(0.01)

    parser.feed(io.readpartial(4096)).each do |command, data|
      arm.run(Arm.monotonic)
      out = arm.answer(command, data)
      send_out.(io, out) if out
    end
  end
rescue EOFError, SystemCallError => e
  Arm.log("the other side is gone (#{e.class})")
end

begin
  if opt[:pty]
    master, slave = PTY.open
    slave.raw!
    Arm.log("serial port #{slave.path}")
    talk.(master)
  else
    host, _, port = opt[:listen].rpartition(":")
    server = TCPServer.new(host, port.to_i)
    Arm.log("listening on #{opt[:listen]}")
    loop do
      io = server.accept
      io.sync = true
      Arm.log("a client")
      talk.(io)
      io.close
    end
  end
rescue Interrupt
  nil
end
