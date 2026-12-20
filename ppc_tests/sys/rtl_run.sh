#!/bin/bash
# rtl_run.sh: the --system directed tests on the RTL (ooo_core -s) under the
# checker.  NO_FP leaves out what needs an FPU.
cd "$(dirname "$0")"
# the CPU model (machine.vh PPC_750, as the Makefile greps it): the tests' PVR checks follow it
CPU=$(grep -q '^`define PPC_750' ../../machine.vh && echo -DPPC_750)
B=build; mkdir -p $B
rc=0
for t in ${@:-exc mmu irq misalfp stwcxf stwcxi resvsnp resvdma}; do
  X=; [ $t = resvsnp -o $t = stwcxi ] && X="--snoop-every ${SNOOP:-401} --snoop-line 3145728"
  [ $t = resvdma ] && X="-c 0 --dma-every ${DMA:-701} --dma-line 3145728 $DMA_OPT"
  clang -target powerpc-unknown-linux-gnu $CPU -DNO_FP -I. -c $t.S -o $B/${t}_rtl.o && ld.lld -static -e _start -Ttext=0 $B/${t}_rtl.o -o $B/${t}_rtl.elf || { echo "BUILD FAIL $t"; rc=1; continue; }
  timeout 1800 ../../ooo_core -s $X -f $B/${t}_rtl.elf > $B/$t.rtl 2>&1
  if grep -qE '^PASS|^sim-control exit\(0\)' $B/$t.rtl; then
    echo "PASS $t ($(grep -o 'instructions retired = [0-9]*, cycles = [0-9]*' $B/$t.rtl), $(grep -o 'exceptions taken = [0-9]*' $B/$t.rtl))"
  else
    echo "FAIL $t"; grep -vE '^retiring' $B/$t.rtl | tail -8; rc=1
  fi
done
exit $rc
