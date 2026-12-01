#!/usr/bin/env python3
"""Recover 32-bit MMIO constants from MIPS objdump output.

Scans `objdump -d` text for `lui rX,hi` and pairs it with the next
instruction (within a small window) that uses rX as base/source with an
immediate (addiu/ori/lw/sw/lbu/...), then prints a histogram of the full
addresses that fall in the EN7528 register windows (0x1fxxxxxx/0xbfxxxxxx).
Format-only tool: it reads disassembly, it never touches hardware.
"""
import re
import sys
from collections import Counter, defaultdict

LUI = re.compile(r'^\s*([0-9a-f]+):\s+[0-9a-f]{8}\s+lui\s+(\w+),0x([0-9a-f]+)')
INS = re.compile(r'^\s*([0-9a-f]+):\s+[0-9a-f]{8}\s+(\w+)\s+(.*)$')
FUNC = re.compile(r'^[0-9a-f]+ <([^>]+)>:')


def s16(v):
    v &= 0xffff
    return v - 0x10000 if v & 0x8000 else v


def scan(path, window=6):
    hits = Counter()
    where = defaultdict(set)
    func = '?'
    lines = open(path, errors='replace').read().splitlines()
    for i, line in enumerate(lines):
        m = FUNC.match(line)
        if m:
            func = m.group(1)
            continue
        m = LUI.match(line)
        if not m:
            continue
        reg, hi = m.group(2), int(m.group(3), 16)
        if not (0x1f00 <= hi <= 0x1fff or 0xbf00 <= hi <= 0xbfff):
            continue
        for nxt in lines[i + 1:i + 1 + window]:
            n = INS.match(nxt)
            if not n:
                continue
            op, args = n.group(2), n.group(3)
            imm = None
            if op in ('addiu', 'ori'):
                a = [x.strip() for x in args.split(',')]
                if len(a) == 3 and a[1] == reg:
                    v = int(a[2], 0)
                    imm = (hi << 16) | (v & 0xffff) if op == 'ori' else ((hi << 16) + s16(v)) & 0xffffffff
            else:
                mm = re.match(r'(\w+),(-?\d+)\((\w+)\)', args)
                if mm and mm.group(3) == reg:
                    imm = ((hi << 16) + int(mm.group(2))) & 0xffffffff
            if imm is not None:
                phys = imm & 0x1fffffff
                hits[phys] += 1
                where[phys].add(func)
                break
        else:
            phys = (hi << 16) & 0x1fffffff
            hits[phys] += 1
            where[phys].add(func + '(lui only)')
    return hits, where


if __name__ == '__main__':
    for p in sys.argv[1:]:
        hits, where = scan(p)
        print('==', p)
        for addr in sorted(hits):
            fn = sorted(where[addr])
            print('  0x%08x x%-3d %s' % (addr, hits[addr], ', '.join(fn[:4]) + (' ...' if len(fn) > 4 else '')))
