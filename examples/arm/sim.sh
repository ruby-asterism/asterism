#!/bin/bash
# The simulated arm on this machine: a router, twin.rb, motion.rb and MuJoCo's window.
#   ./sim.sh start [--no-view]   a router already on port 7447 is used as it is
#   ./sim.sh status              what runs
#   ./sim.sh stop                ends what start started, nothing else
# Needs docker (the router, unless one is there) and CRuby 3.4 with asterism-zenoh; for the
# window python3 with venv. The first start fetches MuJoCo and the arm's meshes, and
# makes vendor/venv with the Python package mujoco. ARM_RUBY names another ruby.
cd "$(dirname "$(readlink -f "$0")")" || exit 1
RUBY=${ARM_RUBY:-ruby}
RUN=${XDG_RUNTIME_DIR:-/tmp}/asterism-arm-sim
ROUTER=tcp/127.0.0.1:7447
IMAGE=eclipse/zenoh:1.10.2
NAME=arm-sim-router
PYTHON=vendor/venv/bin/python
mkdir -p "$RUN"

# A pid file counts only while its process is the program it was written for.
alive() { [ -f "$RUN/$1.pid" ] && tr '\0' ' ' 2> /dev/null < "/proc/$(cat "$RUN/$1.pid")/cmdline" | grep -q "$1\.rb"; }
# Under WSL a port docker has just let go of answers nothing for minutes: that is free too.
port_used() { timeout 1 bash -c 'exec 3<> /dev/tcp/127.0.0.1/7447' 2> /dev/null; }
# 0: a Zenoh router answers and the names are free; else says why not
check_router() {
  "$RUBY" -I ../../lib -I "${ASTERISM_ZENOH_DIR:-../../../asterism-zenoh}/lib" -r asterism -e '
    begin
      net = Asterism.connect(ARGV[0], node: "arm_sim_check", app: "check")
    rescue Asterism::Error => e
      abort "port 7447 is in use, but not by a Zenoh router this can join: #{e.message[0, 120]}"
    end
    there = net.apps & %w[twin/arm twin_motion/arm]
    net.close
    abort "already on that router, not started by this script: #{there.join(", ")}" unless there.empty?' "$ROUTER"
}
run() { # name, arguments
  local name=$1; shift
  nohup "$RUBY" "$name.rb" --router "$ROUTER" "$@" > "$RUN/$name.log" 2>&1 < /dev/null &
  echo $! > "$RUN/$name.pid"
}
wait_for() { # name, text in its log
  for _ in $(seq 100); do
    grep -q "$2" "$RUN/$1.log" && return 0
    alive "$1" || break
    sleep 0.1
  done
  echo "$1.rb did not start:"; tail -n 5 "$RUN/$1.log"; return 1
}
end() {
  alive "$1" || { rm -f "$RUN/$1.pid"; return; }
  kill -INT "$(cat "$RUN/$1.pid")"
  for _ in $(seq 30); do alive "$1" || break; sleep 0.1; done
  alive "$1" && { pkill -KILL -P "$(cat "$RUN/$1.pid")"; kill -KILL "$(cat "$RUN/$1.pid")"; } # with view.py
  rm -f "$RUN/$1.pid"; echo "$1.rb ended"
}
stop() {
  end view; end motion; end twin
  if [ -f "$RUN/router" ]; then
    docker stop -t 2 "$(cat "$RUN/router")" > /dev/null 2>&1; rm -f "$RUN/router"; echo "the router ended"
  fi
}
fail() { [ -n "$1" ] && echo "$1"; stop; exit 1; }

case "$1" in
start)
  case "$2" in "") view=1 ;; --no-view) view= ;; *) echo "start [--no-view]"; exit 1 ;; esac
  { alive twin || alive motion; } && { echo "already running (./sim.sh stop ends it)"; exit 1; }
  ls ../mujoco/vendor/mujoco-*/lib/libmujoco.so* > /dev/null 2>&1 || "$RUBY" ../mujoco/fetch.rb || exit 1
  [ -f vendor/mycobot_ros/stl/gripper_base.stl ] || "$RUBY" fetch.rb || exit 1
  if [ -n "$view" ] && ! "$PYTHON" -c "import mujoco" 2> /dev/null; then
    echo "making vendor/venv with mujoco 3.15.0 (once)"
    python3 -m venv vendor/venv && vendor/venv/bin/pip install -q mujoco==3.15.0 ||
      { echo "no Python for the window: install python3-venv, or start --no-view"; exit 1; }
  fi
  if port_used; then
    check_router || exit 1
    echo "using the router already on port 7447 (stop leaves it)"
  else
    docker run -d --rm --init --name "$NAME" -p 127.0.0.1:7447:7447 "$IMAGE" --no-multicast-scouting > "$RUN/router" ||
      { rm -f "$RUN/router"; exit 1; }
    for _ in $(seq 50); do docker logs "$NAME" 2>&1 | grep -q "can be reached" && break; sleep 0.1; done
    echo "started a router on 127.0.0.1:7447"
  fi
  run twin; wait_for twin "arm/body on" || fail
  run motion; wait_for motion "arm/motion on" || fail
  if [ -n "$view" ]; then
    run view --arm twin --python "$PYTHON"
    sleep 2; alive view || { cat "$RUN/view.log"; fail "no window: is there a display? start --no-view goes without"; }
  fi
  echo "twin/arm/body and twin_motion/arm/motion are there; logs in $RUN" ;;
status)
  if port_used; then [ -f "$RUN/router" ] && echo "router: started here" || echo "router: somebody else's"
  else echo "router: none"; fi
  for p in twin motion view; do alive $p && echo "$p.rb: runs" || echo "$p.rb: no"; done ;;
stop) stop ;;
*) sed -n 2,8p sim.sh ;;
esac
