#!/bin/bash
# Dhrystone 2.1 bare metal on ppc_iss / ooo_core: ./build.sh [runs]
# -> build/dhry_<runs>.elf; r3 = 0x600d at the halting sc when every final
# value checks out.  -O2, -DNO_FP (the timing doubles are stored to globals otherwise).
cd "$(dirname "$0")"
RUNS=${1:-2000}
B=build
mkdir -p $B
O="-target powerpc-unknown-linux-gnu -mcpu=604e -O2 -ffreestanding -fno-builtin -nostdlib -fno-pic -fno-pie -w -Iinc -DDHRY_RUNS=$RUNS -DNO_FP"
clang $O -c dhry21a.c -o $B/dhry21a_$RUNS.o || exit 1
clang $O -c dhry21b.c -o $B/dhry21b.o || exit 1
clang $O -c dhry_rt.c -o $B/dhry_rt.o || exit 1
ld.lld -static -e _start -Ttext=0x10000 -o $B/dhry_$RUNS.elf $B/dhry_rt.o $B/dhry21a_$RUNS.o $B/dhry21b.o
