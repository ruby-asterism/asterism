# The myCobot 280's serial commands in plain Ruby: making the frames, reading
# the answers out of a byte stream that may be cut anywhere or carry noise,
# and the real arm as a drive for lib/arm_body.rb.
#
# A frame is FE FE <length> <command> <data...> FA; the length counts the
# command, the data and the FA. Angles are signed 16-bit big endian numbers
# of 0.01 degree. Command numbers and encodings were read from Elephant
# Robotics' pymycobot (MIT; README "Where the commands come from").
require "socket"
require_relative "arm_body"

module MyCobot
  HEADER = 0xFE
  FOOTER = 0xFA
  LONGEST = 64 # no length byte this example meets is larger

  CLEAR_ERROR = 0x08
  GET_ERROR = 0x07
  POWER_ON = 0x10
  IS_POWER_ON = 0x12
  RELEASE_ALL_SERVOS = 0x13
  GET_ANGLES = 0x20
  SEND_ANGLES = 0x22
  STOP = 0x29
  FOCUS_SERVO = 0x57 # servo 0: all of them
  GET_GRIPPER = 0x65
  SET_GRIPPER = 0x67

  module_function

  def frame(command, data = [])
    [HEADER, HEADER, data.size + 2, command, *data, FOOTER].pack("C*")
  end

  def int16s(numbers) = numbers.pack("s>*").bytes

  def send_angles(angles, speed)
    frame(SEND_ANGLES, int16s(angles.map { |a| (a * 100).round }) + [speed])
  end

  def set_gripper(value, speed) = frame(SET_GRIPPER, [value, speed])

  # Six angles in degrees from the data of a GET_ANGLES answer, or nil.
  def angles(data)
    return nil unless data.size == 12

    data.pack("C*").unpack("s>6").map { |v| v / 100.0 }
  end

  # The number of a one or two byte answer, or nil (an echo of the question
  # has no data).
  def value(data)
    case data.size
    when 1 then data[0]
    when 2 then data.pack("C*").unpack1("s>")
    end
  end

  # Takes bytes as they come and gives whole frames: [[command, [data]], ...].
  # What is not a frame is skipped one byte at a time, so a frame behind
  # noise or behind a cut one is still found.
  class Parser
    attr_reader :skipped

    def initialize
      @buf = []
      @skipped = 0
    end

    def feed(bytes)
      @buf.concat(bytes.bytes)
      found = []
      while @buf.size >= 3
        if @buf[0] != HEADER || @buf[1] != HEADER || !@buf[2].between?(2, LONGEST)
          skip
        elsif @buf.size < 3 + @buf[2]
          break
        elsif @buf[2 + @buf[2]] != FOOTER
          skip
        else
          body = @buf.shift(3 + @buf[2])
          found << [body[3], body[4..-2]]
        end
      end
      found
    end

    private

    def skip
      @buf.shift
      @skipped += 1
    end
  end

  # The arm over a line: TCP to bridge.py, or a serial port of this machine.
  # Asks for the angles, the gripper, the error and the power one after the
  # other, one question at a time. Nothing that moves the arm or its servos
  # is sent unless a call asks for it. When the line is lost it is opened
  # again, and the arm told to stop, no more.
  #
  # The arm drops, without a word, a frame that comes while it is busy with
  # the one before (README "What was seen on a real arm"). So commands wait
  # in a queue until the question before them is answered, and pump sends them.
  class Drive
    ROUND = [[GET_ANGLES], [GET_ANGLES], [GET_GRIPPER, 1], [GET_ANGLES], [GET_ANGLES], [GET_ERROR],
             [GET_ANGLES], [GET_ANGLES], [GET_GRIPPER, 1], [GET_ANGLES], [GET_ANGLES], [IS_POWER_ON]].freeze
    ANSWER = 0.15   # s to wait for one answer
    PACE = 0.03     # s between questions at least
    QUIET = 0.06    # s after a command before anything else is sent
    STOPS = 3       # a stop is told so many times
    SILENCE = 1.0   # s without any answer: the arm is not there
    RETRY = 2.0     # s between attempts to open the line

    attr_reader :angles, :gripper, :reading, :gripper_reading

    # address: ["host", port] or a serial device's path
    def initialize(address, baud: 1_000_000, log: ->(_) {})
      @address = address
      @baud = baud
      @log = log
      @io = nil
      @reading = 0
      @gripper_reading = 0
      @angles = @gripper = @error = @powered = nil
      @released = false
      @opened = false
      @problem = "no connection to the arm yet"
      @next_open = 0.0
      @turn = 0
      @queue = []
      @free_at = 0.0
    end

    def kind = "real"
    def features = %w[move grip stop free]
    def problem = @problem || (@angles.nil? ? "no answer from the arm yet" : nil)
    def error = @error

    def power
      return false if @released

      @powered
    end

    def move(angles, speed)
      clear_error
      tell(MyCobot.send_angles(angles, speed_byte(speed)))
    end

    def grip(value, speed)
      clear_error
      tell(MyCobot.set_gripper(value.round, speed_byte(speed)))
    end

    # The gripper has no stop of its own that every version knows: it is told
    # to stay where it was last read. What was not sent yet is not sent.
    def halt(gripper)
      @queue.clear
      STOPS.times { tell(MyCobot.frame(STOP)) }
      tell(MyCobot.set_gripper(@gripper.round.clamp(0, 100), 50)) if gripper && @gripper
    end

    def free(on)
      if on
        tell(MyCobot.frame(RELEASE_ALL_SERVOS))
      else
        tell(MyCobot.frame(POWER_ON)) if @powered == false
        tell(MyCobot.frame(FOCUS_SERVO, [0]))
      end
      @released = on
    end

    # Reads what came and sends the next command or question; never waits (but for a
    # connection being made, 0.5 s at most).
    def pump(now)
      return open_line(now) if @io.nil?

      bytes = read
      return if @io.nil?

      @parser.feed(bytes).each { |command, data| take(command, data, now) } if bytes
      return lose("the arm does not answer", now) if now - @heard > SILENCE

      waiting = @asked && now - @asked_at < ANSWER
      return if waiting || now - @asked_at < PACE || now < @free_at
      return ask(now) if @queue.empty?

      send!(@queue.shift)
      @asked = nil
      @free_at = now + QUIET
    rescue Arm::NotReady
      nil # told by lose
    end

    # Sends what waits first: a stop is among it when the program ends.
    def close
      last = Arm.monotonic + 1.0
      while @io && !@queue.empty? && Arm.monotonic < last
        pump(Arm.monotonic)
        sleep 0.002
      end
      @io&.close
      @io = nil
      @problem = "closed"
    end

    private

    def speed_byte(speed) = speed.round.clamp(1, 100)

    def clear_error
      return unless @error

      tell(MyCobot.frame(CLEAR_ERROR))
      @error = nil
    end

    def tell(frame)
      raise Arm::NotReady, @problem || "no connection to the arm" if @io.nil?

      @queue << frame
    end

    def ask(now)
      command, *data = ROUND[@turn % ROUND.size]
      @turn += 1
      send!(MyCobot.frame(command, data))
      @asked = command
      @asked_at = now
    end

    def take(command, data, now)
      case command
      when GET_ANGLES
        a = MyCobot.angles(data) or return
        @angles = a
        @reading += 1
      when GET_GRIPPER
        g = MyCobot.value(data) or return
        if g.between?(0, 100)
          @gripper = g.to_f
          @gripper_reading += 1
        end
      when GET_ERROR
        e = MyCobot.value(data) or return
        @error = e.zero? ? nil : error_text(e & 0xFF)
      when IS_POWER_ON
        v = MyCobot.value(data) or return
        @powered = v == 1
      else
        return # the answer to a command
      end
      @heard = now
      @asked = nil if command == @asked
    end

    def error_text(code)
      what = case code
             when 1..6 then "joint #{code} is over its limit"
             when 16..19 then "collision protection"
             when 32 then "no solution for the position"
             when 33, 34 then "no way along a straight line"
             else "unknown"
             end
      "arm error #{code}: #{what}"
    end

    def open_line(now)
      return if now < @next_open

      @io = @address.is_a?(Array) ? open_tcp : open_serial
      @parser = Parser.new
      @heard = now
      @asked = nil
      @asked_at = now
      @problem = nil
      @angles = nil
      @log.call("connected to #{Array(@address).join(':')}")
      halt(false) if @opened
      @opened = true
    rescue SystemCallError, IOError, Arm::Error => e
      @log.call("no connection to the arm (#{e.message}); trying every #{RETRY.to_i} s") if @problem != e.message
      @problem = e.message
      @next_open = now + RETRY
    end

    def open_tcp
      s = Socket.tcp(*@address, connect_timeout: 0.5)
      s.setsockopt(Socket::IPPROTO_TCP, Socket::TCP_NODELAY, 1)
      s
    end

    def open_serial
      ok = system("stty", "-F", @address, @baud.to_s, "raw", "-echo", "clocal", "-hupcl", err: File::NULL)
      raise Arm::NotReady, "cannot set up #{@address} at #{@baud} baud" unless ok

      File.open(@address, "r+b", File::NOCTTY)
    end

    def read
      b = @io.read_nonblock(4096, exception: false)
      return nil if b == :wait_readable

      b.nil? ? lose("the line to the arm was closed") : b
    rescue SystemCallError, IOError => e
      lose("the line to the arm is lost: #{e.message}")
    end

    def send!(bytes)
      raise Arm::NotReady, @problem || "no connection to the arm" if @io.nil?

      n = @io.write_nonblock(bytes, exception: false)
      return if n == bytes.bytesize

      lose("the line to the arm is stuck")
      raise Arm::NotReady, @problem
    rescue SystemCallError, IOError => e
      lose("the line to the arm is lost: #{e.message}")
      raise Arm::NotReady, @problem
    end

    def lose(why, now = Arm.monotonic)
      @log.call(why)
      begin
        @io&.close
      rescue SystemCallError, IOError
        nil
      end
      @io = nil
      @queue.clear
      @problem = why
      @next_open = now + RETRY
      nil
    end
  end
end
