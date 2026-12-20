/* stwcxi.S (--system, RTL: rtl_run.sh snoops LOCK's line): lwarx / stwcx. to a
 * cache-inhibited page, and a stwcx. as the first store to a clean page (C = 0),
 * which must set C.  The adds must all get through, whatever the snoops do. */
#include "sys.inc"

	.set LOCK, 0x300000
	.set ITERS, 3000

	/* the HTAB, cleared; PTEG 0 slot 0 maps EA 0x30003000 (VSID 3) -> LOCK */
	LI32 3, 0x100000
	li 4, 2048
	mtctr 4
1:	dcbz 0, 3
	addi 3, 3, 32
	bdnz 1b
	LI32 3, 0x00100000
	mtspr SDR1, 3
	LI32 3, 0x30000000
	LI32 4, 0x20000003
	mtsrin 4, 3
	LI32 14, 0x100000
	LI32 4, 0x80000180
	stw 4, 0(14)
	/* IBAT0/DBAT0: 0-8MB 1:1; DBAT1: 0x40000000 -> LOCK, I = 1 */
	li 3, 0xff
	mtspr IBAT0U, 3
	mtspr DBAT0U, 3
	li 3, 2
	mtspr IBAT0L, 3
	mtspr DBAT0L, 3
	LI32 3, 0x40000002
	mtspr DBAT1U, 3
	LI32 3, LOCK | 0x22
	mtspr DBAT1L, 3
	LI32 10, 0x40000000
	LI32 11, 0x30003000
	LI32 12, LOCK
	li 3, 0
	stw 3, 0(12)
	dcbf 0, 12
	sync
	MTMSR MSR_ME | MSR_IR | MSR_DR

	/* 1-2: cache-inhibited */
	LI32 20, ITERS
1:	lwarx 5, 0, 10
	addi 5, 5, 1
	stwcx. 5, 0, 10
	bne- 1b
	addic. 20, 20, -1
	bne 1b
	lwz 5, 0(10)
	CHECK 5, ITERS, 1
	lwz 5, 0(12)
	CHECK 5, ITERS, 2

	/* 3-4: the page is clean again before each add */
	LI32 20, 300
1:	LI32 4, LOCK | 2
	stw 4, 4(14)
	sync
	tlbie 11
	sync
2:	lwarx 5, 0, 11
	addi 5, 5, 1
	stwcx. 5, 0, 11
	bne- 2b
	sync
	lwz 6, 4(14)
	andi. 6, 6, 0x80
	bne+ 3f
	FAIL 3
3:	addic. 20, 20, -1
	bne 1b
	lwz 5, 0(12)
	CHECK 5, (ITERS + 300), 4
	PASS
