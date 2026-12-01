#!/usr/bin/env python3
"""Offline UX3320B1 register-image generator for the Nokia G-2425G.

Why: the GPL UX3320 driver (Sirherobrine23/airoha_kernel,
drivers/net/optical/ux/ux3320.c) needs the 768-byte *final* register image
that the stock bosa_ux3320.ko leaves in the chip. Its docs obtain it by
running the stock firmware. We must not boot stock, so this tool runs the
stock MIPS module's own init code (bosa_chip_init -> bosa_read_cfg ->
bosa_read_params_from_mtd -> ux3320_chip_init -> closed-loop/LUT helpers)
in a tiny MIPS32r2 little-endian interpreter, against
  * a modelled UX3320 (A2 lower half + 128-byte upper banks selected by 0x7f,
    status 0x6e "ready", chip ID "UX3320B1" at bank 3 0xf5), and
  * a supplied "bosa" partition image (fed through nand_read_skip_bad).
The stock .ko is only used as data on the PC; nothing touches hardware.

Output: the image in the ux3320.c layout
  0x000 lower 0x00..0x7f | 0x080 bank0 | 0x100 bank3 | 0x180 bank4
  0x200 bank5 | 0x280 bank6        (each 0x80..0xff of that bank)

A real unit's output is per-unit calibration: treat it like the backups
(never commit it). Without --out the tool only prints a summary.

Limitations: chip reads return what was written (or 0); if the stock code
derives values from live ADC readbacks during init, the emulation uses the
modelled values, so compare against a real-chip readback before trusting
TX parameters. The result is a starting point for G4 (bench, power meter),
not something to enable a laser with blindly.
"""
import argparse
import struct
import sys

# ----------------------------------------------------------------- ELF ----

SHT_SYMTAB, SHT_NOBITS, SHT_REL = 2, 8, 9
SHF_ALLOC = 2
R_MIPS_32, R_MIPS_26, R_MIPS_HI16, R_MIPS_LO16 = 2, 4, 5, 6

MOD_BASE = 0x10000000
STUB_BASE = 0x1ff00000          # same 256 MiB region as MOD_BASE for R_MIPS_26
STACK_TOP = 0x0f000000
STACK_SIZE = 0x40000
RET_MAGIC = 0x1fffff00
THREAD_INFO = 0x0e000000        # kernel code reads current_thread_info() via $gp (r28)


class Elf:
    def __init__(self, data):
        self.d = data
        (self.shoff,) = struct.unpack_from('<I', data, 0x20)
        self.shentsize, self.shnum, self.shstrndx = struct.unpack_from('<HHH', data, 0x2e)
        self.sec = []
        for i in range(self.shnum):
            f = struct.unpack_from('<10I', data, self.shoff + i * self.shentsize)
            self.sec.append(dict(name=f[0], type=f[1], flags=f[2], off=f[4], size=f[5],
                                 link=f[6], info=f[7], align=f[8], entsize=f[9]))
        sh = self.sec[self.shstrndx]
        for s in self.sec:
            s['n'] = self.cstr(sh['off'] + s['name'])

    def cstr(self, off):
        return self.d[off:self.d.index(b'\0', off)].decode()

    def symbols(self):
        st = [s for s in self.sec if s['type'] == SHT_SYMTAB][0]
        strtab = self.sec[st['link']]
        out = []
        for i in range(st['size'] // 16):
            name, value, size, info, other, shndx = struct.unpack_from('<IIIBBH', self.d, st['off'] + 16 * i)
            out.append(dict(name=self.cstr(strtab['off'] + name) if name else '', value=value,
                            info=info, shndx=shndx))
        return out


class Memory:
    def __init__(self):
        self.regions = []   # (base, bytearray)

    def add(self, base, size):
        buf = bytearray(size)
        self.regions.append((base, buf))
        return buf

    def _find(self, addr, n=1):
        for base, buf in self.regions:
            if base <= addr and addr + n <= base + len(buf):
                return buf, addr - base
        raise MemoryError('bad access 0x%08x' % addr)

    def r8(self, a):
        b, o = self._find(a)
        return b[o]

    def w8(self, a, v):
        b, o = self._find(a)
        b[o] = v & 0xff

    def r16(self, a):
        b, o = self._find(a, 2)
        return struct.unpack_from('<H', b, o)[0]

    def w16(self, a, v):
        b, o = self._find(a, 2)
        struct.pack_into('<H', b, o, v & 0xffff)

    def r32(self, a):
        b, o = self._find(a, 4)
        return struct.unpack_from('<I', b, o)[0]

    def w32(self, a, v):
        b, o = self._find(a, 4)
        struct.pack_into('<I', b, o, v & 0xffffffff)

    def read(self, a, n):
        return bytes(self.r8(a + i) for i in range(n))

    def write(self, a, data):
        for i, x in enumerate(data):
            self.w8(a + i, x)


def load_module(path, mem):
    elf = Elf(open(path, 'rb').read())
    secaddr = {}
    cur = MOD_BASE
    for i, s in enumerate(elf.sec):
        if not (s['flags'] & SHF_ALLOC) or s['size'] == 0:
            continue
        al = max(s['align'], 16)
        cur = (cur + al - 1) & ~(al - 1)
        secaddr[i] = cur
        cur += s['size']
    buf = mem.add(MOD_BASE, cur - MOD_BASE + 0x1000)
    for i, a in secaddr.items():
        s = elf.sec[i]
        if s['type'] != SHT_NOBITS:
            buf[a - MOD_BASE:a - MOD_BASE + s['size']] = elf.d[s['off']:s['off'] + s['size']]

    syms = elf.symbols()
    stubs = {}          # addr -> name
    stub_by_name = {}
    symaddr = []
    for s in syms:
        if s['shndx'] == 0:
            if s['name'] and s['name'] not in stub_by_name:
                a = STUB_BASE + 8 * len(stub_by_name)
                stub_by_name[s['name']] = a
                stubs[a] = s['name']
            symaddr.append(stub_by_name.get(s['name'], 0))
        elif s['shndx'] < 0xff00 and s['shndx'] in secaddr:
            symaddr.append(secaddr[s['shndx']] + s['value'])
        else:
            symaddr.append(s['value'])
    mem.add(STUB_BASE, 8 * (len(stub_by_name) + 1))

    for rs in elf.sec:
        if rs['type'] != SHT_REL or rs['info'] not in secaddr:
            continue
        tbase = secaddr[rs['info']]
        pending_hi = []
        for k in range(rs['size'] // 8):
            off, info = struct.unpack_from('<II', elf.d, rs['off'] + 8 * k)
            typ, si = info & 0xff, info >> 8
            S = symaddr[si]
            P = tbase + off
            ins = mem.r32(P)
            if typ == R_MIPS_32:
                mem.w32(P, ins + S)
            elif typ == R_MIPS_26:
                # module and stubs both live in 0x1xxxxxxx, so the jump
                # region bits come from PC; the field is just (S + A) >> 2
                A = (ins & 0x03ffffff) << 2
                tgt = S + A
                if (tgt ^ P) & 0xf0000000:
                    raise RuntimeError('R_MIPS_26 target out of region')
                mem.w32(P, (ins & 0xfc000000) | ((tgt >> 2) & 0x03ffffff))
            elif typ == R_MIPS_HI16:
                pending_hi.append((P, si))
            elif typ == R_MIPS_LO16:
                lo = ins & 0xffff
                lo_s = lo - 0x10000 if lo & 0x8000 else lo
                for hp, hsi in pending_hi:
                    hins = mem.r32(hp)
                    ahl = ((hins & 0xffff) << 16) + lo_s
                    v = (symaddr[hsi] + ahl) & 0xffffffff
                    hi = ((v + 0x8000) >> 16) & 0xffff
                    mem.w32(hp, (hins & 0xffff0000) | hi)
                pending_hi = []
                mem.w32(P, (ins & 0xffff0000) | ((S + lo_s) & 0xffff))
            else:
                raise NotImplementedError('reloc type %d' % typ)
    named = {s['name']: symaddr[i] for i, s in enumerate(syms) if s['name'] and s['shndx'] != 0}
    return named, stubs


# ----------------------------------------------------------------- CPU ----

def s32(v):
    v &= 0xffffffff
    return v - (1 << 32) if v & 0x80000000 else v


def sx16(v):
    v &= 0xffff
    return v - 0x10000 if v & 0x8000 else v


class CPU:
    def __init__(self, mem, stubs, hooks):
        self.m = mem
        self.r = [0] * 32
        self.hi = self.lo = 0
        self.pc = 0
        self.stubs = stubs
        self.hooks = hooks
        self.steps = 0
        self.unknown_stubs = set()

    def arg(self, i):
        if i < 4:
            return self.r[4 + i]
        return self.m.r32(self.r[29] + 4 * i)

    def call(self, addr, args, max_steps=50_000_000):
        sp = STACK_TOP - 0x100
        self.r[29] = sp
        self.r[28] = THREAD_INFO
        for i, a in enumerate(args[:4]):
            self.r[4 + i] = a
        self.r[31] = RET_MAGIC
        self.pc = addr
        self.run(max_steps)
        return self.r[2]

    def run(self, max_steps):
        r = self.r
        m = self.m
        delay = None
        while True:
            if self.pc == RET_MAGIC and delay is None:
                return
            if self.pc in self.stubs and delay is None:
                name = self.stubs[self.pc]
                h = self.hooks.get(name)
                if h is None:
                    self.unknown_stubs.add(name)
                    r[2] = 0
                else:
                    r[2] = h(self) & 0xffffffff
                self.pc = r[31]
                continue
            self.steps += 1
            if self.steps > max_steps:
                raise RuntimeError('step limit, pc=0x%08x' % self.pc)
            ins = m.r32(self.pc)
            npc = self.pc + 4
            target = self.exec(ins)
            if delay is not None:
                self.pc = delay
                delay = None
                if target is not None:
                    raise RuntimeError('branch in delay slot')
                continue
            if target is not None:
                # execute delay slot next, then jump
                self.pc = npc
                delay = target
                continue
            self.pc = npc

    def exec(self, ins):
        r = self.r
        m = self.m
        op = ins >> 26
        rs = (ins >> 21) & 31
        rt = (ins >> 16) & 31
        rd = (ins >> 11) & 31
        sa = (ins >> 6) & 31
        fn = ins & 63
        imm = ins & 0xffff
        simm = sx16(imm)
        tgt = None

        def wr(reg, v):
            if reg:
                r[reg] = v & 0xffffffff

        if op == 0:      # SPECIAL
            if fn == 0x00:
                wr(rd, r[rt] << sa)
            elif fn == 0x02:
                wr(rd, r[rt] >> sa)
            elif fn == 0x03:
                wr(rd, s32(r[rt]) >> sa)
            elif fn == 0x04:
                wr(rd, r[rt] << (r[rs] & 31))
            elif fn == 0x06:
                wr(rd, r[rt] >> (r[rs] & 31))
            elif fn == 0x07:
                wr(rd, s32(r[rt]) >> (r[rs] & 31))
            elif fn == 0x08:
                tgt = r[rs]
            elif fn == 0x09:
                t = r[rs]
                wr(rd, self.pc + 8)
                tgt = t
            elif fn == 0x0a:
                if r[rt] == 0:
                    wr(rd, r[rs])
            elif fn == 0x0b:
                if r[rt] != 0:
                    wr(rd, r[rs])
            elif fn == 0x10:
                wr(rd, self.hi)
            elif fn == 0x12:
                wr(rd, self.lo)
            elif fn == 0x11:
                self.hi = r[rs]
            elif fn == 0x13:
                self.lo = r[rs]
            elif fn == 0x18:
                p = s32(r[rs]) * s32(r[rt])
                self.lo, self.hi = p & 0xffffffff, (p >> 32) & 0xffffffff
            elif fn == 0x19:
                p = r[rs] * r[rt]
                self.lo, self.hi = p & 0xffffffff, (p >> 32) & 0xffffffff
            elif fn == 0x1a:
                a, b = s32(r[rs]), s32(r[rt])
                if b:
                    q = abs(a) // abs(b) * (1 if (a < 0) == (b < 0) else -1)
                    self.lo, self.hi = q & 0xffffffff, (a - q * b) & 0xffffffff
            elif fn == 0x1b:
                if r[rt]:
                    self.lo, self.hi = r[rs] // r[rt], r[rs] % r[rt]
            elif fn in (0x20, 0x21):
                wr(rd, r[rs] + r[rt])
            elif fn in (0x22, 0x23):
                wr(rd, r[rs] - r[rt])
            elif fn == 0x24:
                wr(rd, r[rs] & r[rt])
            elif fn == 0x25:
                wr(rd, r[rs] | r[rt])
            elif fn == 0x26:
                wr(rd, r[rs] ^ r[rt])
            elif fn == 0x27:
                wr(rd, ~(r[rs] | r[rt]))
            elif fn == 0x2a:
                wr(rd, 1 if s32(r[rs]) < s32(r[rt]) else 0)
            elif fn == 0x2b:
                wr(rd, 1 if r[rs] < r[rt] else 0)
            elif fn == 0x0d:
                raise RuntimeError('break at 0x%08x' % self.pc)
            else:
                raise NotImplementedError('SPECIAL fn 0x%x at 0x%08x' % (fn, self.pc))
        elif op == 1:    # REGIMM
            v = s32(r[rs])
            cond = {0x00: v < 0, 0x01: v >= 0}.get(rt)
            if rt in (0x10, 0x11):
                cond = v < 0 if rt == 0x10 else v >= 0
                r[31] = self.pc + 8
            if cond is None:
                raise NotImplementedError('REGIMM rt 0x%x' % rt)
            if cond:
                tgt = self.pc + 4 + (simm << 2)
            else:
                tgt = self.pc + 8
        elif op == 2:
            tgt = ((self.pc + 4) & 0xf0000000) | ((ins & 0x03ffffff) << 2)
        elif op == 3:
            r[31] = self.pc + 8
            tgt = ((self.pc + 4) & 0xf0000000) | ((ins & 0x03ffffff) << 2)
        elif op in (4, 5, 6, 7):
            a, b = r[rs], r[rt]
            cond = {4: a == b, 5: a != b, 6: s32(a) <= 0, 7: s32(a) > 0}[op]
            tgt = self.pc + 4 + (simm << 2) if cond else self.pc + 8
        elif op == 9:
            wr(rt, r[rs] + simm)
        elif op == 10:
            wr(rt, 1 if s32(r[rs]) < simm else 0)
        elif op == 11:
            wr(rt, 1 if r[rs] < (simm & 0xffffffff) else 0)
        elif op == 12:
            wr(rt, r[rs] & imm)
        elif op == 13:
            wr(rt, r[rs] | imm)
        elif op == 14:
            wr(rt, r[rs] ^ imm)
        elif op == 15:
            wr(rt, imm << 16)
        elif op == 0x1c:   # SPECIAL2
            if fn == 0x02:
                wr(rd, s32(r[rs]) * s32(r[rt]))
            else:
                raise NotImplementedError('SPECIAL2 fn 0x%x' % fn)
        elif op == 0x1f:   # SPECIAL3
            if fn == 0x00:     # ext
                size = rd + 1
                wr(rt, (r[rs] >> sa) & ((1 << size) - 1))
            elif fn == 0x04:   # ins
                size = rd - sa + 1
                mask = ((1 << size) - 1) << sa
                wr(rt, (r[rt] & ~mask) | ((r[rs] << sa) & mask))
            elif fn == 0x20:
                if sa == 0x10:
                    v = r[rt] & 0xff
                    wr(rd, v - 0x100 if v & 0x80 else v)
                elif sa == 0x18:
                    wr(rd, sx16(r[rt]))
                elif sa == 0x02:
                    v = r[rt]
                    wr(rd, ((v & 0x00ff00ff) << 8) | ((v >> 8) & 0x00ff00ff))
                else:
                    raise NotImplementedError('BSHFL %x' % sa)
            else:
                raise NotImplementedError('SPECIAL3 fn 0x%x' % fn)
        elif op in (0x20, 0x21, 0x23, 0x24, 0x25, 0x22, 0x26):
            a = (r[rs] + simm) & 0xffffffff
            if op == 0x20:
                v = m.r8(a)
                wr(rt, v - 0x100 if v & 0x80 else v)
            elif op == 0x24:
                wr(rt, m.r8(a))
            elif op == 0x21:
                wr(rt, sx16(m.r16(a)))
            elif op == 0x25:
                wr(rt, m.r16(a))
            elif op == 0x23:
                wr(rt, m.r32(a))
            elif op == 0x22:   # lwl (LE)
                al = a & ~3
                w = m.r32(al)
                k = a & 3
                sh = (3 - k) * 8
                mask = (0xffffffff << sh) & 0xffffffff
                wr(rt, (r[rt] & ~mask) | ((w << sh) & mask))
            elif op == 0x26:   # lwr (LE)
                al = a & ~3
                w = m.r32(al)
                k = a & 3
                sh = k * 8
                mask = 0xffffffff >> sh
                wr(rt, (r[rt] & ~mask) | ((w >> sh) & mask))
        elif op in (0x28, 0x29, 0x2b, 0x2a, 0x2e):
            a = (r[rs] + simm) & 0xffffffff
            if op == 0x28:
                m.w8(a, r[rt])
            elif op == 0x29:
                m.w16(a, r[rt])
            elif op == 0x2b:
                m.w32(a, r[rt])
            elif op == 0x2a:   # swl (LE)
                k = a & 3
                for i in range(k + 1):
                    m.w8((a & ~3) + i, (r[rt] >> (8 * (4 - k - 1 + i))) & 0xff)
            elif op == 0x2e:   # swr (LE)
                k = a & 3
                for i in range(4 - k):
                    m.w8(a + i, (r[rt] >> (8 * i)) & 0xff)
        else:
            raise NotImplementedError('opcode 0x%x at 0x%08x' % (op, self.pc))
        return tgt


# ------------------------------------------------------------ UX3320 ----

class UX3320Model:
    def __init__(self, chip_id=b'UX3320B1'):
        self.lower = bytearray(128)
        self.banks = {}
        self.bank = 0
        self.writes = []
        self.reads = 0
        b3 = self.bankbuf(3)
        b3[0xf5 - 0x80:0xfd - 0x80] = chip_id.ljust(8, b'\0')[:8]

    def bankbuf(self, n):
        return self.banks.setdefault(n, bytearray(128))

    def write(self, reg, val):
        reg &= 0xff
        val &= 0xff
        self.writes.append((self.bank, reg, val))
        if reg == 0x7f:
            self.bank = val
            self.lower[0x7f] = val
        elif reg < 0x80:
            self.lower[reg] = val
        elif self.bank == 3 and 0xf5 <= reg < 0xfd:
            pass        # chip ID is read-only on the real part [I]
        else:
            self.bankbuf(self.bank)[reg - 0x80] = val

    def read(self, reg):
        reg &= 0xff
        self.reads += 1
        if reg == 0x6e:
            return self.lower[0x6e] & ~0x01      # data ready
        if reg < 0x80:
            return self.lower[reg]
        return self.bankbuf(self.bank)[reg - 0x80]

    def image(self):
        out = bytearray(self.lower)
        for b in (0, 3, 4, 5, 6):
            out += self.bankbuf(b)
        return bytes(out)


def check_image(data):
    """Mirror of ux3320_check_image() in Sirherobrine23 ux3320.c (GPL)."""
    if len(data) != 768:
        return 'size'
    if data[0x100] != 0xaa or data[0x100 + 0xf5 - 0x80:0x100 + 0xf5 - 0x80 + 7] == b'UX3320S':
        return 'device bank marker (bank3 0x80 != 0xaa)'
    mode = data[0x100 + 0x89 - 0x80] & 0xe0
    if mode not in (0xc0, 0xe0):
        return 'loop mode (bank3 0x89 & 0xe0 = 0x%02x)' % mode
    for off, name in ((0x180, 'bias LUT'), (0x200, 'mod LUT')):
        lut = data[off:off + 105]
        if all(x == 0 for x in lut) or all(x == 0xff for x in lut):
            return name
    return None


def f2b(x):
    return struct.unpack('<I', struct.pack('<f', x))[0]


def b2f(b):
    return struct.unpack('<f', struct.pack('<I', b & 0xffffffff))[0]


def make_hooks(chip, bosa_img, log):
    def printk(c):
        if log is not None:
            try:
                fmt = c.m.read(c.arg(0), 160).split(b'\0')[0]
                log.append(fmt.decode('ascii', 'replace').strip())
            except MemoryError:
                pass
        return 0

    def memset(c):
        a, v, n = c.arg(0), c.arg(1), c.arg(2)
        c.m.write(a, bytes([v & 0xff]) * n)
        return a

    def memcpy(c):
        d, s, n = c.arg(0), c.arg(1), c.arg(2)
        c.m.write(d, c.m.read(s, n))
        return d

    def smt_write(c):
        chip.write(c.arg(0), c.arg(1))
        return 0

    def smt_read(c):
        c.m.w8(c.arg(1), chip.read(c.arg(0)))
        return 0

    def smt_read_bytes(c):
        reg, p, n = c.arg(0), c.arg(1), c.arg(2)
        for i in range(n):
            c.m.w8(p + i, chip.read(reg + i))
        return 0

    def smt_write_bytes(c):
        reg, p, n = c.arg(0), c.arg(1), c.arg(2)
        for i in range(n):
            chip.write(reg + i, c.m.r8(p + i))
        return 0

    def nand_read_skip_bad(c):
        # (part_name, offset, ?, ?, size_t *len, u_char *buf) as called by
        # bosa_read_params_from_mtd: len ptr at sp+16, buf at sp+20.
        lenp, buf = c.arg(4), c.arg(5)
        n = c.m.r32(lenp)
        c.m.write(buf, bosa_img[:n].ljust(n, b'\xff'))
        return 0

    def filp_open(c):
        return (-2) & 0xffffffff     # ERR_PTR(-ENOENT): no cfg.bob files

    def floatsisf(c):
        return f2b(float(s32(c.arg(0))))

    def divsf3(c):
        b = b2f(c.arg(1))
        return f2b(b2f(c.arg(0)) / b) if b else f2b(float('inf'))

    return {
        'printk': printk, 'memset': memset, 'memcpy': memcpy,
        'SMT_Write': smt_write, 'SMT_Read': smt_read,
        'SMT_Read_Bytes': smt_read_bytes, 'SMT_Write_Bytes': smt_write_bytes,
        'nand_read_skip_bad': nand_read_skip_bad, 'nand_write_skip_bad': lambda c: 0,
        'filp_open': filp_open, 'filp_close': lambda c: 0,
        'vfs_stat': lambda c: -2,        # no /configs/bosa/*.bob files
        '__udelay': lambda c: 0,
        '__floatsisf': floatsisf, '__divsf3': divsf3,
        'down_interruptible': lambda c: 0, 'up': lambda c: 0,
    }


def emulate(ko_path, bosa_img, verbose=False, chip_id=b'UX3320B1'):
    mem = Memory()
    mem.add(STACK_TOP - STACK_SIZE, STACK_SIZE)
    mem.add(RET_MAGIC, 16)
    mem.add(THREAD_INFO, 0x2000)
    named, stubs = load_module(ko_path, mem)
    chip = UX3320Model(chip_id)
    log = [] if verbose else None
    cpu = CPU(mem, stubs, make_hooks(chip, bosa_img, log))
    rv = cpu.call(named['bosa_chip_init'], [])
    return chip, cpu, rv, log, named, mem


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('ko', help='stock /lib/driver/bosa_ux3320.ko')
    ap.add_argument('bosa', help='bosa partition image (>= 512 bytes)')
    ap.add_argument('--out', help='write the 768-byte register image here (per-unit secret!)')
    ap.add_argument('-v', action='store_true', help='print stock printk format strings seen')
    ap.add_argument('--chip-id', default='UX3320B1',
                    help='chip ID the model returns (bank 3 0xF5); the G-2425G reads UX3320S0')
    a = ap.parse_args()
    img = open(a.bosa, 'rb').read()
    chip, cpu, rv, log, _, _ = emulate(a.ko, img, a.v, a.chip_id.encode())
    print('bosa_chip_init returned %d after %d instructions' % (s32(rv), cpu.steps))
    print('UX3320 writes: %d, reads: %d, banks touched: %s' %
          (len(chip.writes), chip.reads, sorted({b for b, r, v in chip.writes if r >= 0x80})))
    if cpu.unknown_stubs:
        print('unhooked externals called (returned 0): %s' % ', '.join(sorted(cpu.unknown_stubs)))
    if log is not None:
        for line in log:
            print('  printk:', line)
    bad = check_image(chip.image())
    print('ux3320.c image check: %s' % ('PASS' if bad is None else 'FAIL (%s)' % bad))
    if a.out:
        open(a.out, 'wb').write(chip.image())
        print('wrote %s (768 bytes)' % a.out)


if __name__ == '__main__':
    main()
