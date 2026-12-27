# A robot arm and its MuJoCo twin as one Asterism object

A myCobot 280 (the Jetson Nano version, with a gripper) and a simulation of
it answer the same calls under the same object name, `<node>/arm/body`. One
Ruby script, or a board's application, drives either: only the node's name
differs.

```
 script.rb, a board's app, view.rb
        |  Asterism: <node>/arm/body, the topic <node>/arm/state
   +----+-----------------------+
   |                            |
 twin.rb (node twin)          real.rb (node desk)
 MuJoCo through Fiddle          |  TCP: the arm's own serial frames
                              bridge.rb, on the arm's computer
                                |  serial
                              the arm
```

This directory is an example, not part of the gem. The real side was run on
one arm ([what was seen](#what-was-seen-on-a-real-arm)); `script.rb` was not,
its postures are for the simulated arm. Read
[Before the real arm](#before-the-real-arm).

Figures of the processes, what is in them and how they talk (in Japanese):
[docs/arm_example.ja.html](../../docs/arm_example.ja.html).

| File | |
|---|---|
| `lib/arm_body.rb` | the object: the calls, the jobs, the checks, the state |
| `lib/kinematics.rb` | forward kinematics in plain Ruby (the height check) |
| `lib/arm_node.rb` | puts a body on the network; stops the arm when the router goes away |
| `twin.rb` | the simulated arm |
| `real.rb`, `lib/mycobot.rb` | the real arm; its serial frames |
| `bridge.rb` | the arm's serial port over TCP (one file, Ruby 3.0, no gem), for the arm's computer |
| `fake_arm.rb` | a stand-in for the real arm, over TCP or as a serial port |
| `arm.sh`, `state.rb` | everything for the real arm on its own computer: start, state, carry, halt, stop |
| `carry.rb`, `lib/posture.rb` | carries a block with the real arm, watched at every step; angles for a place |
| `script.rb` | carries a small box from one mark to another, with either arm |
| `view.rb`, `view.py` | shows either arm in MuJoCo's viewer, or writes a PNG |
| `model/` | the desk, the box and the arm (MJCF) |
| `MODEL_PIN`, `fetch.rb` | the maker's meshes: the commits and the sums, the download into `vendor/` (gitignored) |
| `lib/collada.rb` | the gripper's meshes from COLLADA to STL, which MuJoCo reads (used by `fetch.rb`) |
| `test/` | `rake test:arm`: frames, the bridge, jobs and checks, kinematics, the conversion |

## The twin

From the root of this repository, with a zenohd router and asterism-zenoh
built next to it (as for [examples/mujoco](../mujoco/README.md)):

```
ruby examples/mujoco/fetch.rb                                         # MuJoCo, once
ruby examples/arm/fetch.rb                                            # the arm's and the gripper's meshes, once
ruby examples/arm/twin.rb --router tcp/127.0.0.1:7447                 # Ctrl-C ends it
ruby examples/arm/script.rb --router tcp/127.0.0.1:7447 --arm twin
ruby examples/arm/view.rb --router tcp/127.0.0.1:7447 --arm twin --png arm.png
```

`view.rb` without `--png` opens a window. It needs a Python with the `mujoco`
package, best in a virtual environment: `--python venv/bin/python`.

## The object

| Call | What it does | Returns |
|---|---|---|
| `move(angles, speed: 30)` | the six joints to `angles` (degrees) | the job's number, at once |
| `grip(value, speed: 50)` | the gripper: 0 closed to 100 open | the job's number, at once |
| `stop` | stops where it is | `true` |
| `free(on)` | `true` releases the servos (**the arm falls**), `false` holds again. The twin refuses | `true` |
| `state` | `{"angles", "gripper", "job", "power", "error"}` | a Hash |
| `info` | `{"kind" ("twin" / "real"), "joints" [{"name", "min", "max"}], "max_speed", "features", "tool_length"}` | a Hash |

- `state` is also sent 10 times a second on the topic
  `asterism/<node>/arm/state`.
- `job` is the newest one: `{"id", "kind", "target", "speed", "status",
  "done", "why"}`. `status` is `running`, `done`, `stopped` (by `stop`,
  `free` or a lost connection), `canceled`, `failed` (not there in time, the
  arm reports an error, the line is lost; `why` says which) or `none` before
  the first. `done` is true once it no longer runs, however it ended.
- **A new job cancels the one that runs**: the motion stops and the new one
  starts from there. So wait for a job before the next (`script.rb` does).
- `grip` is done at the value, or when the fingers rest before it because
  they hold something. They keep pressing until the next `grip`.
- Refused with an error that says why (`remote_class`), and nothing moves:
  `Arm::BadRequest` (not six numbers, NaN, text), `Arm::OutOfRange`,
  `Arm::TooLow` (the target, or the straight way there in joint angles,
  brings the arm within 5 mm of the desk), `Arm::NotReady`,
  `Arm::NotSupported`.
- `speed` is 1 to 100. A body has a limit of its own (`info["max_speed"]`:
  the twin 100, the real arm 40, `--max-speed`); a higher speed is taken as
  the limit, and the job tells the speed it got.
- Not checked: the arm against itself and against things on the desk.

The joint ranges are the smaller of the maker's model and the documented
ones: joint 1 +-167.9, joint 2 +-119.9, joint 3 +-149.9, joint 4 +-144.9,
joint 5 -155 to 160, joint 6 +-179.9 degrees.

The twin has one more object, `<node>/arm/world`: `reset` (the arm upright,
the box on its mark) and `objects` (where the box is; also on the topic
`asterism/<node>/arm/world`).

## The twin's model

The arm's joint placements, masses and meshes are the maker's
([mycobot_mujoco](https://github.com/elephantrobotics/mycobot_mujoco)), and
so are the placements, the joint range and the meshes of the adaptive gripper
([mycobot_ros](https://github.com/elephantrobotics/mycobot_ros)). The rest is
made for this example:

- The collision shapes are boxes and cylinders around the meshes; the fingers
  hold with one box each. The gripper's links do not collide with each other.
- One motor drives the gripper: the other five hinges follow it, so the
  fingers stay parallel. 0 to 100 is the motor's angle from one end of its
  range to the other, evenly; the gap between the fingers is

  | `grip` | 0 | 50 | 100 |
  |---|---|---|---|
  | gap | 6.0 mm | 28.6 mm | 43.4 mm |

  The maker's model does not close entirely. Whether the real gripper's
  numbers mean the same widths has not been measured.
- **The fingertips move forward by 18 mm as the gripper closes**, as the
  linkage does. The point between the fingertips (`tool_length`) is 10 mm
  behind the tips of the half-open gripper: 105 mm from the flange along its
  axis, and 7.6 mm beside the axis.
- The gripper can sit in two ways: along the flange's axis (`parallel`, the
  default) or across it (`vertical`, the point 71 mm beside the axis). Give
  `--mount vertical` to `twin.rb` and `view.rb`. The script's postures are for
  `parallel`, and **`real.rb` checks the height for `parallel` only**.
- It holds the box by friction alone (nothing ties the box to the hand). The
  gripper's masses and its force are guesses (the maker's file has
  placeholders).
- The links carry no weight for the servos (`gravcomp`), which hold the
  target closely. A real arm sags a little.
- Speed 100 is 160 degrees per second, a provisional value.

## The real arm

`real.rb` is a CRuby 3.4 program like any other on the network. It talks to
the arm through `bridge.rb`, a small process of its own that tells the arm to
stop when `real.rb` crashes or freezes. Both on the arm's computer:

```
ruby examples/arm/bridge.rb --listen 127.0.0.1 --serial /dev/ttyUSB0
ruby examples/arm/real.rb --router tcp/127.0.0.1:7447 --bridge 127.0.0.1:9000
```

`arm.sh` does this, with a router in docker that only this computer reaches:

```
./arm.sh start      # reads only
./arm.sh state
./arm.sh over       # THE ARM MOVES: over the place, the gripper open
./arm.sh carry      # THE ARM MOVES: takes the block there and carries it over
./arm.sh stop
```

When that computer cannot run CRuby 3.4 and zenoh-c, copy `bridge.rb` there
alone and run `real.rb` on a PC, with `--bridge 192.0.2.10:9000`.

- `--listen` has no default. **The bridge has no password: whoever reaches
  the port can move the arm.** Use `127.0.0.1` (from a PC: with an
  SSH tunnel), or an address only your PC reaches.
- The maker's examples use `/dev/ttyTHS1` at 1000000 baud. An arm on USB (a
  CH340) answered on `/dev/ttyUSB0` at 1000000; try `--baud 115200` if nothing
  answers.
- Starting `real.rb` only reads. It sends nothing that moves the arm or
  switches its servos until somebody calls.

What stops the arm:

| What happens | Who stops it |
|---|---|
| `stop` | `real.rb` |
| the router goes away | `real.rb`, when Zenoh notices: at once when the connection closes, up to its lease (10 s by default) when the cable is pulled |
| `real.rb` ends or crashes, the line to the bridge breaks | `bridge.rb` |
| `real.rb` or its computer freezes | `bridge.rb`, after 1 s of silence (`--idle`) |
| `bridge.rb` is ended (Ctrl-C, SIGTERM) | itself. **Not when it is killed by SIGKILL or its computer dies**: the arm then finishes the move it was given |

After a connection comes back nothing goes on by itself: the job is over and
the next move needs a call. With `--serial` (no bridge) nobody is left to
stop the arm when `real.rb` crashes.

### Before the real arm

- Keep a hand at the power switch, and people and things out of its reach
  (about 0.35 m with the gripper). `stop` goes through software and a network.
- **`free(true)` lets the arm fall.** Hold it first. Cutting the power does
  the same.
- Fix the base to the desk. The height check takes the desk to be level with
  the base's foot.
- See that the gripper sits along the flange's axis. Open it half, measure
  from the flange to 10 mm behind the fingertips and give it as `--tool`; the
  height check and the script's postures depend on it.
- Begin with one joint, 5 degrees, `speed: 10`, and see that it turns the way
  the twin does, then `stop` in the middle of a slow move, then the script
  without the box and with the postures corrected for your gripper.

### What was seen on a real arm

One arm on USB, at 1000000 baud, joint by joint:

- **It drops, with no answer and no error, a frame that comes while it is busy
  with the one before.** A question sent within 5 ms of another was lost each
  time; the answer to a question takes 28 to 37 ms; 30 ms after a stop 18 of 20
  questions were lost, after 40 ms none. This goes for a move and a stop too.
  So `lib/mycobot.rb` sends a command only after the question before it is
  answered, waits 60 ms after each command, and tells a stop three times.
- All six joints turn the way the twin's do. The arm's own answer for its
  flange (command 0x23), read in one posture, has the same tilt as
  `lib/kinematics.rb` (within 0.1 degree) and is 2.6 mm away from it, once its
  origin is taken 26.3 mm above the base's foot.
- It comes to rest up to 2 degrees from the target. So a move is done when the
  arm is at rest within 3 degrees (`--tolerance`).
- Joints 4 and 5 rest off their targets by about 1 degree, each time to the
  same side. So do not send the angles just read as the next target: ten moves
  made that way took joint 4 down by 10 degrees. Send the posture you want.
- The offsets repeat: the same posture was reached twice within 0.2 degrees,
  and the hand was about 7 mm lower than planned. `script.rb` leaves 6 mm over
  the desk where it grasps, so **on a real arm its fingers would touch the
  desk**. Grasp something taller, or take the offsets off the angles sent.
- The gripper's number is not the simulated one's. With a block 25 mm thick
  between the fingers and a target of 10 it rested at 18, then at 13 while it
  held the block; the simulated one rests at 41.
- A stop in the middle of a turn at speed 10 ended it 3 degrees further on
  (once, joint 1).

### Without an arm

```
ruby examples/arm/fake_arm.rb --listen 127.0.0.1:9000                 # in place of bridge.rb and the arm
ruby examples/arm/real.rb --router tcp/127.0.0.1:7447 --bridge 127.0.0.1:9000

ruby examples/arm/fake_arm.rb --pty                                   # in place of the arm: prints /dev/pts/N
ruby examples/arm/bridge.rb --listen 127.0.0.1 --serial /dev/pts/N
```

## Where the commands come from

The frames, command numbers and encodings were read from
[pymycobot](https://github.com/elephantrobotics/pymycobot) (Elephant
Robotics, MIT), commit 82afe14: `pymycobot/common.py`, `generate.py`,
`mycobot280.py` and `docs/MyCobot_280_en.md`. No code was copied.

| Command | Number | Data |
|---|---|---|
| read the angles | 0x20 | answer: 6 x int16, big endian, 0.01 degree |
| go to angles | 0x22 | 6 x int16, speed |
| stop | 0x29 | |
| read / set the gripper | 0x65 / 0x67 | 1 (the adaptive gripper) / value, speed |
| read / clear the error | 0x07 / 0x08 | answer: a code, 0 for none |
| is the power on / switch it on | 0x12 / 0x10 | answer: 1 or 0 |
| release all servos / hold all | 0x13 / 0x57 | / 0 |

Every frame is `FE FE <length> <command> <data> FA`; the length counts the
command, the data and the `FA`.

## License

The files here are Asterism's (MIT), except for numbers taken from Elephant
Robotics:

- the arm's joint placements, masses and inertias in `model/arm.xml` and
  `lib/kinematics.rb`, from mycobot_mujoco, under the Apache License 2.0
  ([text](../../data/msgs/LICENSE-Apache-2.0.txt)); `model/arm.xml` says what
  was changed;
- the gripper's placements and joint range in the same files, from the
  package mycobot_description of mycobot_ros, under the BSD 2-Clause License
  ([text](LICENSE-mycobot_description)).

The meshes are not in this repository: `fetch.rb` downloads them with their
`LICENSE` files.
