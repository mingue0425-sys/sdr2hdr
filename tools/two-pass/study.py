"""Causal scene control (now) against two-pass, shot-bounded smoothing.

Reads a pass-1 dump (pass1_dump.py), builds parameter tracks for each method,
and measures on the V4 tone curve for calibrated-v10 and calibrated-v5:
- cut error: how far the rendered curve is from the new shot's settled curve
  on the cut frame and the frames after it (true cuts, checked by eye),
- pumping: frame-to-frame curve change inside shots,
- events: a fade through black, a one-frame flash and an exposure ramp put
  onto a steady real shot, measured before, during and after the event.

Usage: python3 -I study.py PASS1.npz OUT_DIR [--truth 55,120,...]
Writes OUT_DIR/results.json and SVG plots.
"""
import argparse
import json
import os
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import twopass as tp  # noqa: E402
import svgplot  # noqa: E402

PRESETS = (tp.V10, tp.V5)


def targets_from(points_codes, hist, gains=None):
    """144-point targets (production) and full-frame targets (pass 1)."""
    n = len(points_codes)
    lin = tp.luma_code_to_linear(points_codes.reshape(n, -1))
    if gains is not None:
        lin = np.clip(lin * np.asarray(gains)[:, None], 0, 1)
    pts = tp.Targets.from_linear(lin)
    dense = tp.Targets.from_histogram(hist, gains)
    return pts, dense


def make_tracks(pts, dense, preset, fps, shots):
    return {
        "now (144 points, 1-frame wait, causal)": tp.causal_track(pts, preset.stability, fps, delay=1),
        "now, stability read as documented (alpha 1 - s)": tp.causal_track(pts, preset.stability, fps, delay=1, documented_alpha=True),
        "pass-1 stats, causal, no wait": tp.causal_track(pts, preset.stability, fps, delay=0),
        "dense stats, causal, no wait": tp.causal_track(dense, preset.stability, fps, delay=0),
        "two-pass 144 points, 0.25 s": tp.two_pass_track(pts, shots, fps, 0.25),
        "two-pass dense, 0.1 s": tp.two_pass_track(dense, shots, fps, 0.10),
        "two-pass dense, 0.25 s": tp.two_pass_track(dense, shots, fps, 0.25),
        "two-pass dense, 0.5 s": tp.two_pass_track(dense, shots, fps, 0.50),
        "two-pass dense, 0.25 s, bilateral 0.25 stop": tp.two_pass_track(dense, shots, fps, 0.25, bilateral_stops=0.25),
        "two-pass dense, 0.5 s, bilateral 0.25 stop": tp.two_pass_track(dense, shots, fps, 0.50, bilateral_stops=0.25),
        "two-pass dense, 0.5 s, bilateral 0.5 stop": tp.two_pass_track(dense, shots, fps, 0.50, bilateral_stops=0.5),
        "shot constant (dense median)": tp.shot_constant_track(dense, shots),
    }


def settled_reference(dense, truth, n, fps):
    """Curve parameters each true shot settles to: the median of the dense,
    instantaneous targets over its first 0.2 s (at least 1 frame)."""
    shots = tp.shots_from_cuts(n, truth)
    m, f, t = np.empty(n), np.empty(n), np.empty(n)
    span = max(1, int(round(0.2 * fps)))
    for a, b in shots:
        hi = min(b, a + span)
        m[a:b] = np.median(dense.mean[a:hi])
        f[a:b] = np.median(dense.floor[a:hi])
        t[a:b] = np.median(dense.top[a:hi])
    return tp.Track(tp.adaptation_of(m), f, np.maximum(t, f + 0.025), np.ones(n, bool))


def instantaneous(dense, n):
    return tp.Track(tp.adaptation_of(dense.mean), dense.floor,
                    np.maximum(dense.top, dense.floor + 0.025), np.ones(n, bool))

# ---------------------------------------------------------------- events

def gain_codes(codes, gains):
    """Apply a linear-light gain per frame to 8-bit limited-range luma codes."""
    lin = tp.luma_code_to_linear(codes)
    shape = (-1,) + (1,) * (lin.ndim - 1)
    lin = np.clip(lin * gains.reshape(shape), 0, 1)
    s = np.where(lin < 0.018, lin * 4.5, 1.099 * lin ** 0.45 - 0.099)
    return 16 + 219 * s


def event_sequences(points, cells, start, length, fps):
    """Real frames [start, start+length) with photometric events laid on them;
    returns {name: (gains, cells, (event_start, event_end))} relative frames.
    Statistics take the gain exactly (in linear light); the cell means used by
    the cut test take it approximately (on the mean code)."""
    c = cells[start:start + length].astype(np.float32)
    out = {}
    e0 = length // 2 - int(0.6 * fps)
    ramp = int(0.5 * fps)
    hold = int(0.2 * fps)
    g = np.ones(length)
    g[e0:e0 + ramp] = np.linspace(1, 0.002, ramp)
    g[e0 + ramp:e0 + ramp + hold] = 0.002
    g[e0 + ramp + hold:e0 + 2 * ramp + hold] = np.linspace(0.002, 1, ramp)
    out["fade through black (0.5 s out, 0.2 s black, 0.5 s in)"] = (
        g, gain_codes(c, g), (e0, e0 + 2 * ramp + hold))
    g = np.ones(length)
    g[length // 2] = 3.0
    out["one-frame flash (x3 linear)"] = (g, gain_codes(c, g), (length // 2, length // 2 + 1))
    g = np.ones(length)
    r = int(1.0 * fps)
    g[e0:e0 + r] = np.exp2(np.linspace(0, -1.5, r))
    g[e0 + r:] = np.exp2(-1.5)
    out["exposure ramp (-1.5 stops over 1 s)"] = (g, gain_codes(c, g), (e0, e0 + r))
    return out


def event_study(points, cells, hist, start, length, fps):
    results = {}
    seqs = event_sequences(points, cells, start, length, fps)
    plots = {}
    for name, (g, c, (a, b)) in seqs.items():
        n = len(g)
        pts, dense = targets_from(points[start:start + length], hist[start:start + length], g)
        means = dense.mean
        cuts, _, _ = tp.detect_cuts(c, means)
        shots = tp.shots_from_cuts(n, cuts)
        res = {"detected_cuts": cuts.tolist(), "event_frames": [int(a), int(b)]}
        w = int(0.5 * fps)
        for preset in PRESETS:
            ref = tp.curve_log2(instantaneous(dense, n), preset)
            per = {}
            tracks = make_tracks(pts, dense, preset, fps, shots)
            for mname, tr in tracks.items():
                cv = tp.curve_log2(tr, preset)
                e = np.abs(cv - ref).max(axis=1) * 1000
                per[mname] = {
                    "before_max_mstops": float(e[max(0, a - w):a].max()),
                    "during_mean_mstops": float(e[a:b].mean()),
                    "after_max_mstops": float(e[b:min(n, b + w)].max()) if b < n else 0.0,
                }
            res[preset.name] = per
            if preset is tp.V5:
                plots[name] = (a, b, ref, {k: tp.curve_log2(v, preset) for k, v in tracks.items()})
        results[name] = res
    return results, plots


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("pass1")
    ap.add_argument("out")
    ap.add_argument("--truth", default="55,120,170,215,278,574,724,909,1152,2221,2677,2767,2846,2992")
    ap.add_argument("--steady", default="1536,500", help="start,length of a steady shot for events")
    a = ap.parse_args(argv)
    os.makedirs(a.out, exist_ok=True)
    d = np.load(a.pass1)
    fps = float(d["fps"])
    points, cells = d["points"], d["cells"]
    n = len(points)
    truth = np.array([int(x) for x in a.truth.split(",")])
    hist = d["hist"]
    pts, dense = targets_from(points, hist)
    cuts, shares, gains = tp.detect_cuts(cells, dense.mean)
    shots = tp.shots_from_cuts(n, cuts)
    tset = set(truth.tolist())
    found = [int(c) for c in cuts if c in tset]
    results = {
        "clip": {"frames": n, "fps": fps, "width": int(d["width"]), "height": int(d["height"])},
        "cut_detection": {
            "truth": truth.tolist(), "detected": cuts.tolist(),
            "found": found, "missed": sorted(tset - set(found)),
            "false": [int(c) for c in cuts if c not in tset],
            "production_mean_ratio_rule": [int(i) for i in
                                           np.where(np.abs(np.diff(np.log2(pts.mean))) > 1.25)[0] + 1],
        },
        "presets": {},
    }
    timeline = {}
    for preset in PRESETS:
        ref = tp.curve_log2(settled_reference(dense, truth, n, fps), preset)
        tracks = make_tracks(pts, dense, preset, fps, shots)
        per = {}
        curves = {}
        for name, tr in tracks.items():
            cv = tp.curve_log2(tr, preset)
            curves[name] = cv
            per[name] = {
                "cut": tp.cut_error(cv, ref, truth, n),
                "pumping": tp.pumping(cv, truth, n),
            }
        # how much the scene state can move the curve at all for this preset
        lo = tp.Track(np.full(1, 1.06), np.full(1, 0.001), np.full(1, 0.026), np.ones(1, bool))
        hi = tp.Track(np.full(1, 0.90), np.full(1, 0.20), np.full(1, 0.60), np.ones(1, bool))
        span = np.abs(tp.curve_log2(lo, preset) - tp.curve_log2(hi, preset)).max() * 1000
        results["presets"][preset.name] = {"curve_range_of_scene_state_mstops": float(span), "methods": per}
        timeline[preset.name] = curves
    ev, ev_plots = event_study(points, cells, hist, *[int(x) for x in a.steady.split(",")], fps)
    results["events"] = ev
    with open(os.path.join(a.out, "results.json"), "w") as f:
        json.dump(results, f, indent=1)

    # plots: output at two input levels over time, around cuts and the fade-in
    keep = ["now (144 points, 1-frame wait, causal)", "dense stats, causal, no wait",
            "two-pass dense, 0.25 s", "two-pass dense, 0.25 s, bilateral 0.25 stop"]
    yi = {"shadow (input 0.05)": int(np.argmin(np.abs(tp.Y_GRID - 0.05))),
          "highlight (input 0.9)": int(np.argmin(np.abs(tp.Y_GRID - 0.9)))}
    for preset in PRESETS:
        for label, j in yi.items():
            for win_name, (lo, hi) in {"cuts-200-300": (200, 300), "cave-fade-in-1100-1400": (1100, 1400),
                                       "whole-clip": (0, n)}.items():
                series = {k: timeline[preset.name][k][lo:hi, j] - np.log2(tp.Y_GRID[j]) for k in keep}
                svgplot.line_plot(
                    os.path.join(a.out, f"{preset.name}-{label.split()[0]}-{win_name}.svg"),
                    np.arange(lo, hi), series,
                    title=f"{preset.name}: curve gain at {label}, frames {lo}-{hi - 1}",
                    ylabel="log2 gain (stops)", marks=[c for c in truth if lo <= c < hi])
    for name, (ea, eb, ref, cvs) in ev_plots.items():
        j = yi["highlight (input 0.9)"]
        series = {"instantaneous target": ref[:, j] - np.log2(tp.Y_GRID[j])}
        series.update({k: cvs[k][:, j] - np.log2(tp.Y_GRID[j]) for k in keep})
        slug = name.split(" (")[0].replace(" ", "-")
        svgplot.line_plot(os.path.join(a.out, f"event-{slug}-calibrated-v5.svg"),
                          np.arange(len(ref)), series,
                          title=f"calibrated-v5, {name}: curve gain at input 0.9",
                          ylabel="log2 gain (stops)", marks=[ea, eb])
    print(json.dumps(results["cut_detection"], indent=1))


if __name__ == "__main__":
    main()
