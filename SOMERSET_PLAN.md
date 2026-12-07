# somerset: superdupersparc -> 32-bit PowerPC (604-level UISA)

Fork of superdupersparc (2026-12-06).  Goal of the first cut: user-level
instructions, no MMU/protection, co-sim checker on.  The SPARC sources stay in
git history (and in ~/code/superdupersparc).

## ISS (done)
`ppc_iss` (interpret.cc/hh, iss_main.cc).  `ppc_tests/run.sh` runs each test
under ppc_iss --user, qemu-ppc and (C tests) the host; all must agree.
Architectural register layout (shared with the RTL rename, interpret.hh):

| index | register |
|---|---|
| 0 | zero (the `(rA|0)` source; physreg 0) |
| 1..32 | r0..r31 |
| 33..40 | CR field 0..7 (4 bits) |
| 41 | XER[CA] |
| 42 | XER without CA (SO, OV, byte count) |
| 43 | LR |
| 44 | CTR |

## RTL design, first cut

### Flags: per-field rename on the icc machinery
The SPARC icc PRF (exec.sv r_icc_prf, core.sv r_icc_*_rat) becomes the flag
PRF.  Its RAT goes from one entry to nine (CR0..CR7, CA), indexed by a field
number in the uop.  Each uop has at most ONE flag source and ONE flag
destination (as icc).  Entries grow from 16 to 32 (9 are always committed).

* cmp/cmpl/cmpi/cmpli -> flag dst CRn (and a dummy int dst, as SPARC cmp).
* record forms (Rc=1) -> int dst + flag dst CR0.
* CA writers (addc/adde/subfc/subfe/addze/addme/subfze/subfme/addic/subfic/
  srawi/sraw) -> int dst + flag dst CA; adde & co. also flag src CA.
* a record form that also writes CA (addic., adde., srawi., ...) -> cracked:
  uop0 = the op (rD, CA), uop1 = P_REC (rD -> CR0).
* bc/bclr/bcctr -> flag src = the BI field.
* crXXX/mcrf whose fields fit one source (ba, bb, bt in one field, or mcrf)
  -> flag src + flag dst.  Anything wider -> serializing slow path.

### XER: two renamed files (2026-12-06)
XER's CA (1 bit) and {SO, OV} (2 bits) are separate renamed register files
(machine.vh LG_XER_PRF_ENTRIES), each with its own RAT entry, free list,
in-flight bits and scheduler wakeup (core.sv r_x_*, exec.sv r_xca_prf /
r_xso_prf); a uop reads and writes either or both (uop.xsrc/xdst, XCA/XSO)
beside its GPRs and CR field.  So nothing XER-related cracks or serializes
except mullwo/divwo/divwuo:
* CA writers write XCA only (adde & co. read it); no dependence on SO/OV.
* OE=1 ALU forms read and write XSO (SO |= OV; the sticky SO chain is real).
* compares and record forms read XSO for SO; a record form with OE=1 takes the
  new SO.  addco., addeo., addic. are one uop (CR0 + XCA + XSO).
* mtxer: byte count (arch 42) + XCA + XSO; mfxer reads all three; mcrxr reads
  both files, writes the CR field and clears both.
* mullwo/divwo/divwuo serialize: OV/SO (and CR0) written in place at the
  committed XSO entry when the unit completes.
lswx/stswx (later) drain the machine and read the committed byte count.
An earlier version (8d29d5b) kept {SO, OV, CA} in one flag register; that made
every XER writer and every compare one serial chain.

### Serializing slow path (committed state in place)
A serializing op is alone in the machine (core.sv: allocates only into an
empty ROB, the front end restarts after it), so the alloc RATs equal the
retire RATs and it may read and write the committed flag registers in place
through the retire RAT: mfcr, multi-field mtcrf, multi-field CR logical ops,
and mullwo/divwo/divwuo (the other XER writers are renamed, above).

### Cracking (slot 0 only)
decode may split one instruction into two uops; core pushes both DQ slots from
it and leaves insn_two for the next cycle.  uop0 is not an architectural
retirement (no ISS step), uop1 is.  Used for: load/store with update (access,
then `addi/add rA`; an access fault leaves rA unchanged), record+CA forms.

### Load/store multiple and string ops
Later: a counter-driven sequencer modelled on the trap-entry injection
(core.sv w_trap_push), restart-whole-instruction on a fault.  First cut: illegal.

### Delay slots (windows: removed outright, see Status)
* decode never sets has_delay_slot / has_nullifying_delay_slot / annul_skip.
* l1i.sv: every predicted-taken case drops the sequential read like pd 10
  (`ba,a`); disable the branch-pair path; t_insn*.is_branch = 0; return stack
  pushes pc+4.  exec.sv not-taken pc = pc+4 (w_s_pc8 users).
* windows: CWP stays 0; arch indices 0..47 all resident from reset (r_grp_res
  all ones, reset_preg maps 0..47).  WMISS never fires.

### Traps
First cut: no interrupts.  PSR.ET stays 0, so any decode fault (illegal,
`sc`, `tw`) halts in error mode at its pc -- the bare-metal tests end with `sc`
and the checker compares halt pcs (ppc_iss without --user halts on sc too).

### Checker
Flag registers reach top.cc through DPI (flag PRF writes + flag retire-RAT
updates, as the FP registers do); XER through the per-retire sregs DPI.
top.cc is slimmed to the bare-metal path (no sun4m devices, checkpoints,
storms).

## Status (2026-12-06)
Milestones 1-4 done: `ppc_tests/rtl_regress.sh` passes (smoke, br, isa_rtl,
fib and sort in C) under the checker.  Register windows are gone: the integer
rename is flat (N_INT_ARCH_REGS 48, identity-mapped at reset, as r9999).
Known leftovers: LG_PRF_ENTRIES still 9 (sized for 136 windowed registers).

SPARC infrastructure stripped (still passing rtl_regress.sh, ppc_iss builds):
* delay slots: has_delay_slot/annul_skip/in_delay_slot/dcti, restart_npc and
  the l1i npc re-steer, the faulted-delay-slot serialize funnel, the DRAIN
  delay-slot arms, Fix-A (head_of_rob_ds_committable).  r_ds_done /
  drain_ds_complete stay as the restart flush-in-progress flag (exec flash
  clear, l1d dead-op drain).
* SPARC traps/state: PSR, TBR, WRPSR/RDPSR/RETT/RDTBR/WRTBR/RDWIM/WRWIM, trap
  vectoring (WRITE_EPC/EXCEPTION_DRAIN), MCR.NF skip, rtl_sregs DPI, irl.  Any
  fault halts in error mode at its pc.  The L1I's supervisor bit (psr_s) is
  tied to 0 (user): it becomes !MSR[PR].
* Y (HILO) and fcc (FCR) renames and the SPARC mul/div/mulscc/rdy/wry, FBfcc,
  LDFSR/STFSR/STDFQ, the FSR trap path; the MIPS CFC1/CTC1/BC1x/MOVCI.  The FP
  control register r_fcsr (rounding, TEM, cexc/aexc) stays for the FPU.
* SPARC integer memory ops: ldstub/swap/casa, ldd/std (dst2/srcD, ldd parking).
  The l1d/l2 keep their MEM_LDSTUB/MEM_SWAP/MEM_CAS and dst2 response paths.
* dead opcodes and exec arms (cc forms, tagged ops, Ticc, sethi, Bicc/call/jmpl,
  rdasr, sll/srl/sra/sub, IRQ, MIPS moves/CACHE ops/FP_CMOV).
* C++: sun4m devices, checkpoints, decode_sparc.sv, sparc_tests/, the
  sparc_iss and decode_test targets.
Kept for the PowerPC MMU: mmu.sv/tlb.sv, the L1I/L1D TLBs and walker, MCR /
mmu_preload, uop.asi.

## Status, milestone 5 (2026-12-06)
Serializing slow path in: mfcr, multi-field mtcrf, multi-field CR logical ops
(P_CRLOG_SER), mcrxr, mtxer, the OE=1 forms (incl. mullwo/divwo/divwuo, OV at
the unit's completion).  exec.sv holds the committed XER (r_xer, decode's
constant) and writes the committed flags in place through the flag retire RAT
(core.sv w_flag_rrat).  A serializing op restarts at pc + 4.
lmw/stmw: core.sv's decode-queue sequencer (r_seq_k), one LW/SW per cycle,
crack0 on all but the r31 access.  String ops (lswi/lswx/stswi/stswx) are still
illegal (byte-granular, unaligned EAs: wait for the misaligned-access work).
Regression: rtl_regress.sh adds slow.S and lmw.S (7 tests).

## Misaligned loads (2026-12-06)
Inside a 16-byte line: the normal path (l1d.sv cl_bytes32 extracts at any
offset).  Across a line (and so across a page): exec.sv's LSU replays the
entry as two aligned-word halves -- MEM_LWL at EA, then MEM_LWR at EA + 3
with the first half's bytes in req.data (MIPS big-endian LWL/LWR semantics,
from r9999).  The first answer is flagged `partial`: no register write, the
core ignores it (no ROB count), the LSU keeps the bytes (r_mem_sched_part)
and re-arms (r_mem_sched_ph).  A crossing halfword is the top half of the
merged word (req.split_w).  Each half is its own aligned access, so
forwarding/disambiguation stay word-granular and a page split gets two
translations.  ppc_tests/misld.S.
Known gap: snoop replay (core.sv r_ld_line) records only the line of the
half last issued, so a DMA snoop to the first half's line between the halves
is not caught.  Stores still trap when misaligned.  A fault on either half
(once the MMU is on) needs fault-ordering work (user, 2026-12-06).

## Renamed XER (2026-12-06)
See "XER: two renamed files" above.  ppc_tests/xer.S (OE/carry/compare/record
mix with random mtxer/mcrxr and SO-dependent branches); rtl_regress.sh 9 tests.

## Deferred (user, 2026-12-06)
Misaligned and cache-line-crossing accesses: still trap (as the SPARC LSU did)
until the bigger pieces are done.  Then: unaligned within a line in hardware,
line-crossing -> alignment exception (OS emulates), as axpcore-fixes'
nu_l1d.sv does (it faults; it does not replay the second half).
String ops (lswi/lswx/stswi/stswx) land with it: the lmw/stmw sequencer with a
decode-time length (NB immediate, or XER's byte count -- also a decode
constant), a register count that wraps r31 -> r0, and special last-uop
opcodes for a partial register (left-justified 1-3 byte load, byte-masked
store).  Every access is EA + 4k, so unaligned support covers the rest.

## Milestones
1. straight-line integer code (ALU, compares, record forms, loads/stores)
2. branches: bc/b/bl/blr/bctr, predecode, no delay slots
3. cracking: update forms, record+CA
4. the C tests (fib, sort) and isa.S under the checker
5. serializing slow path; then lmw/stmw/string sequencer; FP arithmetic
