"""Appends the HDR master's frame to a comparison sheet written by `HDRSample --area-sheet`.

The master (BT.2020 PQ) is shown the way the sheet shows converted frames: luminance relative to 203-nit reference
white, mapped onto a 2.0x EDR display with the player's curve (`EDRDisplayMapper.mapLuminance`, mastering headroom =
master peak / 203), converted to BT.709, halved (SDR white = 50%) and sRGB-encoded.

An HLG master (`--hlg`, BT.2100 at a 1000-nit display: scene light through the inverse OETF, then the luminance
OOTF with system gamma 1.2) is shown the same way; MASTER_PEAK_NITS is then the HLG nominal peak (1000).

Usage: python3 -I append_master_panel.py SHEET.png MASTER FRAME_INDEX MASTER_PEAK_NITS OUT.png [--hlg]
"""
import subprocess
import sys

import numpy as np

REFERENCE_WHITE = 203.0
DISPLAY = 2.0
BT2020_TO_BT709 = np.array([[1.6605, -0.5876, -0.0728], [-0.1246, 1.1329, -0.0083], [-0.0182, -0.1006, 1.1187]])


def probe_size(path):
    out = subprocess.check_output(['ffprobe', '-v', 'error', '-select_streams', 'v:0', '-show_entries',
                                   'stream=width,height', '-of', 'csv=p=0', path]).decode().strip().split(',')
    return int(out[0]), int(out[1])


def read_png(path):
    w, h = probe_size(path)
    raw = subprocess.check_output(['ffmpeg', '-v', 'error', '-i', path, '-f', 'rawvideo', '-pix_fmt', 'rgb24', 'pipe:1'])
    return np.frombuffer(raw, np.uint8).reshape(h, w, 3)


def pq_eotf(e):
    m1, m2, c1, c2, c3 = 0.1593017578125, 78.84375, 0.8359375, 18.8515625, 18.6875
    p = np.clip(e, 0, 1) ** (1 / m2)
    return 10000 * (np.maximum(p - c1, 0) / (c2 - c3 * p)) ** (1 / m1)


def hlg_display_nits(e, peak):
    """BT.2100 HLG: inverse OETF to scene light, then the OOTF (gamma 1.2) at `peak` nits."""
    a, b, c = 0.17883277, 0.28466892, 0.55991073
    e = np.clip(e, 0, 1)
    scene = np.where(e <= 0.5, e * e / 3, (np.exp((e - c) / a) + b) / 12)
    ys = scene @ np.array([0.2627, 0.6780, 0.0593])
    return peak * np.power(np.maximum(ys, 1e-12), 0.2)[..., None] * scene


def map_luminance(y, mastering):
    mastering = max(mastering, 1.0)
    display = min(DISPLAY, mastering)
    out = y.copy()
    hi = y > 1
    if display >= mastering - 1e-6:
        out[hi] = np.minimum(y[hi], mastering)
        return out
    x = np.minimum(y[hi], mastering) - 1
    curvature = 1 / (display - 1) - 1 / (mastering - 1)
    out[hi] = np.minimum(1 + x / np.maximum(1 + curvature * x, 1e-6), display)
    return out


def main():
    sheet_path, master, index, peak, out_path = sys.argv[1], sys.argv[2], int(sys.argv[3]), float(sys.argv[4]), sys.argv[5]
    hlg = '--hlg' in sys.argv[6:]
    sheet = read_png(sheet_path)
    height = sheet.shape[0]
    panel_width = (sheet.shape[1] - 8) // 3
    raw = subprocess.check_output([
        'ffmpeg', '-v', 'error', '-i', master, '-vf',
        f"select='eq(n\\,{index})',scale={panel_width}:{height}:flags=area:in_color_matrix=bt2020:in_range=tv:out_range=pc,format=rgb48le",
        '-frames:v', '1', '-f', 'rawvideo', 'pipe:1'])
    signal = np.frombuffer(raw, '<u2').reshape(height, panel_width, 3) / 65535
    rgb = (hlg_display_nits(signal, peak) if hlg else pq_eotf(signal)) / REFERENCE_WHITE
    y = rgb @ np.array([0.2627, 0.6780, 0.0593])
    mapped = map_luminance(y, peak / REFERENCE_WHITE)
    rgb = np.where(y[..., None] > 0, rgb * (mapped / np.maximum(y, 1e-9))[..., None], 0)
    chroma = rgb - mapped[..., None]
    positive = chroma.max(axis=-1)
    squeeze = np.where((positive > 0) & (mapped + positive > DISPLAY),
                       np.clip((DISPLAY - mapped) / np.maximum(positive, 1e-9), 0, 1), 1)
    rgb = mapped[..., None] + chroma * squeeze[..., None]
    rgb = np.clip(np.maximum(rgb @ BT2020_TO_BT709.T, 0) / DISPLAY, 0, 1)
    srgb = np.where(rgb <= 0.0031308, 12.92 * rgb, 1.055 * rgb ** (1 / 2.4) - 0.055)
    panel = (srgb * 255 + 0.5).astype(np.uint8)
    gap = np.zeros((height, 4, 3), np.uint8)
    combined = np.ascontiguousarray(np.concatenate([sheet, gap, panel], axis=1))
    subprocess.run(['ffmpeg', '-v', 'error', '-y', '-f', 'rawvideo', '-pix_fmt', 'rgb24', '-s',
                    f'{combined.shape[1]}x{height}', '-i', 'pipe:0', out_path], input=combined.tobytes(), check=True)


if __name__ == '__main__':
    main()
