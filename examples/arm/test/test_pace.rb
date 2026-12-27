# lib/pace.rb: when the arm is where. Plain Ruby.
require "minitest/autorun"
require_relative "../lib/pace"

class TestPace < Minitest::Test
  def j(*first) = first + [0.0] * (6 - first.size)

  def speeds(points, times)
    points.zip(times).each_cons(2).map { |(a, t0), (b, t1)| Arm::Pace.far(a, b) / (t1 - t0) }
  end

  def test_takes_up_a_speed_and_leaves_it
    points, times, places = Arm::Pace.new(30).along([j(0), j(90)])
    assert_equal [0, points.size - 1], places
    v = speeds(points, times)
    assert_in_delta 48, v.max, 0.1
    assert_operator v.first, :<, 15
    assert_operator v.last, :<, 15
    # The time of an even change of speed at both ends.
    assert_in_delta 90 / 48.0 + 48 / Arm::Pace::FASTER, times.last, 0.01
  end

  def test_a_bend_is_slow_but_no_stop_and_a_gentle_one_is_not_slow
    points, times, places = Arm::Pace.new(30).along([j(0, 0), j(60, 0), j(60, 60)])
    v = speeds(points, times)
    assert_in_delta 60, points[places[1]][0]
    assert v[places[1] - 1].between?(5, 20), v[places[1] - 1]
    arc = (0..90).map { |d| j(30 * Math.cos(d * Math::PI / 180), 30 * Math.sin(d * Math::PI / 180)) }
    v = speeds(*Arm::Pace.new(30).along(arc).first(2))
    assert_operator v[v.size / 4..v.size * 3 / 4].min, :>, 45
  end

  def test_there_and_back_and_nowhere
    _, times, = Arm::Pace.new(100).along([j(0), j(0.5), j(0)])
    assert times.each_cons(2).all? { |a, b| b > a && b.finite? }, times.inspect
    assert_equal [[j(5)], [0.0], [0, 0]], Arm::Pace.new(100).along([j(5), j(5)])
  end
end
