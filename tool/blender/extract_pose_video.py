#!/usr/bin/env python3
"""Extract smooth articulated rig animations from a side-profile video.

Uses MediaPipe Pose Landmarker (Heavy) + swap-free stance/swing cycle stitching
+ periodic cubic spline interpolation (scipy) + forward-kinematic ground contact
to convert a side-view character video (e.g., generated in Google Flow) into a
compact, engine-ready JSON keyframe clip (`assets/animations/*.json`) usable by
both Blender (`build_player.py`) and the Dart runtime (`RigClip` / `RigAnimator`).

Coordinate convention (identical in Blender & flutter_scene RigPart):
  +rx = swing downward limb forward (thigh/arm forward, elbow bend, foot toe-up)
  -rx = swing downward limb backward (knee bend, foot toe-down, torso lean forward)
"""

import argparse
import json
import math
import os

import cv2
import mediapipe as mp
import numpy as np
from mediapipe.tasks import python as mp_python
from mediapipe.tasks.python import vision as mp_vision
from scipy.interpolate import CubicSpline
from scipy.signal import savgol_filter


# MediaPipe Pose 33 landmark indices
L_EAR = 7
R_EAR = 8
L_SHOULDER = 11
R_SHOULDER = 12
L_ELBOW = 13
R_ELBOW = 14
L_WRIST = 15
R_WRIST = 16
L_HIP = 23
R_HIP = 24
L_KNEE = 25
R_KNEE = 26
L_ANKLE = 27
R_ANKLE = 28
L_HEEL = 29
R_HEEL = 30
L_TOE = 31
R_TOE = 32


def down_angle(p0, p1):
    """Sagittal angle from straight-down (+v) toward forward (+u), in radians."""
    du = float(p1[0] - p0[0])
    dv = float(p1[1] - p0[1])
    return math.atan2(du, dv)


def up_angle(p0, p1):
    """Sagittal angle from straight-up (-v) toward forward (+u), in radians."""
    du = float(p1[0] - p0[0])
    dv = float(p0[1] - p1[1])
    return math.atan2(du, dv)


def extract_raw_landmarks(video_path, model_path):
    cap = cv2.VideoCapture(video_path)
    if not cap.isOpened():
        raise RuntimeError(f"Could not open video: {video_path}")
    fps = cap.get(cv2.CAP_PROP_FPS) or 24.0
    width = int(cap.get(cv2.CAP_PROP_FRAME_WIDTH))
    height = int(cap.get(cv2.CAP_PROP_FRAME_HEIGHT))

    frames = []
    while True:
        ok, bgr = cap.read()
        if not ok:
            break
        frames.append(bgr)
    cap.release()
    if not frames:
        raise RuntimeError(f"No frames read from {video_path}")

    # Detect character bounding box from frame 0 against studio grey border
    f0 = frames[0].astype(np.float32)
    border = np.concatenate([f0[0, :, :], f0[:, 0, :], f0[:, -1, :]], axis=0)
    bg_color = np.median(border, axis=0)
    diff = np.linalg.norm(f0 - bg_color, axis=2)
    ys, xs = np.where(diff > 18.0)
    if len(xs) > 100:
        cx = int(np.median(xs))
        char_h = max(120, int(np.percentile(ys, 99) - np.percentile(ys, 1)))
        pad = int(char_h * 0.45)
        x0 = max(0, cx - int(char_h * 0.65))
        x1 = min(width, cx + int(char_h * 0.65))
        y0 = max(0, int(np.percentile(ys, 1)) - int(pad * 0.45))
        y1 = min(height, int(np.percentile(ys, 99)) + int(pad * 0.35))
    else:
        x0, y0, x1, y1 = int(width * 0.25), 0, int(width * 0.75), height
        char_h = int(height * 0.65)

    roi_w = x1 - x0
    roi_h = y1 - y0
    print(f"[extract] Video {width}x{height} @ {fps:.2f}fps, {len(frames)} frames; ROI=({x0},{y0})-({x1},{y1}), char_h~{char_h}px")

    base_options = mp_python.BaseOptions(model_asset_path=model_path)
    options = mp_vision.PoseLandmarkerOptions(
        base_options=base_options,
        running_mode=mp_vision.RunningMode.VIDEO,
        num_poses=1,
        min_pose_detection_confidence=0.2,
        min_pose_presence_confidence=0.2,
        min_tracking_confidence=0.2,
    )

    landmarks_px = []
    with mp_vision.PoseLandmarker.create_from_options(options) as landmarker:
        for idx, bgr in enumerate(frames):
            crop = cv2.cvtColor(bgr[y0:y1, x0:x1], cv2.COLOR_BGR2RGB)
            mp_img = mp.Image(image_format=mp.ImageFormat.SRGB, data=crop)
            ts_ms = int(round((idx / fps) * 1000.0))
            res = landmarker.detect_for_video(mp_img, ts_ms)
            if res.pose_landmarks and len(res.pose_landmarks) > 0:
                pts = np.zeros((33, 4), dtype=np.float64)
                for j, lm in enumerate(res.pose_landmarks[0]):
                    pts[j, 0] = x0 + lm.x * roi_w
                    pts[j, 1] = y0 + lm.y * roi_h
                    pts[j, 2] = lm.z * roi_w
                    pts[j, 3] = lm.visibility
                landmarks_px.append(pts)
            else:
                landmarks_px.append(landmarks_px[-1].copy() if landmarks_px else np.zeros((33, 4)))

    return frames, np.array(landmarks_px), fps, char_h


def fit_periodic_curve(values, num_samples=24, keyframe_count=12):
    """Downsample a 1-cycle signal to `keyframe_count` control points and fit a
    C2 periodic cubic spline (`scipy`), evaluating `num_samples` uniform phases."""
    y = np.asarray(values, dtype=np.float64)
    m = len(y)
    if m >= 7:
        w = 7 if m >= 9 else 5
        y = savgol_filter(y, w, 2, mode="wrap")

    seam = y[-1] - y[0]
    t_orig = np.linspace(0.0, 1.0, m, endpoint=True)
    y_per = y - seam * t_orig
    y_per[-1] = y_per[0]

    t_kf = np.linspace(0.0, 1.0, keyframe_count + 1, endpoint=True)
    y_kf = np.interp(t_kf, t_orig, y_per)
    y_kf[-1] = y_kf[0]

    cs = CubicSpline(t_kf, y_kf, bc_type="periodic")
    t_out = np.linspace(0.0, 1.0, num_samples, endpoint=False)
    return cs(t_out)


def compute_lowest_foot_y(leg_rx, shin_rx, foot_rx):
    """Exact 2D sagittal forward kinematics of the Explorer boot sole (world Y).

    Rig dimensions (matching tool/blender/build_player.py):
      hip_y = 0.66
      knee offset from hip = (z_fwd=+0.008, y=-0.31)
      ankle offset from knee = (z_fwd=-0.004, y=-0.27)
      boot sole corners from ankle: heel=(z_fwd=-0.085, y=-0.08), toe=(z_fwd=+0.155, y=-0.08)
    """
    def rot(fwd, up, a):
        # +a rotates downward (0, -1) toward forward (+1, 0):
        # fwd' = fwd*cos(a) - up*sin(a)
        # up'  = fwd*sin(a) + up*cos(a)
        ca, sa = math.cos(a), math.sin(a)
        return (fwd * ca - up * sa, fwd * sa + up * ca)

    # Hip -> knee
    _, ky = rot(0.008, -0.31, leg_rx)
    # Knee -> ankle (accumulated angle leg_rx + shin_rx)
    a_shin = leg_rx + shin_rx
    _, ay = rot(-0.004, -0.27, a_shin)
    ankle_y = 0.66 + ky + ay

    # Ankle -> heel & toe corners of the boot sole
    a_foot = a_shin + foot_rx
    _, hy = rot(-0.085, -0.08, a_foot)
    _, ty = rot(0.155, -0.08, a_foot)
    return min(ankle_y + hy, ankle_y + ty)


def extract_walk_clip_from_landmarks(lm_px, fps, num_samples=24, keyframe_count=12):
    """Extract a swap-free, biomechanically grounded 1-cycle bipedal walk clip.

    Because the near-side arm (`R_SHOULDER -> R_ELBOW -> R_WRIST`) is completely
    unoccluded on a 90-deg right-facing profile, we use its clean sinusoidal
    swing to detect the exact full stride period `T` and anchor a swap-free
    half-cycle window `[h0 .. h1]` where one MediaPipe leg cleanly executes the
    full stance phase while the other executes the full swing phase!
    """
    n = len(lm_px)

    r_thigh = np.zeros(n)
    l_thigh = np.zeros(n)
    r_shin = np.zeros(n)
    l_shin = np.zeros(n)
    r_foot = np.zeros(n)
    l_foot = np.zeros(n)
    r_arm_w = np.zeros(n)
    r_fore_w = np.zeros(n)
    torso_rx = np.zeros(n)

    for t in range(n):
        p = lm_px[t]
        hip_mid = 0.5 * (p[L_HIP, :2] + p[R_HIP, :2])
        sho_mid = 0.5 * (p[L_SHOULDER, :2] + p[R_SHOULDER, :2])
        torso_rx[t] = -up_angle(hip_mid, sho_mid)

        rt = down_angle(p[R_HIP, :2], p[R_KNEE, :2])
        lt = down_angle(p[L_HIP, :2], p[L_KNEE, :2])
        rs_w = down_angle(p[R_KNEE, :2], p[R_ANKLE, :2])
        ls_w = down_angle(p[L_KNEE, :2], p[L_ANKLE, :2])
        rf_w = down_angle(p[R_HEEL, :2], p[R_TOE, :2]) - math.pi / 2.0
        lf_w = down_angle(p[L_HEEL, :2], p[L_TOE, :2]) - math.pi / 2.0

        r_thigh[t] = rt
        l_thigh[t] = lt
        r_shin[t] = np.clip(rs_w - rt, -1.65, 0.0)
        l_shin[t] = np.clip(ls_w - lt, -1.65, 0.0)
        r_foot[t] = np.clip(rf_w - (rt + r_shin[t]), -0.55, 0.45)
        l_foot[t] = np.clip(lf_w - (lt + l_shin[t]), -0.55, 0.45)

        r_arm_w[t] = down_angle(p[R_SHOULDER, :2], p[R_ELBOW, :2])
        r_fore_w[t] = down_angle(p[R_ELBOW, :2], p[R_WRIST, :2])

    rest_torso = float(np.median(torso_rx[:3]))
    torso_rx = np.clip(torso_rx - rest_torso, -0.35, 0.15)
    r_arm = r_arm_w - torso_rx
    r_fore = np.clip(r_fore_w - (torso_rx + r_arm), 0.04, 1.65)

    # Locate the cleanest half-cycle where the two legs stay cleanly separated
    # (no MediaPipe label jump): detect where near-arm crosses 0 going positive
    # (swinging forward) to next zero-crossing going negative!
    arm_smooth = savgol_filter(r_arm, 9, 2)
    lo, hi = int(n * 0.20), int(n * 0.85)
    up_cross = [t for t in range(lo, hi) if arm_smooth[t - 1] <= 0.0 and arm_smooth[t] > 0.0]
    dn_cross = [t for t in range(lo, hi) if arm_smooth[t - 1] >= 0.0 and arm_smooth[t] < 0.0]

    # Find best half-cycle [h0 .. h1] where near arm is positive (forward) and
    # the two leg tracks have smooth continuity (no label jump inside [h0..h1])
    best_half = None
    for a in up_cross:
        for b in dn_cross:
            span = b - a
            if 10 <= span <= 26:
                # Score by smoothness of BOTH leg thigh curves inside [a..b]
                max_jump = max(
                    float(np.max(np.abs(np.diff(r_thigh[a : b + 1])))),
                    float(np.max(np.abs(np.diff(l_thigh[a : b + 1])))),
                )
                amp = float(np.max(arm_smooth[a : b + 1]))
                score = amp - 1.5 * max_jump
                if best_half is None or score > best_half[0]:
                    best_half = (score, a, b)

    if best_half is not None:
        _, h0, h1 = best_half
    else:
        h0, h1 = int(n * 0.54), int(n * 0.72)

    half_len = h1 - h0
    # Extend h1 by ~3 frames if needed so the swing leg completes forward reach
    # right up to where the stance leg started at h0!
    best_seam = None
    for cand_end in range(max(h0 + 11, h1 - 2), min(n - 3, h1 + 5)):
        # At cand_end, swing leg (r) should match stance leg (l) at h0, and vice versa
        err = abs(r_thigh[cand_end] - l_thigh[h0]) + 0.5 * abs(r_shin[cand_end] - l_shin[h0])
        err += abs(l_thigh[cand_end] - r_thigh[h0]) + 0.5 * abs(l_shin[cand_end] - r_shin[h0])
        if best_seam is None or err < best_seam[0]:
            best_seam = (err, cand_end)
    if best_seam is not None:
        h1 = best_seam[1]

    half_frames = h1 - h0
    full_duration = (2 * half_frames) / fps
    print(f"[extract] Clean half-cycle window: frames [{h0} .. {h1}] ({half_frames}f -> full 2-step cycle = {2*half_frames}f = {full_duration:.3f}s)")

    # Determine which MediaPipe leg is stance (starts forward > 0) vs swing (starts back <= 0) at h0
    if l_thigh[h0] >= r_thigh[h0]:
        stance_th, stance_sh, stance_ft = l_thigh[h0 : h1 + 1], l_shin[h0 : h1 + 1], l_foot[h0 : h1 + 1]
        swing_th, swing_sh, swing_ft = r_thigh[h0 : h1 + 1], r_shin[h0 : h1 + 1], r_foot[h0 : h1 + 1]
    else:
        stance_th, stance_sh, stance_ft = r_thigh[h0 : h1 + 1], r_shin[h0 : h1 + 1], r_foot[h0 : h1 + 1]
        swing_th, swing_sh, swing_ft = l_thigh[h0 : h1 + 1], l_shin[h0 : h1 + 1], l_foot[h0 : h1 + 1]

    # Stitch 1 full leg cycle: [stance (0..50%), swing (50..100%)] -> ZERO swaps!
    # Exclude duplicate midpoint vertex
    full_thigh = np.concatenate([stance_th[:-1], swing_th])
    full_shin = np.concatenate([stance_sh[:-1], swing_sh])
    full_foot = np.concatenate([stance_ft[:-1], swing_ft])

    # Fit smooth periodic cubic splines
    leg1_rx = fit_periodic_curve(full_thigh, num_samples=num_samples, keyframe_count=keyframe_count)
    shin1_rx = np.clip(fit_periodic_curve(full_shin, num_samples=num_samples, keyframe_count=keyframe_count), -1.65, 0.0)
    foot1_rx = np.clip(fit_periodic_curve(full_foot, num_samples=num_samples, keyframe_count=keyframe_count), -0.55, 0.45)

    half = num_samples // 2
    leg0_rx = np.roll(leg1_rx, half)
    shin0_rx = np.roll(shin1_rx, half)
    foot0_rx = np.roll(foot1_rx, half)

    # Extract full-cycle arm swing centered around [h0 .. h0 + 2*half_frames] (or [h0 - half_frames .. h1])
    a_start = max(2, h0 - half_frames)
    a_end = min(n - 2, a_start + 2 * half_frames)
    raw_arm = r_arm[a_start : a_end + 1]
    raw_fore = r_fore[a_start : a_end + 1]
    arm_fit = fit_periodic_curve(raw_arm, num_samples=num_samples, keyframe_count=keyframe_count)
    fore_fit = np.clip(fit_periodic_curve(raw_fore, num_samples=num_samples, keyframe_count=keyframe_count), 0.04, 1.55)

    # Phase-align arm1 so arm1 is strictly contra-lateral to leg1 (arm1 max back when leg1 max forward)
    leg1_peak = int(np.argmax(leg1_rx))
    arm_min = int(np.argmin(arm_fit))
    shift = (leg1_peak - arm_min) % num_samples
    arm1_rx = np.roll(arm_fit, shift)
    forearm1_rx = np.roll(fore_fit, shift)
    arm0_rx = np.roll(arm1_rx, half)
    forearm0_rx = np.roll(forearm1_rx, half)

    # Torso forward lean & counter-twist (2x per stride for lean bob, 1x for yaw)
    raw_torso = torso_rx[a_start : a_end + 1]
    body_rx_raw = fit_periodic_curve(raw_torso, num_samples=num_samples, keyframe_count=8)
    body_rx = 0.5 * (body_rx_raw + np.roll(body_rx_raw, half))
    head_rx = -body_rx * 0.72
    body_ry = -0.16 * (leg1_rx - leg0_rx) * 0.5

    # Exact forward-kinematic ground contact: shift hips vertically on every
    # sample so the lowest planted boot sole rests flush on y = 0.000!
    raw_off_y = np.zeros(num_samples)
    for k in range(num_samples):
        low0 = compute_lowest_foot_y(leg0_rx[k], shin0_rx[k], foot0_rx[k])
        low1 = compute_lowest_foot_y(leg1_rx[k], shin1_rx[k], foot1_rx[k])
        lowest = min(low0, low1)
        raw_off_y[k] = -lowest
    # Smooth slightly with periodic filter to remove any tiny heel/toe corner kink
    body_off_y = fit_periodic_curve(np.append(raw_off_y, raw_off_y[0]), num_samples=num_samples, keyframe_count=12)

    tracks = {
        "body": {
            "rx": [round(float(x), 4) for x in body_rx],
            "ry": [round(float(x), 4) for x in body_ry],
            "offY": [round(float(x), 4) for x in body_off_y],
        },
        "head": {"rx": [round(float(x), 4) for x in head_rx]},
        "leg0": {"rx": [round(float(x), 4) for x in leg0_rx]},
        "shin0": {"rx": [round(float(x), 4) for x in shin0_rx]},
        "foot0": {"rx": [round(float(x), 4) for x in foot0_rx]},
        "leg1": {"rx": [round(float(x), 4) for x in leg1_rx]},
        "shin1": {"rx": [round(float(x), 4) for x in shin1_rx]},
        "foot1": {"rx": [round(float(x), 4) for x in foot1_rx]},
        "arm0": {"rx": [round(float(x), 4) for x in arm0_rx]},
        "forearm0": {"rx": [round(float(x), 4) for x in forearm0_rx]},
        "arm1": {"rx": [round(float(x), 4) for x in arm1_rx]},
        "forearm1": {"rx": [round(float(x), 4) for x in forearm1_rx]},
    }

    print("\n[extract] Extracted swap-free 1-cycle joint ranges:")
    for part, props in tracks.items():
        summary = []
        for prop, arr in props.items():
            lo_v, hi_v = min(arr), max(arr)
            if prop == "offY":
                summary.append(f"{prop}=[{lo_v*100:+.1f}, {hi_v*100:+.1f}]cm")
            else:
                summary.append(f"{prop}=[{math.degrees(lo_v):+.1f}, {math.degrees(hi_v):+.1f}]deg")
        print(f"  {part:10s}: " + ", ".join(summary))

    # Print key gait phases for verification (0%, 25%, 50%, 75%)
    print("\n[extract] Key gait phase sanity check (leg1 / shin1 / foot1 / arm1 / offY):")
    for idx in (0, 3, 6, 9, 12, 15, 18, 21):
        pct = int(round(100 * idx / num_samples))
        print(
            f"  {pct:3d}%: leg1={math.degrees(leg1_rx[idx]):+5.1f}  shin1={math.degrees(shin1_rx[idx]):+5.1f}  "
            f"foot1={math.degrees(foot1_rx[idx]):+5.1f}  arm1={math.degrees(arm1_rx[idx]):+5.1f}  "
            f"fore1={math.degrees(forearm1_rx[idx]):+5.1f}  offY={body_off_y[idx]*100:+.1f}cm"
        )

    return {
        "name": "walk",
        "loop": True,
        "duration": round(float(full_duration), 4),
        "samples": num_samples,
        "source_video": "",
        "source_window_frames": [int(h0), int(h1)],
        "source_fps": round(float(fps), 3),
        "tracks": tracks,
    }, h0, h1


def render_overlay_sheet(frames, lm_px, f0, f1, out_png):
    """Render an 8-tile skeleton-overlay contact sheet over the clean half-cycle."""
    indices = np.linspace(f0, f1, 8, dtype=int)
    tiles = []
    h, w = frames[0].shape[:2]
    cx = int(np.median(lm_px[f0:f1, R_HIP, 0]))
    crop_w, crop_h = 420, 560
    x0 = max(0, min(w - crop_w, cx - crop_w // 2))
    y0 = max(0, min(h - crop_h, int(np.median(lm_px[f0:f1, R_HIP, 1])) - crop_h // 2))

    bones_near = [
        (R_HIP, R_KNEE),
        (R_KNEE, R_ANKLE),
        (R_ANKLE, R_HEEL),
        (R_HEEL, R_TOE),
        (R_SHOULDER, R_ELBOW),
        (R_ELBOW, R_WRIST),
        (R_HIP, R_SHOULDER),
    ]
    bones_far = [
        (L_HIP, L_KNEE),
        (L_KNEE, L_ANKLE),
        (L_SHOULDER, L_ELBOW),
        (L_ELBOW, L_WRIST),
    ]

    for k, idx in enumerate(indices):
        img = frames[idx][y0 : y0 + crop_h, x0 : x0 + crop_w].copy()
        p = lm_px[idx]
        for a, b in bones_far:
            pa = (int(p[a, 0] - x0), int(p[a, 1] - y0))
            pb = (int(p[b, 0] - x0), int(p[b, 1] - y0))
            cv2.line(img, pa, pb, (255, 160, 40), 2, cv2.LINE_AA)
        for a, b in bones_near:
            pa = (int(p[a, 0] - x0), int(p[a, 1] - y0))
            pb = (int(p[b, 0] - x0), int(p[b, 1] - y0))
            cv2.line(img, pa, pb, (0, 240, 80), 3, cv2.LINE_AA)
            cv2.circle(img, pa, 5, (0, 255, 255), -1)
            cv2.circle(img, pb, 5, (0, 255, 255), -1)
        label = f"f{idx} ({int(round(50 * k / 7))}%)"
        cv2.putText(img, label, (10, 28), cv2.FONT_HERSHEY_SIMPLEX, 0.7, (20, 20, 20), 3, cv2.LINE_AA)
        cv2.putText(img, label, (10, 28), cv2.FONT_HERSHEY_SIMPLEX, 0.7, (255, 240, 80), 1, cv2.LINE_AA)
        tiles.append(cv2.resize(img, (280, 373)))

    rows = [np.hstack(tiles[r * 4 : (r + 1) * 4]) for r in range(2)]
    sheet = np.vstack(rows)
    os.makedirs(os.path.dirname(os.path.abspath(out_png)), exist_ok=True)
    cv2.imwrite(out_png, sheet)
    print(f"[extract] Saved skeleton overlay sheet -> {out_png}")


def main():
    ap = argparse.ArgumentParser(description="Extract smooth rig animation keyframes from side-profile video")
    ap.add_argument("--video", required=True, help="Path to input .mp4 video")
    ap.add_argument("--model", required=True, help="Path to pose_landmarker_heavy.task")
    ap.add_argument("--out", required=True, help="Output JSON animation file")
    ap.add_argument("--overlay", default=None, help="Optional skeleton overlay contact sheet PNG")
    ap.add_argument("--samples", type=int, default=24, help="Output interpolated samples per cycle")
    ap.add_argument("--keyframes", type=int, default=12, help="Spline control keyframes sampled across cycle")
    args = ap.parse_args()

    frames, lm_px, fps, _ = extract_raw_landmarks(args.video, args.model)
    clip, h0, h1 = extract_walk_clip_from_landmarks(
        lm_px,
        fps,
        num_samples=args.samples,
        keyframe_count=args.keyframes,
    )
    clip["source_video"] = os.path.basename(args.video)

    os.makedirs(os.path.dirname(os.path.abspath(args.out)), exist_ok=True)
    with open(args.out, "w", encoding="utf-8") as f:
        json.dump(clip, f, indent=2)
    print(f"[extract] Wrote animation clip -> {args.out}")

    if args.overlay:
        render_overlay_sheet(frames, lm_px, h0, h1, args.overlay)


if __name__ == "__main__":
    main()
