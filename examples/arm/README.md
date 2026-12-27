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
| `lib/twin_drive.rb`, `lib/scene.rb` | the simulated arm's servos; the MuJoCo model with any things on the desk, and the gaps in it |
| `motion.rb`, `lib/motion.rb`, `lib/hand.rb`, `lib/ahead.rb` | [the hand steered in real time](#steering-the-hand): the program, who steers and how fast, the joints for a small step of the hand, the look half a second ahead |
| `lib/goals.rb`, `lib/planner.rb`, `lib/solver.rb`, `lib/pace.rb`, `lib/runner.rb` | [the hand from A to B](#from-a-to-b): what a goal is, from goals to a motion that was tried, the ways (asked of MoveIt by `ros.rb`), how fast along them, the motion given to the arm |
| `rehearsal.rb`, `lib/rehearsal.rb` | [a planned motion tried in MuJoCo](#trying-a-motion-first) before an arm makes it |
| `ros.rb`, `ros2/`, `msgs/` | [ROS 2](#ros-2-moveit-and-rviz): the bridge and the solver; the container with MoveIt and RViz; the types the gem does not have |
| `sim.sh` | the simulated arm with everything around it: start, status, stop |
| `real.rb`, `lib/mycobot.rb` | the real arm; its serial frames |
| `bridge.rb` | the arm's serial port over TCP (one file, Ruby 3.0, no gem), for the arm's computer |
| `fake_arm.rb` | a stand-in for the real arm, over TCP or as a serial port |
| `arm.sh`, `state.rb` | everything for the real arm on its own computer: start, state, halt, stop |
| `carry.rb`, `draw.rb`, `lib/pilot.rb` | [a box carried, a figure drawn in the air](#from-a-to-b), both by goals; what the two share |
| `script.rb` | carries a small box from one mark to another by angles, with either arm |
| `view.rb`, `view.py` | shows either arm in MuJoCo's viewer, or writes a PNG |
| `model/` | the desk, the box and the arm (MJCF) |
| `MODEL_PIN`, `fetch.rb` | the maker's meshes: the commits and the sums, the download into `vendor/` (gitignored) |
| `lib/collada.rb` | the gripper's meshes from COLLADA to STL, which MuJoCo reads (used by `fetch.rb`) |
| `test/` | `rake test:arm`: frames, the bridge, jobs and checks, kinematics, the look ahead, the rehearsal, the conversion, what ROS 2 is told |

## The twin

`./sim.sh start` brings up a router (in docker), `twin.rb`, `motion.rb`,
`rehearsal.rb` and MuJoCo's window, `./sim.sh stop` ends what it started. A router already on
port 7447 is used and left alone; `start --no-view` goes without the window,
`start --plan` adds [MoveIt](#ros-2-moveit-and-rviz), which plans need, `start --rviz` RViz too.
It fetches what is missing the first time, a Python with `mujoco` in
`vendor/venv` included. One by one it is this:

From the root of this repository, with a zenohd router and asterism-zenoh
built next to it (as for [examples/mujoco](../mujoco/README.md)):

```
ruby examples/mujoco/fetch.rb                                         # MuJoCo, once
ruby examples/arm/fetch.rb                                            # the arm's and the gripper's meshes, once
ruby examples/arm/twin.rb --router tcp/127.0.0.1:7447                 # Ctrl-C ends it
ruby examples/arm/script.rb --router tcp/127.0.0.1:7447 --arm twin
ruby examples/arm/motion.rb --router tcp/127.0.0.1:7447 --arm twin    # to steer the hand
ruby examples/arm/view.rb --router tcp/127.0.0.1:7447 --arm twin --png arm.png
```

`view.rb` without `--png` opens a window. It needs a Python with the `mujoco`
package, best in a virtual environment: `--python venv/bin/python`.

## The object

| Call | What it does | Returns |
|---|---|---|
| `move(angles, speed: 30)` | the six joints to `angles` (degrees) | the job's number, at once |
| `grip(value, speed: 50)` | the gripper: 0 closed to 100 open | the job's number, at once |
| `follow(angles, job: nil)` | goes towards `angles`, a target that is given anew again and again. The first call begins and returns a number, the next ones give it as `job:`. Only with `"follow"` in `info["features"]` (the twin) | the number, at once |
| `stop` | stops where it is | `true` |
| `free(on)` | `true` releases the servos (**the arm falls**), `false` holds again. The twin refuses | `true` |
| `state` | `{"angles", "gripper", "job", "follow", "power", "error"}` | a Hash |
| `info` | `{"kind" ("twin" / "real"), "joints" [{"name", "min", "max"}], "max_speed", "features", "tool_length"}` | a Hash |

- `state` is also sent on the topic `asterism/<node>/arm/state`, 10 times a
  second by the real arm and 50 times by the twin.
- `job` is the newest one: `{"id", "kind", "target", "speed", "status",
  "done", "why"}`. `status` is `running`, `done`, `stopped` (by `stop`,
  `free` or a lost connection), `canceled`, `failed` (not there in time, the
  arm reports an error, the line is lost; `why` says which) or `none` before
  the first. `done` is true once it no longer runs, however it ended.
- **A new job cancels the one that runs**: the motion stops and the new one
  starts from there. So wait for a job before the next (`script.rb` does).
- `follow` is not a `job`: `state["follow"]` tells of the newest one (`{"id",
  "status", "done", "why"}`, nil before the first).
  - It ends 0.3 s after the last target, by `stop`, by `move`, or when the
    network or the arm goes away; `why` says which. After that its number is
    refused (`Arm::NotFollowing`), so a target still on its way cannot start
    the arm again after a `stop`.
  - It ends a `move`. The gripper is apart: a running `grip` goes on, and
    `grip` may be called while the arm follows. `stop` stops both.
  - Each target passes the checks of `move`, and no joint turns faster than
    the body's speed limit. A refused target changes nothing: the arm goes to
    the last good one, and the 0.3 s run on.
  - The real arm refuses it (`Arm::NotSupported`): how fast its serial line
    takes targets has not been measured.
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
- Not checked here: the arm against itself and against things on the desk.
  `motion.rb` and `rehearsal.rb` look at those.

The joint ranges are the smaller of the maker's model and the documented
ones: joint 1 +-167.9, joint 2 +-119.9, joint 3 +-149.9, joint 4 +-144.9,
joint 5 -155 to 160, joint 6 +-179.9 degrees.

The twin has one more object, `<node>/arm/world`: `reset` (the arm upright,
the box on its mark), `reset(things)` (the arm upright, these
[things](#things) on the desk instead; `[]`: none) and `objects` (the list of
things; also on the topic `asterism/<node>/arm/world`).

## Steering the hand

`motion.rb` moves the point between the fingertips the way somebody pushes a
stick. It is a node of its own, `<arm>_motion/arm/motion` (`twin_motion` for
`twin`), and asks the arm's body to `follow` the targets it makes 50 times a
second.

| Call | What it does | Returns |
|---|---|---|
| `jog(velocity, touch: [])` | moves the hand at `[forward, left, up]` in m/s, seen from the arm's base (at most 0.15 m/s), the hand kept turned as it is. `touch`: names of things that the fingers may touch | the state, at once |
| `state` | `{"status", "why", "by", "velocity", "tool", "held"}`, also 10 times a second on the topic `asterism/<arm>_motion/arm/motion` | a Hash |
| `scene` | the [things](#things) it knows of | a list |
| `set_scene(things)` | tells it what is on the desk, for an arm without `arm/world` | `true` |
| `plan`, `run`, `go` | [the hand from A to B](#from-a-to-b) | |
| `info` | `{"arm", "max_speed", "ready", "features"}`; `ready` is a posture from which every direction is free, for `move` | a Hash |

```ruby
motion = net["twin_motion/arm/motion"].async
loop { motion.jog([0.05, 0, 0]); net.poll; sleep 0.03 }   # forward, until this ends
```

- **Call `jog` again and again, about 30 times a second.** The hand stops
  0.3 s after the last call. `jog([0, 0, 0])` stops it without that wait.
- **To stop the arm, call the body's `stop`**, not this program. A stick that
  is still held does not start the arm again: it has to come back to zero
  first (or be silent for 0.3 s).
- One at a time: `by` is who steers, others get `Arm::Busy` until that one has
  been silent for 0.3 s.
- `status` is `moving`, `idle`, `blocked` (that way goes no further; another
  may) or `stopped` (by the body; `why` says). The hand slows down before the
  end of a joint's range, over the desk (6 mm) and where the arm is nearly
  stretched out, and is never bent off the way asked for. Slowed but not
  stopped, `why` already says by what.
- Upright (all joints at 0) the arm is stretched out: only forward and back
  begin there. Go to `info["ready"]` first.
- The hand's turn is kept, so the reach is less than the arm's: with the
  fingers down and 100 mm over the desk, from about 60 to 250 mm in front.
- **It stops before it hits something.** 50 times a second the postures of the
  next half second are put into MuJoCo and the gaps measured: between the
  parts of the arm, to the desk and to the things. Where a gap closes the hand
  slows down and stops 5 mm before; `why` says what: `link2 and gripper come
  together`. The other ways stay free, also from a place that is nearer already.
- `touch: ["box"]` lets the fingers, and only them, come to the box. The names
  have to be those of things in `scene`.
- A thing that touches both fingers goes with the hand (`held` in the state)
  and is kept from the desk and the other things like the arm itself. So a
  thing put down by `jog` stops 5 mm over the desk.
- The things come from the topic `arm/world`. **An arm without it (the real
  one) does not see them: tell it by `set_scene`, and again when something was
  moved, taken or let go.**
- `--mount` as given to `twin.rb`.

These pairs are never looked at, since their shapes overlap at the joint
between them or stand on each other:

| | with |
|---|---|
| desk | base, link1 |
| base | link1 |
| link1 | link2 |
| link2 | link3 |
| link3 | link4 |
| link4 | link5 |
| link5 | gripper |
| gripper | fingers |
| fingers | each other |

The shapes are the boxes and cylinders of `model/arm.xml`, not the meshes.
`gripper` is the gripper's body, `fingers` are the pads and their links.

### Things

A list, the same for `arm/world`, `set_scene` and `rehearsal.rb`; metres:

```ruby
[{ "name" => "cup", "shape" => "cylinder", "size" => [0.06, 0.06, 0.09], "pos" => [0.2, 0.1, 0.045] }]
```

`shape` is `box` (when not given), `cylinder` or `sphere`; `size` the whole
widths along x, y, z; `pos` the middle. Not needed: `quat` (w, x, y, z),
`moves` (`false`: fixed where it is), `mass` (kg; else that of water).

## From A to B

`motion.rb` also takes places: it plans the motion there round the things and
the arm itself, tries it in MuJoCo, and only then moves. It needs `ros.rb` with
MoveIt and `rehearsal.rb`; `./sim.sh start --plan` brings all up.

```ruby
motion = net["twin_motion/arm/motion"]
id = motion.plan([{ pos: [0.2, 0, 0.1] }, { pos: [0, 0.2, 0.1] }])   # returns at once, nothing moves
sleep 0.05 while motion.state["plan"]["status"] == "planning"        # a second or so
motion.state["plan"]   # => {"id" => 1, "status" => "ready", "seconds" => 2.8, ...} or "failed", "goal", "why"
motion.run(id)         # or motion.go(goals): both in one
```

| Call | What it does | Returns |
|---|---|---|
| `plan(goals, speed: 30)` | finds a motion from where the arm is over all goals and tries it. `speed`: 1 to 100, as `move`'s. The newest plan takes the place of the one before; refused while another caller's is being made | the plan's number, at once |
| `run(id)` | makes the motion of a plan that is `ready` | the number, at once |
| `go(goals, speed: 30)` | `plan`, then `run` as soon as it is ready | the number, at once |

A goal is one of these; `goals` is a list of them, or one:

| Goal | |
|---|---|
| `pos: [x, y, z]` | the point between the fingertips there (metres, from the arm's base) |
| with `fingers: [0, 0, -1]` | the way the fingers point |
| and `open: [0, 1, 0]` | the line along which they open |
| with `straight: true` | on a straight line |
| `angles: [...]` | this posture, six degrees |
| `grip: 25` | the gripper, 0 to 100 |
| `wait: 1.0` | seconds |

- **`touch: [["fingers", "cup"]]` with a goal: the pairs that may touch on the
  way to it**, names as [below](#trying-a-motion-first). Everything not named
  keeps apart, a thing and the desk too once it was lifted. Fingers that close
  press a thing a little onto the desk: name `["cup", "desk"]` with that grip.
- **Without `fingers` the hand may come turned any way.** The arm is short: with
  the turn it has, much of what it reaches would be refused. A `straight` way
  keeps the turn, as `jog` does, since a line on which the hand turns by chance
  is of no use.
- The arm does not stop at a goal, it slows down as much as the way bends
  there. It stands still for `grip` and `wait`.
- These calls return at once and `state["plan"]` tells the rest, like the
  body's `job`: a plan takes longer than a call should wait, and `jog`, `state`
  and `stop` go on meanwhile.

`state["plan"]` is `{"id", "by", "status", "why", "goal", "seconds", "at",
"nearest", "took", "off", "moved"}` or nil. `status`:

| | |
|---|---|
| `planning` | |
| `ready` | `run` may be called; `seconds` is how long it takes, `nearest` the smallest gap |
| `failed` | nothing has moved; `goal` (from 0) and `why`: `the hand does not reach that far`, `there fingers and wall come too near each other`, `MoveIt does not answer` |
| `refused` | `go` only: when it was ready the arm or a thing was not where it had been |
| `running` | `at`: seconds since the start |
| `stopped` | `why`: somebody steers, `stop` was called, a joint was more than 5 degrees away from the plan |
| `arriving` | at the end, until the things were seen again (0.4 s) |
| `done` | `off`: how far the hand (`tool`, metres) and the worst joint are from the plan; `moved`: where each thing is, where it was to be, how far that is apart. **A thing that slipped away is still `done`: look at `moved`** |

- `run` is refused when a joint has turned by more than 1.5 degrees since the
  plan was made, the gripper by 5 of 100 or a thing moved by 3 mm, and while
  somebody steers. The body's `move` does not look at things; `go` does.
- **A `jog` ends a run and takes over** without a halt between. To stop call the
  body's `stop`, as ever.
- An arm without `arm/world` has to be told of the things (`set_scene`). After a
  run they are taken to be where the plan has them.
- **The real arm refuses `run`** (it has no `follow`).

How a plan is made:

1. The goals are cut after each `grip` and `wait`. For each part
   `<arm>_ros/arm/solver` gives up to four ways. It looks for postures with the
   hand at a goal, takes those near the present one that touch nothing, asks
   MoveIt for ways to them, and leads four at once from goal to goal.
   MoveIt sees the same shapes as MuJoCo, and keeps 8 mm from things.
2. Each way is tried by the rehearsal, once, as planned. Of those that pass the one
   is taken that costs least: **its seconds, and 0.1 s more for each millimetre
   that its smallest gap is under 20 mm** (pairs in `touch` do not count).
3. The next part starts from where the rehearsal ended: the arm, the gripper on
   what it holds, the things.
4. At last the whole motion is tried, as planned and with the joints off to
   eight sides. When something fails the next best way is taken, for 30 s at most.

`carry.rb` takes the box over with nine such goals, and `draw.rb` draws a star, a
circle or a square in the air:

```
./sim.sh start --rviz
ruby carry.rb            # and back: ruby carry.rb 0 0.2 0.2 0
ruby draw.rb star
```

Something in the way: `net["twin/arm/world"].reset([{ "name" => "wall", "size" =>
[0.03, 0.1, 0.25], "pos" => [0.17, 0.13, 0.125], "moves" => false }])`. Both
windows show the way of the hand in yellow before it moves.

## Trying a motion first

`rehearsal.rb` makes a planned motion in MuJoCo, with forces and the servos of
the simulated arm, faster than real time and without a window. It moves no arm.

```ruby
rehearsal = net["twin_rehearsal/arm/rehearsal", timeout: 30]
state = net["twin/arm/body"].state
rehearsal.try({ "angles" => state["angles"], "gripper" => state["gripper"] },
              [{ "t" => 2.0, "angles" => [17.97, -15.19, -82.25, 7.44, 0, 17.97] }, { "t" => 2.5, "grip" => 25 }],
              things: net["twin/arm/world"].objects, touch: [["fingers", "box"], ["box", "desk"]])
# => {"ok" => false, "why" => "fingers and cup are 4.1 mm apart", "what" => ["fingers", "cup"],
#     "at" => [0.181, 0.092, 0.061], "t" => 1.12, "gap" => 0.0041, "off" => [0.0, ...], ...}
```

| Given | |
|---|---|
| `start` | `angles`, `gripper` (0 to 100). When the gripper holds something also `grip`, what it was told: it presses on |
| `motion` | a list in order of time: `t` (s, at most 60) with `angles`, `grip` and/or `touch` (from there on in place of the `touch:` below). Between two entries the joints turn evenly |
| `things:` | what is on the desk; none when not given |
| `touch:` | the pairs that may touch, of the names of things and `desk`, `base`, `link1` to `link5`, `gripper`, `fingers` |
| `off:` | degrees that each joint is off in the further runs (0.5); 0: only as planned |
| `max_speed:` | the body's (100): a joint that would have to turn faster is refused |

- It fails (`ok` false) when two shapes come nearer than 5 mm and `touch` does
  not name them, when a joint would be too fast, when the arm would be lower than
  its body allows, does not arrive, or a thing falls off the desk. `why`, `what`,
  `at` (metres), `t` and, where there is one, `gap` say more; `off` in which run.
- Two that are nearer than 5 mm at the start (a thing on the desk) may stay so
  or part. Once parted, they have to be named to come together again. Something
  pushed along the desk is pressed into it a little: name that pair too.
- When it is `ok`: `nearest` (the smallest gap, between what and when; not of
  pairs named in `touch`), `arrived` (how far from the last `angles` it ends:
  degrees, metres), `end` (`angles`, `gripper`, `grip`, `things`, and `held`, the
  names of what is between the fingers: another try can start from there), `moved`
  (each thing's place and how far that is from the first). **It does not judge where a thing ends up**: one that slipped out of the
  fingers onto a desk it may touch is `ok`. Look at `moved`.
- A real arm does not come exactly where it is told. So eight further runs have
  every joint off by `off:` to one side or the other; there nothing may touch, but
  5 mm are not asked for. 0.5 degrees move the hand by up to 7 mm, about what was
  seen on the real arm; a single joint there was off by up to 2.
- Motions of `move` have another course in time (`lib/twin_drive.rb`). What was
  tried is what an arm does that gets the same angles by `follow` every 20 ms
  (`Arm::Track#at` gives them).
- A motion that passed can still fail on a real arm: the shapes are rough, and
  the friction and the gripper's force are guesses.

## ROS 2, MoveIt and RViz

```
./sim.sh start --plan     # with docker: ROS 2 with MoveIt; ./sim.sh stop ends it all
./sim.sh start --rviz     # and RViz, with a display
```

ROS 2 runs over the same Zenoh router (`rmw_zenoh`), so there are two worlds
side by side on it, and one small program between them:

```
        Asterism: moves the arm                 ROS 2: looks and computes
 motion.rb, script.rb, a board's app     robot_state_publisher --> tf --> RViz
        |  calls            |                    ^ /joint_states     ^ /arm_markers
        v                   |                    |                   |
 <arm>/arm/body --- arm/state, arm/world ---> ros.rb (the ROS 2 node arm_bridge)
                            |
                            +--- arm/solver ---> ros.rb (arm_solver) ---> MoveIt's services
```

| | Asterism | ROS 2 |
|---|---|---|
| does | moves, stops, holds the state | shows, finds ways |
| keys | `asterism/<node>/<app>/...` | `0/<topic>/<type>/<hash>` |
| values | MessagePack; degrees, grip 0 to 100 | CDR; radians, the URDF's joint names |

- **`ros.rb` is the only place that knows both**, and units and names are
  turned there once.
- **Nothing in ROS 2 moves the arm**: MoveIt answers with ways, and `move_group`
  runs without what could execute one. Without `ros.rb` or the
  container the arm is steered and stopped just the same, and a plan fails with the
  reason.
- `/joint_states` comes as often as the arm tells its state (the twin 50 times
  a second, the real arm 10), at rest too, stamped with the arm's time.
  `/arm_markers` has the desk, the hand, its trail (blue), the way that is planned
  (yellow) and the things of `arm/world`; an arm without that topic is shown
  without things.
- `<arm>_ros/arm/solver` has one method: `solve(start, goals, things:, speed:)`,
  goals with `pos` or `angles`. It says degrees and names of parts, nothing of
  ROS 2, and moves nothing. Another program can take its place.
- The solver is a process of its own under `ros.rb`, so that the arm in RViz does
  not stand still while it works. The types it needs are in `msgs/`
  (`msgs/NOTICE`), as the gem does not have them.
- The arm, the router and ROS 2 may come later, go away and come back. While
  the arm is away nothing is sent, and the markers go after a second.
- It shows any arm of this directory: `ros.rb --arm desk`. The gripper has
  to be mounted `parallel`, for plans too.
- The container (`ros2/`: Jazzy, `robot_state_publisher`, `move_group` with OMPL and
  KDL, RViz) joins the network of the router's container, so no port is opened
  for it. The image `asterism-arm-ros2:moveit` (2.5 GB) is built once; remove it
  after a change of the `Dockerfile`. On WSL the window is drawn by the GPU.
- The arm in RViz is the maker's URDF,
  `mycobot_280_jn_adaptive_gripper_parallel.urdf` of
  [mycobot_ros](https://github.com/elephantrobotics/mycobot_ros) at commit
  e275d8b, with its meshes, downloaded by `fetch.rb` ([License](#license)).
  The launch file adds `tool`, the point between the fingertips, and puts the shapes
  of `model/arm.xml`, 3 mm larger, in place of the meshes that MoveIt would look at.
  `ros2/arm.srdf` leaves out the pairs of the [table above](#steering-the-hand). In
  seven postures `tool` was within 0.002 mm of MuJoCo's.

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
  target closely. A real arm sags a little. While it follows a target they are
  also told where it is going, which a real arm's servos are not.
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

The types in `msgs/` are those of the packages named in `msgs/NOTICE`, each under
its own license, given there.

The meshes and the URDFs are not in this repository: `fetch.rb` downloads them
with their `LICENSE` files. mycobot_ros names its license in three ways: the
`LICENSE` of the package mycobot_description, where all the files used here are,
is the BSD 2-Clause License, its `package.xml` says "BSD", and the `LICENSE` at
the top of the repository is the BSD 3-Clause License. The package's own is
taken to hold.
