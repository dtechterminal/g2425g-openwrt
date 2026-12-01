#!/usr/bin/env python3
"""Nokia/ALU "RI" (ri / riback partition) parser for the G-2425G.

Layout source (VERIFIED): the field table in the stock kernel module
/lib/driver/scfg.ko (.data, 0x98-byte entries: name, offset, length,
ascii-flag, ...) and the checksum routine scfg_drv_checksum() in the same
module:
    Checksum  (0x7c, LE16) = -(sum of bytes 0x00..0x7b) & 0xffff
    Checksum1 (0xfc, LE16) = -(sum of bytes 0x80..0xfb) & 0xffff
A second 0x258-byte-offset record exists in the partition and carries its own
valid Checksum at +0x7c; the stock driver reads the first one.

GPON-relevant fields:
    MfrID      0x02  4  ASCII   -> GPON vendor ID (Serial_Number_ONU bytes 0..3)
    G984Serial 0x58  4  binary  -> vendor-specific serial number (VSSN)
    Password   0x4e 10  binary  -> 10-byte G.984.3 PLOAM password  [I]
    SLID       0xe4 16  binary  -> Nokia subscriber location ID     [I]
    MACAddress 0x3e  6  binary

By default this tool prints STRUCTURE ONLY (offsets, lengths, checksum status,
whether a field is blank). Values are printed only with --reveal, because the
RI holds per-unit secrets (serial, PLOAM password, MACs, Wi-Fi keys). Never
paste --reveal output into notes, git, issues or chat.
"""
import argparse
import struct
import sys

# name, offset, length, ascii  (scfg.ko field table, in table order)
RI_FIELDS = [
    ("Format", 0x00, 2, True),
    ("MfrID", 0x02, 4, True),
    ("Factorycode", 0x06, 2, True),
    ("HardwareVersion", 0x08, 12, True),
    ("ICS", 0x14, 2, True),
    ("YPSerialNum", 0x16, 16, True),
    ("CleiCode", 0x26, 10, True),
    ("Mnemonic", 0x30, 8, True),
    ("ProgDate", 0x38, 6, True),
    ("MACAddress", 0x3e, 6, False),
    ("DeviceIDPref", 0x44, 2, False),
    ("SWImage", 0x46, 2, False),
    ("OnuMode", 0x48, 2, False),
    ("Mnemonic2", 0x4a, 4, True),
    ("Password", 0x4e, 10, False),
    ("G984Serial", 0x58, 4, False),
    ("HWConfiguration", 0x5c, 8, False),
    ("PartNumber", 0x64, 12, True),
    ("Variant", 0x6e, 2, True),
    ("Spare4", 0x70, 12, False),
    ("Checksum", 0x7c, 2, False),
    ("InserviceReg", 0x7e, 2, False),
    ("UserName", 0x80, 16, True),
    ("UserPassword", 0x90, 8, True),
    ("MgntUserName", 0x98, 16, True),
    ("MgntUserPassword", 0xa8, 8, True),
    ("SSID-1Name", 0xb0, 16, True),
    ("SSID-1Password", 0xc0, 8, True),
    ("SSID-2Name", 0xc8, 16, True),
    ("SSID-2Password", 0xd8, 8, True),
    ("OperatorID", 0xe0, 4, True),
    ("SLID", 0xe4, 16, False),
    ("CountryID", 0xf4, 2, True),
    ("GroupID", 0xf6, 4, False),
    ("Spare5", 0xfa, 2, False),
    ("Checksum1", 0xfc, 2, False),
    ("Spare6", 0xfe, 2, False),
    ("RollbackFlag", 0x100, 2, False),
]
FIELD = {f[0]: f for f in RI_FIELDS}
SECOND_RECORD = 0x258


def ri_sum_checksum(buf, start, end):
    return (-sum(buf[start:end])) & 0xFFFF


def check(buf, base=0):
    c0 = struct.unpack_from('<H', buf, base + 0x7c)[0] == ri_sum_checksum(buf, base, base + 0x7c)
    c1 = struct.unpack_from('<H', buf, base + 0xfc)[0] == ri_sum_checksum(buf, base + 0x80, base + 0xfc)
    return c0, c1


def field_bytes(buf, name, base=0):
    _, off, ln, _ = FIELD[name]
    return buf[base + off:base + off + ln]


def gpon_identity(buf):
    """Return (serial_string, vendor_id_bytes, vssn_bytes, password_bytes)."""
    vid = field_bytes(buf, "MfrID")
    vssn = field_bytes(buf, "G984Serial")
    pw = field_bytes(buf, "Password")
    return vid.decode('ascii', 'replace') + vssn.hex().upper(), vid, vssn, pw


def blank(b):
    return all(x in (0x00, 0xff) for x in b)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('image', help='raw ri or riback partition dump')
    ap.add_argument('--reveal', action='store_true',
                    help='print field VALUES (secrets!) instead of structure only')
    ap.add_argument('--get', metavar='FIELD', help='print one field (needs --reveal)')
    ap.add_argument('--gpon', action='store_true',
                    help='print GPON SN and PLOAM password (needs --reveal)')
    a = ap.parse_args()
    buf = open(a.image, 'rb').read()
    if len(buf) < 0x200:
        sys.exit('image too small')

    if (a.get or a.gpon) and not a.reveal:
        sys.exit('refusing to print secret values without --reveal')
    if a.get:
        name, off, ln, asc = FIELD[a.get]
        b = field_bytes(buf, a.get)
        print(b.rstrip(b'\0\xff').decode('ascii', 'replace') if asc else b.hex())
        return
    if a.gpon:
        sn, _, _, pw = gpon_identity(buf)
        print('gpon_sn=%s' % sn)
        print('ploam_password_hex=%s' % pw.hex())
        return

    for base, label in ((0, 'record@0x000'), (SECOND_RECORD, 'record@0x258')):
        c0, c1 = check(buf, base)
        print('%s: Checksum(0x7c) %s, Checksum1(0xfc) %s' %
              (label, 'OK' if c0 else 'BAD', 'OK' if c1 else 'BAD'))
    print('%-16s %6s %4s %-6s %s' % ('field', 'offset', 'len', 'type', 'value' if a.reveal else 'state'))
    for name, off, ln, asc in RI_FIELDS:
        b = buf[off:off + ln]
        if a.reveal:
            v = b.rstrip(b'\0\xff').decode('ascii', 'replace') if asc else b.hex()
        else:
            v = 'blank' if blank(b) else 'set'
        print('%-16s 0x%04x %4d %-6s %s' % (name, off, ln, 'ascii' if asc else 'bin', v))


if __name__ == '__main__':
    main()
