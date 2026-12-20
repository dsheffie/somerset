#!/bin/bash
# run_resv.sh NAME KNOB=VAL ... -- check a variant of ppc_resv.m with Rumur (THREADS=N, default 4)
HERE=$(cd "$(dirname "$0")" && pwd)
BUILD=${MURPHI_BUILD:-$HERE/build}
set -e
N=$1; shift
D=$BUILD/$N; mkdir -p "$D"
cp "$HERE/ppc_resv.m" "$D/$N.m"
for kv in "$@"; do k=${kv%=*}; v=${kv#*=}; sed -i "s/^  $k: [0-9]*;/  $k: $v;/" "$D/$N.m"; grep -q "^  $k: $v;" "$D/$N.m" || { echo "knob $k not found"; exit 1; }; done
cd "$D"
rumur --threads "${THREADS:-4}" --deadlock-detection off --counterexample-trace diff --max-errors 1 --output "$N.c" "$N.m" > rumur.log 2>&1
cc -std=c11 -O3 -march=native -pthread -mcx16 -o "$N" "$N.c" -latomic >> rumur.log 2>&1
timeout "${TMO:-300}" "./$N" > run.log 2>&1 || true
printf '%-14s %-46s ' "$N" "$*"
grep -oE 'atomic: [a-z. A-Z]*|lost: [a-zA-Z ]*|w1: [a-zA-Z ]*|live: [a-zA-Z .]*|No error found' run.log | sort -u | tr '\n' ';'
grep -oE '[0-9]+ states' run.log | tail -1
