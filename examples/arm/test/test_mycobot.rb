# The serial frames (lib/mycobot.rb): made and read back, cut anywhere, with
# noise; and the drive against fake_arm.rb's arm over a socket pair. The
# expected bytes were worked out from pymycobot's source. No network.
require "minitest/autorun"
require_relative "../lib/mycobot"
load File.expand_path("../fake_arm.rb", __dir__)

class TestMyCobot < Minitest::Test
  M = MyCobot

  def hex(s) = s.unpack1("H*").upcase

  def test_frames
    assert_equal "FEFE0220FA", hex(M.frame(M::GET_ANGLES))
    assert_equal "FEFE0229FA", hex(M.frame(M::STOP))
    # 1.0 degree = 100 = 0x0064, -90.5 = -9050 = 0xDCA6; speed 30 = 0x1E
    assert_equal "FEFE0F22" "0064DCA60000000000000000" "1EFA", hex(M.send_angles([1.0, -90.5, 0, 0, 0, 0], 30))
    assert_equal "FEFE04673214FA", hex(M.set_gripper(50, 20))
    assert_equal "FEFE035700FA", hex(M.frame(M::FOCUS_SERVO, [0]))
  end

  def test_angles
    data = M.int16s([100, -9050, 16_790, 0, 1, -1])
    assert_equal [1.0, -90.5, 167.9, 0.0, 0.01, -0.01], M.angles(data)
    assert_nil M.angles([])
  end

  def test_value
    assert_equal 55, M.value([55])
    assert_equal 55, M.value([0, 55])
    assert_nil M.value([])
  end

  ANSWERS = [M.frame(M::GET_ANGLES, M.int16s([1, -2, 0xFE, -2, 300, -16_790])), M.frame(M::GET_GRIPPER, [0xFA]),
             M.frame(M::STOP, [1])].freeze

  def test_every_cut
    bytes = ANSWERS.join
    want = M::Parser.new.feed(bytes)
    assert_equal [0x20, 0x65, 0x29], want.map(&:first)
    (0..bytes.bytesize).each do |i|
      p = M::Parser.new
      assert_equal want, p.feed(bytes.byteslice(0, i)) + p.feed(bytes.byteslice(i..))
    end
    p = M::Parser.new
    assert_equal want, bytes.each_byte.flat_map { |b| p.feed([b].pack("C")) }
  end

  def test_noise
    want = M::Parser.new.feed(ANSWERS.join)
    # stray bytes, a lone header, three headers in a row, a wrong length, a frame cut short
    ["\x00\x7F", "\xFE", "\xFE\xFE", "\xFE\xFE\xF0", "\xFE\xFE\x05\x20\x01"].each do |junk|
      p = M::Parser.new
      got = ANSWERS.flat_map { |a| p.feed(junk.b + a) }
      assert_equal want, got, junk.b.inspect
    end
  end

  # A drive whose line is a socket pair with the stand-in arm on the other end.
  class PairDrive < M::Drive
    attr_reader :far

    def open_tcp
      near, @far = UNIXSocket.pair
      near
    end
  end

  def setup
    @drive = PairDrive.new(["pair", 0])
    @arm = FakeArm.new
    @parser = M::Parser.new
    @got = []
    @t = 1000.0
  end

  # Lets time pass, the arm answering (or not).
  def advance(seconds, answering: true)
    (seconds / 0.01).round.times do
      @t += 0.01
      @drive.pump(@t)
      @arm.run(@t)
      bytes = @drive.far&.read_nonblock(4096, exception: false)
      next unless bytes.is_a?(String)

      @parser.feed(bytes).each do |command, data|
        @got << command
        out = @arm.answer(command, data) if answering
        @drive.far.write(out) if out
      end
    end
  end

  def test_starting_only_reads
    advance(1.0)
    assert_equal [M::IS_POWER_ON, M::GET_ANGLES, M::GET_GRIPPER, M::GET_ERROR].sort - @got.uniq, []
    assert_empty @got.uniq - [M::IS_POWER_ON, M::GET_ANGLES, M::GET_GRIPPER, M::GET_ERROR]
    assert_equal [0.0] * 6, @drive.angles
    assert_equal true, @drive.power
    assert_nil @drive.problem
  end

  def test_a_silent_arm_and_the_line_opened_again
    advance(0.5)
    @drive.move([50, 0, 0, 0, 0, 0], 10)
    advance(0.5)
    advance(1.2, answering: false)
    assert_equal "the arm does not answer", @drive.problem
    assert_raises(Arm::NotReady) { @drive.move([0] * 6, 10) }
    @got.clear
    advance(3.0)
    assert_nil @drive.problem
    assert_equal M::STOP, @got.first
    refute_includes @got, M::SEND_ANGLES
  end

  def test_free_and_hold
    advance(0.5)
    @drive.free(true)
    assert_equal false, @drive.power
    @drive.free(false)
    advance(0.3)
    assert_equal [M::RELEASE_ALL_SERVOS, M::FOCUS_SERVO], @got & [M::RELEASE_ALL_SERVOS, M::FOCUS_SERVO]
    assert_equal true, @drive.power
  end

  # Whatever the moment of the call, no command comes while the arm is busy.
  def test_no_command_is_lost
    advance(0.5)
    12.times do |i|
      @got.clear
      @drive.halt(false)
      @drive.move([i + 1.0, 0, 0, 0, 0, 0], 40)
      advance(0.6 + i * 0.01)
      told = @got.select { |c| [M::STOP, M::SEND_ANGLES].include?(c) }
      assert_equal [M::STOP] * M::Drive::STOPS + [M::SEND_ANGLES], told
      assert_in_delta i + 1.0, @arm.angles[0], 0.01
    end
    assert_equal 0, @arm.lost
  end

  def test_a_stop_drops_what_was_not_sent
    advance(0.5)
    @got.clear
    @drive.move([50, 0, 0, 0, 0, 0], 10)
    @drive.halt(false)
    advance(0.5)
    refute_includes @got, M::SEND_ANGLES
    assert_equal M::Drive::STOPS, @got.count(M::STOP)
  end

  def test_the_stop_goes_out_before_the_line_is_closed
    @t = Arm.monotonic - 0.6 # close goes by the real clock
    advance(0.5)
    @drive.halt(false)
    @drive.close
    bytes = @drive.far.read
    assert_equal M::Drive::STOPS, bytes.scan(M.frame(M::STOP)).size
  end
end
