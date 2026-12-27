#!/bin/bash
# The arm on this machine alone: a router, the bridge to the serial line and real.rb.
#   ./arm.sh start [/dev/ttyUSB0]   reads only, nothing moves
#   ./arm.sh state                  the angles now
#   ./arm.sh over | carry           THE ARM MOVES (carry.rb)
#   ./arm.sh halt                   tells the arm to stop
#   ./arm.sh stop                   ends the three programs
# Needs docker (the router) and CRuby 3.4 with the gems msgpack and asterism-zenoh.
# ARM_FAKE=1 ./arm.sh start         fake_arm.rb in place of the bridge and the arm
cd "$(dirname "$(readlink -f "$0")")" || exit 1
# CRuby 3.4: ARM_RUBY, one under ~/.local/opt, or the ruby in the PATH
RUBY=${ARM_RUBY:-$(ls -d "$HOME"/.local/opt/ruby-3.4*/bin/ruby 2> /dev/null | tail -n 1)}
RUBY=${RUBY:-ruby}
RUN=${XDG_RUNTIME_DIR:-/tmp}/asterism-arm
mkdir -p "$RUN"
alive() { [ -f "$RUN/$1.pid" ] && kill -0 "$(cat "$RUN/$1.pid")" 2>/dev/null; }
case "$1" in
start)
  dev=${2:-/dev/ttyUSB0}
  alive real && { echo "already running"; exit 1; }
  [ -c "$dev" ] || [ -n "$ARM_FAKE" ] || { echo "$dev is not there: is the arm on and plugged in?"; exit 1; }
  docker run -d --rm --name arm-router -p 127.0.0.1:7447:7447 eclipse/zenoh:1.10.2 --no-multicast-scouting > /dev/null || exit 1
  if [ -n "$ARM_FAKE" ]; then nohup "$RUBY" fake_arm.rb --listen 127.0.0.1:9000 > "$RUN"/bridge.log 2>&1 < /dev/null &
  else nohup "$RUBY" bridge.rb --listen 127.0.0.1 --serial "$dev" > "$RUN"/bridge.log 2>&1 < /dev/null & fi
  echo $! > "$RUN"/bridge.pid; sleep 1.5
  nohup "$RUBY" real.rb --router tcp/127.0.0.1:7447 --bridge 127.0.0.1:9000 > "$RUN"/real.log 2>&1 < /dev/null &
  echo $! > "$RUN"/real.pid; sleep 2.5
  cat "$RUN"/bridge.log "$RUN"/real.log
  alive real && alive bridge || { echo "did not start"; ./arm.sh stop; exit 1; } ;;
state) exec "$RUBY" state.rb ;;
over | carry) exec "$RUBY" carry.rb "$@" ;;
halt) exec "$RUBY" -I ../../lib -r asterism -e 'n = Asterism.connect("tcp/127.0.0.1:7447", node: "arm_halt", app: "halt"); n["desk/arm/body"].stop; puts "told to stop"; n.close' ;;
stop)
  if alive real; then kill -INT "$(cat "$RUN"/real.pid)"; for _ in 1 2 3 4 5 6 7 8 9 10; do alive real || break; sleep 0.3; done; fi
  alive bridge && kill "$(cat "$RUN"/bridge.pid)"
  docker stop arm-router > /dev/null 2>&1; rm -f "$RUN"/*.pid; echo "stopped" ;;
*) sed -n 2,10p arm.sh ;;
esac
