#!/usr/bin/env ruby
# The arm's serial port over TCP, for real.rb. Runs on the arm's computer, as
# a process of its own: when real.rb crashes or freezes, this one still tells
# the arm to stop.
#
#   ruby bridge.rb --listen 127.0.0.1 [--port 9000] [--serial /dev/ttyUSB0] [--baud 1000000]
#
# One file, Ruby 3.0 or newer and no gem, so that a computer whose Ruby is too
# old for Asterism can run it too. --listen has no default: whoever reaches
# the port can move the arm, there is no password. Give 127.0.0.1 (real.rb on
# the same computer, or an SSH tunnel) or the address of a network only your
# own PC is on.
#
# One client at a time; another one is closed at once. The arm is told to stop
# when the client goes away, when it says nothing for --idle seconds (real.rb
# asks many times a second) and when this program ends. Only whole frames
# (FE FE length ... FA) go to the arm, so a client cut off in the middle of one
# cannot swallow the stop.
require "io/wait"
require "optparse"
require "socket"

class ArmBridge
  STOP = [0xFE, 0xFE, 0x02, 0x29, 0xFA].pack("C*").freeze
  STOPS = 3
  # The arm drops a frame that comes while it is busy with the one before: the
  # first stop may be lost, the others come after a pause.
  PAUSE = 0.06
  LONGEST = 64
  TICK = 0.1         # s: how soon silence and the end are noticed
  WRITE_TIME = 1.0   # s

  class PortLost < StandardError; end

  # Takes the whole frames out of buf (a binary String) and drops the noise.
  def self.whole_frames(buf)
    out = String.new(encoding: Encoding::BINARY)
    while buf.bytesize >= 3
      size = 3 + buf.getbyte(2)
      if buf.getbyte(0) != 0xFE || buf.getbyte(1) != 0xFE || !buf.getbyte(2).between?(2, LONGEST)
        buf.slice!(0)
      elsif buf.bytesize < size
        break
      elsif buf.getbyte(size - 1) != 0xFA
        buf.slice!(0)
      else
        out << buf.slice!(0, size)
      end
    end
    out
  end

  def initialize(device, baud, server, idle)
    @idle = idle
    @server = server
    @ending = false
    ok = system("stty", "-F", device, baud.to_s, "raw", "-echo", "clocal", "-hupcl")
    raise PortLost, "cannot set up #{device} at #{baud} baud" unless ok

    @port = File.open(device, File::RDWR | File::NOCTTY | File::NONBLOCK)
    @port.binmode
    @port.sync = true
    raise PortLost, "#{device} is used by another bridge" unless @port.flock(File::LOCK_EX | File::LOCK_NB)
  end

  # Safe to call from a signal handler.
  def finish = @ending = true

  # Serves one client after the other until finish.
  def run
    until @ending
      next unless @server.wait_readable(TICK)

      client = @server.accept
      client.setsockopt(Socket::IPPROTO_TCP, Socket::TCP_NODELAY, 1)
      log("client #{client.peeraddr(false)[3]}")
      begin
        nil while @port.read_nonblock(4096, exception: false).is_a?(String) # old answers
        why = serve(client)
      rescue IOError, SystemCallError => e
        why = "the connection failed: #{e.message}"
      rescue PortLost => e
        why = e.message
      ensure
        stop_arm(why || "the bridge fails")
        client.close
      end
    end
  end

  private

  def log(text)
    puts "#{Time.now.strftime('%H:%M:%S')} #{text}"
    $stdout.flush
  end

  def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

  # Passes bytes both ways until the client is gone; returns why.
  def serve(client)
    buf = String.new(encoding: Encoding::BINARY)
    heard = now
    until @ending
      ready, = IO.select([client, @server, @port], nil, nil, TICK)
      ready ||= []
      refuse if ready.include?(@server)
      if ready.include?(@port)
        data = from_port
        write(client, data) if data
      end
      if ready.include?(client)
        data = client.read_nonblock(4096, exception: false)
        return "the client closed the connection" if data.nil?

        if data.is_a?(String)
          heard = now
          frames = ArmBridge.whole_frames(buf << data)
          to_port(frames) unless frames.empty?
        end
      end
      return format("nothing from the client for %.1f s", @idle) if now - heard > @idle
    end
    "the bridge ends"
  end

  def refuse
    other = @server.accept_nonblock(exception: false)
    return if other == :wait_readable

    log("refused another client: one at a time")
    other.close
  end

  def from_port
    data = @port.read_nonblock(4096, exception: false)
    raise PortLost, "the serial port is gone" if data.nil?

    data if data.is_a?(String)
  rescue SystemCallError, EOFError => e
    raise PortLost, "the serial port failed: #{e.message}"
  end

  def to_port(bytes)
    write(@port, bytes)
  rescue SystemCallError, IOError => e
    raise PortLost, "the serial port failed: #{e.message}"
  end

  def write(io, bytes)
    last = now + WRITE_TIME
    until bytes.empty?
      n = io.write_nonblock(bytes, exception: false)
      if n == :wait_writable
        raise IOError, "it takes no bytes" if now > last

        io.wait_writable(TICK)
      else
        bytes = bytes.byteslice(n..)
      end
    end
  end

  def stop_arm(why)
    log("stop: #{why}")
    STOPS.times do
      to_port(STOP)
      sleep PAUSE
    end
  rescue PortLost => e
    log("THE STOP DID NOT GO OUT, #{e.message}")
    exit 1
  end
end

return unless $PROGRAM_NAME == __FILE__

opt = { listen: nil, port: 9000, serial: "/dev/ttyUSB0", baud: 1_000_000, idle: 1.0 }
OptionParser.new do |o|
  o.on("--listen ADDRESS", "the address to listen on (needed)") { |v| opt[:listen] = v }
  o.on("--port N", Integer, "default 9000") { |v| opt[:port] = v }
  o.on("--serial DEVICE", "default /dev/ttyUSB0") { |v| opt[:serial] = v }
  o.on("--baud N", Integer, "1000000 (default), or 115200 for some versions") { |v| opt[:baud] = v }
  o.on("--idle S", Float, "seconds of silence that count as gone (default 1.0)") { |v| opt[:idle] = v }
end.parse!
abort "bridge.rb: --listen ADDRESS" unless opt[:listen]

begin
  server = TCPServer.new(opt[:listen], opt[:port])
  bridge = ArmBridge.new(opt[:serial], opt[:baud], server, opt[:idle])
rescue ArmBridge::PortLost, SystemCallError => e
  abort "bridge.rb: #{e.message}"
end
%w[INT TERM HUP].each { |s| trap(s) { bridge.finish } }
puts "#{Time.now.strftime('%H:%M:%S')} #{opt[:serial]} at #{opt[:baud]} baud on #{opt[:listen]}:#{server.addr[1]}"
$stdout.flush
bridge.run
