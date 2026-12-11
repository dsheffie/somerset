/* sys.inc: the frame for the --system directed tests (ppc_iss -s).
 *
 * The image is linked at 0 so the vectors land at 0x200-0xd00 (MSR[IP] = 0);
 * the code starts at _start, 0x3000.  Every vector records the exception and
 * continues at the address the test put in SPRG0, still in the handler's
 * state (real mode, supervisor, EE off); an exception no EXPECT armed fails
 * the test with 255:
 *   r30 = vector offset   r29 = SRR0   r28 = SRR1   r27 = DAR   r26 = DSISR
 *   r25 = scratch (the continuation)
 * A test ends by storing its result to the sim-control register (0 = pass, n
 * = check n failed), which ends the run with that exit code.  DBAT3 maps the
 * devices 1:1 (cache-inhibited, guarded, user and supervisor) so PASS and
 * FAIL also work with data translation on. */

	.set SIMCTL_HI, 0xf000
	.set SIMCTL_LO, 0x1000
	.set IRQTMR_LO, 0x1004	/* interrupt timer: N > 0 raises the line in N, 0 drops it */

	/* SPR numbers the assembler may not know by name */
	.set DSISR, 18
	.set DAR, 19
	.set DEC, 22
	.set SDR1, 25
	.set SRR0, 26
	.set SRR1, 27
	.set SPRG0, 272
	.set SPRG1, 273
	.set SPRG2, 274
	.set SPRG3, 275
	.set PVR, 287
	.set IBAT0U, 528
	.set IBAT0L, 529
	.set IBAT1U, 530
	.set IBAT1L, 531
	.set DBAT0U, 536
	.set DBAT0L, 537
	.set DBAT1U, 538
	.set DBAT1L, 539
	.set DBAT2U, 540
	.set DBAT2L, 541
	.set DBAT3U, 542
	.set DBAT3L, 543
	.set HID0, 1008

	/* MSR bits */
	.set MSR_EE, 0x8000
	.set MSR_PR, 0x4000
	.set MSR_FP, 0x2000
	.set MSR_ME, 0x1000
	.set MSR_IR, 0x0020
	.set MSR_DR, 0x0010

.macro PASS
	lis 31, SIMCTL_HI
	li 0, 0
	stw 0, SIMCTL_LO(31)
.Lpass_spin\@:	b .Lpass_spin\@
.endm

.macro FAIL n
	lis 31, SIMCTL_HI
	li 0, \n
	stw 0, SIMCTL_LO(31)
.Lfail_spin\@:	b .Lfail_spin\@
.endm

/* CHECK r, v, n: check n fails unless register r == v (clobbers r24) */
.macro CHECK r, v, n
	lis 24, (\v)@h
	ori 24, 24, (\v)@l
	cmpw \r, 24
	beq .Lcheck_ok\@
	FAIL \n
.Lcheck_ok\@:
.endm

/* LI32 r, v: r = v */
.macro LI32 r, v
	lis \r, (\v)@h
	ori \r, \r, (\v)@l
.endm

/* EXPECT label: the next exception continues at label */
.macro EXPECT label
	lis 25, \label@ha
	addi 25, 25, \label@l
	mtspr SPRG0, 25
.endm

/* MTMSR v: MSR = v (clobbers r24) */
.macro MTMSR v
	LI32 24, \v
	mtmsr 24
	isync
.endm

.macro VEC off
	.org \off
	li 30, \off
	b exc_common
.endm

	.text
	.globl _start
	.org 0x100
	b _start
	VEC 0x200
	VEC 0x300
	VEC 0x400
#ifdef EXT_HANDLER
	.org 0x500
	b EXT_HANDLER		/* the test's own, returning, external interrupt handler */
#else
	VEC 0x500
#endif
	VEC 0x600
	VEC 0x700
	VEC 0x800
	VEC 0x900
	VEC 0xa00
	VEC 0xb00
	VEC 0xc00
	VEC 0xd00
	VEC 0xe00
	VEC 0xf00
	.org 0x1000
exc_common:
	mfspr 29, SRR0
	mfspr 28, SRR1
	mfspr 27, DAR
	mfspr 26, DSISR
	mfspr 25, SPRG0
	mtctr 25
	/* one EXPECT per exception: another one fails the test (255) */
	lis 25, exc_unexpected@ha
	addi 25, 25, exc_unexpected@l
	mtspr SPRG0, 25
	bctr
exc_unexpected:
	FAIL 255

	/* the device window, for PASS/FAIL with translation on */
setup_dbat3:
	LI32 3, 0xf0000003	/* BEPI 0xf0000000, 128KB, Vs Vp */
	mtspr DBAT3U, 3
	LI32 3, 0xf000002a	/* BRPN 0xf0000000, I G, PP rw */
	mtspr DBAT3L, 3
	blr

	.org 0x3000
_start:
	bl setup_dbat3
