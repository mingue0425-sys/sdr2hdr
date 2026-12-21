"""Appends the HDR master's frame to a comparison sheet written by `HDRSample --area-sheet`.

The master (BT.2020 PQ) is shown the way the sheet shows converted frames: luminance relative to 203-nit reference
white, mapped onto a 2.0x EDR display with the player's curve (`EDRDisplayMapper.mapLuminance`, mastering headroom =
master peak / 203), converted to BT.709, halved (SDR white = 50%) and sRGB-encoded.

An HLG master (`--hlg`, BT.2100 at a 1000-nit display: scene light through the inverse OETF, then the luminance
OOTF with system gamma 1.2) is shown the same way; MASTER_PEAK_NITS is then the HLG nominal peak (1000).

With `--p3` the sheet is a 16-bit Display P3 sheet (`HDRSample --sheet-colour p3`): it is read as rgb48le, the master
is converted to Display P3 instead of BT.709 (negative channels clipped at the P3 gamut edge, as the sheet does) with
the same sRGB transfer, and the result is written as a 16-bit RGB PNG by a stdlib writer (zlib + struct) that copies
the sheet's iCCP chunk. Without `--p3` the output is the 8-bit sRGB sheet as before.

Usage: python3 -I append_master_panel.py SHEET.png MASTER FRAME_INDEX MASTER_PEAK_NITS OUT.png [--hlg] [--p3]
"""
import struct
import subprocess
import sys
import zlib

import numpy as np

REFERENCE_WHITE = 203.0
DISPLAY = 2.0
BT2020_TO_BT709 = np.array([[1.6605, -0.5876, -0.0728], [-0.1246, 1.1329, -0.0083], [-0.0182, -0.1006, 1.1187]])
# Linear BT.2020 -> Display P3, both D65 (HDRColorMath.bt2020ToDisplayP3Double, the matrix AreaSheet uses).
BT2020_TO_P3 = np.array([[1.3435782525843323, -0.28217967052613591, -0.061398582058196226],
                         [-0.06529745278911947, 1.0757879158485741, -0.010490463059454964],
                         [0.0028217872617010515, -0.019598494524494178, 1.0167767072627931]])
PNG_SIGNATURE = b'\x89PNG\r\n\x1a\n'


def probe_size(path):
    out = subprocess.check_output(['ffprobe', '-v', 'error', '-select_streams', 'v:0', '-show_entries',
                                   'stream=width,height', '-of', 'csv=p=0', path]).decode().strip().split(',')
    return int(out[0]), int(out[1])


def read_png(path, sixteen=False):
    w, h = probe_size(path)
    pix_fmt = 'rgb48le' if sixteen else 'rgb24'
    raw = subprocess.check_output(['ffmpeg', '-v', 'error', '-i', path, '-f', 'rawvideo', '-pix_fmt', pix_fmt, 'pipe:1'])
    return np.frombuffer(raw, '<u2' if sixteen else np.uint8).reshape(h, w, 3)


def png_chunks(path):
    """[(type, data)] of a PNG file, in order."""
    with open(path, 'rb') as f:
        data = f.read()
    if data[:8] != PNG_SIGNATURE:
        raise SystemExit(f'{path}: not a PNG')
    chunks, at = [], 8
    while at < len(data):
        length, kind = struct.unpack('>I4s', data[at:at + 8])
        chunks.append((kind, data[at + 8:at + 8 + length]))
        at += 12 + length
    return chunks


def write_png16(path, rgb, iccp=None):
    """16-bit RGB PNG (no filter, no alpha); `iccp` is the raw iCCP chunk data to embed, if any."""
    rgb = np.ascontiguousarray(rgb, dtype='>u2')
    height, width, _ = rgb.shape

    def chunk(kind, payload):
        return struct.pack('>I', len(payload)) + kind + payload + struct.pack('>I', zlib.crc32(kind + payload))
    rows = np.concatenate([np.zeros((height, 1), np.uint8), rgb.reshape(height, -1).view(np.uint8)], axis=1)
    out = PNG_SIGNATURE + chunk(b'IHDR', struct.pack('>IIBBBBB', width, height, 16, 2, 0, 0, 0))
    if iccp is not None:
        out += chunk(b'iCCP', iccp)
    out += chunk(b'IDAT', zlib.compress(rows.tobytes(), 6)) + chunk(b'IEND', b'')
    with open(path, 'wb') as f:
        f.write(out)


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


def display_linear(rgb, mastering, p3):
    """Linear BT.2020 relative to reference white -> the 2.0x display at half scale, linear BT.709 or Display P3
    (negative channels clipped to 0, i.e. to that gamut's edge), in [0, 1]."""
    y = rgb @ np.array([0.2627, 0.6780, 0.0593])
    mapped = map_luminance(y, mastering)
    rgb = np.where(y[..., None] > 0, rgb * (mapped / np.maximum(y, 1e-9))[..., None], 0)
    chroma = rgb - mapped[..., None]
    positive = chroma.max(axis=-1)
    squeeze = np.where((positive > 0) & (mapped + positive > DISPLAY),
                       np.clip((DISPLAY - mapped) / np.maximum(positive, 1e-9), 0, 1), 1)
    rgb = mapped[..., None] + chroma * squeeze[..., None]
    return np.clip(np.maximum(rgb @ (BT2020_TO_P3 if p3 else BT2020_TO_BT709).T, 0) / DISPLAY, 0, 1)


def srgb_encode(v):
    return np.where(v <= 0.0031308, 12.92 * v, 1.055 * v ** (1 / 2.4) - 0.055)


def main():
    sheet_path, master, index, peak, out_path = sys.argv[1], sys.argv[2], int(sys.argv[3]), float(sys.argv[4]), sys.argv[5]
    hlg = '--hlg' in sys.argv[6:]
    p3 = '--p3' in sys.argv[6:]
    iccp = None
    if p3:
        chunks = png_chunks(sheet_path)
        iccp = next((data for kind, data in chunks if kind == b'iCCP'), None)
        if iccp is None or chunks[0][0] != b'IHDR' or chunks[0][1][8] != 16:
            raise SystemExit(f'{sheet_path}: --p3 needs a 16-bit sheet with an iCCP chunk (HDRSample --sheet-colour p3)')
    sheet = read_png(sheet_path, sixteen=p3)
    height = sheet.shape[0]
    panel_width = (sheet.shape[1] - 8) // 3
    raw = subprocess.check_output([
        'ffmpeg', '-v', 'error', '-i', master, '-vf',
        f"select='eq(n\\,{index})',scale={panel_width}:{height}:flags=area:in_color_matrix=bt2020:in_range=tv:out_range=pc,format=rgb48le",
        '-frames:v', '1', '-f', 'rawvideo', 'pipe:1'])
    signal = np.frombuffer(raw, '<u2').reshape(height, panel_width, 3) / 65535
    rgb = (hlg_display_nits(signal, peak) if hlg else pq_eotf(signal)) / REFERENCE_WHITE
    encoded = srgb_encode(display_linear(rgb, peak / REFERENCE_WHITE, p3))
    if p3:
        panel = (encoded * 65535 + 0.5).astype(np.uint16)
        combined = np.concatenate([sheet, np.zeros((height, 4, 3), np.uint16), panel], axis=1)
        write_png16(out_path, combined, iccp)
        return
    panel = (encoded * 255 + 0.5).astype(np.uint8)
    gap = np.zeros((height, 4, 3), np.uint8)
    combined = np.ascontiguousarray(np.concatenate([sheet, gap, panel], axis=1))
    subprocess.run(['ffmpeg', '-v', 'error', '-y', '-f', 'rawvideo', '-pix_fmt', 'rgb24', '-s',
                    f'{combined.shape[1]}x{height}', '-i', 'pipe:0', out_path], input=combined.tobytes(), check=True)


if __name__ == '__main__':
    main()
