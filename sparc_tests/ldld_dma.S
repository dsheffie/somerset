/* TSO load->load ordering against DMA (the polling-driver case):
 *     lda [seqw] 0x20, a    uncached: the "device" says DMA number a has landed
 *     ld  [seql], b         cached: the DMA'd data
 * b must never be smaller than a.  ooo_core --dma-seq seql:seqw:PERIOD writes
 * the next number into seql by a DMA write (snoop, then the bytes land) and only
 * then into seqw.  The uncached load issues only at the ROB head and an older
 * udiv keeps it from there, so the younger cached load runs first: a DMA landing
 * between the two leaves b stale unless the core replays the load.
 * Bare metal, supervisor, ET=1, MMU off.  Run with the checker off (-c 0: the
 * testbench's DMA writes only the RTL's memory):
 *   ooo_core -c 0 -f build/ldld_dma.elf --nack-dev-loads --dma-seq <seql>:<seqw>:40
 * Passes in error mode at `pass`, fails in error mode at `fail` (nm for both).
 * BOARD=1: on Kodiak under kodiak_arm --elf ... --dma-seq <seql>:<seqw>:USEC, as
 * relsw.S BOARD=1 (a PROM stub at PA 0).  Runs forever and counts instead of
 * stopping, in the mailbox at MBOX by bypass stores ([0] "LDLD", [1] rounds / 1024,
 * [2] violations, [3] the last violation's a); sparc/kodiak mbox prints it. */
#define ROUNDS 20000
#define MBOX 0x3ff000

#if BOARD
	.section .boot, "ax"
	/* reset, boot mode: MCR = MB | DE | AC (E = 0, BM = 0) */
	set 0x8900, %g1
	sta %g1, [%g0] 4
	nop; nop; nop
	set _start, %g1
	jmp %g1
	 nop
#endif

	.text
	.align 4096
	.globl trap_table
trap_table:
	.rept 256
	rd %tbr, %g7; ba bad_trap; nop; nop
	.endr

bad_trap:			/* ET=0 here: ta 0 -> error mode -> the run ends */
	.globl pass
pass:
	ta 0
	nop

	.globl _start
_start:
	set trap_table, %g1
	wr %g1, %tbr
	wr %g0, 2, %wim
	set 0x00e0, %g1		/* S=1, PS=1, ET=1, PIL=0, CWP=0 */
	wr %g1, %psr
	nop; nop; nop
	set seqw, %g4
	set seql, %g3
	set ROUNDS, %g5
	mov 1000, %g6
#if BOARD
	set MBOX, %g2
	set 0x4c444c44, %g1	/* "LDLD" */
	sta %g1, [%g2] 0x20
	clr %g1			/* violations */
	clr %g5			/* rounds */
	add %g2, 4, %l2
	sta %g0, [%l2] 0x20
	add %g2, 8, %l2
	sta %g0, [%l2] 0x20
#endif
loop:
	wr %g0, %y
	udiv %g6, 3, %o0	/* older and slow: holds the uncached load off the head */
	lda [%g4] 0x20, %l0	/* a: landed so far */
	ld [%g3], %l1		/* b: younger, cached, independent: runs first */
	cmp %l1, %l0
#if BOARD
	bgeu 1f
	 inc %g5
	inc %g1
	add %g2, 8, %l2
	sta %g1, [%l2] 0x20
	add %g2, 12, %l2
	sta %l0, [%l2] 0x20
1:	andcc %g5, 1023, %g0
	bne loop
	 add %g6, %o0, %g6
	srl %g5, 10, %l3
	add %g2, 4, %l2
	ba loop
	 sta %l3, [%l2] 0x20
#endif
	blu fail
	 nop
	subcc %g5, 1, %g5
	bne loop
	 add %g6, %o0, %g6
	ta 0x7f			/* clean end -> bad_trap -> pass */
	nop

fail:
	wr %g0, 0x80, %psr	/* S=1, ET=0: the next trap is error mode, here */
	nop; nop; nop
	.globl fail_halt
fail_halt:
	ta 0
	nop

	.data
	.align 64
seqw:
	.word 0, 0, 0, 0
	.align 64
seql:
	.word 0, 0, 0, 0

	.section .note.GNU-stack,"",@progbits
