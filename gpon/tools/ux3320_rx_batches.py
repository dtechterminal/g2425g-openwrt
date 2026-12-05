#!/usr/bin/env python3
"""Build the UX3320 receive-side init batches for `g2425g-gpon rxinit`.

From a ux3320_emu.py register image (768 bytes, the ux3320.c layout) this
writes two files of "B RR VV" hex lines:
  bank6.txt  the APD table, bank 6 0x80..0xdc (93 registers);
  bank3.txt  the bank-3 registers that ux3320.c ux3320_rx_reg_ok() lets
             through (47 non-TX device settings).
These are the stock constants for the unit's loop mode, not per-unit
calibration (notes/research/gpon.md 12.9). They still come from the stock
module. The UX3320S0 loop-mode-2 set ships in packages/g2425g-gpon-onu/
files/rxinit/; for other hardware copy both files to the router's
/root/gpon-rxinit/ (kept across sysupgrade, used instead of the built-in
set). The g2425g-fibre service replays them at boot; by hand:
  g2425g-gpon load optics && g2425g-gpon rxinit bank6.txt bank3.txt

usage: ux3320_rx_batches.py IMAGE.bin PATH/TO/ux3320.c OUTDIR
Values are not printed.
"""
import os
import re
import sys


def allowed_bank3(src):
    body = src[src.index('static bool ux3320_rx_reg_ok'):]
    body = body[:body.index('\n}\n')]
    regs = []
    for a, b in re.findall(r'case (0x[0-9a-f]+)(?: \.\.\. (0x[0-9a-f]+))?:', body):
        regs += range(int(a, 16), int(b or a, 16) + 1)
    return regs


def main():
    if len(sys.argv) != 4:
        sys.exit(__doc__)
    img = open(sys.argv[1], 'rb').read()
    if len(img) != 768:
        sys.exit('image must be 768 bytes (ux3320_emu.py --out)')
    regs = allowed_bank3(open(sys.argv[2]).read())
    out = sys.argv[3]
    os.makedirs(out, mode=0o700, exist_ok=True)
    batches = {
        'bank6': [(6, r, img[0x280 + r - 0x80]) for r in range(0x80, 0xdd)],
        'bank3': [(3, r, img[0x100 + r - 0x80]) for r in regs],
    }
    for name, rows in batches.items():
        path = os.path.join(out, f'{name}.txt')
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, 'w') as f:
            f.writelines(f'{b:x} {r:02x} {v:02x}\n' for b, r, v in rows)
        print(f'{path}: {len(rows)} registers')


if __name__ == '__main__':
    main()
