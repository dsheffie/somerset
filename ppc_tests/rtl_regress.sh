#!/bin/bash
# rtl_regress.sh: build the bare-metal tests and run each on ooo_core with the
# co-sim checker; every one must end "PASS: RTL and ISS halt in error mode".
cd "$(dirname "$0")"
B=build; mkdir -p $B
CF="-target powerpc-unknown-linux-gnu -O2 -fno-pic -fno-pie -ffreestanding -fno-builtin -nostdlib -static -fuse-ld=lld -Wl,-Ttext=0x10000"
for t in smoke br isa_rtl slow lmw misld misld2 xer rsv misst misfp tw str fpls fpscr fparith fpcmp fma rsqrte fpdenorm ctrq fctpipe; do
  clang -target powerpc-unknown-linux-gnu -c $t.S -o $B/$t.o && ld.lld -static -e _start -Ttext=0x10000 $B/$t.o -o $B/$t.elf || exit 1
done
for t in fib sort; do
  clang $CF -DBARE $t.c -o $B/${t}_bare.elf || exit 1
done
# Dhrystone 2.1, bare metal (dhrystone/build.sh): main's result, 0x600d when every
# final value checks out, is r3 at the halting sc (the checker compares r3)
dhrystone/build.sh 2000 && cp dhrystone/build/dhry_2000.elf $B/dhry.elf || exit 1
if ! ../ppc_iss -f $B/dhry.elf -d 2>&1 | grep -qE 'r3 600d( |$)'; then
  echo "FAIL dhry (ISS result is not 0x600d)"; exit 1
fi
rc=0
for t in smoke br isa_rtl slow lmw misld misld2 xer rsv misst misfp tw str fpls fpscr fparith fpcmp fma rsqrte fpdenorm ctrq fctpipe sort_bare fib_bare dhry; do
  timeout 1800 ../ooo_core -f $B/$t.elf > $B/$t.rtl 2>&1
  if grep -q '^PASS' $B/$t.rtl; then
    echo "PASS $t ($(grep -o 'instructions retired = [0-9]*, cycles = [0-9]*' $B/$t.rtl))"
  else
    echo "FAIL $t"; grep -E 'FAIL|does not match|DESYNC|no retire' $B/$t.rtl | head -3; rc=1
  fi
done
exit $rc
