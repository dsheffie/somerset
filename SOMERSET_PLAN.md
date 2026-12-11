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

## FPGA (2026-12-07)
Out-of-context synth + P&R of core_l1d_l1i, xczu3eg, 100 MHz:
* integer PRF 512 -> 128 (LG_PRF_ENTRIES 7): 55.0K -> 46.8K LUTs post-synth,
  46.3K routed (Kodiak's core: 61.6K).
* TLB sizes: deferred until virtual memory exists (user).  N_ITLB_ENTRIES 16
  takes the icache tag -> ITLB CAM -> pa_reg path out of the top 40 (-0.4K LUT,
  -0.6K FF), but there is no miss-rate data yet.
* The worst path is the shared L1D <-> LSU loop (l1d r_req2 -> store-buffer
  mask -> exec mem scheduler pick -> r_sb_op LUTRAM -> DTLB hit -> L1D next
  state -> tag/data BRAM address), 26-32 levels, ~70% route.  Henry and Kodiak
  ship with the same path at +0.028 (it came with r9999 4c161c7, the store
  queue / non-blocking L1D); a fix belongs in the shared L1D, not here.

## Linux user programs on the RTL (2026-12-08)
`ooo_core -u -f prog [-a args...]` (and `ppc_iss -u ... -a`): static glibc
binaries under the checker.  An `sc` halts the RTL (ARCH_FAULT ->
FLUSH_FOR_HALT writes back and invalidates the L1D and L2); the ISS runs the
syscall once, the bytes it wrote (state_t::sc_wr) are copied into the RTL's
memory, and the RTL resumes at a fixed stub (0xffff8000: lwz/mtcrf/lwz from a
data slot, then sc) that loads r3 and CR0, then at sc + 4.  The process entry
registers get in the same way (lmw r1 from a slot).  The checker skips the
stubs' retirements.
* A resume from HALT now goes through DRAIN and RAT like a mispredict restart
  (core.sv): after a fault the younger ROB entries, their renames, their
  queued uops and machine_clr were left behind (harmless at reset only).
* Cost: a flushing halt is ~70K cycles (mostly the L2 walk); the testbench
  reports the halt cycles ("cycles in flush/halt").  Since 2026-12-08 only a
  syscall that may write guest memory (interpret.cc syscall_writes_memory:
  read, _llseek, statx, brk, mmap2, ...; and exit, for the final compare)
  flushes: the testbench raises core input halt_no_flush otherwise (sim only).
  The return stub carries r3/CR0 as immediates in code written fresh for each
  syscall (512-byte slots from 0xe0000000), so a skipped flush leaves nothing
  stale.  vortex's startup is all file I/O (read, _llseek): still ~70K cycles
  per syscall there, negligible over a whole run (~2200 in 6.3G insns).  Next
  step if it matters: small writes (_llseek's 8 bytes) as stores in the stub.
* lwarx/stwcx.: core.sv r_resv, set when a lwarx retires, cleared when a
  stwcx. retires.  stwcx. serializes, so it allocates with r_resv final: held,
  a store with update whose int half (P_STWCX) writes CR0 in place; not held,
  its store half is dropped at allocation.  The address is not compared (the
  architecture leaves a mismatch undefined; the ISS matches, qemu compares).
  One processor: nothing else clears it yet (snoops, once DMA/OS matter).
* dcbz: the lmw/stmw sequencer's eight word stores of zero; the AGU forces
  EA[4:0] = {k, 00} (uop.ppc[PPC_DCBZ]).
* lwzux/lbzux/lhzux/lhaux with rB = rD cracked load-first read the loaded rD
  for the update: now add-first (uop b may be a load).  TODO (MMU): a fault on
  the load is then taken with rA already updated.
* ppc_tests/rsv.S (dcbz, lwarx/stwcx., rB = rD update loads).
* Next blocker: glibc's __libc_start_call_main calls _setjmp (stfd f14-f31)
  before main, so every glibc program needs FP loads/stores on the RTL.
  For the integer work: a soft-float toolchain instead (below).

## Soft-float CINT95 + misaligned stores (2026-12-08)
* Toolchain: ~/bakeoff/buildroot configs/bakeoff_ppc_sf_defconfig (stock
  BR2_POWERPC_SOFT_FLOAT, 604e) -> /mnt/ssd/bakeoff-ppc-sf (toolchain only; /
  is full).  CINT95 -> ~/bakeoff/bin/ppc.sf: no FP instructions at all; all 8
  match the SPEC test outputs under qemu-ppc and ppc_iss.
* Misaligned-store census (ISS, test inputs): gcc 514 inside a line + 452
  crossing, ijpeg 256 inside, perl ~40 inside + 6 crossing, the rest none.
* Misaligned stores, any alignment, no trap (stores are not single-copy atomic
  when misaligned, so the halves need not be visible together):
  - inside the 16-byte line: one access.  make_mask/sb_line take any byte
    offset; the port-1 merge is a byte-mask merge.
  - across it: the first half is the same store truncated at the line (mask,
    sb_line); the second (mem_req_t.split_hi) is the bytes past it, to PA + 16
    at the same offset and the next L1D set.  The LSU slot (r_mem_sched_sp)
    commits twice: after the first half's st_done it re-arms (ph) instead of
    freeing.  A younger store may not commit until the second half has gone
    (t_mem_cmt_all); a younger load parks (BLK_SB_CONFLICT) on any older live
    crossing store (l1d r_sb_split) until both halves drain.
  - TODO (MMU): PA + 16 is wrong across a page; the second half needs its own
    translation before the store retires.
* ppc_tests/misst.S.
* csmith (2026-12-08; scratchpad csm.sh: csmith 2.3.0, soft-float -O2 static,
  qemu-ppc reference, ppc_iss, ooo_core --user under the checker when under 5M
  insns): seeds 1-406 -> 341 pass, 47 too long for qemu's 10 s, 18 hung.  All
  18: a line-crossing load (packed struct fields) whose first half missed under
  another miss.  BLK_MISS is cache-owned (the miss queue answers it, no wake),
  and the partial answer re-armed the LSU slot for its second half but left
  the BLK_MISS code, so it never issued again.  Fixed (exec.sv: a partial
  answer clears the block); ppc_tests/misld2.S (cold lines) hangs without it.

## Supervisor mode + MMU plan (user, 2026-12-08; steps 1, 3 done, 4 boots)
Order changed: supervisor/MMU before FP -- Linux boots with a soft-float
userland (user).  MMU = the 604's: BATs + 16 segment registers + a hardware
hashed page table walk (user picked it over the 603's software TLB reload and
BookE).  Platform: the minimum inside somerset now, but every core-side choice
must also suit a later real SoC that is a 604-based Mac (user), as Kodiak is to
the SS-20.  So the core gets only OEA state; devices stay out of it.

Architected state (OEA, 604e):
* MSR (EE PR FP ME FE0 SE BE FE1 IP IR DR RI LE ILE POW), SRR0/1, SPRG0-3, DAR,
  DSISR, SDR1, SR0-15, IBAT0-3/DBAT0-3, DEC, TBL/TBU, PVR (604e), HID0, PIR.
  HID0's cache-control bits are accepted and ignored (the caches are always
  on and coherent; ENABLE_COHERENT_L1I covers icbi).
* exceptions: 0x100 reset, 0x200 machine check, 0x300 DSI, 0x400 ISI, 0x500
  external, 0x600 alignment, 0x700 program (illegal, privileged, trap), 0x800
  FP unavailable (every FP op, as MSR[FP] never matters without an FPU), 0x900
  decrementer, 0xC00 sc, 0xD00 trace.  The vector base follows MSR[IP].  SRR0
  gets the faulting or next pc, SRR1 the MSR bits plus the cause bits, and the
  new MSR clears IR DR EE PR FP FE SE BE RI and sets LE from ILE.
* instructions: mtmsr/mfmsr, rfi, mtspr/mfspr (privileged SPRs), mtsr/mfsr/
  mtsrin/mfsrin, tlbie, tlbsync, mftb, dcbi/dcbf/dcbst/icbi, eieio, sync,
  isync.  Privileged ones in user mode raise a program exception.

Translation:
* real mode when MSR[IR]/[DR] is clear (EA = PA).
* BAT match first (BEPI/BL/Vs/Vp, BRPN/WIMG/PP); else the segment register
  picked by EA[0:3] gives VSID/Ks/Kp/N.  T=1 (direct store) is not supported.
* HTAB walk: primary hash = VSID[5:23] ^ page index, PTEG address = HTABORG |
  (hash & HTABMASK) << 6; 8 PTEs; then the secondary hash (~hash, H=1).  A miss
  in both -> DSI/ISI with the "no PTE" bit, and Linux's hash_page fills it.
* the walker reuses the SRMMU walker FSM and its R/M rule as R/C: R set at
  walk time, C only by a mark walk once the store is at the ROB head.
* the TLBs stay EA-tagged and hold the page's rights for user and supervisor,
  so MSR[PR] needs no flush.  BAT, SR and SDR1 writes are serializing and
  flush the TLBs, the L2 TLB and the walk cache.  BAT hits fill the TLB with
  4KB pieces of the block, so the lookup path does not change.  tlbie flushes
  by page index (any VSID), like the 604.
* the page-crossing misaligned access TODOs (the split store's PA + 16, and
  the load-with-update fault ordering) come due here.

Platform (minimal, ISS testbench only): RAM at PA 0, a 16550 UART, the in-core
DEC/TB, a flat device tree; Linux built as a simpleImage with the DTB inside,
so no firmware.  A small arch/powerpc/platforms board file (like the
embedded6xx boards), patched in the bakeoff buildroot.  No interrupt
controller at first (8250 polling); the Mac SoC brings its own later.

Steps:
1. ISS: the state, exceptions, translation and walk above, plus directed
   tests per exception and translation case; then a full-system ppc_iss mode
   (kernel + UART + DEC) that boots the kernel to a shell.
2. Kernel: the bakeoff_ppc_sf toolchain plus a 604e book3s_32 kernel for the
   board.  qemu-system-ppc (not installed) is only a sanity check on the
   ISS's MMU semantics, e.g. by running the directed tests on g3beige.
3. RTL: MSR and the SPRs as committed state on the serializing slow path;
   exceptions vector from the ROB head; rfi serializing; translation in the
   walker; DEC/external interrupts taken at the head.  The checker compares
   the supervisor state.
4. Linux on the RTL under the checker, with the OS co-sim harness for random
   start points.

### Step 1 status (2026-12-08): ISS done, Linux boots to a busybox shell
`ppc_iss -s` (state_t::oea): the OEA state above, exceptions as C++ throws
caught in execPPC (vector, SRR0/1, new MSR), rfi, the privileged SPRs (an
unknown SPR is an illegal instruction, reported once), mtsr/mfsr/mtsrin/
mfsrin, tlbie/tlbsync (no TLB in the ISS: every access walks), mftb.
Translation: real mode, BAT, segment, HTAB walk with R/C, the protection
keys, N and guarded-fetch ISIs.  A page-crossing access translates both
pages before touching either; a fault on the second page reports that
page's first byte in DAR (so the OS maps the page that missed).  The
timebase and DEC tick once per instruction.  An exception does not count as
an instruction.
* Not modeled (halts in error mode, or noted): MSR[SE]/[BE] trace, external
  interrupts (no PIC), machine check (a bus error halts), LE mode, T=1
  segments, IABR/DABR (stored only); alignment exceptions only for
  misaligned lwarx/stwcx. (the hardware handles every other misaligned
  access).
* Devices (uart16550.hh, io_ld/io_st): 16550 at PA 0xf0000000 (TX to
  stdout, RX polls stdin; IIR names RDA/THRI per IER, since the 8250
  driver's poll timer only moves bytes when IIR names a source), and the
  sim-control register at PA 0xf0001000 (a store ends the run, the value is
  the exit code).
* Directed tests: ppc_tests/sys/ (run.sh): exc.S (sc, illegal, trap, FP
  unavailable, MSR[FP], problem state and privilege, SPRs, alignment, the
  timebase, DEC with EE on and EE off) and mmu.S (primary/secondary/API PTE
  lookup, R/C, no-PTE and protection DSIs, page-crossing stores, BAT block
  length and Vs/Vp, user keys, guarded/N/no-PTE ISIs, fetch through a PTE
  and an IBAT).  The hashes in mmu.S are worked by hand, not by the ISS's
  formula.
* Linux: ~/bakeoff/somerset/build.sh (kernel 7.1-rc7 worktree
  ~/bakeoff/linux-ppc + ~/bakeoff/linux-ppc-somerset.patch: board file
  embedded6xx/somerset.c, somerset.dts, simpleImage; static soft-float
  busybox initramfs).  PPC_BOOK3S_604 only (the 603 SW-TLB path off).
  __setup_cpu_604 runs no FP instruction, so PPC_FPU=y (it cannot be turned
  off on 6xx) is harmless with a soft-float userland.  Boot to the busybox
  prompt is ~280M instructions; ~150M instructions/s on the ISS.

### Step 3 status (2026-12-08): OEA + translation in the RTL, directed tests pass
`ooo_core -s` (port `oea`); ppc_tests/sys/rtl_run.sh runs exc.S and mmu.S
(built -DNO_FP) under the checker, which also compares the OEA state (DPI
rtl_oea_state: MSR, SRRs, DAR/DSISR, SDR1, DEC/TB, SPRGs, HIDs, SRs, BATs).
* core.sv: the OEA state as committed state.  mfspr/mtspr of an OEA SPR,
  mfmsr/mtmsr, mfsr/mtsr(in), rfi and tlbie decode to P_MFOEA/P_MTOEA/P_RFI,
  serializing; a write lands at the op's restart, before anything younger
  decodes (DEC/TB at retire, after the op's own tick).  TB/DEC tick per
  retired instruction and per exception taken, as the ISS does.  Exceptions
  vector from the ROB head (ARCH_FAULT), restarting through DRAIN like a
  mispredict; decode turns privilege/illegal/sc/FP-unavailable/pending DEC
  into II ops with a cause code.  The checker steps the ISS through each
  exception the RTL takes (rtl_exception) and forces its DEC interrupt onto
  the same instruction (state_t::irq_ext/take_irq).
* mmu_ppc.sv replaces the SRMMU walker (mmu.sv stays in the tree, out of the
  build): BAT, segment, PTEG search, primary then secondary, two PTEs per
  line read.  No L2 TLB or walk cache.  The R/C set rides the line read: the
  L2 (pte_set) ORs the bits into the PTE whose word 0 matches the one
  looked for, so it is atomic with the lookup.  R may be set on a wrong path
  (mirrored into the ISS by mmu_set_ref); C only by a mark walk at the ROB
  head.  TLB acc is 6 bits ({sup valid, user valid, sup w, sup r, user w,
  user r}): an entry from a BAT valid for one privilege only misses for the
  other.  SR/BAT/SDR1 writes and tlbie flush every TLB entry (tlbie: all,
  not by page index) and restart a walk in flight.
* L1D/L1I translate on MSR[DR]/[IR]; privilege = !MSR[PR] (the L1D sees it
  as asi 0xb/0xa from decode).  DSI 0x300 (DAR = EA, DSISR cause | store),
  ISI 0x400 (cause in SRR1).
* the split store TODO is closed: a line-crossing store makes a second
  address pass for the next line (exec r_mem_sched_xa, l1d r_sb_pa_hi), so
  that line is translated and permission-checked on its own; a fault there
  reports the line's first byte, which is the second page's first byte when
  it crosses a page (the ISS's DAR).
* Known gaps: device loads under the checker return 0 to the ISS (step 4
  must hand the RTL's value over); dcbi/dcbf/dcbst/icbi do not translate (no
  DSI); a misaligned stwcx. without a reservation does not fault; the
  load-with-update fault ordering across a page is unchecked; T=1 segments,
  trace, external interrupts and machine check are not modeled.

### Step 4 status (2026-12-08): Linux boots to the busybox prompt on the RTL
`ooo_core -s -f simpleImage.somerset.elf` under the checker (no mismatch), ~300M
cycles to `~ # `.  `poweroff -f` ends a run (the board's pm_power_off writes
sim-control).  Changes the boot needed:
* devices under the checker are the RTL's: top.cc queues every RTL device
  load's bytes (performed once, at the ROB head, in order) and the ISS's
  device loads take them (state_t::io_ld_hook); its device stores are dropped
  but for sim-control.
* lwbrx/lhbrx/stwbrx/sthbrx: the plain op with PPC_BRX.  A load's result is
  byte-reversed between the L1D and the core (core_l1d_l1i.sv, mem_rsp_t.brx),
  a store's data in exec's store-data stage.
* a load with update whose rB is rD (cracked add first) retires as a pair
  (core.sv t_upd_pair): the add waits for the load, and a faulting or
  replaying load is taken at the add, so rA keeps its value (mmu.S 50-54).
A scripted session passes end to end under the checker (292M instructions,
every one checked): boot, then `cat /proc/cpuinfo`, `ls /`, `echo`, `sleep 1;
poweroff -f` -> sim-control exit(0).  Feed the commands only once `~ # ` is in
the log (earlier bytes are eaten by the 8250 probe or go to /init's tty), log
unbuffered (`stdbuf -o0`, no `head` in the pipe: the prompt has no newline),
and sleep before poweroff (the polled 8250 drains TX from a timer).
Still to do: the OS co-sim harness's random start points; string ops
(lswi/stswi, not used by the kernel).

## FP plan (user, 2026-12-07; not started)
* FMA (user, 2026-12-09; replaces the two-pass plan): one fused multiply-add
  pipe, as the 604 (MPR 1994: add/mul 3 cycles, 1/cycle, SP and DP; no slower
  fmadd).  fadd = a*1.0 + b, fmul = a*c with the addend switched off (not +-0:
  x*y + -0 gives the wrong zero sign in round-to-minus), fmadd/fmsub/fnmadd/
  fnmsub = a*c +- b, one rounding.  Every op one latency, 1/cycle; FPU_LAT is
  whatever timing needs (add pipe flops).  The r9999 two-pass madd (w_restart,
  the 2*FPU_LAT+1 slot reservation) and fpu_add/fpu_mul go away; fp_srcC and
  the srcC wakeup stay (PPC frA*frC + frB: frB rides srcC).  rd2 (mfc1) has no
  PPC user -> fp_regfile can drop to 4R.  Two-pass with an unrounded product
  was rejected: fmadd at ~2x latency holding the pipe for both passes, and
  compiled PPC FP code is fmadd-heavy.
* FP PRF: 32 arch FPRs, banked by producer -> LG_FP_PRF_ENTRIES 7.
* FPR format: IEEE double, 64 bits (user, 2026-12-09; replaces the earlier
  plan of Hauser's recoded format in the registers).  Denormals in full
  hardware at fixed latency -- no traps, no microcode, no replays, no
  data-dependent FPU stalls (user, 2026-12-07).  Timing problems are fixed by
  adding pipe flops (user).
  - Why IEEE over recoded: no recoder on the FP load writeback and no decoder on
    the store path (the L1D <-> LSU loop is the critical path); the validated
    IEEE-interface units keep their interfaces; mffs / fctiw / stfiwx / raw
    lfd-stfd bits need no converters; the FPR file stays 64 wide; the checker's
    FPR mirror is unchanged.
  - Denormal operands are normalized at unpack, in the units: the adder needs
    only hidden bit = (exp != 0) and exp = max(exp, 1) (its final normalize
    absorbs the leading zeros); mul / FMA get an lzc + left shift ahead of the
    array (one more stage, fixed latency, if timing needs it); uni_divider
    normalizes in its unpack state; fctiw / frsp just see a tiny input.  The
    604e does the same (MPC604EUM 2.2: two extra exponent bits inside the FPU,
    "when denormalized double-precision numbers are prenormalized").
  - Tiny results: one shared round/pack module (add, mul/FMA, divider, f2f) that
    denormalizes (right shift by emin - exp, emin = -1022 or -126 for single
    precision) and rounds at denormal precision, tininess before rounding, UX
    only when tiny and inexact.  The 604e returns true denormals with NI = 0
    (MPC604EUM Tables 2-12/2-13); NI = 1 (flush to zero) is not needed by
    Linux and is unimplemented.
* Divide: fdiv/fdivs/fres need hardware (no unimplemented-FPop trap on PPC;
  Mac OS has no emulation).  An iterative unit (r9999 fpu_iter.sv as a start).
  fsqrt optional (-mpowerpc-gpopt for the Linux bakeoff only).
* ISS FP first: ppc_iss has no FP; bit-exact FP + FPSCR (FPRF, FR/FI, sticky,
  denormals) validated against qemu-ppc (CFP95 test inputs + directed tests)
  before the RTL.
* FPSCR: not renamed, as the 604e (MPC604EUM 6.4.7.3: every FPSCR instruction
  and FP record form is postdispatch-serialized; its FPU, like our fp_uq, issues
  in order).  Every field at retire: an FP op leaves FPRF/FR/FI and its exception
  flags in a ROB side table; retire writes FPRF/FR/FI (last retiree wins) and ORs
  in the sticky bits.  mffs, mtfs*, mcrfs and FP record forms take the existing
  serializing slow path; FP ops read RN as a stable value.
  Evidence (fp95run/fpstatic.py, 2026-12-07): no CFP95 benchmark code touches
  FPSCR; all of it is glibc libm's save/force-RN/restore around sqrt (software on
  604e) and sin/cos/tan/atan/sincos/trunc, called at loop depth 2-4 in mgrid,
  hydro2d, apsi, wave5, turb3d; Mac OS boot: mffs/mtfsf pairs at 277/M insns.
  FPRF is read only by mffs (save/restore).  Refinements if measured to matter:
  mtfs* restarts only when RN/NI/enables change (libm rewrites the same RN);
  mffs executes at the ROB head without the restart.
* Exceptions: MSR[FE0,FE1] = 0 (ignore mode) first; enabled traps later.

### FMA status (2026-12-09)
fpu_fma.sv: fadd, fsub, fmul and fmadd/fmsub/fnmadd/fnmsub (double and
single) through one fused multiply-add, FPU_LAT 5, 1/cycle.  Exact a*c+b in a
163-bit window (a, c normalized at unpack; the far-smaller operand folds into a
sticky bit), full leading-zero normalize, rounding at a variable position so
tiny results round at denormal precision: denormal operands and results are in
hardware, no punt.  fpu_add/fpu_mul/fpu_compare are gone.  Validation:
fma_tb/run.sh (the unit alone vs fp_arith, 40M+ random cases incl. denormal,
cancellation, overflow), ppc_tests/fma.S in rtl_regress, CFP95 test inputs
100M insns each under the checker.  Still punting denormals: the divider
(fdiv, fsqrt, fres) and frsp.  frsqrte is still II.

### ISS FP status (2026-12-09)
fp_iss.cc/.hh: pure functions (op, operands, FPSCR) -> (frD, FPSCR, write);
interpret.cc dispatches opcodes 59/63 to them.  Berkeley SoftFloat 3e is a git
submodule (./softfloat, the interp_mips/ss10sim pin a0c6494).  SoftFloat never
sees a NaN operand: PowerPC NaN propagation (frA, frB, frC, quieted; default
0x7ff8...) and the invalid causes are decided first.  Single precision = the op
in double with round-to-odd, then f64_to_f32 in the real mode (one rounding);
an exact zero from the odd step is redone in the real mode (its sign depends on
it).  FR = the op re-run toward zero, set when the rounded magnitude is larger.
Tininess before rounding (qemu agrees at the min-normal boundary).
lfs/stfs are now exact bit moves (the host float cast quieted SNaNs and made
stfs round); stfs denormalizes by truncation, per the architecture.
Choices where the architecture leaves a value undefined (the RTL must match):
fctiw(z) and mffs high word 0xfff80000 (the 750's); FPRF unchanged by fctiw(z);
FPRF of a single-precision result classed as a single (C set for a single
denormal); FPSCR bit 20 reserved (reads 0); NI ignored (IEEE behavior).
fres = 1/x rounded to single; frsqrte = 1/sqrt(x) in double (qemu's formulas);
both become whatever estimate the RTL builds.  fsqrt/fsqrts are in the ISS but
not in the sweep (qemu's default CPU lacks them).  Not modeled (the ISS halts
loudly): OE/UE = 1 scaled results, and enabled-exception program interrupts
(MSR[FE0|FE1] != 0 with FEX).
Validation:
- Host cross-check (session scratch, fpchk/hostchk.cc): 20M random operands,
  every op, all four RN, double and single, against x86 SSE/FMA: results, FI,
  FR, OX, ZX, UX (except the 26 cases at the min-normal boundary, where x86
  detects tininess after rounding).  Found the exact-zero sign bug above.
- ppc_tests/fp.c, in run.sh: 214K cases (26 special operands x every FP op x 8
  starting FPSCRs, plus the FPSCR moves), ISS vs qemu-ppc.  fp_cmp.py names
  each place qemu departs from the architecture text, and the ISS keeps the
  text: qemu never sets FR; negates fnmadd/fnmsub before rounding (the text:
  rounded, then negated); sets C on an unordered fcmpo and VXVC for an SNaN with
  VE = 1; omits VXSNAN on inf*0 + SNaN; mtfsb1 of an exception bit doesn't set
  FX; can't set NI; fres(+-0) = +-0.5 instead of +-inf.  qemu-user runs with
  FE0/FE1 set, so fp.c steps over its SIGFPEs.

## Branch queue (2026-12-09)
Dhrystone pipetraces showed the single integer ALU as the limit: ALU uops
issue one a cycle, oldest first, and branches took ALU slots.  b and bc with
no link and no CTR decrement (uop.is_bru, decode_ppc.sv) now go to a 4-entry
in-order queue in exec.sv (LG_BR_UQ_ENTRIES).  The head pops when its CR
field is not in flight (r_icc_inflight) and resolves from the head entry's own
pc and imm, so it needs no GPR or pc-table port.  It completes on ROB port 2;
FP completions have priority there, and complete_t.br_unit keeps is_fpe and
fp_set_flags off for branches.  Its wait bits join the fault-drain clear mask.
Dhrystone, cycles per iteration (4000 minus 2000 runs):

| | byte-loop runtime | word-at-a-time runtime |
|---|---|---|
| without the branch queue | 589 | 378 |
| with the branch queue | 568 | 353 |

The runtime (ppc_tests/dhrystone/dhry_rt.c) now copies and compares a word
at a time, as the vendor libcs did; with the byte loops, about 3/4 of the
cycles were in strcpy/strcmp/memcpy.  353 cycles is 1.61 Dhrystone MIPS/MHz.

## String ops (2026-12-09)
lswi/lswx/stswi/stswx run as a step program on the lmw/stmw sequencer:
decode_ppc builds each step's uop from core.sv's r_seq_k (now 6 bits; lswx can
take 36 steps) and names the last one.  Step 0 puts (rA|0) [+ rB] in a scratch
register, so an rA inside the target range (an invalid form) still reads the
EA once, as the ISS does.  Whole words are lwz/stw off it (misaligned and
line-crossing handled by the LSU as usual; register numbers wrap r31 -> r0).
The 1-3 byte tail uses lhz/lbz into scratch registers and rlwinm/rlwimi into
place (loads), or rlwinm then sth/stb (stores): no L1D changes.  Scratch
registers are arch 45..47, unused otherwise; top.cc skips them in the
architectural compare.
lswx/stswx: functional first (user).  Before step 0, decode holds the
instruction until the ROB and the decode queue are empty, then reads r_xer_bc,
a copy of XER's byte count that core.sv takes at retire of every arch-42 write.
Found on the way: a held multi-step instruction fell through to the generic
push branch, which pushed its step every cycle without acking it; the
sequencer branch now owns a held multi op.
Tests: ppc_tests/str.S (every NB at aligned, misaligned and line-crossing EAs,
the wrap, an invalid-form rA, lswx/stswx counts 0..40 just after mtxer) in
rtl_regress; isa --user now passes on the RTL.  Not yet tested: a DSI part way
through a string op.  Register state then matches the ISS (whole words before
the fault are written in both), but a store word that crosses into the
faulting page writes nothing in the RTL, while the ISS has already written its
first-page bytes.  The OS restarts the instruction, so memory converges.

## Mac SoC plan (user, 2026-12-10; not started)

The direction is the ES40 way (`~/code/electric-vlasic`), the lightest SoC we have:
- **PL:** the core and its caches.
- **ARM:** every Mac device stays C++, as `mac_board_t`, the same code the ISS runs.
- **Uncached accesses:** one at a time through the ARM window (`arm_window.sv`).
- **DMA:** only through a PL mover under the L2 snoop port. The ARM never touches guest memory after boot.
- **VRAM:** decoded in the PL straight to DDR.

ES40's docs: `README.md`, `docs/common/arm-window.md`, `docs/es40/fpga-regs.md`, `docs/es40/plan.md`, `docs/es40/scsi-53c810.md`.

### Device traffic (ISS, `mac_board_t` access counters, 2026-12-10)

Uncached accesses, not counting VRAM:

| Phase | Window loads | Window stores | Top loads |
|---|---|---|---|
| Boot from HD to the Finder (0–8G insns) | 2.17M (1 per 3.7K insns) | 0.57M (1 per 14K insns) | 53C94 645K, ESCC 500K, VIA/Cuda 465K, GC intc 357K, Control regs 158K |
| Graphing Calculator demo (8–20G insns) | 1.35M (1 per 8.9K insns) | 0.28M (1 per 43K insns) | VIA/Cuda 1.02M, GC intc 301K |

Cost: at an assumed ~2 us per ARM round trip, the boot's window loads cost about 4 s, roughly 2-3% of the boot on silicon. The window is fine for registers.

VRAM is different: in the demo it takes 78.5M stores (1 per 153 insns) and 1.5M loads, which would swamp the window. VRAM must be decoded in the PL (ES40's `fb_decode`).

### Core-side starting points

- **Core bus:** somerset's memory bus is Kodiak's: untagged, one access outstanding, with `mem_req_uncached` and the retry and bus-error answers. ES40's bus is tagged. So `kodiak_soc.sv` is the closer template for the core side; ES40 supplies the record format, the DMA rule and the framebuffer decode.
- **Snoop port:** the L2 has henry's snoop port (`snoop_req_*`, write back + invalidate, `snoop_done`), the same one ES40 drives. The D3 snoop-race fix is in.
- **L1I coherence:** the L2 keeps the L1I inclusive (pi), so a DMA snoop also drops the line from the L1I. That covers DMA-loaded code (QEMU's Mac OS 9 bug), and is more than ES40 does: its L1I isn't snooped.
- **External interrupt:** missing. The core only takes the decrementer interrupt (`w_dec_irq`). It needs an `ext_int` pin, a level-sensitive 0x500 taken under MSR[EE], driven by the Grand Central interrupt controller in the ARM model.

### Steps

1. **PPC cacheability.** Done 2026-12-10: `PPC_MEM_PA` and `PPC_RAM_TOP` in `machine.vh`, l1d.sv's `oea` port, l1i.sv's device-fetch check. See "Step 1 status" below. Original plan: `l1d.sv` still uses `SUN4M_RAM_PA` and the Viking cache-enable rule. Replace it with: guest RAM and ROM cached, everything else uncached. The WIMG I bit (from the BAT or page table entry) makes a page uncached.
2. **External interrupt pin.** 0x500, level-sensitive, gated by MSR[EE]. Add it to the ISS (the board's level), the RTL and the checker.
3. **`kansas_soc.sv`.** The core, plus a PA split: RAM and ROM cached to DDR, VRAM decoded to DDR, the rest to the window. Also `arm_window.sv` with the record carrying pa[31:3], `mem_arbiter`, `dma_snoop_shim` and `dma_mover` from ES40.
   - ROM: the 4MB image at 0xffc00000 sits in DDR as cached and read-only.
4. **Co-sim (`sim/mac`).** Serve the window from `mac_board_t` in Verilator through the same `win_service.h`, in lockstep with the ISS. Board time is the RTL cycle count.
5. **DMA.** DBDMA command lists and data go through the mover, so the ARM never touches guest memory. First write a directed coherence test with a negative control (snoops off must fail).
6. **ARM program (`arm/mac`).** `mac_board_t` behind `win_service_one()`, with time from the PL cycle counter. Input comes from VNC or a keyboard and mouse instead of the `--input` script. The interrupt line is written on every change.
7. **FPGA.** A clone of Kodiak's project. Boot to the Finder on silicon.

Open questions:
- Cuda/ADB timing comes from the board clock (the cycle counter), not from ARM speed, so DingusPPC's devices port as they are.
- The DBDMA command-list fetch through the mover: what does each round trip cost?

### Step 1 status (2026-12-10)

- **The rule.** Without OEA (`-u`) every access is cacheable. With OEA, an access is cacheable only if its PA is memory (`PPC_MEM_PA`: RAM below `PPC_RAM_TOP`, or the ROM mirrors from 0xff000000) and, when translated, its page has the WIMG I bit clear. `mmu_ppc.sv` already set the TLB's C bit to !I, for both BATs and page table entries.
- **Fetches.** l1i.sv refuses a translated fetch from any non-memory PA. The SPARC check it replaced let a PPC fetch reach any 32-bit PA, devices included.
- **Bug this fixed.** The old SPARC rule (PA < 0x20000000) put the `-u` process stack (0xbf000000, loadelf.cc) and everything else above 512MB uncached. `swim`'s first 3M instructions made 637K uncached requests; IPC went from 0.194 to 0.384 with the fix. Every user-mode RTL performance number before 2026-12-10 (CINT95/CFP95 IPC) is pessimistic.
- **Mac caveat.** The Mac model has 64MB of RAM and `PPC_RAM_TOP` is the Linux board's 128MB, so Mac on the RTL needs the two to agree.
- **Checks.** rtl_regress passes 20/20, the OEA directed tests (exc, mmu) pass on the RTL, and Linux boots on the RTL under the checker through `42 DONE` and `poweroff` (PASS, 0 cache-check mismatches; 279M insns, IPC 0.43, was 0.40).

## Future perf fixes (found 2026-12-09, not started)
In rough order of payoff per unit of work:
* Split-store load block (l1d.sv, the `t_sb_older & r_sb_split` case): an
  older line-crossing store blocks EVERY younger load until both halves
  drain after retire.  The word strcpy with a misaligned destination loses
  about 17 cycles per crossing (3 blocked loads per Dhrystone iteration).
  Fix: block only loads whose line matches r_sb_pa or r_sb_pa_hi (or all
  loads while the hi pass has not run); still never forward from a split
  store.  Verify with misst, rtl_regress, and a Linux boot under the checker.
* Update-form loads (lbzu/lwzu): the address update cracks into a second ALU
  uop, about 21% of ALU uops in the byte loops, and costs a decode slot.  The
  AGU already has the EA; writing rA back from the memory pipe removes the
  uop.  The catch is a write port: a load already uses the memory bank's
  only write port.
* Compares: they allocate a dummy int destination and write the CR field on
  the int writeback port (an icc-era artifact).  Dropping the dummy frees a
  physical register and a write-port cycle.  cmpi/cmpli could then run in
  the branch unit with one more GPR read port; cmp/cmpl would need two.
* Compare + branch fusion: adjacent cmp/bc where BI's field is the compare's
  crfD, one uop that writes the CR field and resolves the branch.  strcmp's
  pairs are adjacent; strcpy's are not (a stbu sits between).
* Front end: every predicted-taken branch costs a one-cycle fetch bubble
  (all 1118 taken branches in a 10-iteration trace), and the cracked lbzu's
  extra uop eats decode bandwidth (stbu and bne then decode one a cycle).
  The byte strcpy loop is front-end bound at 4 cycles once the branch is off
  the ALU.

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
(Done 2026-12-09 without the special opcodes: the tail is lhz/lbz plus
rotates through scratch registers; see "String ops".)

## Milestones
1. straight-line integer code (ALU, compares, record forms, loads/stores)
2. branches: bc/b/bl/blr/bctr, predecode, no delay slots
3. cracking: update forms, record+CA
4. the C tests (fib, sort) and isa.S under the checker
5. serializing slow path; then lmw/stmw/string sequencer; FP arithmetic
