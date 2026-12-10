#!/usr/bin/env python3
"""trdiff.py A.tr B.tr [context]: the first record where two {pc, insn} traces
(ppc_iss --bintrace / DingusPPC DPPC_TRACE) differ, with the records around it."""
import sys, struct, mmap

def main():
    a, b = sys.argv[1], sys.argv[2]
    ctx = int(sys.argv[3]) if len(sys.argv) > 3 else 8
    fa, fb = open(a, 'rb'), open(b, 'rb')
    ma = mmap.mmap(fa.fileno(), 0, access=mmap.ACCESS_READ)
    mb = mmap.mmap(fb.fileno(), 0, access=mmap.ACCESS_READ)
    n = min(len(ma), len(mb)) // 8
    # binary search is wrong for traces (they can re-converge); scan in chunks
    step = 1 << 20
    i = 0
    while i < n:
        j = min(n, i + step)
        if ma[8*i:8*j] != mb[8*i:8*j]:
            while ma[8*i:8*i+8] == mb[8*i:8*i+8]:
                i += 1
            break
        i = j
    if i >= n:
        print(f"identical for {n} records")
        return
    print(f"first difference at record {i}")
    for k in range(max(0, i - ctx), min(n, i + ctx)):
        pa, ia = struct.unpack('>II', ma[8*k:8*k+8])
        pb, ib = struct.unpack('>II', mb[8*k:8*k+8])
        mark = '  ' if (pa, ia) == (pb, ib) else '**'
        print(f"{mark} {k:10d}  {pa:08x} {ia:08x}   {pb:08x} {ib:08x}")

main()
