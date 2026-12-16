/* sweep.S: every 32-bit PowerPC (604e: UISA, VEA, OEA) instruction form,
 * executed once, to find what the RTL does not implement.  Each T runs one
 * instruction with r3 = buf, r4 = 8, r5 = 2, r6 = 3 and the continuation
 * armed; an exception it takes prints "X <SRR0> <vector>" on the UART and the
 * sweep goes on.  Run it on the ISS and on the RTL with the checker off and
 * diff the X lines: the ISS's are the architectural ones (sc), any other
 * RTL one is a decode (II -> 0x700) or exec gap.  Ends "sweep done" + PASS.
 * r7-r19 are scratch destinations; r20-r23 the sweep's own; r24-r31 sys.inc's. */
#include "sys.inc"

	.set UART_HI, 0xf000

.macro SETUP
	LI32 3, buf
	li 4, 8
	li 5, 2
	li 6, 3
	li 30, 0
.endm

/* T insn: run insn, report an exception */
.macro T insn:vararg
	SETUP
	EXPECT 9f
	\insn
9:	bl check
.endm

/* TLR insn: the same with LR = the continuation (bclr forms), CTR = 2 */
.macro TLR insn:vararg
	SETUP
	lis 7, 9f@ha
	addi 7, 7, 9f@l
	mtlr 7
	mtctr 5
	EXPECT 9f
	\insn
9:	bl check
.endm

/* TCTR insn: CTR = the continuation (bcctr forms) */
.macro TCTR insn:vararg
	SETUP
	lis 7, 9f@ha
	addi 7, 7, 9f@l
	mtctr 7
	EXPECT 9f
	\insn
9:	bl check
.endm

	MTMSR (MSR_ME | MSR_FP)
	LI32 3, fpinit
	lfd 1, 0(3)
	lfd 2, 8(3)
	lfd 3, 16(3)
	lfd 4, 24(3)
	mtfsf 0xff, 4

	/* ---- integer arithmetic (XO forms, with OE and Rc) ---- */
	T add 7, 5, 6
	T add. 7, 5, 6
	T addo 7, 5, 6
	T addo. 7, 5, 6
	T addc 7, 5, 6
	T addc. 7, 5, 6
	T addco 7, 5, 6
	T addco. 7, 5, 6
	T adde 7, 5, 6
	T adde. 7, 5, 6
	T addeo 7, 5, 6
	T addeo. 7, 5, 6
	T addme 7, 5
	T addme. 7, 5
	T addmeo 7, 5
	T addmeo. 7, 5
	T addze 7, 5
	T addze. 7, 5
	T addzeo 7, 5
	T addzeo. 7, 5
	T subf 7, 5, 6
	T subf. 7, 5, 6
	T subfo 7, 5, 6
	T subfo. 7, 5, 6
	T subfc 7, 5, 6
	T subfc. 7, 5, 6
	T subfco 7, 5, 6
	T subfco. 7, 5, 6
	T subfe 7, 5, 6
	T subfe. 7, 5, 6
	T subfeo 7, 5, 6
	T subfeo. 7, 5, 6
	T subfme 7, 5
	T subfme. 7, 5
	T subfmeo 7, 5
	T subfmeo. 7, 5
	T subfze 7, 5
	T subfze. 7, 5
	T subfzeo 7, 5
	T subfzeo. 7, 5
	T neg 7, 5
	T neg. 7, 5
	T nego 7, 5
	T nego. 7, 5
	T mullw 7, 5, 6
	T mullw. 7, 5, 6
	T mullwo 7, 5, 6
	T mullwo. 7, 5, 6
	T mulhw 7, 5, 6
	T mulhw. 7, 5, 6
	T mulhwu 7, 5, 6
	T mulhwu. 7, 5, 6
	T divw 7, 6, 5
	T divw. 7, 6, 5
	T divwo 7, 6, 5
	T divwo. 7, 6, 5
	T divwu 7, 6, 5
	T divwu. 7, 6, 5
	T divwuo 7, 6, 5
	T divwuo. 7, 6, 5
	T addi 7, 5, 1
	T addis 7, 5, 1
	T addic 7, 5, 1
	T addic. 7, 5, 1
	T subfic 7, 5, 1
	T mulli 7, 5, 3

	/* ---- compares and traps (TO = 0: never trap) ---- */
	T cmpw 5, 6
	T cmpw 3, 5, 6
	T cmplw 5, 6
	T cmplw 3, 5, 6
	T cmpwi 5, 1
	T cmplwi 5, 1
	T tw 0, 5, 6
	T twi 0, 5, 1

	/* ---- logical, shifts, rotates ---- */
	T and 7, 5, 6
	T and. 7, 5, 6
	T andc 7, 5, 6
	T andc. 7, 5, 6
	T or 7, 5, 6
	T or. 7, 5, 6
	T orc 7, 5, 6
	T orc. 7, 5, 6
	T nor 7, 5, 6
	T nor. 7, 5, 6
	T nand 7, 5, 6
	T nand. 7, 5, 6
	T xor 7, 5, 6
	T xor. 7, 5, 6
	T eqv 7, 5, 6
	T eqv. 7, 5, 6
	T andi. 7, 5, 3
	T andis. 7, 5, 3
	T ori 7, 5, 3
	T oris 7, 5, 3
	T xori 7, 5, 3
	T xoris 7, 5, 3
	T extsb 7, 5
	T extsb. 7, 5
	T extsh 7, 5
	T extsh. 7, 5
	T cntlzw 7, 5
	T cntlzw. 7, 5
	T slw 7, 5, 6
	T slw. 7, 5, 6
	T srw 7, 5, 6
	T srw. 7, 5, 6
	T sraw 7, 5, 6
	T sraw. 7, 5, 6
	T srawi 7, 5, 1
	T srawi. 7, 5, 1
	T rlwinm 7, 5, 3, 4, 28
	T rlwinm. 7, 5, 3, 4, 28
	T rlwnm 7, 5, 6, 4, 28
	T rlwnm. 7, 5, 6, 4, 28
	T rlwimi 7, 5, 3, 4, 28
	T rlwimi. 7, 5, 3, 4, 28

	/* ---- integer loads and stores ---- */
	T lbz 7, 4(3)
	T lbzu 7, 4(3)
	T lbzx 7, 3, 4
	T lbzux 7, 3, 4
	T lhz 7, 4(3)
	T lhzu 7, 4(3)
	T lhzx 7, 3, 4
	T lhzux 7, 3, 4
	T lha 7, 4(3)
	T lhau 7, 4(3)
	T lhax 7, 3, 4
	T lhaux 7, 3, 4
	T lwz 7, 4(3)
	T lwzu 7, 4(3)
	T lwzx 7, 3, 4
	T lwzux 7, 3, 4
	T stb 5, 4(3)
	T stbu 5, 4(3)
	T stbx 5, 3, 4
	T stbux 5, 3, 4
	T sth 5, 4(3)
	T sthu 5, 4(3)
	T sthx 5, 3, 4
	T sthux 5, 3, 4
	T stw 5, 4(3)
	T stwu 5, 4(3)
	T stwx 5, 3, 4
	T stwux 5, 3, 4
	T lhbrx 7, 3, 4
	T lwbrx 7, 3, 4
	T sthbrx 5, 3, 4
	T stwbrx 5, 3, 4
	T lwarx 7, 3, 4
	T stwcx. 5, 3, 4
	T stmw 28, 0(3)
	T lmw 28, 32(3)		/* buf+32.. are zero: r28-r31 = 0 */
	T lswi 10, 3, 8
	T stswi 10, 3, 8
	T mtxer 4
	T .long 0x7d43242a	/* lswx 10, 3, 4: XER byte count 8 (the mtxer above) */
	T .long 0x7d43252a	/* stswx 10, 3, 4 */

	/* ---- FP loads, stores, arithmetic ---- */
	T lfs 7, 0(3)
	T lfsu 7, 0(3)
	T lfsx 7, 3, 4
	T lfsux 7, 3, 4
	T lfd 7, 0(3)
	T lfdu 7, 0(3)
	T lfdx 7, 3, 4
	T lfdux 7, 3, 4
	T stfs 1, 0(3)
	T stfsu 1, 0(3)
	T stfsx 1, 3, 4
	T stfsux 1, 3, 4
	T stfd 1, 0(3)
	T stfdu 1, 0(3)
	T stfdx 1, 3, 4
	T stfdux 1, 3, 4
	T stfiwx 1, 3, 4
	T fadd 7, 1, 2
	T fadd. 7, 1, 2
	T fadds 7, 1, 2
	T fadds. 7, 1, 2
	T fsub 7, 1, 2
	T fsub. 7, 1, 2
	T fsubs 7, 1, 2
	T fsubs. 7, 1, 2
	T fmul 7, 1, 2
	T fmul. 7, 1, 2
	T fmuls 7, 1, 2
	T fmuls. 7, 1, 2
	T fdiv 7, 1, 2
	T fdiv. 7, 1, 2
	T fdivs 7, 1, 2
	T fdivs. 7, 1, 2
	T fmadd 7, 1, 2, 3
	T fmadd. 7, 1, 2, 3
	T fmadds 7, 1, 2, 3
	T fmadds. 7, 1, 2, 3
	T fmsub 7, 1, 2, 3
	T fmsub. 7, 1, 2, 3
	T fmsubs 7, 1, 2, 3
	T fmsubs. 7, 1, 2, 3
	T fnmadd 7, 1, 2, 3
	T fnmadd. 7, 1, 2, 3
	T fnmadds 7, 1, 2, 3
	T fnmadds. 7, 1, 2, 3
	T fnmsub 7, 1, 2, 3
	T fnmsub. 7, 1, 2, 3
	T fnmsubs 7, 1, 2, 3
	T fnmsubs. 7, 1, 2, 3
	T fres 7, 2
	T fres. 7, 2
	T frsqrte 7, 2
	T frsqrte. 7, 2
	T fsel 7, 1, 2, 3
	T fsel. 7, 1, 2, 3
	T fsqrt 7, 2		/* optional: not on the 604e */
	T fsqrts 7, 2		/* optional: not on the 604e */
	T fabs 7, 1
	T fabs. 7, 1
	T fnabs 7, 1
	T fnabs. 7, 1
	T fneg 7, 1
	T fneg. 7, 1
	T fmr 7, 1
	T fmr. 7, 1
	T frsp 7, 1
	T frsp. 7, 1
	T fctiw 7, 1
	T fctiw. 7, 1
	T fctiwz 7, 1
	T fctiwz. 7, 1
	T fcmpu 3, 1, 2
	T fcmpo 3, 1, 2
	T mffs 7
	T mffs. 7
	T mcrfs 3, 0
	T mtfsfi 7, 0
	T mtfsfi. 7, 0
	T mtfsf 0xff, 4
	T mtfsf. 0xff, 4
	T mtfsb0 30
	T .long 0xffc0008d	/* mtfsb0. 30 */
	T mtfsb1 30
	T .long 0xffc0004d	/* mtfsb1. 30 */
	T mtfsb0 30

	/* ---- CR and XER ---- */
	T mcrf 3, 0
	T crand 1, 2, 3
	T cror 1, 2, 3
	T crxor 1, 2, 3
	T crnand 1, 2, 3
	T crnor 1, 2, 3
	T creqv 1, 2, 3
	T crandc 1, 2, 3
	T crorc 1, 2, 3
	T crand 5, 10, 15	/* several fields */
	T mfcr 7
	T mtcrf 0xff, 5
	T mtcrf 0x01, 5
	T .long 0x7d800400	/* mcrxr 3 */
	T mfxer 7
	T mfctr 7
	T mflr 7

	/* ---- branches ---- */
	T b 9f
	T ba 9f
	T bl 9f
	T bla 9f
	T beq 9f
	T bne 9f
	T bdnz 9f
	T bdz 9f
	T bdnzt 2, 9f
	T bdzf 2, 9f
	T beql 9f
	T bdnzl 9f		/* a decrementing bcl writes CTR and LR */
	T bdzl 9f
	T .long 0x42800003 + 9f	/* bcla 20, 0 (bcl always, absolute) */
	TLR blr
	TLR blrl
	TLR beqlr
	TLR bnelr
	TLR bdnzlr
	TLR bdzlr
	TLR bdnztlr 2
	TLR bdzflr 2
	TLR bdnzlrl		/* decrementing bclrl: writes CTR and LR */
	TLR bdzlrl
	TCTR bctr
	TCTR bctrl
	TCTR beqctr
	TCTR bnectr

	/* ---- system: SPRs, MSR, segments, TLB, caches, sync ---- */
	T mfmsr 7
	T mfmsr 22
	T mtmsr 22
	T mfspr 7, SRR0
	T mfspr 7, SRR1
	T mfspr 7, DAR
	T mfspr 7, DSISR
	T mfspr 7, SPRG1
	T mfspr 7, SPRG2
	T mfspr 7, SPRG3
	T mfspr 7, PVR
	T mfspr 7, HID0
	T mfspr 7, SDR1
	T mfspr 7, DEC
	T mfspr 7, IBAT0U
	T mfspr 7, DBAT2L
	T mfspr 7, 282		/* EAR */
	T mfspr 7, 1010		/* IABR */
	T mfspr 7, 1013		/* DABR */
	T mfspr 7, 1023		/* PIR */
	T mfspr 7, 952		/* MMCR0 */
	T mfspr 7, 953		/* PMC1 */
	T mfspr 7, 954		/* PMC2 */
	T mfspr 7, 955		/* SIA */
	T mfspr 7, 959		/* SDA */
	T mfspr 7, 1009		/* HID1 */
	T mftb 7
	T mftbu 7
	T mfspr 7, 268		/* mfspr TBL (the 604e: mftb only) */
	T mfspr 22, SPRG1
	T mtspr SPRG1, 22
	T mtspr SPRG2, 22
	T mtspr SPRG3, 22
	T mtspr DAR, 22
	T mtspr DSISR, 22
	T mtspr SRR0, 22
	T mtspr SRR1, 22
	T mtspr 282, 22		/* EAR */
	li 22, 0		/* no IABR / DABR match enabled */
	T mtspr 1013, 22	/* DABR */
	T mtspr 1010, 22	/* IABR */
	T mfspr 22, HID0
	T mtspr HID0, 22
	T mfspr 22, SDR1
	T mtspr SDR1, 22
	T mfspr 22, IBAT1U
	T mtspr IBAT1U, 22
	T mfspr 22, DBAT1L
	T mtspr DBAT1L, 22
	T mfspr 22, DEC
	T mtspr DEC, 22
	T mftb 22
	T mtspr 284, 22		/* TBL */
	T mftbu 22
	T mtspr 285, 22		/* TBU */
	T mfspr 22, 952
	T mtspr 952, 22		/* MMCR0 */
	T mtspr 953, 22		/* PMC1 */
	T mfsr 22, 1
	T mtsr 1, 22
	T mfsrin 22, 3
	T mtsrin 22, 3
	T tlbie 3
	T tlbsync
	T tlbia			/* optional: not on the 604e */
	T sync
	T eieio
	T isync
	T dcbt 3, 4
	T dcbtst 3, 4
	T dcbst 3, 4
	T dcbf 3, 4
	T dcbi 3, 4
	T dcbz 3, 4
	T icbi 3, 4
	T .long 0x7ce3226c	/* eciwx 7, 3, 4: optional; EAR[E] = 0: a DSI */
	T .long 0x7ca3236c	/* ecowx 5, 3, 4: optional; EAR[E] = 0: a DSI */
	T sc

	bl 9f
	.asciz "sweep done\n"
	.balign 4
9:	mflr 22
	bl puts
	PASS

/* check: after a T, report an exception (r30 = vector, r29 = SRR0) and put
 * MSR back (an exception clears FP) */
check:
	cmpwi 30, 0
	beqlr
	mflr 23
	bl 9f
	.asciz "X"
	.balign 4
9:	mflr 22
	bl puts
	mr 22, 29
	bl puthex
	mr 22, 30
	bl puthex
	li 21, 10
	stb 21, 0(20)
	MTMSR (MSR_ME | MSR_FP)
	mtlr 23
	blr

/* puts(r22); clobbers r20, r21 */
puts:
	lis 20, UART_HI
1:	lbz 21, 0(22)
	cmpwi 21, 0
	beqlr
	stb 21, 0(20)
	addi 22, 22, 1
	b 1b

/* puthex(r22): " xxxxxxxx"; clobbers r20, r21, ctr */
puthex:
	lis 20, UART_HI
	li 21, 0x20
	stb 21, 0(20)
	li 21, 8
	mtctr 21
1:	rlwinm 22, 22, 4, 0, 31
	andi. 21, 22, 0xf
	cmpwi 21, 10
	blt 2f
	addi 21, 21, 0x57
	b 3f
2:	addi 21, 21, 0x30
3:	stb 21, 0(20)
	bdnz 1b
	blr

	.data
	.balign 64
buf:	.space 128
fpinit:	.double 1.5, 2.25, -3.0
	.long 0, 0		/* FPSCR = 0 */
