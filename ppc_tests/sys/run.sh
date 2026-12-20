#!/bin/bash
# run.sh: the --system directed tests on ppc_iss -s.  Each test ends by storing
# its result to the sim-control register: exit code 0 = pass, n = check n failed.
cd "$(dirname "$0")"
# the CPU model (machine.vh PPC_750, as the Makefile greps it): the tests' PVR checks follow it
CPU=$(grep -q '^`define PPC_750' ../../machine.vh && echo -DPPC_750)
B=build; mkdir -p $B
rc=0
for t in ${@:-exc mmu stwcxf}; do
  clang -target powerpc-unknown-linux-gnu $CPU -I. -c $t.S -o $B/$t.o && ld.lld -static -e _start -Ttext=0 $B/$t.o -o $B/$t.elf || { echo "BUILD FAIL $t"; rc=1; continue; }
  timeout 60 ../../ppc_iss -s -f $B/$t.elf > $B/$t.out 2>&1
  r=$?
  if [ $r = 0 ]; then
    echo "PASS $t ($(grep -o '[0-9]* insns' $B/$t.out))"
  else
    echo "FAIL $t (exit $r)"; tail -3 $B/$t.out; rc=1
  fi
done
exit $rc
