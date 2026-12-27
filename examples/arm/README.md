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
 twin.rb (node twin)          real.rb (node desk), on a PC
 MuJoCo through Fiddle          |  TCP: the arm's own serial frames
                              bridge.py, on the arm's computer
                                |  serial
                              the arm
```

This directory is an example, not part of the gem. **It has not been run on a
real arm yet**: the real side was checked against `fake_arm.rb`, which does
what the maker's library says an arm does. Read
[Before the real arm](#before-the-real-arm).

| File | |
|---|---|
| `lib/arm_body.rb` | the object: the calls, the jobs, the checks, the state |
| `lib/kinematics.rb` | forward kinematics in plain Ruby (the height check) |
| `lib/arm_node.rb` | puts a body on the network; stops the arm when the router goes away |
| `twin.rb` | the simulated arm |
| `real.rb`, `lib/mycobot.rb` | the real arm; its serial frames |
| `bridge.py` | the arm's serial port over TCP (Python 3.6, pyserial), for the arm's computer |
| `fake_arm.rb` | a stand-in for the real arm, over TCP or as a serial port |
| `script.rb` | carries a small box from one mark to another, with either arm |
| `view.rb`, `view.py` | shows either arm in MuJoCo's viewer, or writes a PNG |
| `model/` | the desk, the box and the arm (MJCF) |
| `MODEL_PIN`, `fetch.rb` | the maker's meshes: the commit and the sums, the download into `vendor/` (gitignored) |
| `test/` | `rake test:arm`: frames, jobs and checks, kinematics |

## The twin

From the root of this repository, with a zenohd router and asterism-zenoh
built next to it (as for [examples/mujoco](../mujoco/README.md)):

```
ruby examples/mujoco/fetch.rb                                         # MuJoCo, once
ruby examples/arm/fetch.rb                                            # the arm's meshes, once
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

The joint placements, masses and meshes are the maker's
([mycobot_mujoco](https://github.com/elephantrobotics/mycobot_mujoco)). The
rest is made for this example:

- The collision shapes are boxes and cylinders around the meshes.
- **The gripper is not a model of the maker's**: two parallel fingers, 45 mm
  apart at most, the point between the fingertips 100 mm from the flange.
- It holds the box by friction alone (nothing ties the box to the hand).
- The links carry no weight for the servos (`gravcomp`), which hold the
  target closely. A real arm sags a little.
- Speed 100 is 160 degrees per second, a provisional value.

## The real arm

`real.rb` runs on a PC with CRuby 3.4 and talks to the arm's serial line
through `bridge.py`, because the arm's computer has too old a system for
CRuby 3.4 and zenoh-c. On the arm's computer (copy the one file there):

```
python3 bridge.py --listen 192.0.2.10 --serial /dev/ttyTHS1 --baud 1000000
```

and on the PC:

```
ruby examples/arm/real.rb --router tcp/127.0.0.1:7447 --bridge 192.0.2.10:9000
ruby examples/arm/script.rb --router tcp/127.0.0.1:7447 --arm desk --speed 10
```

- `--listen` has no default. **The bridge has no password: whoever reaches
  the port can move the arm.** Use an address only your PC reaches, or
  `127.0.0.1` with an SSH tunnel.
- The serial port and the speed are not confirmed. The maker's examples use
  `/dev/ttyTHS1` at 1000000 baud; try `--baud 115200` if nothing answers.
- Starting `real.rb` only reads. It sends nothing that moves the arm or
  switches its servos until somebody calls.

What stops the arm:

| What happens | Who stops it |
|---|---|
| `stop` | `real.rb` |
| the router goes away | `real.rb`, when Zenoh notices: at once when the connection closes, up to its lease (10 s by default) when the cable is pulled |
| `real.rb` ends or crashes, the line to the bridge breaks | `bridge.py` |
| `real.rb` or the PC freezes | `bridge.py`, after 1 s of silence (`--idle`) |
| `bridge.py` is ended (Ctrl-C, SIGTERM) | itself. **Not when it is killed by SIGKILL or its computer dies**: the arm then finishes the move it was given |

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
- Measure the gripper from the flange to between the fingertips and give it
  as `--tool`; the height check and the script's postures depend on it.
- Begin with one joint, 5 degrees, `speed: 10`, and see that it turns the way
  the twin does, then `stop` in the middle of a slow move, then the script
  without the box and with the postures corrected for your gripper.

### Without an arm

```
ruby examples/arm/fake_arm.rb --listen 127.0.0.1:9000                 # in place of bridge.py and the arm
ruby examples/arm/real.rb --router tcp/127.0.0.1:7447 --bridge 127.0.0.1:9000

ruby examples/arm/fake_arm.rb --pty                                   # in place of the arm: prints /dev/pts/N
python3 examples/arm/bridge.py --listen 127.0.0.1 --serial /dev/pts/N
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

The files here are Asterism's (MIT), except that the joint placements, masses
and inertias in `model/arm.xml` and `lib/kinematics.rb` are taken from
Elephant Robotics' mycobot_mujoco, under the Apache License 2.0
([text](../../data/msgs/LICENSE-Apache-2.0.txt)); `model/arm.xml` says what
was changed. The meshes are not in this repository: `fetch.rb` downloads them
with their `LICENSE`.
