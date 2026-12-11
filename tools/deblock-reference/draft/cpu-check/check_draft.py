"""Runs the uncompiled Metal draft (../SDRDeblock.metal.draft) on the CPU through a C++ stand-in for the Metal types
and compares it with the Python reference. Needs clang++ (or g++) and numpy. Bounds are asserted on every texture
read and write.

Run: python3 -I tools/deblock-reference/draft/cpu-check/check_draft.py
"""
import os
import re
import shutil
import subprocess
import sys
import tempfile

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(os.path.dirname(HERE)))
import deblock_reference as ref  # noqa: E402
import synthetic  # noqa: E402


def build(work):
    with open(os.path.join(HERE, '..', 'SDRDeblock.metal.draft')) as f:
        source = f.read()
    source = source.replace("    // ... today's dequantize body, unchanged ...", '    return centre;')
    source = re.sub(r'\[\[(texture|buffer)\(\d\)\]\]|\[\[thread_position_in_grid\]\]', '', source)
    with open(os.path.join(work, 'draft.inc'), 'w') as f:
        f.write(source)
    for name in ('metal_stub.h', 'run_draft.cpp'):
        shutil.copy(os.path.join(HERE, name), work)
    compiler = shutil.which('clang++') or shutil.which('g++')
    binary = os.path.join(work, 'run_draft')
    subprocess.run([compiler, '-std=c++17', '-O2', '-Wall', '-Wno-unused-variable', '-Wno-unused-result',
                    os.path.join(work, 'run_draft.cpp'), '-o', binary], check=True)
    return binary


def main():
    work = tempfile.mkdtemp(prefix='deblock-draft-')
    binary = build(work)
    cases = {
        'staircase 512x256': synthetic.staircase()[0],
        'odd 202x138': synthetic.staircase(138, 202, 2.0)[0],
        'sunset 1280x720': synthetic.make_frames(frames=1)[0][0],
        'shallow 1280x720': synthetic.make_frames(frames=1, plateau=220)[0][0],
        'faint grain 1280x720': synthetic.make_frames(frames=1, grain_std=0.2)[0][0],
    }
    worst = 0.0
    for name, y in cases.items():
        h, w = y.shape
        for level, variant in ((128, '128'), (64, '64'), (0, 'block')):
            for gate in (0, 1):
                for guard in (0, 1):
                    src, dst = os.path.join(work, 'in.f32'), os.path.join(work, 'out.f32')
                    y.astype(np.float32).tofile(src)
                    subprocess.run([binary, src, str(w), str(h), str(level), dst, str(gate), str(guard)], check=True)
                    draft = np.fromfile(dst, np.float32).reshape(h, w)
                    expected = ref.deblock(y, variant, 1.0, 1.0, 1.0, keep_grain=bool(guard),
                                           gate='gradient' if gate else 'union')
                    diff = float(np.abs(draft - expected).max())
                    worst = max(worst, diff)
                    print(f'{name:<20} {variant:>5} {"gradient" if gate else "union":>8} '
                          f'{"guard" if guard else "-":>5}  max |draft - reference| = {diff:.2e} code')
    shutil.rmtree(work)
    print('OK' if worst < 1e-3 else 'MISMATCH')
    return 0 if worst < 1e-3 else 1


if __name__ == '__main__':
    sys.exit(main())
