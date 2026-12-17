/* g3spr.S: the 750 G3 knob (machine.vh PPC_750): its PVR and SPRs.  Build
 * ooo_core and ppc_iss with PPC_750 on; on a 604e build check 1 fails (and
 * L2CR et al. are illegal).
 *   L2CR: storage, but L2IP (bit 31) never reads back set: a global
 *         invalidate (L2I) is done at once, so the "wait for L2IP = 0" loop
 *         Mac OS and OS X run after setting L2I exits.
 *   THRM1/2: a valid threshold (V) compares at once and is never exceeded:
 *         reads give TIV set and TIN clear; writes of TIN/TIV are dropped.
 *   ICTC, THRM3: storage.
 *   MSR[POW] (the G3 idle loop's nap/doze, HID0 NAP set first): no effect,
 *         execution just goes on. */
#include "sys.inc"

	.set L2CR, 1017
	.set ICTC, 1019
	.set THRM1, 1020
	.set THRM2, 1021
	.set THRM3, 1022
	.set MSR_POW, 0x40000
	.set HID0_NAP, 0x00400000

	/* 1: the PVR is a 750 DD2.2 */
	mfspr 10, PVR
	CHECK 10, 0x00080202, 1

	/* 2: L2CR keeps L2E | L2I (and the size/clock fields), drops L2IP */
	LI32 9, 0x80200001
	mtspr L2CR, 9
	mfspr 10, L2CR
	CHECK 10, 0x80200000, 2
	/* 3: the invalidate-done poll exits at once */
	li 11, 0
3:	addi 11, 11, 1
	mfspr 10, L2CR
	andi. 10, 10, 1
	bne 3b
	CHECK 11, 1, 3

	/* 4: ICTC: storage */
	li 9, 0x1ff
	mtspr ICTC, 9
	mfspr 10, ICTC
	CHECK 10, 0x1ff, 4

	/* 5: THRM1 with V: threshold 60 C (bits 2-8), TID clear, TIN/TIV written
	 * as 1 -> reads TIV set, TIN clear */
	LI32 9, 0xc0000001 + (60 << 23)
	mtspr THRM1, 9
	mfspr 10, THRM1
	CHECK 10, 0x40000001 + (60 << 23), 5
	/* 6: THRM2 without V: no TIV */
	LI32 9, (40 << 23) + 4
	mtspr THRM2, 9
	mfspr 10, THRM2
	CHECK 10, (40 << 23) + 4, 6
	/* 7: THRM3: storage */
	LI32 9, 0x00003ffe + 1
	mtspr THRM3, 9
	mfspr 10, THRM3
	CHECK 10, 0x00003fff, 7

	/* 8: the idle loop's nap: HID0 NAP, then MSR[POW] -- execution goes on */
	mfspr 12, HID0
	LI32 9, HID0_NAP
	or 9, 12, 9
	mtspr HID0, 9
	mfmsr 13
	LI32 9, MSR_POW
	or 9, 13, 9
	sync
	mtmsr 9
	isync
	li 11, 77
	mtmsr 13
	isync
	mtspr HID0, 12
	CHECK 11, 77, 8

	PASS
