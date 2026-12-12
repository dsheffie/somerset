#!/usr/bin/env bash
# gen_kansas_fpga.sh -- regenerate hdl/mipscore.v, the one Verilog file the
# ultra96v2-kansas "axi_is_the_worst" IP synthesizes (the IP is Kodiak's,
# whose component.xml lists mipscore.v: the name is kept so it never needs
# re-packaging), from the Kansas SoC (kansas_soc.sv and the somerset core in
# the repo root, plus arm_snoop.sv here) via sv2v with KANSAS_SOC defined.
# Then copies the AXI wrapper (ip_hdl/*.v, Kodiak's with kansas_soc in
# kodiak_soc's place) next to it.
#
# Then synth with ~/fpga/ultra96v2-kansas/rebuild_kansas.tcl (Vivado batch):
#   vivado -mode batch -source ~/fpga/ultra96v2-kansas/rebuild_kansas.tcl -tclargs impl_1
set -eu
FPGA="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$FPGA/.." && pwd)"
HDL="$FPGA/hdl"
[ -d "$HDL" ] || { echo "[gen_kansas_fpga] ERROR: $HDL (symlink to the IP's hdl dir) missing" >&2; exit 1; }
echo "[gen_kansas_fpga] somerset @ $(git -C "$ROOT" rev-parse --short HEAD)$(git -C "$ROOT" diff --quiet || echo ' +local changes')"

CORE=$(cd "$ROOT" && ls *.sv | sed "s#^#$ROOT/#")
OUT="$(mktemp)"
sv2v -I"$ROOT" -DFPGA -DKANSAS_SOC $CORE "$FPGA"/arm_snoop.sv > "$OUT"
[ -s "$OUT" ] || { echo "[gen_kansas_fpga] ERROR: empty sv2v output" >&2; exit 1; }
if grep -q 'import "DPI-C"' "$OUT"; then
  echo "[gen_kansas_fpga] ERROR: a DPI import reached the FPGA netlist" >&2
  exit 1
fi
cp "$OUT" "$HDL/mipscore.v"
rm -f "$OUT"
cp "$FPGA"/ip_hdl/*.v "$HDL"/
echo "[gen_kansas_fpga] wrote hdl/mipscore.v ($(wc -c < "$HDL/mipscore.v") bytes, $(grep -c '^module' "$HDL/mipscore.v") modules) + $(ls "$FPGA"/ip_hdl/*.v | wc -l) wrapper files"
