#!/usr/bin/env python3
"""Generate disposable test inputs and independent IETF AEAD answers."""
import ctypes
from ctypes.util import find_library
import secrets
import sys

sodium = ctypes.CDLL(find_library("sodium") or "libsodium.so")
encrypt = sodium.crypto_aead_chacha20poly1305_ietf_encrypt
pointer = ctypes.c_void_p
size = ctypes.c_ulonglong
encrypt.argtypes = [pointer, ctypes.POINTER(size), pointer, size, pointer,
                    size, pointer, pointer, pointer]
if sodium.sodium_init() < 0:
    sys.exit("libsodium initialization failed")


def c_bytes(data):
    return '(const unsigned char *)"' + ''.join(f'\\x{x:02x}' for x in data) + '"'


def record(key, nonce, ad, msg):
    out = ctypes.create_string_buffer(len(msg) + 16)
    length = size()
    if encrypt(out, ctypes.byref(length), msg, len(msg), ad, len(ad),
               None, nonce, key) or length.value != len(out):
        sys.exit("libsodium encryption failed")
    fields = [str(len(ad)), str(len(msg)), *map(c_bytes, (key, nonce, ad, msg, out.raw))]
    print('    {' + ', '.join(fields) + '},')
    return out.raw


print('static const struct vector {')
print('    unsigned int ad_len, len;')
print('    const unsigned char *key, *nonce, *ad, *msg, *sealed;')
print('} vectors[] = {')
# RFC 8439 section 2.8.2. The first nonce word is nonzero in this vector.
rfc = record(bytes(range(128, 160)), bytes.fromhex('070000004041424344454647'),
             bytes.fromhex('50515253c0c1c2c3c4c5c6c7'),
             b"Ladies and Gentlemen of the class of '99: If I could offer you only "
             b"one tip for the future, sunscreen would be it.")
if rfc.hex() != ('d31a8d34648e60db7b86afbc53ef7ec2a4aded51296e08fea9e2b5a736ee62d6'
                 '3dbea45e8ca9671282fafb69da92728b1a71de0a9e060b2905d6a5b67ecd3b36'
                 '92ddbd7f2d778b8c9803aee328091b58fab324e4fad675945585808b4831d7bc'
                 '3ff4def08e4b7a9de576d26586cec64b61161ae10b594f09e26a7e902ecbd0600691'):
    sys.exit("RFC 8439 section 2.8.2 mismatch")
lengths = [0, 1, 15, 16, 17, 63, 64, 65, 128, 1024, 1424, 1500]
lengths.extend(secrets.randbelow(1501) for _ in range(52))
for i, length in enumerate(lengths):
    counter = (0 if i == 0 else 2**64 - 1 if i == 1 else secrets.randbits(64))
    record(secrets.token_bytes(32), bytes(4) + counter.to_bytes(8, 'little'),
           b'', secrets.token_bytes(length))
print('};')
