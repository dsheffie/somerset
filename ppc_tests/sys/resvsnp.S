/* resvsnp.S (--system, RTL only: rtl_run.sh runs it with --snoop-every on LOCK's
 * line): a DMA snoop of the reserved line takes the reservation, and one of
 * another line does not.  The waits are several snoops long. */
#include "sys.inc"

	.set LOCK, 0x300000	/* the snooped line */
	.set ITERS, 8
	.set ADDS, 1000

.macro WAIT
	li 4, 2000
	mtctr 4
1:	bdnz 1b
.endm

	LI32 10, LOCK
	addi 11, 10, 0x10	/* the next line */
	li 3, 0
	stw 3, 0(10)
	stw 3, 4(10)
	stw 3, 0(11)
	li 20, 0

loop:
	addi 21, 20, 0x100
	/* 1-2: snooped while reserved: fails, stores nothing */
	lwarx 5, 0, 10
	WAIT
	stwcx. 21, 0, 10
	mfcr 22
	rlwinm 22, 22, 4, 28, 31
	CHECK 22, 0, 1
	lwz 5, 0(10)
	CHECK 5, 0, 2
	/* 3-4: the next line is not: succeeds */
	lwarx 5, 0, 11
	WAIT
	stwcx. 21, 0, 11
	mfcr 22
	rlwinm 22, 22, 4, 28, 31
	CHECK 22, 2, 3
	lwz 5, 0(11)
	cmpw 5, 21
	beq 1f
	FAIL 4
1:	addi 20, 20, 1
	cmpwi 20, ITERS
	blt loop

	/* 5: back to back, the snoops land anywhere: no add is lost or made twice */
	li 20, ADDS
	addi 12, 10, 4
1:	lwarx 5, 0, 12
	addi 5, 5, 1
	stwcx. 5, 0, 12
	bne- 1b
	addi 20, 20, -1
	cmpwi 20, 0
	bne 1b
	lwz 5, 4(10)
	CHECK 5, ADDS, 5
	PASS
