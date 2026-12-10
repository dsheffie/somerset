#!/usr/bin/env python3
"""streamcmp.py A B [MAX]: compare two {pc, insn} trace streams (FIFOs) chunk by
chunk without storing them; on the first difference print the record index
and context from both sides, then exit (the writers get SIGPIPE)."""
import sys, struct

CH = 1 << 20   # records per chunk

def show(tag, buf, base, lo, hi):
    for k in range(lo, hi):
        if 8 * k + 8 <= len(buf):
            pc, ins = struct.unpack('>II', buf[8*k:8*k+8])
            print(f"  {tag} {base + k:12d}  {pc:08x} {ins:08x}")

def main():
    fa, fb = open(sys.argv[1], 'rb'), open(sys.argv[2], 'rb')
    mx = int(sys.argv[3]) if len(sys.argv) > 3 else 1 << 62
    n = 0
    prev_a = b''
    while n < mx:
        a = fa.read(8 * CH)
        b = fb.read(8 * CH)
        m = min(len(a), len(b)) // 8
        if a[:8*m] != b[:8*m]:
            k = next(i for i in range(m) if a[8*i:8*i+8] != b[8*i:8*i+8])
            print(f"first difference at record {n + k}")
            lo = max(0, k - 12)
            show('A', a, n, lo, min(m, k + 6))
            show('B', b, n, lo, min(m, k + 6))
            return
        n += m
        if len(a) < 8 * CH or len(b) < 8 * CH:
            print(f"identical for {n} records (A {'ended' if len(a) < 8*CH else 'more'}, B {'ended' if len(b) < 8*CH else 'more'})")
            return
        if (n // CH) % 100 == 0:
            print(f"  ... {n} identical", flush=True)
    print(f"identical for {n} records (limit)")

main()
