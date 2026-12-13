/* misalfp.S: the alignment exception's DSISR for FP loads and stores that
 * are not word-aligned (the 604 traps them; 604 UM 4.5.6).  Graphing
 * Calculator's 3D demo does lfd from a halfword-aligned stack slot; the Mac
 * ROM's alignment handler dispatches on DSISR[15:21] and writes the result to
 * the register in DSISR[22:26].  The RTL gave these an X-form lwarx/stwcx.
 * DSISR (opcode bits 0, rD from the GPR numbering), so the ROM emulated
 * "lfd f2" as an integer load into r2 (0x40000000, the high word of 2.0).
 * Every D-form, X-form, update and stfiwx case, then lwarx/stwcx.  The
 * checker compares the handler's mfspr DSISR/DAR against the ISS; the two
 * hand-computed CHECKs pin the ISS to PEM 6.4.6.  r3 = buf + 2, r4 = 0,
 * r5 = buf + 2 (the update forms' rA, which must not change). */
#include "sys.inc"
	MTMSR MSR_ME | MSR_FP
	LI32 3, buf + 2
	li 4, 0

	/* each case re-enables FP: the exception cleared MSR[FP] and the harness
	 * continues in the handler's state */
	.macro ALN n, insn:vararg
	MTMSR MSR_ME | MSR_FP
	mr 5, 3
	EXPECT .Lal\n
	\insn
	FAIL \n
.Lal\n:
	CHECK 30, 0x600, \n
	cmpw 5, 3
	beq .Lup\n
	FAIL \n
.Lup\n:
	.endm

	ALN 1, lfs 1, 0(3)
	ALN 2, lfsu 2, 0(5)
	ALN 3, lfd 3, 0(3)
	CHECK 26, 0x00002463, 40	/* lfd: opcd 50 -> [18:21] 1001, RT 3, RA 3 */
	ALN 4, lfdu 4, 0(5)
	ALN 5, lfsx 5, 3, 4
	ALN 6, lfsux 6, 5, 4
	ALN 7, lfdx 7, 3, 4
	CHECK 26, 0x0001a4e3, 41	/* lfdx: xo 599 -> [15:16] 11, [17] 0, [18:21] 1001, RT 7, RA 3 */
	ALN 8, lfdux 8, 5, 4
	ALN 9, stfs 9, 0(3)
	ALN 10, stfsu 10, 0(5)
	ALN 11, stfd 11, 0(3)
	ALN 12, stfdu 12, 0(5)
	ALN 13, stfsx 13, 3, 4
	ALN 14, stfsux 14, 5, 4
	ALN 15, stfdx 15, 3, 4
	ALN 16, stfdux 16, 5, 4
	ALN 17, stfiwx 17, 3, 4
	ALN 18, lwarx 18, 3, 4
	/* stwcx. with a reservation held (an aligned lwarx).  Without one the RTL
	 * fails it before memory (core.sv, CR0 EQ = 0) and the ISS takes the
	 * alignment exception: both are allowed (boundedly undefined) */
	LI32 6, buf
	lwarx 20, 0, 6
	ALN 19, stwcx. 19, 3, 4
	PASS

	.data
	.balign 64
buf:	.space 64
