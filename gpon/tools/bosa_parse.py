#!/usr/bin/env python3
"""G-2425G "bosa" partition / cfg.bob / modlut.bob format checker.

Format source (VERIFIED, stock /lib/driver/bosa_ux3320.ko):
  bosa_read_params_from_mtd() reads 512 bytes from offset 0 of the "bosa"
  MTD partition (nand_read_skip_bad) and accepts it when
    - LE16 at 0x000 == 0x55AA                      ("bosa head code")
    - do_checksum(bytes 0x000..0x07f) passes
  then copies
    - bytes 0x000..0x07f -> bob_param (BOSA_PARAMS, 128 B; same as cfg.bob)
    - bytes 0x100..0x1ff -> base_mod_lut (256 B; same as modlut.bob)
  Bytes 0x080..0x0ff are not used by that function.
  do_checksum(): CRC-16/MODBUS (poly 0xA001 reflected, init 0xFFFF) over
  bytes 0x00..0x7d, stored little-endian at 0x7e..0x7f. (Verified by
  comparing the module's two 256-byte lookup tables with a bitwise
  CRC-16/MODBUS on random data.)
  Fallback files: /configs/bosa/cfg.bob (128 B) and /configs/bosa/modlut.bob
  (256 B) in the config UBI volume, same layouts.

The bosa partition holds per-unit laser calibration (and per-unit identity
strings further in). By default only structure/validity is printed; --reveal
dumps values. Never commit or paste --reveal output.

The BOSA_PARAMS field map below lists byte offsets that ux3320_chip_init()
reads and the UX3320 bank/register each lands in ([V] from disassembly,
names [I]). 16-bit values are little-endian in bob_param and are written
MSB-first to an even/odd register pair.
"""
import argparse
import struct
import sys

HEAD_CODE = 0x55AA
PARAMS_LEN = 0x80
MODLUT_OFF = 0x100
MODLUT_LEN = 0x100

# offset(s) in bob_param -> UX3320 destination ([V] ux3320_chip_init trace)
PARAM_USES = [
    ((42,), 'loop mode selector (1 / 2 = single / double closed loop) [I]'),
    ((61, 62), 'bank3 0xbc/0xbd'),
    ((63, 64), 'bank3 0xbe/0xbf'),
    ((67, 68), 'bank3 0xc0/0xc1 and 0xc4/0xc5'),
    ((69, 70), 'bank3 0xc2/0xc3 and 0xc6/0xc7'),
    ((71,), 'bank3 0x9d'),
    ((72,), 'used by bosa_chip_init after ux3320_chip_init'),
    ((74, 75), 'bank3 0xa8/0xa9, 0xac/0xad, 0xb0/0xb1'),
    ((76, 77), 'bank3 0xaa/0xab, 0xae/0xaf, 0xb2/0xb3'),
    ((87,), 'closed-loop init input'),
    ((90,), 'closed-loop init input'),
    ((91,), 'bank3 0xb6'),
    ((92,), 'bank3 0xb7'),
    ((93,), 'bank3 0x95'),
    ((95,), 'bank3 0x83'),
    ((126, 127), 'CRC-16/MODBUS of 0x00..0x7d (LE)'),
]


def crc16_modbus(data):
    crc = 0xFFFF
    for b in data:
        crc ^= b
        for _ in range(8):
            crc = (crc >> 1) ^ 0xA001 if crc & 1 else crc >> 1
    return crc


def params_ok(p):
    return len(p) >= PARAMS_LEN and struct.unpack_from('<H', p, 0x7e)[0] == crc16_modbus(p[:0x7e])


def fix_crc(p):
    """Return a copy of a 128-byte params block with a correct CRC (for test vectors)."""
    p = bytearray(p[:PARAMS_LEN])
    struct.pack_into('<H', p, 0x7e, crc16_modbus(bytes(p[:0x7e])))
    return bytes(p)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('image', help='bosa partition dump, cfg.bob (128 B) or modlut.bob (256 B)')
    ap.add_argument('--reveal', action='store_true', help='print values (per-unit calibration!)')
    a = ap.parse_args()
    buf = open(a.image, 'rb').read()

    if len(buf) == MODLUT_LEN:
        print('modlut.bob: 256-byte modulation LUT (no checksum in format)')
        if a.reveal:
            print(buf.hex())
        return
    if len(buf) == PARAMS_LEN:
        kind, params, modlut = 'cfg.bob', buf, None
    else:
        kind, params, modlut = 'bosa partition', buf[:PARAMS_LEN], buf[MODLUT_OFF:MODLUT_OFF + MODLUT_LEN]
        head = struct.unpack_from('<H', buf, 0)[0]
        print('head code 0x55AA: %s' % ('OK' if head == HEAD_CODE else 'BAD'))
        print('0x080..0x0ff unused by driver: %s' %
              ('zero' if not any(buf[0x80:0x100]) else 'non-zero'))
        print('mod LUT 0x100..0x1ff: %s' %
              ('present' if any(x not in (0, 0xff) for x in modlut) else 'empty'))
        tail = sum(1 for x in buf[0x200:0x1000] if x != 0xff)
        print('0x200..0xfff: %d non-0xFF bytes (not read by bosa_ux3320)' % tail)
    print('%s params CRC-16/MODBUS: %s' % (kind, 'OK' if params_ok(params) else 'BAD'))
    for offs, what in PARAM_USES:
        st = ' '.join('%02x' % params[o] for o in offs) if a.reveal else \
            ('zero' if not any(params[o] for o in offs) else 'set')
        print('  bob_param[%s] -> %-55s %s' % (','.join(str(o) for o in offs), what, st))
    if a.reveal and modlut is not None:
        print('modlut:', modlut.hex())


if __name__ == '__main__':
    main()
