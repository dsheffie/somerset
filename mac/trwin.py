#!/usr/bin/env python3
"""trwin.py TRACE first last: disassemble records [first, last) of a {pc, insn}
trace (ppc_iss --bintrace / DingusPPC DPPC_TRACE)."""
import sys, struct, mmap
import capstone

def main():
    f = open(sys.argv[1], 'rb')
    m = mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ)
    a, b = int(sys.argv[2]), int(sys.argv[3])
    md = capstone.Cs(capstone.CS_ARCH_PPC, capstone.CS_MODE_32 | capstone.CS_MODE_BIG_ENDIAN)
    for k in range(a, min(b, len(m) // 8)):
        pc, ins = struct.unpack('>II', m[8*k:8*k+8])
        d = list(md.disasm(struct.pack('>I', ins), pc))
        txt = f"{d[0].mnemonic} {d[0].op_str}" if d else '.long'
        print(f"{k:10d}  {pc:08x}  {ins:08x}  {txt}")

main()
