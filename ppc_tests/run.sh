#!/bin/bash
# run.sh: build the C tests for ppc32, run each under ppc_iss --user, qemu-ppc
# and (host build of the same C) the host, and diff the outputs.
cd "$(dirname "$0")"
B=build; mkdir -p $B
CF="-target powerpc-unknown-linux-gnu -O2 -fno-pic -fno-pie -ffreestanding -fno-builtin -nostdlib -static -fuse-ld=lld -Wl,-Ttext=0x10000000"
rc=0
for t in fib sort; do
  clang $CF $t.c -o $B/$t.elf || { echo "BUILD FAIL $t"; rc=1; continue; }
  ../ppc_iss -u -f $B/$t.elf > $B/$t.iss 2> $B/$t.iss_err
  qemu-ppc $B/$t.elf > $B/$t.qemu
  sed -e 's/#include "crt.h"/#include <stdio.h>\n#define puthex(v) printf("0x%08x\\n",(unsigned)(v))\n#define puts_(s) printf("%s",s)/' $t.c > $B/${t}_host.c
  cc -O1 -w $B/${t}_host.c -o $B/${t}_host && $B/${t}_host > $B/$t.host
  if cmp -s $B/$t.iss $B/$t.qemu && cmp -s $B/$t.iss $B/$t.host; then
    echo "PASS $t ($(grep -o '[0-9]* insns' $B/$t.iss_err))"
  else
    echo "FAIL $t"; diff $B/$t.iss $B/$t.qemu | head; diff $B/$t.iss $B/$t.host | head; tail -3 $B/$t.iss_err; rc=1
  fi
done
# asm coverage: ISS vs qemu only
clang -target powerpc-unknown-linux-gnu -c isa.S -o $B/isa.o && clang $CF isa_main.c $B/isa.o -o $B/isa.elf || { echo "BUILD FAIL isa"; exit 1; }
../ppc_iss -u -f $B/isa.elf > $B/isa.iss 2> $B/isa.iss_err
qemu-ppc $B/isa.elf > $B/isa.qemu
if cmp -s $B/isa.iss $B/isa.qemu; then
  echo "PASS isa ($(grep -o '[0-9]* insns' $B/isa.iss_err), $(tail -1 $B/isa.iss))"
else
  echo "FAIL isa"; diff $B/isa.iss $B/isa.qemu | head -20; tail -3 $B/isa.iss_err; rc=1
fi
# FP semantics sweep: ISS vs qemu, with qemu's known departures named in fp_cmp.py
clang $CF fp.c -o $B/fp.elf || { echo "BUILD FAIL fp"; exit 1; }
../ppc_iss -u -f $B/fp.elf > $B/fp.iss 2> $B/fp.iss_err
qemu-ppc $B/fp.elf > $B/fp.qemu
python3 fp_cmp.py $B/fp.iss $B/fp.qemu || rc=1
exit $rc
