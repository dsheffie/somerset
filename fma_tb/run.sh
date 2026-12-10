#!/bin/bash
# fma_tb/run.sh [tb args]: build fpu_fma.sv under Verilator and check it against
# the ISS's fp_arith (fp_iss.cc + SoftFloat).
set -e
cd "$(dirname "$0")"
SF=../softfloat/build/Linux-x86_64-GCC
make -s -C $SF >/dev/null
verilator --cc --exe --build -j 4 -Wno-fatal -Wno-WIDTH -O3 \
  --top-module fpu_fma -I.. ../fpu_fma.sv ../count_leading_zeros.sv \
  tb.cc ../fp_iss.cc \
  -CFLAGS "-O2 -std=c++14 -I$PWD/../softfloat/source/include" \
  -LDFLAGS "-flto -fuse-ld=lld $PWD/$SF/softfloat.a" -o fma_tb > build.log 2>&1 || { tail -30 build.log; exit 1; }
./obj_dir/fma_tb "$@"
