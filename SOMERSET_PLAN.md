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

### XER SO/OV/BC: not renamed
Every writer of SO/OV/BC (the OE=1 forms, mtxer, mcrxr) is serializing and
writes a committed core flop r_xer in place.  Decode takes r_xer as an input
(like the SPARC PSR bits): record forms and compares get SO as a constant,
lswx/stswx the byte count.  mfxer = r_xer constant | the CA flag source.

### Serializing slow path (committed state in place)
A serializing op is alone in the machine (core.sv: allocates only into an
empty ROB, the front end restarts after it), so the alloc RATs equal the
retire RATs and it may read and write the committed flag registers in place
through the retire RAT: mfcr, multi-field mtcrf, multi-field CR logical ops,
mcrxr, mtxer, the OE=1 forms.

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
Known leftovers: LG_PRF_ENTRIES still 9 (sized for 136 windowed registers);
dead SPARC exec arms (S_RDPSR/S_WRPSR/S_RETT...); sparc_tests/ and the
tb_decode_sparc unit test are stale.

## Milestones
1. straight-line integer code (ALU, compares, record forms, loads/stores)
2. branches: bc/b/bl/blr/bctr, predecode, no delay slots
3. cracking: update forms, record+CA
4. the C tests (fib, sort) and isa.S under the checker
5. serializing slow path; then lmw/stmw/string sequencer; FP arithmetic
