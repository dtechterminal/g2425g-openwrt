#!/usr/bin/env python3
"""Compare the offline UX3320 image (ux3320_emu.py) with a chip readback.

The readback is the 768-byte debugfs file of the RX-only ux3320 driver
(/sys/kernel/debug/<i2c-dev>/image): lower page 0x00..0x7f, then 0x80..0xff
of banks 0, 3, 4, 5, 6, the same layout as ux3320_emu.py --out.

Both inputs are per-unit calibration. This tool prints STRUCTURE ONLY:
regions, offsets and counts, never a register value, so its output can go
into the public notes. It re-runs the emulator to know which bytes the stock
bosa_chip_init() writes; bytes it never writes are reported separately (on
the chip they hold power-on or NVM content, the model holds 0).

usage: ux3320_compare.py STOCK_bosa_ux3320.ko BOSA_PARTITION READBACK.bin

The emulator is given the chip ID found in the readback (bank 3 0xF5), so
stock takes the same branch it takes on the real chip (UX3320S0 selects
deviceSettingsFlash_3320s).
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ux3320_emu  # noqa: E402

REGIONS = [('lower', None, 0x00), ('bank0', 0, 0x80), ('bank3', 3, 0x80),
           ('bank4', 4, 0x80), ('bank5', 5, 0x80), ('bank6', 6, 0x80)]
# Live lower-page bytes: DDM A/D results, status/control, bank select.
LIVE = set(range(0x60, 0x70)) | {0x7f}


def ranges(offs):
    out, start, prev = [], None, None
    for o in sorted(offs):
        if start is None:
            start = prev = o
        elif o == prev + 1:
            prev = o
        else:
            out.append((start, prev))
            start = prev = o
    if start is not None:
        out.append((start, prev))
    return ', '.join('0x%02x' % a if a == b else '0x%02x-0x%02x' % (a, b) for a, b in out) or '-'


def main():
    if len(sys.argv) != 4:
        sys.exit(__doc__)
    ko, bosa, rb_path = sys.argv[1:]
    rb = open(rb_path, 'rb').read()
    if len(rb) != 768:
        sys.exit('readback must be 768 bytes, got %d' % len(rb))
    chip_id = bytes(rb[0x100 + 0x75:0x100 + 0x7d])
    chip, cpu, rv, _, _, _ = ux3320_emu.emulate(ko, open(bosa, 'rb').read(), chip_id=chip_id)
    emu = chip.image()

    written = {}            # region -> set of register offsets written by stock init
    for bank, reg, _ in chip.writes:
        if reg == 0x7f:
            continue
        name = 'lower' if reg < 0x80 else {0: 'bank0', 3: 'bank3', 4: 'bank4',
                                           5: 'bank5', 6: 'bank6'}.get(bank)
        if name:
            written.setdefault(name, set()).add(reg)

    print('chip ID in readback: %s' % chip_id.decode('ascii', 'replace'))
    print('stock bosa_chip_init (emulated): rc=%d, %d chip writes' % (ux3320_emu.s32(rv), len(chip.writes)))
    print('readback image check (ux3320.c rules): %s' %
          ('PASS' if ux3320_emu.check_image(rb) is None else 'FAIL (%s)' % ux3320_emu.check_image(rb)))
    tot_w = tot_eq = 0
    for i, (name, _bank, base) in enumerate(REGIONS):
        e, r = emu[i * 128:(i + 1) * 128], rb[i * 128:(i + 1) * 128]
        regs = range(base, base + 128)
        w = written.get(name, set())
        live = LIVE if name == 'lower' else set()
        same = {reg for reg in w - live if e[reg - base] == r[reg - base]}
        diff = (w - live) - same
        unwritten_nz = {reg for reg in regs if reg not in w and reg not in live and r[reg - base] != 0}
        tot_w += len(w - live)
        tot_eq += len(same)
        print('%-6s stock-written %3d: equal %3d, differ %3d %s' % (name, len(w - live), len(same), len(diff),
              ('[' + ranges(diff) + ']') if diff else ''))
        if unwritten_nz:
            print('       not written by stock but non-zero on chip: %d [%s]' % (len(unwritten_nz), ranges(unwritten_nz)))
        if live:
            print('       live bytes skipped: %s' % ranges(live))
    print('total: %d/%d stock-written registers equal (%.0f%%)' % (tot_eq, tot_w, 100.0 * tot_eq / max(tot_w, 1)))


if __name__ == '__main__':
    main()
