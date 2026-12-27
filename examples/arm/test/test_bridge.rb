# bridge.rb as a process, with a pseudo terminal in place of the arm: what
# passes, and that the arm is told to stop however the client ends.
require "minitest/autorun"
require "io/console"
require "pty"
require "socket"
require "timeout"
require_relative "../bridge"

class TestBridge < Minitest::Test
  STOP = ArmBridge::STOP
  ASK = [0xFE, 0xFE, 0x02, 0x20, 0xFA].pack("C*")

  def setup
    @arm, @slave = PTY.open
    @slave.raw!
    @out, w = IO.pipe
    @pid = spawn(RbConfig.ruby, File.expand_path("../bridge.rb", __dir__), "--listen", "127.0.0.1", "--port", "0",
                 "--serial", @slave.path, "--idle", "0.6", out: w, err: w)
    w.close
    @port = Timeout.timeout(5) { @out.gets }[/:(\d+)$/, 1].to_i
  end

  def teardown
    if @pid
      Process.kill(:KILL, @pid)
      Process.wait(@pid)
    end
    [@arm, @slave, @out].each { |io| io.close unless io.closed? }
  end

  def client = TCPSocket.new("127.0.0.1", @port)

  # What the arm gets within the time.
  def heard(seconds)
    last = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
    got = String.new(encoding: Encoding::BINARY)
    while (left = last - Process.clock_gettime(Process::CLOCK_MONOTONIC)) > 0
      got << @arm.readpartial(4096) if @arm.wait_readable(left)
    end
    got
  end

  def test_both_ways
    c = client
    c.write("\x05\xFE".b + ASK.byteslice(0, 3))
    c.write(ASK.byteslice(3..) + ASK)
    assert_equal ASK * 2, heard(0.2)
    @arm.write("answer")
    assert_equal "answer", Timeout.timeout(2) { c.readpartial(100) }
    c.close
    assert_equal STOP * 3, heard(0.5)
  end

  def test_a_frame_cut_off_does_not_swallow_the_stop
    c = client
    c.write([0xFE, 0xFE, 0x0F, 0x22, 1, 2].pack("C*"))
    c.close
    assert_equal STOP * 3, heard(0.5)
  end

  def test_a_silent_client
    c = client
    assert_equal STOP * 3, heard(1.2)
    assert_nil Timeout.timeout(2) { c.read(1) }
  end

  def test_one_client_at_a_time
    a = client
    a.write(ASK)
    assert_equal ASK, heard(0.1)
    b = client
    assert_nil Timeout.timeout(2) { b.read(1) }
    a.write(ASK)
    assert_equal ASK, heard(0.1)
    a.close
    heard(0.4)
    d = client
    d.write(ASK)
    assert_equal ASK, heard(0.2)
  end

  def test_the_end_of_the_bridge
    c = client
    c.write(ASK)
    heard(0.1)
    Process.kill(:TERM, @pid)
    assert_equal STOP * 3, heard(0.5)
    _, status = Process.wait2(@pid)
    @pid = nil
    assert status.success?
  end

  def test_the_port_goes_away
    c = client
    c.write(ASK)
    heard(0.1)
    @slave.close
    @arm.close
    _, status = Timeout.timeout(3) { Process.wait2(@pid) }
    @pid = nil
    assert_equal 1, status.exitstatus
    assert_match(/THE STOP DID NOT GO OUT/, @out.read)
  end
end
