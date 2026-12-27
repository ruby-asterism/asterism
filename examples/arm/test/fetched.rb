# Skips the tests that need MuJoCo where it is not fetched.
require_relative "../../mujoco/lib/mujoco"

module Fetched
  def need_mujoco
    skip "MuJoCo is not fetched" unless File.exist?(ENV["MUJOCO_LIB"] || MuJoCo::Lib::VENDOR)
  end
end
