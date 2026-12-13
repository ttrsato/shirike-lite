#!/usr/bin/env python3
"""Recompute Go Configure .ffpga nvmData checksum (SLG47910V-bb).

Algorithm (reverse-engineered 2026-12-13, verified on 7 files and by
GP6 opening/building an XML-edited project):
  bits = nvmData bytes expanded LSB-first (480 bits)
  seq  = bits at ADDRS (139 project-register bits) + TAIL (21 bits)
  pack seq LSB-first into 20 bytes
  crc  = zlib.crc32(packed) ^ 0xFFFFFFFF   (init FFFFFFFF, no final xor)
"""
import re
import sys
import zlib

ADDRS = (list(range(0, 27)) + [28, 29] + list(range(192, 218))
         + list(range(224, 306)) + [320, 321])
TAIL = '011000001100001000000'

def compute(nvm_bytes):
    bits = [(b >> i) & 1 for b in nvm_bytes for i in range(8)]
    seq = ''.join(str(bits[a]) for a in ADDRS) + TAIL
    packed = bytes(int(seq[i:i+8][::-1], 2) for i in range(0, 160, 8))
    return (zlib.crc32(packed) & 0xFFFFFFFF) ^ 0xFFFFFFFF

def update(path):
    """nvmData の値から crc32 を計算し直す。crc32 の文字以外は 1 バイトも変えない。"""
    with open(path, 'rb') as f:
        data = f.read()
    nvm = re.findall(rb'<nvmData[^>]*>([^<]*)</nvmData>', data)
    if len(nvm) != 1:
        sys.exit('error: %s: <nvmData> が %d 箇所' % (path, len(nvm)))
    crc = compute([int(t, 16) for t in nvm[0].split()])
    new, n = re.subn(rb'(</nvmData>\s*<checksum crc32=")0x[0-9A-Fa-f]+(")',
                     lambda m: m.group(1) + b'0x%08X' % crc + m.group(2), data)
    if n != 1:
        sys.exit('error: %s: <nvmData> 直後の <checksum> が %d 箇所' % (path, n))
    if new != data:
        with open(path, 'wb') as f:
            f.write(new)
    return crc

if __name__ == '__main__':
    if len(sys.argv) < 2:
        sys.exit('usage: ffpga_checksum.py <project.ffpga> ...')
    for p in sys.argv[1:]:
        print(p, '0x%08X' % update(p))
