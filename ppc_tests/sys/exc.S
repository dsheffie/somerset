/* exc.S (ppc_iss -s): exception entry and exit, MSR, SPRs, the timebase and
 * the decrementer.  Expected values follow the PEM / MPC604EUM: SRR1 = MSR
 * bits 16-23, 25-27, 30-31 plus the cause bits; the new MSR keeps ME (and IP,
 * ILE). */
#include "sys.inc"

	/* 1: the hand-off MSR */
	mfmsr 20
	CHECK 20, MSR_ME, 1

	/* 2-6: sc -> 0xc00, SRR0 = the next instruction */
	EXPECT 1f
t_sc:	sc
	FAIL 2
1:	CHECK 30, 0xc00, 3
	CHECK 29, t_sc + 4, 4
	CHECK 28, MSR_ME, 5
	mfmsr 20
	CHECK 20, MSR_ME, 6

	/* 7-9: illegal instruction -> 0x700, SRR1[12] */
	EXPECT 1f
t_ill:	.long 0
	FAIL 7
1:	CHECK 30, 0x700, 8
	CHECK 29, t_ill, 9
	CHECK 28, 0x00080000 | MSR_ME, 10

	/* 11-13: trap -> 0x700, SRR1[14], SRR0 = the trap */
	EXPECT 1f
t_trap:	trap
	FAIL 11
1:	CHECK 29, t_trap, 12
	CHECK 28, 0x00020000 | MSR_ME, 13
	li 3, 5
	twi 4, 3, 6		/* 5 == 6? no trap */

	/* 14-15: an FP load with MSR[FP] clear -> 0x800 */
	EXPECT 1f
	lis 3, buf@ha
	addi 3, 3, buf@l
t_fpu:	lfd 1, 0(3)
	FAIL 14
1:	CHECK 30, 0x800, 15
	CHECK 29, t_fpu, 16

	/* 17: with MSR[FP] set the FP load and store run (not on the RTL
	 * until it has an FPU: rtl_run.sh builds with NO_FP) */
#ifndef NO_FP
	MTMSR MSR_ME | MSR_FP
	lfd 1, 0(3)
	stfd 1, 8(3)
	lwz 4, 12(3)
	CHECK 4, 0x55667788, 17
	MTMSR MSR_ME
#endif

	/* 18-23: rfi into problem state; mftb is allowed there, mfmsr and a
	 * supervisor SPR are not; the exception clears PR */
	LI32 3, user_code
	mtspr SRR0, 3
	LI32 3, MSR_ME | MSR_PR
	mtspr SRR1, 3
	EXPECT 1f
	rfi
	FAIL 18
user_code:
	mftb 5
u_mfmsr: mfmsr 3
	FAIL 19
1:	CHECK 30, 0x700, 20
	CHECK 29, u_mfmsr, 21
	CHECK 28, 0x00040000 | MSR_PR | MSR_ME, 22
	mfmsr 20
	CHECK 20, MSR_ME, 23
	LI32 3, user_code2
	mtspr SRR0, 3
	LI32 3, MSR_ME | MSR_PR
	mtspr SRR1, 3
	EXPECT 1f
	rfi
user_code2:
u_spr:	mfspr 3, SPRG0
	FAIL 24
1:	CHECK 29, u_spr, 25
	CHECK 28, 0x00040000 | MSR_PR | MSR_ME, 26
	/* sc from problem state saves PR in SRR1 */
	LI32 3, user_code3
	mtspr SRR0, 3
	LI32 3, MSR_ME | MSR_PR
	mtspr SRR1, 3
	EXPECT 1f
	rfi
user_code3:
	sc
	FAIL 27
1:	CHECK 30, 0xc00, 28
	CHECK 28, MSR_PR | MSR_ME, 29

	/* 30-36: SPRs */
	LI32 3, 0x11111111
	mtspr SPRG1, 3
	LI32 3, 0x22222222
	mtspr SPRG2, 3
	LI32 3, 0x33333333
	mtspr SPRG3, 3
	mfspr 4, SPRG1
	CHECK 4, 0x11111111, 30
	mfspr 4, SPRG2
	CHECK 4, 0x22222222, 31
	mfspr 4, SPRG3
	CHECK 4, 0x33333333, 32
	mfspr 4, PVR
#ifdef PPC_750
	CHECK 4, 0x00080202, 33		/* 750 G3 DD2.2 (machine.vh PPC_750) */
#else
	CHECK 4, 0x00090202, 33		/* 604e */
#endif
	LI32 3, 0x12340000
	mtspr DAR, 3
	mfspr 4, DAR
	CHECK 4, 0x12340000, 34
	LI32 3, 0x8000c000
	mtspr HID0, 3
	mfspr 4, HID0
	CHECK 4, 0x8000c000, 35
	LI32 3, 0x00fe0003
	mtspr DBAT1U, 3
	mfspr 4, DBAT1U
	CHECK 4, 0x00fe0003, 36
	li 3, 0
	mtspr DBAT1U, 3

	/* 37-40: a misaligned lwarx -> alignment, DAR = EA, DSISR = rD/rA */
	lis 6, buf@ha
	addi 6, 6, buf@l
	addi 6, 6, 2
	li 7, 0
	EXPECT 1f
t_align: lwarx 5, 7, 6
	FAIL 37
1:	CHECK 30, 0x600, 38
	CHECK 29, t_align, 39
	CHECK 27, buf + 2, 40
	CHECK 26, (5 << 5) | 7, 41

	/* 42-44: the timebase counts up */
	mftb 3
	nop
	mftb 4
	cmplw 4, 3
	bgt 1f
	FAIL 42
1:	mftbu 5
	CHECK 5, 0, 43

	/* 44-47: the decrementer passes zero with EE on -> 0x900 in the loop;
	 * the exception clears EE */
	li 3, 50
	mtspr DEC, 3
	EXPECT 2f
	li 3, 0
	MTMSR MSR_ME | MSR_EE
dec_loop:
	addi 3, 3, 1
	b dec_loop
2:	CHECK 30, 0x900, 44
	CHECK 28, MSR_EE | MSR_ME, 45
	mfmsr 20
	CHECK 20, MSR_ME, 46
	lis 4, dec_loop@ha
	addi 4, 4, dec_loop@l
	cmplw 29, 4
	blt 3f
	addi 4, 4, 8
	cmplw 29, 4
	blt 4f
3:	FAIL 47
4:

	/* 48-50: a decrementer exception requested with EE off waits for EE,
	 * then is taken before the next instruction */
	li 3, 5
	mtspr DEC, 3
	li 4, 40
	mtctr 4
5:	bdnz 5b
	EXPECT 1f
	LI32 24, MSR_ME | MSR_EE
t_ee:	mtmsr 24
t_next:	nop
	FAIL 48
1:	CHECK 30, 0x900, 49
	CHECK 29, t_next, 50
	/* taken once: EE back on does not take it again */
	EXPECT 1f
	LI32 3, 0x7fffffff
	mtspr DEC, 3
	MTMSR MSR_ME | MSR_EE
	nop
	nop
	MTMSR MSR_ME
	PASS
1:	FAIL 51

	.data
	.align 3
buf:	.long 0x11223344, 0x55667788, 0, 0
