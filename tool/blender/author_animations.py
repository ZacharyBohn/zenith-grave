#!/usr/bin/env python3
"""Author smooth spline-interpolated combat & locomotion animation clips for the
12-part joint-split Explorer rig directly in Python (scipy cubic splines).

Exports engine-ready JSON clips (`assets/animations/*.json`) using the exact
same schema and coordinate convention as `extract_pose_video.py`:
  - player_dodge_roll.json : GW2-style grounded 360-deg forward shoulder roll
  - player_sprint.json     : energetic leaning-forward athletic sprint loop
  - player_jump.json       : takeoff -> mid-air tuck -> landing absorption
  - player_slash.json      : snappy GW2-style diagonal melee slash

Coordinate convention (identical in Blender & flutter_scene RigPart):
  +rx = swing downward limb forward (thigh/arm forward, elbow bend, foot toe-up)
  -rx = swing downward limb backward (knee bend, foot toe-down, torso/root pitch forward)
  ry  = yaw around vertical axis (+Y in game, +Z in Blender)
  rz  = roll around forward axis
"""

import json
import math
import os
import sys

import numpy as np
from scipy.interpolate import CubicSpline, PchipInterpolator


ALL_PARTS = (
    "root",
    "body",
    "head",
    "leg0",
    "shin0",
    "foot0",
    "leg1",
    "shin1",
    "foot1",
    "arm0",
    "forearm0",
    "arm1",
    "forearm1",
)


def _rad(deg):
    return math.radians(deg)


def _lowest_foot_y(leg_rx, shin_rx, foot_rx):
    """Exact 2D sagittal forward kinematics of the Explorer boot sole (world Y)."""
    def rot(fwd, up, a):
        ca, sa = math.cos(a), math.sin(a)
        return (fwd * ca - up * sa, fwd * sa + up * ca)

    _, ky = rot(0.008, -0.31, leg_rx)
    a_shin = leg_rx + shin_rx
    _, ay = rot(-0.004, -0.27, a_shin)
    ankle_y = 0.66 + ky + ay
    a_foot = a_shin + foot_rx
    _, hy = rot(-0.085, -0.08, a_foot)
    _, ty = rot(0.155, -0.08, a_foot)
    return min(ankle_y + hy, ankle_y + ty)


def _interp_keyframes(times, key_dicts, num_samples, loop=False):
    """Interpolate a list of `{part: {prop: value}}` keyframe dicts onto
    `num_samples` uniform phases using PCHIP (overshoot-free for non-looping
    combat beats) or periodic CubicSpline (C2 smooth for loops)."""
    # Collect all (part, prop) pairs referenced across any keyframe
    part_props = {}
    for kd in key_dicts:
        for part, props in kd.items():
            s = part_props.setdefault(part, set())
            for prop in props.keys():
                s.add(prop)

    t_in = np.asarray(times, dtype=np.float64)
    t_out = np.linspace(0.0, 1.0, num_samples, endpoint=not loop)

    tracks = {}
    for part in ALL_PARTS:
        if part not in part_props:
            continue
        tracks[part] = {}
        for prop in sorted(part_props[part]):
            vals = np.array([kd.get(part, {}).get(prop, 0.0) for kd in key_dicts], dtype=np.float64)
            if loop:
                vals[-1] = vals[0]
                cs = CubicSpline(t_in, vals, bc_type="periodic")
                sampled = cs(t_out)
            else:
                interp = PchipInterpolator(t_in, vals)
                sampled = interp(t_out)
            tracks[part][prop] = [round(float(x), 4) for x in sampled]
    return tracks


def _roll_ground_and_center(root_rx, body_rx, leg0_rx, shin0_rx, leg1_rx, shin1_rx, arm0_rx, fore0_rx, arm1_rx, fore1_rx):
    """Exact 2D sagittal forward kinematics of key outer hull points on our
    12-part Explorer rig (in game coords: +Y up, +F = forward = -Z).
    Returns `(offY, offF)` so the lowest point rests flush on `y = 0.000`
    and the tucked body stays horizontally centered at `f = 0.0`!"""
    def rot_f_y(f, y, rx):
        # In game coords (+Y up, +F forward = -Z):
        # Rotating (f, y) around +X by `rx`:
        #   downward (0, -1) -> (+sin(rx), -cos(rx))  [+rx swings forward!]
        #   upward   (0, +1) -> (-sin(rx), +cos(rx))  [-rx leans forward!]
        #   forward  (+1, 0) -> (+cos(rx), +sin(rx))
        ca, sa = math.cos(rx), math.sin(rx)
        return (f * ca - y * sa, f * sa + y * ca)

    # Collect sample hull points in local character space (before root_rx):
    pts = []
    hip_f, hip_y = 0.0, 0.66

    # Body points relative to hip (0, 0.66): chest, shoulders, backpack back/top/bottom, head crown & face
    body_local = [
        (0.14, 0.05),   # belt front
        (-0.14, 0.05),  # belt back
        (0.14, 0.56),   # upper chest
        (-0.31, 0.28),  # backpack lower back corner
        (-0.31, 0.56),  # backpack upper back corner
        (-0.16, 0.64),  # upper shoulder back
        (0.12, 0.86),   # face / brow
        (-0.14, 0.86),  # back of head
        (0.00, 1.05),   # spiky hair crown
    ]
    for bf, by in body_local:
        rf, ry = rot_f_y(bf, by, body_rx)
        pts.append((hip_f + rf, hip_y + ry))

    # Arms (shoulder relative to hip is (0, +0.60))
    sh_f, sh_y = rot_f_y(0.0, 0.60, body_rx)
    sh_f += hip_f
    sh_y += hip_y
    for arm_rx, fore_rx in ((arm0_rx, fore0_rx), (arm1_rx, fore1_rx)):
        a_arm = body_rx + arm_rx
        ef, ey = rot_f_y(0.0, -0.265, a_arm)
        ef += sh_f
        ey += sh_y
        pts.append((ef, ey))
        a_fore = a_arm + fore_rx
        hf, hy = rot_f_y(0.02, -0.30, a_fore)
        pts.append((ef + hf, ey + hy))

    # Legs (hip at (0, 0.66))
    for leg_rx, shin_rx in ((leg0_rx, shin0_rx), (leg1_rx, shin1_rx)):
        kf, ky = rot_f_y(0.008, -0.31, leg_rx)
        kf += hip_f
        ky += hip_y
        pts.append((kf, ky))
        a_shin = leg_rx + shin_rx
        af, ay = rot_f_y(-0.004, -0.27, a_shin)
        af += kf
        ay += ky
        pts.append((af, ay))
        # Boot heel & toe
        for bf, by in ((-0.085, -0.08), (0.155, -0.08)):
            rf, ry = rot_f_y(bf, by, a_shin)
            pts.append((af + rf, ay + ry))

    # Now apply whole-body root_rx around (0, 0)
    rpts = [rot_f_y(f, y, root_rx) for (f, y) in pts]
    min_y = min(y for (_, y) in rpts)
    mid_f = 0.5 * (min(f for (f, _) in rpts) + max(f for (f, _) in rpts))
    return (-min_y, -mid_f)


def build_dodge_roll(num_samples=28):
    """Guild Wars 2 grounded 360-degree forward shoulder dodge roll (0.56s)."""
    times = [0.00, 0.14, 0.30, 0.50, 0.68, 0.85, 1.00]
    kfs = [
        # 0.00: Standing rest
        {
            "root": {"rx": 0.0, "ry": 0.0, "rz": 0.0},
            "body": {"rx": 0.0, "ry": 0.0},
            "head": {"rx": 0.0},
            "leg0": {"rx": 0.0}, "shin0": {"rx": 0.0}, "foot0": {"rx": 0.0},
            "leg1": {"rx": 0.0}, "shin1": {"rx": 0.0}, "foot1": {"rx": 0.0},
            "arm0": {"rx": 0.0, "rz": 0.0}, "forearm0": {"rx": 0.0},
            "arm1": {"rx": 0.0, "rz": 0.0}, "forearm1": {"rx": 0.0},
        },
        # 0.14: Deep anticipation crouch & forward lean
        {
            "root": {"rx": _rad(-16), "ry": _rad(-6), "rz": _rad(4)},
            "body": {"rx": _rad(-32), "ry": _rad(-6)},
            "head": {"rx": _rad(16)},
            "leg1": {"rx": _rad(60)}, "shin1": {"rx": _rad(-82)}, "foot1": {"rx": _rad(22)},
            "leg0": {"rx": _rad(34)}, "shin0": {"rx": _rad(-74)}, "foot0": {"rx": _rad(34)},
            "arm1": {"rx": _rad(62), "rz": _rad(-8)}, "forearm1": {"rx": _rad(28)},
            "arm0": {"rx": _rad(44), "rz": _rad(8)}, "forearm0": {"rx": _rad(36)},
        },
        # 0.30: Hands-down / shoulder dive entry
        {
            "root": {"rx": _rad(-118), "ry": _rad(-10), "rz": _rad(12)},
            "body": {"rx": _rad(-8), "ry": 0.0},
            "head": {"rx": _rad(-34)},
            "leg1": {"rx": _rad(72)}, "shin1": {"rx": _rad(-96)}, "foot1": {"rx": _rad(-18)},
            "leg0": {"rx": _rad(50)}, "shin0": {"rx": _rad(-82)}, "foot0": {"rx": _rad(-22)},
            "arm1": {"rx": _rad(106), "rz": _rad(-14)}, "forearm1": {"rx": _rad(42)},
            "arm0": {"rx": _rad(86), "rz": _rad(14)}, "forearm0": {"rx": _rad(56)},
        },
        # 0.50: Mid-roll apex on upper back/shoulder flush on the ground
        {
            "root": {"rx": _rad(-222), "ry": _rad(-12), "rz": _rad(14)},
            "body": {"rx": 0.0, "ry": 0.0},
            "head": {"rx": _rad(-38)},
            "leg1": {"rx": _rad(110)}, "shin1": {"rx": _rad(-126)}, "foot1": {"rx": _rad(-22)},
            "leg0": {"rx": _rad(96)}, "shin0": {"rx": _rad(-114)}, "foot0": {"rx": _rad(-18)},
            "arm1": {"rx": _rad(82), "rz": _rad(-18)}, "forearm1": {"rx": _rad(86)},
            "arm0": {"rx": _rad(68), "rz": _rad(18)}, "forearm0": {"rx": _rad(76)},
        },
        # 0.68: Exit uncurl onto feet in compact low squat
        {
            "root": {"rx": _rad(-332), "ry": _rad(-4), "rz": _rad(4)},
            "body": {"rx": _rad(-26), "ry": 0.0},
            "head": {"rx": _rad(16)},
            "leg1": {"rx": _rad(96)}, "shin1": {"rx": _rad(-112)}, "foot1": {"rx": _rad(16)},
            "leg0": {"rx": _rad(78)}, "shin0": {"rx": _rad(-102)}, "foot0": {"rx": _rad(26)},
            "arm1": {"rx": _rad(70), "rz": _rad(-6)}, "forearm1": {"rx": _rad(34)},
            "arm0": {"rx": _rad(52), "rz": _rad(6)}, "forearm0": {"rx": _rad(42)},
        },
        # 0.85: Athletic recovery lunge rising back up
        {
            "root": {"rx": _rad(-360), "ry": 0.0, "rz": 0.0},
            "body": {"rx": _rad(-22), "ry": _rad(6)},
            "head": {"rx": _rad(14)},
            "leg1": {"rx": _rad(46)}, "shin1": {"rx": _rad(-50)}, "foot1": {"rx": _rad(4)},
            "leg0": {"rx": _rad(-22)}, "shin0": {"rx": _rad(-24)}, "foot0": {"rx": _rad(32)},
            "arm1": {"rx": _rad(-16), "rz": 0.0}, "forearm1": {"rx": _rad(44)},
            "arm0": {"rx": _rad(34), "rz": 0.0}, "forearm0": {"rx": _rad(34)},
        },
        # 1.00: Back to exact upright standing pose (-360 deg == 0 deg!)
        {
            "root": {"rx": _rad(-360), "ry": 0.0, "rz": 0.0},
            "body": {"rx": 0.0, "ry": 0.0},
            "head": {"rx": 0.0},
            "leg0": {"rx": 0.0}, "shin0": {"rx": 0.0}, "foot0": {"rx": 0.0},
            "leg1": {"rx": 0.0}, "shin1": {"rx": 0.0}, "foot1": {"rx": 0.0},
            "arm0": {"rx": 0.0, "rz": 0.0}, "forearm0": {"rx": 0.0},
            "arm1": {"rx": 0.0, "rz": 0.0}, "forearm1": {"rx": 0.0},
        },
    ]
    tracks = _interp_keyframes(times, kfs, num_samples=num_samples, loop=False)

    # Compute exact forward-kinematic ground contact (`root.offY`) and centered
    # forward offset (`root.offZ`, where game forward is -Z -> offZ = -offF) on
    # EVERY single sample so the character NEVER sinks into the floor!
    off_y = []
    off_z = []
    for k in range(num_samples):
        oy, of = _roll_ground_and_center(
            tracks["root"]["rx"][k],
            tracks["body"]["rx"][k],
            tracks["leg0"]["rx"][k],
            tracks["shin0"]["rx"][k],
            tracks["leg1"]["rx"][k],
            tracks["shin1"]["rx"][k],
            tracks["arm0"]["rx"][k],
            tracks["forearm0"]["rx"][k],
            tracks["arm1"]["rx"][k],
            tracks["forearm1"]["rx"][k],
        )
        # Keep exact 0 at endpoints
        if k == 0 or k == num_samples - 1:
            oy, of = 0.0, 0.0
        off_y.append(round(float(oy), 4))
        off_z.append(round(float(-of), 4))
    tracks["root"]["offY"] = off_y
    tracks["root"]["offZ"] = off_z

    return {
        "name": "dodge_roll",
        "loop": False,
        "duration": 0.56,
        "samples": num_samples,
        "tracks": tracks,
    }


def build_sprint(num_samples=24):
    """Energetic leaning-forward GW2-style sprint cycle (0.62s full 2-step loop)."""
    # 8 evenly spaced gait phases for one leg (leg1 = right), leg0 = half-cycle shifted!
    times = [0.00, 0.125, 0.25, 0.375, 0.50, 0.625, 0.75, 0.875, 1.00]
    # Leg1 (right): 0%=contact, 12.5%=down/absorb, 25%=push-off, 37.5%=flight/kick-back,
    # 50%=high knee recovery, 62.5%=drive forward, 75%=reach, 87.5%=pre-contact
    leg1_deg  = [ 36,  14, -22, -38, -14,  34,  52,  46,  36]
    shin1_deg = [-14, -34, -18, -56, -92, -74, -44, -20, -14]
    foot1_deg = [ 12,  16,  24, -22, -16,  -8,   6,  14,  12]

    # Arm1 (right, contra-lateral to leg1: back at leg1 contact, forward at leg1 push-off!)
    arm1_deg  = [-44, -18,  22,  48,  46,  18, -22, -46, -44]
    fore1_deg = [ 68,  80,  94,  98,  92,  82,  72,  66,  68]

    t_in = np.asarray(times, dtype=np.float64)
    t_out = np.linspace(0.0, 1.0, num_samples, endpoint=False)

    def fit_deg(arr):
        return CubicSpline(t_in, np.radians(arr), bc_type="periodic")(t_out)

    leg1 = fit_deg(leg1_deg)
    shin1 = np.clip(fit_deg(shin1_deg), -1.75, 0.0)
    foot1 = fit_deg(foot1_deg)
    arm1 = fit_deg(arm1_deg)
    fore1 = np.clip(fit_deg(fore1_deg), 0.1, 1.9)

    half = num_samples // 2
    leg0 = np.roll(leg1, half)
    shin0 = np.roll(shin1, half)
    foot0 = np.roll(foot1, half)
    arm0 = np.roll(arm1, half)
    fore0 = np.roll(fore1, half)

    # Pronounced forward sprint lean + double-frequency bounce + counter-twist
    phase2 = 2.0 * np.pi * t_out * 2.0
    body_rx = _rad(-19.0) + _rad(2.5) * np.sin(phase2)
    head_rx = -body_rx * 0.78
    body_ry = -0.18 * (leg1 - leg0) * 0.5

    # Exact grounded kinematics + slight energetic flight lift (+3.5 cm) at push-off apex
    off_y = np.zeros(num_samples)
    for k in range(num_samples):
        low = min(_lowest_foot_y(leg0[k], shin0[k], foot0[k]), _lowest_foot_y(leg1[k], shin1[k], foot1[k]))
        flight_lift = 0.035 * max(0.0, math.sin(phase2[k] - 0.9))
        off_y[k] = -low + flight_lift

    def rlist(a):
        return [round(float(x), 4) for x in a]

    return {
        "name": "sprint",
        "loop": True,
        "duration": 0.62,
        "samples": num_samples,
        "tracks": {
            "body": {"rx": rlist(body_rx), "ry": rlist(body_ry), "offY": rlist(off_y)},
            "head": {"rx": rlist(head_rx)},
            "leg0": {"rx": rlist(leg0)},
            "shin0": {"rx": rlist(shin0)},
            "foot0": {"rx": rlist(foot0)},
            "leg1": {"rx": rlist(leg1)},
            "shin1": {"rx": rlist(shin1)},
            "foot1": {"rx": rlist(foot1)},
            "arm0": {"rx": rlist(arm0)},
            "forearm0": {"rx": rlist(fore0)},
            "arm1": {"rx": rlist(arm1)},
            "forearm1": {"rx": rlist(fore1)},
        },
    }


def build_jump(num_samples=24):
    """Athletic takeoff -> mid-air tuck -> landing absorption (0.72s)."""
    times = [0.00, 0.14, 0.34, 0.58, 0.80, 1.00]
    kfs = [
        # 0.00: Takeoff launch (legs extending down, arms driving up)
        {
            "body": {"rx": _rad(-10), "offY": -0.04},
            "head": {"rx": _rad(8)},
            "leg1": {"rx": _rad(18)}, "shin1": {"rx": _rad(-22)}, "foot1": {"rx": _rad(-16)},
            "leg0": {"rx": _rad(-14)}, "shin0": {"rx": _rad(-12)}, "foot0": {"rx": _rad(-24)},
            "arm1": {"rx": _rad(54), "rz": _rad(12)}, "forearm1": {"rx": _rad(42)},
            "arm0": {"rx": _rad(46), "rz": _rad(-12)}, "forearm0": {"rx": _rad(38)},
        },
        # 0.14: Rising drive (lead knee lifting)
        {
            "body": {"rx": _rad(-12), "offY": 0.04},
            "head": {"rx": _rad(10)},
            "leg1": {"rx": _rad(48)}, "shin1": {"rx": _rad(-68)}, "foot1": {"rx": _rad(-14)},
            "leg0": {"rx": _rad(-16)}, "shin0": {"rx": _rad(-28)}, "foot0": {"rx": _rad(-22)},
            "arm1": {"rx": _rad(64), "rz": _rad(18)}, "forearm1": {"rx": _rad(54)},
            "arm0": {"rx": _rad(34), "rz": _rad(-18)}, "forearm0": {"rx": _rad(48)},
        },
        # 0.34: Mid-air apex tuck
        {
            "body": {"rx": _rad(-14), "offY": 0.06},
            "head": {"rx": _rad(8)},
            "leg1": {"rx": _rad(52)}, "shin1": {"rx": _rad(-74)}, "foot1": {"rx": _rad(-12)},
            "leg0": {"rx": _rad(18)}, "shin0": {"rx": _rad(-48)}, "foot0": {"rx": _rad(-18)},
            "arm1": {"rx": _rad(38), "rz": _rad(22)}, "forearm1": {"rx": _rad(52)},
            "arm0": {"rx": _rad(24), "rz": _rad(-22)}, "forearm0": {"rx": _rad(46)},
        },
        # 0.58: Descent reaching boots down
        {
            "body": {"rx": _rad(-8), "offY": 0.0},
            "head": {"rx": _rad(4)},
            "leg1": {"rx": _rad(20)}, "shin1": {"rx": _rad(-24)}, "foot1": {"rx": _rad(8)},
            "leg0": {"rx": _rad(6)}, "shin0": {"rx": _rad(-18)}, "foot0": {"rx": _rad(6)},
            "arm1": {"rx": _rad(18), "rz": _rad(16)}, "forearm1": {"rx": _rad(32)},
            "arm0": {"rx": _rad(14), "rz": _rad(-16)}, "forearm0": {"rx": _rad(28)},
        },
        # 0.80: Cushioned landing knee-bend absorption
        {
            "body": {"rx": _rad(-18), "offY": -0.10},
            "head": {"rx": _rad(12)},
            "leg1": {"rx": _rad(42)}, "shin1": {"rx": _rad(-58)}, "foot1": {"rx": _rad(16)},
            "leg0": {"rx": _rad(36)}, "shin0": {"rx": _rad(-52)}, "foot0": {"rx": _rad(16)},
            "arm1": {"rx": _rad(34), "rz": _rad(8)}, "forearm1": {"rx": _rad(38)},
            "arm0": {"rx": _rad(28), "rz": _rad(-8)}, "forearm0": {"rx": _rad(36)},
        },
        # 1.00: Standing rest
        {
            "body": {"rx": 0.0, "offY": 0.0},
            "head": {"rx": 0.0},
            "leg1": {"rx": 0.0}, "shin1": {"rx": 0.0}, "foot1": {"rx": 0.0},
            "leg0": {"rx": 0.0}, "shin0": {"rx": 0.0}, "foot0": {"rx": 0.0},
            "arm1": {"rx": 0.0, "rz": 0.0}, "forearm1": {"rx": 0.0},
            "arm0": {"rx": 0.0, "rz": 0.0}, "forearm0": {"rx": 0.0},
        },
    ]
    tracks = _interp_keyframes(times, kfs, num_samples=num_samples, loop=False)
    return {
        "name": "jump",
        "loop": False,
        "duration": 0.72,
        "samples": num_samples,
        "tracks": tracks,
    }


def build_slash(num_samples=24):
    """Snappy Guild Wars 2 one-handed diagonal combat sword slash (0.42s)."""
    times = [0.00, 0.22, 0.48, 0.68, 1.00]
    kfs = [
        # 0.00: Ready stance
        {
            "body": {"rx": 0.0, "ry": 0.0, "offY": 0.0},
            "head": {"rx": 0.0, "ry": 0.0},
            "leg0": {"rx": 0.0}, "shin0": {"rx": 0.0}, "foot0": {"rx": 0.0},
            "leg1": {"rx": 0.0}, "shin1": {"rx": 0.0}, "foot1": {"rx": 0.0},
            "arm0": {"rx": 0.0, "rz": 0.0}, "forearm0": {"rx": 0.0},
            "arm1": {"rx": 0.0, "ry": 0.0, "rz": 0.0}, "forearm1": {"rx": 0.0},
        },
        # 0.22: Snappy coil windup (torso twisted right, right arm cocked high & back)
        {
            "body": {"rx": _rad(-6), "ry": _rad(-28), "offY": -0.03},
            "head": {"rx": _rad(4), "ry": _rad(22)},
            "leg1": {"rx": _rad(-10)}, "shin1": {"rx": _rad(-16)}, "foot1": {"rx": _rad(14)},
            "leg0": {"rx": _rad(20)}, "shin0": {"rx": _rad(-26)}, "foot0": {"rx": _rad(6)},
            "arm1": {"rx": _rad(138), "ry": _rad(-18), "rz": _rad(24)}, "forearm1": {"rx": _rad(46)},
            "arm0": {"rx": _rad(32), "rz": _rad(-12)}, "forearm0": {"rx": _rad(58)},
        },
        # 0.48: Explosive diagonal slash across & down with forward lunge
        {
            "body": {"rx": _rad(-18), "ry": _rad(34), "offY": -0.05},
            "head": {"rx": _rad(12), "ry": _rad(-24)},
            "leg1": {"rx": _rad(30)}, "shin1": {"rx": _rad(-38)}, "foot1": {"rx": _rad(8)},
            "leg0": {"rx": _rad(-20)}, "shin0": {"rx": _rad(-16)}, "foot0": {"rx": _rad(26)},
            "arm1": {"rx": _rad(14), "ry": _rad(32), "rz": _rad(-18)}, "forearm1": {"rx": _rad(20)},
            "arm0": {"rx": _rad(-34), "rz": _rad(-18)}, "forearm0": {"rx": _rad(42)},
        },
        # 0.68: Crisp follow-through hold
        {
            "body": {"rx": _rad(-15), "ry": _rad(30), "offY": -0.04},
            "head": {"rx": _rad(10), "ry": _rad(-20)},
            "leg1": {"rx": _rad(26)}, "shin1": {"rx": _rad(-32)}, "foot1": {"rx": _rad(6)},
            "leg0": {"rx": _rad(-16)}, "shin0": {"rx": _rad(-14)}, "foot0": {"rx": _rad(22)},
            "arm1": {"rx": _rad(-12), "ry": _rad(26), "rz": _rad(-14)}, "forearm1": {"rx": _rad(26)},
            "arm0": {"rx": _rad(-28), "rz": _rad(-14)}, "forearm0": {"rx": _rad(38)},
        },
        # 1.00: Smooth recovery to rest
        {
            "body": {"rx": 0.0, "ry": 0.0, "offY": 0.0},
            "head": {"rx": 0.0, "ry": 0.0},
            "leg0": {"rx": 0.0}, "shin0": {"rx": 0.0}, "foot0": {"rx": 0.0},
            "leg1": {"rx": 0.0}, "shin1": {"rx": 0.0}, "foot1": {"rx": 0.0},
            "arm0": {"rx": 0.0, "rz": 0.0}, "forearm0": {"rx": 0.0},
            "arm1": {"rx": 0.0, "ry": 0.0, "rz": 0.0}, "forearm1": {"rx": 0.0},
        },
    ]
    tracks = _interp_keyframes(times, kfs, num_samples=num_samples, loop=False)
    return {
        "name": "slash",
        "loop": False,
        "duration": 0.42,
        "samples": num_samples,
        "tracks": tracks,
    }


def main():
    out_dir = sys.argv[1] if len(sys.argv) > 1 else "assets/animations"
    os.makedirs(out_dir, exist_ok=True)
    clips = [
        ("player_dodge_roll.json", build_dodge_roll()),
        ("player_sprint.json", build_sprint()),
        ("player_jump.json", build_jump()),
        ("player_slash.json", build_slash()),
    ]
    for fname, clip in clips:
        path = os.path.join(out_dir, fname)
        with open(path, "w", encoding="utf-8") as f:
            json.dump(clip, f, indent=2)
        print(f"[author] Wrote {path} ({clip['duration']}s, loop={clip['loop']}, {clip['samples']} samples)")


if __name__ == "__main__":
    main()
