"""Draws the arm: reads lines of JSON (an arm's state, from view.rb) and shows
the newest posture in MuJoCo's viewer, or writes one PNG with --png.

Nothing is simulated here: the joints are put where the state says. Needs the
mujoco package (and numpy, which it brings).
"""
import argparse
import json
import math
import os
import struct
import sys
import threading
import time
import zlib

ap = argparse.ArgumentParser()
ap.add_argument("--png", metavar="FILE", help="write the first posture that comes and end")
ap.add_argument("--size", default="960x720")
ap.add_argument("--mount", metavar="NUMBERS", help="the gripper on the flange: x,y,z,qw,qx,qy,qz (default as in the model)")
opt = ap.parse_args()
if opt.png:
    os.environ.setdefault("MUJOCO_GL", "egl")

import mujoco  # noqa: E402  (MUJOCO_GL is read at import)

HERE = os.path.dirname(os.path.abspath(__file__))
CLOSED, OPEN = -0.7, 0.15  # rad, the gripper's joint at 0 and at 100
LINKAGE = {"gripper": 1, "left2": 1, "left1": -1, "right3": -1, "right2": -1, "right1": 1}


def pose(model, data, state):
    for i, deg in enumerate(state["angles"]):
        data.joint("joint%d" % (i + 1)).qpos[0] = math.radians(deg)
    if state.get("gripper") is not None:
        angle = CLOSED + (OPEN - CLOSED) * state["gripper"] / 100.0
        for name, way in LINKAGE.items():
            data.joint(name).qpos[0] = way * angle
    things = state.get("world")
    # Only the twin tells where the box is; for the real arm it is not drawn.
    model.geom("box").rgba[3] = 1.0 if things else 0.0
    for thing in things or []:
        data.joint(thing["name"]).qpos[:] = thing["pos"] + thing["quat"]
    mujoco.mj_forward(model, data)


def write_png(path, pixels):
    h, w, _ = pixels.shape
    raw = b"".join(b"\0" + pixels[y].tobytes() for y in range(h))

    def chunk(kind, body):
        return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body))

    with open(path, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) +
                chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))


def main():
    model = mujoco.MjModel.from_xml_path(os.path.join(HERE, "model", "scene.xml"))
    if opt.mount:
        mount = [float(n) for n in opt.mount.split(",")]
        model.body("gripper").pos[:] = mount[:3]
        model.body("gripper").quat[:] = mount[3:]
    data = mujoco.MjData(model)
    if opt.png:
        line = sys.stdin.readline()
        if not line:
            sys.exit("view.py: no state came")
        pose(model, data, json.loads(line))
        w, h = (int(n) for n in opt.size.split("x"))
        with mujoco.Renderer(model, h, w) as r:
            r.update_scene(data)
            write_png(opt.png, r.render())
        return

    from mujoco import viewer
    newest = []

    def read():
        for line in sys.stdin:
            newest[:] = [line]
        # view.rb has ended. At once and from here: closing the viewer in the
        # usual way sometimes waits for its own threads for ever.
        os._exit(0)

    threading.Thread(target=read, daemon=True).start()
    with viewer.launch_passive(model, data) as v:
        while v.is_running():
            line = newest.pop() if newest else ""
            if line:
                with v.lock():
                    pose(model, data, json.loads(line))
                v.sync()
            time.sleep(0.02)
        os._exit(0)  # the window was closed


main()
