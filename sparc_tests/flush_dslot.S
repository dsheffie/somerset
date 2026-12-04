/* flush in the delay slot of a mispredicted branch (core.sv's faulted-delay-slot
 * serialize funnel).  Each round patches the immediate of `add %o0, imm, %o0' in
 * a leaf the I-cache holds (it ran last round), then runs `flush leaf' in the
 * slot of a xorshift-bit bne (~50% mispredicted), then calls the leaf: it must
 * return the new immediate.  A predicted branch retires alone and the flush takes
 * the normal serialize path; a mispredicted one sends its slot through the funnel,
 * which must still wait for the patch store and invalidate the L1I line -- else
 * the stale add runs.  Self-checking (the ISS has no I-cache, so the checker
 * alone cannot be trusted to see stale code), and run with the checker too.
 * Bare metal, supervisor, ET=1, MMU off.  Build:
 *   clang -E -P -x assembler-with-cpp flush_dslot.S -o build/flush_dslot.s
 *   sparc64-linux-gnu-as -32 build/flush_dslot.s -o build/flush_dslot.o
 *   sparc64-linux-gnu-ld -m elf32_sparc -static -e _start -Ttext=0x400000 build/flush_dslot.o -o build/flush_dslot.elf
 * Run: ooo_core -f build/flush_dslot.elf.  Passes in error mode at `pass', fails
 * in error mode at `fail_halt' (nm for both). */
#define ROUNDS 4000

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
	set leaf, %g2
	set 0x90022000, %g3	/* add %o0, simm13, %o0 */
	set ROUNDS, %g4
	set 0x2545f491, %g5	/* xorshift state */
	mov 1, %g6		/* this round's immediate */
	set cold, %l4		/* the cold region: 8MB, stores stride past the L2 */
	mov %l4, %l5
	set 0x7fffff, %l7
	mov 0, %o0
	call leaf		/* the leaf's line into the I-cache */
	 nop
loop:
	/* stores to cold lines first (DRAM misses), so the patch store is still
	 * queued behind them when the flush runs: flush must wait for it */
	st %g0, [%l5]
	st %g0, [%l5 + 0x40]
	st %g0, [%l5 + 0x80]
	st %g0, [%l5 + 0xc0]
	set 0x40100, %l6
	add %l5, %l6, %l5
	and %l5, %l7, %l5	/* wrap in the cold region */
	or %l5, %l4, %l5
	or %g3, %g6, %l0
	st %l0, [%g2]		/* patch the immediate */
	sll %g5, 13, %l3	/* xorshift32 */
	xor %g5, %l3, %g5
	srl %g5, 17, %l3
	xor %g5, %l3, %g5
	sll %g5, 5, %l3
	xor %g5, %l3, %g5
	andcc %g5, 1, %g0
	bne 1f
	 flush %g2		/* the slot: runs either way */
	nop
1:	call leaf
	 mov 0, %o0
	cmp %o0, %g6
	bne fail
	 nop
	add %g6, 1, %g6
	and %g6, 0xfff, %g6	/* simm13 stays positive */
	subcc %g4, 1, %g4
	bne loop
	 nop
	ta 0x7f			/* clean end -> bad_trap -> pass */
	nop

fail:
	wr %g0, 0x80, %psr	/* S=1, ET=0: the next trap is error mode, here */
	nop; nop; nop
	.globl fail_halt
fail_halt:
	ta 0
	nop

	.align 64
	.globl leaf
leaf:
	add %o0, 0, %o0		/* patched every round */
	retl
	 nop

	.bss
	.align 0x800000
	.globl cold
cold:
	.skip 0x800000

	.section .note.GNU-stack,"",@progbits
