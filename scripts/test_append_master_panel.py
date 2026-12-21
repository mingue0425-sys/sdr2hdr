"""append_master_panel.py: Display P3 output (--p3), the stdlib 16-bit PNG writer, and the unchanged sRGB mode.

Synthetic media only (a tiny ffv1 test-pattern master and synthetic sheets under $TMPDIR).
Run: python3 -I scripts/test_append_master_panel.py
"""
import os
import struct
import subprocess
import sys
import tempfile
import unittest
import zlib

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import append_master_panel as amp  # noqa: E402

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'append_master_panel.py')
# Display P3 -> BT.2020 (HDRColorMath.displayP3ToBT2020Double)
P3_TO_2020 = np.array([[0.75383303436172178, 0.19859736905261652, 0.04756959658566183],
                       [0.045743848965358297, 0.94177721981169393, 0.012478931222948129],
                       [-0.0012103403545183937, 0.017601717301089993, 0.98360862305342844]])
FAKE_ICCP = b'Display P3\x00\x00' + zlib.compress(b'not a real profile, only bytes to copy')


def make_master(directory):
    """A 1 s, 64x36 10-bit test pattern, tagged nothing (read as BT.2020 limited range like the real masters)."""
    path = os.path.join(directory, 'master.mkv')
    subprocess.run(['ffmpeg', '-v', 'error', '-y', '-f', 'lavfi', '-i', 'testsrc2=size=64x36:rate=10', '-t', '1',
                    '-pix_fmt', 'yuv420p10le', '-c:v', 'ffv1', path], check=True)
    return path


def old_srgb_panel(master, index, peak, panel_width, height, hlg):
    """The sRGB master panel exactly as append_master_panel.py computed it before --p3 (frozen copy)."""
    bt2020_to_bt709 = np.array([[1.6605, -0.5876, -0.0728], [-0.1246, 1.1329, -0.0083], [-0.0182, -0.1006, 1.1187]])
    raw = subprocess.check_output([
        'ffmpeg', '-v', 'error', '-i', master, '-vf',
        f"select='eq(n\\,{index})',scale={panel_width}:{height}:flags=area:in_color_matrix=bt2020:in_range=tv:out_range=pc,format=rgb48le",
        '-frames:v', '1', '-f', 'rawvideo', 'pipe:1'])
    signal = np.frombuffer(raw, '<u2').reshape(height, panel_width, 3) / 65535
    rgb = (amp.hlg_display_nits(signal, peak) if hlg else amp.pq_eotf(signal)) / 203.0
    y = rgb @ np.array([0.2627, 0.6780, 0.0593])
    mapped = amp.map_luminance(y, peak / 203.0)
    rgb = np.where(y[..., None] > 0, rgb * (mapped / np.maximum(y, 1e-9))[..., None], 0)
    chroma = rgb - mapped[..., None]
    positive = chroma.max(axis=-1)
    squeeze = np.where((positive > 0) & (mapped + positive > 2.0),
                       np.clip((2.0 - mapped) / np.maximum(positive, 1e-9), 0, 1), 1)
    rgb = mapped[..., None] + chroma * squeeze[..., None]
    rgb = np.clip(np.maximum(rgb @ bt2020_to_bt709.T, 0) / 2.0, 0, 1)
    srgb = np.where(rgb <= 0.0031308, 12.92 * rgb, 1.055 * rgb ** (1 / 2.4) - 0.055)
    return (srgb * 255 + 0.5).astype(np.uint8)


def decode(path, pix_fmt):
    width, height = amp.probe_size(path)
    raw = subprocess.check_output(['ffmpeg', '-v', 'error', '-i', path, '-f', 'rawvideo', '-pix_fmt', pix_fmt, 'pipe:1'])
    return np.frombuffer(raw, '<u2' if pix_fmt == 'rgb48le' else np.uint8).reshape(height, width, 3)


class P3ConversionTests(unittest.TestCase):
    def test_p3_conversion_of_bt2020_primaries(self):
        # Below SDR white the 2.0x mapping is the identity, so only the primaries conversion and the halving act.
        p3_red = P3_TO_2020 @ np.array([0.5, 0, 0])
        bt2020_green = np.array([0, 0.5, 0])
        out = amp.display_linear(np.array([[p3_red, bt2020_green]]), 1000 / 203.0, p3=True)[0]
        np.testing.assert_allclose(out[0], [0.25, 0, 0], atol=1e-6)            # P3 red stays in range, unclipped
        p3_green_edge = 0.5 * amp.BT2020_TO_P3[1, 1] / 2.0
        np.testing.assert_allclose(out[1], [0, p3_green_edge, 0], atol=1e-9)    # clipped to the P3 edge
        bt709 = amp.display_linear(np.array([[bt2020_green]]), 1000 / 203.0, p3=False)[0, 0]
        np.testing.assert_allclose(bt709, [0, 0.5 * 1.1329 / 2.0, 0], atol=1e-9)
        self.assertGreater(abs(out[1, 1] - bt709[1]), 0.01)                    # not the BT.709 clip


class PNGTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = self.tmp.name

    def tearDown(self):
        self.tmp.cleanup()

    def test_png_round_trip_keeps_iccp_and_16_bits(self):
        rng = np.random.default_rng(7)
        pixels = rng.integers(0, 65536, size=(9, 13, 3), dtype=np.uint16)
        path = os.path.join(self.dir, 'round.png')
        amp.write_png16(path, pixels, FAKE_ICCP)
        chunks = dict(amp.png_chunks(path))
        width, height, depth, colour_type = struct.unpack('>IIBB', chunks[b'IHDR'][:10])
        self.assertEqual((width, height, depth, colour_type), (13, 9, 16, 2))
        self.assertEqual(chunks[b'iCCP'], FAKE_ICCP)
        np.testing.assert_array_equal(decode(path, 'rgb48le'), pixels)          # an independent decoder agrees

        # The whole --p3 path: a 16-bit sheet with an iCCP chunk keeps its pixels, profile and depth.
        master = make_master(self.dir)
        panel_width, height = 20, 12
        sheet = rng.integers(0, 65536, size=(height, 3 * panel_width + 8, 3), dtype=np.uint16)
        sheet_path, out_path = os.path.join(self.dir, 'sheet.png'), os.path.join(self.dir, 'out.png')
        amp.write_png16(sheet_path, sheet, FAKE_ICCP)
        subprocess.run([sys.executable, '-I', SCRIPT, sheet_path, master, '3', '1000', out_path, '--hlg', '--p3'],
                       check=True)
        chunks = dict(amp.png_chunks(out_path))
        self.assertEqual(chunks[b'iCCP'], FAKE_ICCP)
        self.assertEqual(struct.unpack('>IIBB', chunks[b'IHDR'][:10]), (4 * panel_width + 12, height, 16, 2))
        out = decode(out_path, 'rgb48le')
        np.testing.assert_array_equal(out[:, :sheet.shape[1]], sheet)
        np.testing.assert_array_equal(out[:, sheet.shape[1]:sheet.shape[1] + 4], 0)
        self.assertGreater(int(out[:, sheet.shape[1] + 4:].max()), 255)          # a real 16-bit panel

    def test_p3_refuses_a_sheet_without_a_profile(self):
        sheet_path = os.path.join(self.dir, 'plain.png')
        amp.write_png16(sheet_path, np.zeros((4, 3 * 4 + 8, 3), np.uint16), None)
        result = subprocess.run([sys.executable, '-I', SCRIPT, sheet_path, 'unused.mkv', '0', '1000',
                                 os.path.join(self.dir, 'x.png'), '--p3'], capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(b'iCCP', result.stderr)

    def test_srgb_mode_is_unchanged(self):
        master = make_master(self.dir)
        panel_width, height = 20, 12
        rng = np.random.default_rng(3)
        sheet = rng.integers(0, 256, size=(height, 3 * panel_width + 8, 3), dtype=np.uint8)
        sheet_path = os.path.join(self.dir, 'sheet8.png')
        subprocess.run(['ffmpeg', '-v', 'error', '-y', '-f', 'rawvideo', '-pix_fmt', 'rgb24', '-s',
                        f'{sheet.shape[1]}x{height}', '-i', 'pipe:0', sheet_path], input=sheet.tobytes(), check=True)
        for hlg, peak in ((True, 1000), (False, 4000)):
            out_path = os.path.join(self.dir, f'out_{hlg}.png')
            subprocess.run([sys.executable, '-I', SCRIPT, sheet_path, master, '4', str(peak), out_path]
                           + (['--hlg'] if hlg else []), check=True)
            out = decode(out_path, 'rgb24')
            expected = np.concatenate([sheet, np.zeros((height, 4, 3), np.uint8),
                                       old_srgb_panel(master, 4, float(peak), panel_width, height, hlg)], axis=1)
            np.testing.assert_array_equal(out, expected)
            chunks = dict(amp.png_chunks(out_path))
            self.assertEqual(chunks[b'IHDR'][8], 8)
            self.assertNotIn(b'iCCP', chunks)


if __name__ == '__main__':
    unittest.main()
