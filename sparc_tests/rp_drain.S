/* Snoop replay of a load in a delay slot, mostly of a MISPREDICTED branch (core.sv
 * DRAIN's replay arm).  An older, independent udiv holds the branch off the
 * ROB head while its delay-slot load (cached, in the snooped lines) takes its
 * data; a data-less storm snoop on that line then marks it, and the branch --
 * a xorshift bit, ~50% mispredicted -- retires as a mispredict with a marked
 * slot.  Both a plain and an annulling (b<cond>,a) slot; the annulling one loads
 * a register that otherwise only counts, so running an annulled slot (a b<cond>,a
 * predicted taken, not taken) changes it.  The checker (on: the
 * storm moves no data) compares every retire, so a slot run twice, skipped, or
 * restarted with the wrong nPC shows up.
 * Bare metal, supervisor, ET=1, MMU off.  Build:
 *   clang -E -P -x assembler-with-cpp rp_drain.S -o build/rp_drain.s
 *   sparc64-linux-gnu-as -32 build/rp_drain.s -o build/rp_drain.o
 *   sparc64-linux-gnu-ld -m elf32_sparc -static -e _start -Ttext=0x400000 build/rp_drain.o -o build/rp_drain.elf
 * Run (snoop the data lines; nm for `lines'):
 *   ooo_core -f build/rp_drain.elf --snoop-storm 2 --snoop-region <lines>:40 */
#define ROUNDS 20000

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
	set lines, %g3
	set ROUNDS, %g4
	set 0x2545f491, %g5	/* xorshift state */
	mov 1000, %g6
	clr %l2			/* checksum */
	set 0x10000, %l4	/* the annulling slot's register */
	clr %o1			/* word offset in the lines */
loop:
	wr %g0, %y
	udiv %g6, 3, %o0	/* older and slow: keeps the branch off the head */
	sll %g5, 13, %l3	/* xorshift32 */
	xor %g5, %l3, %g5
	srl %g5, 17, %l3
	xor %g5, %l3, %g5
	sll %g5, 5, %l3
	xor %g5, %l3, %g5
	andcc %g5, 1, %g0
	bne 1f
	 ld [%g3 + %o1], %l1	/* the slot: a cached load in a snooped line */
	add %l2, 7, %l2		/* fall-through only */
1:	add %l2, %l1, %l2
	add %g6, %o0, %g6
	wr %g0, %y
	udiv %g6, 5, %o0
	andcc %g5, 2, %g0
	bne,a 2f
	 ld [%g3 + %o1], %l4	/* annulling slot: runs only when taken */
	add %l2, 11, %l2
2:	add %l2, %l4, %l2
	add %l4, 1, %l4		/* not memory: an annulled slot run anyway shows */
	add %g6, %o0, %g6
	st %l2, [%g3 + %o1]	/* the lines' contents change too */
	add %o1, 4, %o1
	and %o1, 0x3c, %o1	/* 16 words: 4 lines */
	subcc %g4, 1, %g4
	bne loop
	 nop
	ta 0x7f			/* clean end -> bad_trap -> pass */
	nop

	.data
	.align 64
	.globl lines
lines:
	.word 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16

	.section .note.GNU-stack,"",@progbits
