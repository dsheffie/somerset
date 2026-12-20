/* stwcxf.S (--system): a stwcx. that faults must leave CR0 and the reservation
 * alone.  DR2 (a copy-on-write page under a lock) diverged from the ISS here:
 * the RTL's CR0 read EQ, the store half's success, in the DSI handler.
 * Each case sets CR0 to a value a stwcx. never writes (GT or LT), takes the
 * fault with the reservation held, and looks at CR first thing in the
 * continuation; then it repairs the page and the same stwcx. must succeed, so
 * the fault did not take the reservation either.
 *
 * Hashes (HTAB 64KB at 0x100000, SR n = Kp | VSID n, as pf2.S):
 *   G EA 0x30001000  pi 1  hash 2  PTEG 0x100080 slot 0 -> PA 0x200000 rw
 *   A EA 0x30003000  pi 3  hash 0  PTEG 0x100000 slot 0: none, then PA 0x201000
 *   R EA 0x30006000  pi 6  hash 5  PTEG 0x100140 slot 0: read only, then rw, PA 0x202000 */
#include "sys.inc"

	.set ITERS, 8

	/* the HTAB, cleared */
	LI32 3, 0x100000
	li 4, 2048
	mtctr 4
1:	dcbz 0, 3
	addi 3, 3, 32
	bdnz 1b
	LI32 3, 0x00100000
	mtspr SDR1, 3
	li 5, 0
	LI32 4, 0x20000000
1:	slwi 3, 5, 28
	or 6, 4, 5
	mtsrin 6, 3
	addi 5, 5, 1
	cmpwi 5, 16
	blt 1b
	/* IBAT0/DBAT0: 0-8MB 1:1, Vs Vp, PP rw */
	li 3, 0xff
	mtspr IBAT0U, 3
	mtspr DBAT0U, 3
	li 3, 2
	mtspr IBAT0L, 3
	mtspr DBAT0L, 3
	LI32 3, 0x100080	/* G */
	LI32 4, 0x00200002
	stw 4, 4(3)
	LI32 4, 0x80000180
	stw 4, 0(3)
	LI32 10, 0x30001000
	LI32 11, 0x30003000
	LI32 12, 0x30006000
	li 20, 0

loop:
	/* A has no PTE, R is read only (PP = 3) */
	MTMSR MSR_ME
	LI32 3, 0x100000
	li 4, 0
	stw 4, 0(3)
	LI32 3, 0x100140
	LI32 4, 0x00202003
	stw 4, 4(3)
	LI32 4, 0x80000180
	stw 4, 0(3)
	sync
	tlbie 11
	tlbie 12
	sync
	addi 21, 20, 0x100	/* the value stored */
	MTMSR MSR_ME | MSR_IR | MSR_DR

	/* 1-5: no PTE, CR0 = GT */
	EXPECT 1f
	lwarx 5, 0, 10
	cmpwi 21, 0
	stwcx. 21, 0, 11
	FAIL 1
1:	mfcr 22
	CHECK 30, 0x300, 2
	rlwinm 22, 22, 4, 28, 31
	CHECK 22, 4, 3
	LI32 3, 0x100000
	LI32 4, 0x00201002
	stw 4, 4(3)
	LI32 4, 0x80000180
	stw 4, 0(3)
	sync
	MTMSR MSR_ME | MSR_IR | MSR_DR
	cmpwi 21, 0
	stwcx. 21, 0, 11
	mfcr 22
	rlwinm 22, 22, 4, 28, 31
	CHECK 22, 2, 4
	lwz 5, 0(11)
	cmpw 5, 21
	beq 2f
	FAIL 5
2:
	/* 6-10: a read-only page, CR0 = LT */
	li 23, -1
	EXPECT 1f
	lwarx 5, 0, 10
	cmpwi 23, 0
	stwcx. 21, 0, 12
	FAIL 6
1:	mfcr 22
	CHECK 30, 0x300, 7
	rlwinm 22, 22, 4, 28, 31
	CHECK 22, 8, 8
	LI32 3, 0x100140
	LI32 4, 0x00202002
	stw 4, 4(3)
	sync
	tlbie 12
	sync
	MTMSR MSR_ME | MSR_IR | MSR_DR
	cmpwi 23, 0
	stwcx. 21, 0, 12
	mfcr 22
	rlwinm 22, 22, 4, 28, 31
	CHECK 22, 2, 9
	lwz 5, 0(12)
	cmpw 5, 21
	beq 2f
	FAIL 10
2:
	/* 11-13: misaligned: the alignment exception */
	EXPECT 1f
	addi 13, 10, 2
	lwarx 5, 0, 10
	cmpwi 23, 0
	stwcx. 21, 0, 13
	FAIL 11
1:	mfcr 22
	CHECK 30, 0x600, 12
	rlwinm 22, 22, 4, 28, 31
	CHECK 22, 8, 13
	/* 14-15: misaligned with no reservation: no access, so no exception; it fails */
	stwcx. 21, 0, 10
	cmpwi 23, 0
	stwcx. 21, 0, 13
	mfcr 22
	rlwinm 22, 22, 4, 28, 31
	CHECK 22, 0, 14
	stwcx. 21, 0, 10
	mfcr 22
	rlwinm 22, 22, 4, 28, 31
	CHECK 22, 0, 15
	addi 20, 20, 1
	cmpwi 20, ITERS
	blt loop

	PASS
