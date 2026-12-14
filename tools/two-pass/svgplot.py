"""Tiny line-plot writer (SVG, no dependencies)."""
import html

import numpy as np

COLORS = ["#2a6fdb", "#d1495b", "#2e8b57", "#e09f3e", "#7b4fb3", "#555555"]


def line_plot(path, x, series, title="", ylabel="", marks=(), width=960, height=420):
    x = np.asarray(x, float)
    ys = {k: np.asarray(v, float) for k, v in series.items()}
    lo = min(float(np.nanmin(v)) for v in ys.values())
    hi = max(float(np.nanmax(v)) for v in ys.values())
    if hi - lo < 1e-9:
        hi, lo = hi + 1e-3, lo - 1e-3
    pad = (hi - lo) * 0.06
    lo, hi = lo - pad, hi + pad
    L, R, T, B = 70, 20, 40, 30 + 18 * len(ys)
    pw, ph = width - L - R, height - T - B

    def px(v):
        return L + (v - x[0]) / max(x[-1] - x[0], 1e-9) * pw

    def py(v):
        return T + (hi - v) / (hi - lo) * ph

    out = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{width}" height="{height}" '
           f'font-family="sans-serif" font-size="12">',
           f'<rect width="{width}" height="{height}" fill="white"/>',
           f'<text x="{L}" y="22" font-size="14">{html.escape(title)}</text>',
           f'<rect x="{L}" y="{T}" width="{pw}" height="{ph}" fill="none" stroke="#999"/>']
    for k in range(5):
        v = lo + (hi - lo) * k / 4
        out.append(f'<line x1="{L}" x2="{L + pw}" y1="{py(v):.1f}" y2="{py(v):.1f}" stroke="#eee"/>')
        out.append(f'<text x="{L - 6}" y="{py(v) + 4:.1f}" text-anchor="end">{v:.4f}</text>')
    for k in range(6):
        v = x[0] + (x[-1] - x[0]) * k / 5
        out.append(f'<text x="{px(v):.1f}" y="{T + ph + 16}" text-anchor="middle">{int(round(v))}</text>')
    for m in marks:
        out.append(f'<line x1="{px(m):.1f}" x2="{px(m):.1f}" y1="{T}" y2="{T + ph}" '
                   f'stroke="#bbb" stroke-dasharray="4 3"/>')
    out.append(f'<text x="14" y="{T + ph / 2}" transform="rotate(-90 14 {T + ph / 2})" '
               f'text-anchor="middle">{html.escape(ylabel)}</text>')
    for i, (name, v) in enumerate(ys.items()):
        c = COLORS[i % len(COLORS)]
        pts = " ".join(f"{px(a):.1f},{py(b):.1f}" for a, b in zip(x, v))
        out.append(f'<polyline fill="none" stroke="{c}" stroke-width="1.4" points="{pts}"/>')
        ly = T + ph + 34 + 18 * i
        out.append(f'<line x1="{L}" x2="{L + 24}" y1="{ly - 4}" y2="{ly - 4}" stroke="{c}" stroke-width="2"/>')
        out.append(f'<text x="{L + 30}" y="{ly}">{html.escape(name)}</text>')
    out.append("</svg>")
    with open(path, "w") as f:
        f.write("\n".join(out))
