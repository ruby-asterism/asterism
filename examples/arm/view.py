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
import numpy as np  # noqa: E402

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
    model.geom("box").rgba[3] = 0.0  # the things are drawn by extras
    mujoco.mj_forward(model, data)


SHAPES = {"box": mujoco.mjtGeom.mjGEOM_BOX, "cylinder": mujoco.mjtGeom.mjGEOM_CYLINDER, "sphere": mujoco.mjtGeom.mjGEOM_SPHERE}


def extras(scene, state, first):
    """What the model does not have, from geom number first on: the things (only the twin tells of them), and
    the way of the hand that is planned."""
    scene.ngeom = first

    def add(kind, size, pos, turn, color):
        geom = scene.geoms[scene.ngeom]
        mujoco.mjv_initGeom(geom, kind, np.array(size, float), np.array(pos, float), turn, np.array(color, np.float32))
        scene.ngeom += 1
        return geom

    upright = np.eye(3).flatten()
    for thing in state.get("world") or []:
        turn = np.zeros(9)
        mujoco.mju_quat2Mat(turn, np.array(thing["quat"], float))
        x, y, z = (w / 2 for w in thing["size"])
        shape = thing.get("shape", "box")
        size = {"box": [x, y, z], "cylinder": [x, x, z], "sphere": [x, x, x]}[shape]
        add(SHAPES[shape], size, thing["pos"], turn, [0.9, 0.35, 0.2, 1] if thing.get("moves", True) else [0.45, 0.5, 0.6, 1])
    line = state.get("planned") or []
    for a, b in zip(line, line[1:]):
        if a != b and scene.ngeom < scene.maxgeom:
            geom = add(mujoco.mjtGeom.mjGEOM_CAPSULE, [0, 0, 0], [0, 0, 0], upright, [1, 0.8, 0, 1])
            mujoco.mjv_connector(geom, mujoco.mjtGeom.mjGEOM_CAPSULE, 0.0015, np.array(a, float), np.array(b, float))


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
        state = json.loads(line)
        pose(model, data, state)
        w, h = (int(n) for n in opt.size.split("x"))
        with mujoco.Renderer(model, h, w) as r:
            r.update_scene(data)
            extras(r.scene, state, r.scene.ngeom)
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
                state = json.loads(line)
                with v.lock():
                    pose(model, data, state)
                    extras(v.user_scn, state, 0)
                v.sync()
            time.sleep(0.02)
        os._exit(0)  # the window was closed


main()
