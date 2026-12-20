/* resvdma.S (--system, RTL only: rtl_run.sh runs it with --dma-every, without the
 * checker, which sees no DMA): a device writes word 0 of LOCK's line with n << 16,
 * then, that write done, word 0 of the next line with n (the status).  So once the
 * CPU has read status n, word 0 must come from write n or later: an older one means
 * that a stwcx. or a store put the line back over the DMA's data.
 * formal/murphi/ppc_resv.m is the model. */
#include "sys.inc"

	.set LOCK, 0x300000
	.set EVICT, 0x500000	/* the same L1D and L2 set */
	.set ITERS, 20000

/* r5 = word 0 (lwarx or lwz), read after the status: fail n if it is older */
.macro READ op, n
	lwz 6, 0(11)
	xor 7, 6, 6
	\op 5, 7, 10
	srwi 7, 5, 16
	cmplw 7, 6
	bge+ .Lrd_ok\@
	FAIL \n
.Lrd_ok\@:
.endm

	LI32 10, LOCK
	addi 11, 10, 0x10
	LI32 12, EVICT

	/* 1: lwarx / stwcx., the line stays in the L1D */
	LI32 20, ITERS
1:	READ lwarx, 1
	addi 5, 5, 1
	stwcx. 5, 0, 10
	addic. 20, 20, -1
	bne 1b

	/* 2: the line is evicted in between, so the stwcx. misses */
	LI32 20, ITERS
1:	READ lwarx, 2
	addi 5, 5, 1
	lwz 8, 0(12)
	add 8, 8, 5
	stwcx. 5, 0, 10
	addic. 20, 20, -1
	bne 1b

	/* 3-4: plain stores to the line's next word, which must not be lost either */
	LI32 20, ITERS
1:	READ lwzx, 3
	stw 20, 4(10)
	lwz 8, 0(12)
	lwz 9, 4(10)
	cmpw 9, 20
	beq+ 2f
	FAIL 4
2:	addic. 20, 20, -1
	bne 1b

	/* 5: retried to success: the adds still get through */
	LI32 20, ITERS
1:	READ lwarx, 5
	addi 5, 5, 1
	stwcx. 5, 0, 10
	bne- 1b
	addic. 20, 20, -1
	bne 1b

	/* 6: the device did write */
	lwz 6, 0(11)
	cmpwi 6, 100
	bge 1f
	FAIL 6
1:	PASS
