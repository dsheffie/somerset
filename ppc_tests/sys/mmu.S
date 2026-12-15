/* mmu.S (ppc_iss -s): BATs, segments and the hashed page table walk.
 *
 * HTAB: 64KB at PA 0x100000 (SDR1 = 0x00100000: HTABORG 0x0010, HTABMASK 0),
 * so PTEG address = 0x100000 | (hash[9:0] << 6).  SR n = Kp | VSID n (Ks = 0:
 * supervisor key 0, user key 1), SR6 also N.  IBAT0/DBAT0 map 0-8MB 1:1 for
 * both privileges, so the code, the HTAB and the target pages stay reachable
 * with translation on.  Every hash below is worked by hand:
 *   EA 0x30001000  VSID 3 pi 0x0001  hash 3^1 = 2      PTEG 0x100080 slot 0  -> PA 0x200000 rw
 *   EA 0x30401000  VSID 3 pi 0x0401  hash 0x402 (API 1) PTEG 0x100080 slot 1  -> PA 0x206000 rw
 *   EA 0x30002000  VSID 3 pi 0x0002  hash 1, secondary 0x7fffe: PTEG 0x10ff80 slot 3 (H=1) -> PA 0x201000 rw
 *   EA 0x30003000  VSID 3 pi 0x0003  no PTE
 *   EA 0x30004000  VSID 3 pi 0x0004  hash 7            PTEG 0x1001c0 slot 0  -> PA 0x204000 PP=3 (read only)
 *   EA 0x30005000  VSID 3 pi 0x0005  hash 6            PTEG 0x100180 slot 0  -> PA 0x205000 PP=0 (supervisor only)
 *   EA 0x50000000  VSID 5 pi 0       hash 5            PTEG 0x100140 slot 0  -> PA 0x207000 rw (code)
 *   EA 0x50001000  VSID 5 pi 1       hash 4            PTEG 0x100100 slot 0  -> PA 0x207000 guarded
 * PTE word 0 = V | VSID << 7 | H << 6 | API; word 1 = RPN | R 0x100 | C 0x80 | WIMG << 3 | PP. */
#include "sys.inc"

.macro PTE addr, w0, w1
	LI32 3, \addr
	LI32 4, \w1
	stw 4, 4(3)
	LI32 4, \w0
	stw 4, 0(3)
.endm

/* LDW r, ea: r = the word at ea (clobbers r3) */
.macro LDW r, ea
	LI32 3, \ea
	lwz \r, 0(3)
.endm

	/* the HTAB, cleared */
	LI32 3, 0x100000
	li 4, 2048
	mtctr 4
1:	dcbz 0, 3
	addi 3, 3, 32
	bdnz 1b
	LI32 3, 0x00100000
	mtspr SDR1, 3

	/* SR n = Kp | n; SR6 = Kp | N | 6 */
	li 5, 0
	LI32 4, 0x20000000
1:	slwi 3, 5, 28
	or 6, 4, 5
	mtsrin 6, 3
	addi 5, 5, 1
	cmpwi 5, 16
	blt 1b
	LI32 6, 0x30000006
	LI32 3, 0x60000000
	mtsrin 6, 3

	/* IBAT0/DBAT0: 0-8MB 1:1, Vs Vp, PP rw */
	li 3, 0xff
	mtspr IBAT0U, 3
	mtspr DBAT0U, 3
	li 3, 2
	mtspr IBAT0L, 3
	mtspr DBAT0L, 3

	PTE 0x100080, 0x80000180, 0x00200002
	PTE 0x100088, 0x80000181, 0x00206002
	PTE 0x10ff98, 0x800001c0, 0x00201002
	PTE 0x1001c0, 0x80000180, 0x00204003
	PTE 0x100180, 0x80000180, 0x00205000
	PTE 0x100140, 0x80000280, 0x00207002
	PTE 0x100100, 0x80000280, 0x0020700a

	/* data the translated loads should see, and code at PA 0x207000 */
	LI32 3, 0x201010
	LI32 4, 0x51515151
	stw 4, 0(3)
	LI32 3, 0x204000
	LI32 4, 0x40404040
	stw 4, 0(3)
	LI32 3, 0x380010
	LI32 4, 0x77777777
	stw 4, 0(3)
	LI32 3, 0x207000
	LI32 4, 0x38600077	/* li 3, 0x77 */
	stw 4, 0(3)
	LI32 4, 0x4e800020	/* blr */
	stw 4, 4(3)
	dcbst 0, 3
	sync
	icbi 0, 3
	isync
	sync

	MTMSR MSR_ME | MSR_IR | MSR_DR

	/* 1-4: a primary-hash store and load; R and C set */
	LI32 3, 0x30001004
	LI32 4, 0xdeadbeef
	stw 4, 0(3)
	lwz 5, 0(3)
	CHECK 5, 0xdeadbeef, 1
	LDW 5, 0x00200004
	CHECK 5, 0xdeadbeef, 2
	LDW 5, 0x00100084
	CHECK 5, 0x00200182, 3

	/* 5-6: same PTEG, told apart by the API */
	LI32 3, 0x30401000
	LI32 4, 0x0a0a0a0a
	stw 4, 0(3)
	LDW 5, 0x00206000
	CHECK 5, 0x0a0a0a0a, 5
	LDW 5, 0x30001000
	CHECK 5, 0, 6

	/* 7-8: the secondary hash; a load sets R only */
	LDW 5, 0x30002010
	CHECK 5, 0x51515151, 7
	LDW 5, 0x0010ff9c
	CHECK 5, 0x00201102, 8

	/* 9-14: no PTE -> DSI, DAR = EA, DSISR[1] (and [6] for a store) */
	EXPECT 1f
	LDW 5, 0x30003000
	FAIL 9
1:	CHECK 30, 0x300, 10
	CHECK 27, 0x30003000, 11
	CHECK 26, 0x40000000, 12
	CHECK 28, MSR_ME | MSR_IR | MSR_DR, 13
	MTMSR MSR_ME | MSR_IR | MSR_DR
	EXPECT 1f
	LI32 3, 0x30003008
	stw 3, 0(3)
	FAIL 14
1:	CHECK 26, 0x42000000, 15
	CHECK 27, 0x30003008, 16
	MTMSR MSR_ME | MSR_IR | MSR_DR

	/* 17-20: read-only page: the load works, the store is a protection DSI
	 * and leaves C clear */
	LDW 5, 0x30004000
	CHECK 5, 0x40404040, 17
	EXPECT 1f
	LI32 3, 0x30004000
	stw 3, 0(3)
	FAIL 18
1:	CHECK 26, 0x0a000000, 19
	MTMSR MSR_ME | MSR_IR | MSR_DR
	LDW 5, 0x001001c4
	CHECK 5, 0x00204103, 20

	/* 21-24: a page-crossing store lands in both pages */
	LI32 3, 0x30001ffe
	LI32 4, 0x11223344
	stw 4, 0(3)
	lwz 5, 0(3)
	CHECK 5, 0x11223344, 21
	LI32 3, 0x00200ffe
	lhz 5, 0(3)
	CHECK 5, 0x1122, 22
	LI32 3, 0x00201000
	lhz 5, 0(3)
	CHECK 5, 0x3344, 23

	/* 24-27: crossing into an unmapped page: DSI on the second page, DAR =
	 * its first byte, and the first page is not written */
	EXPECT 1f
	LI32 3, 0x30002ffe
	LI32 4, 0x99887766
	stw 4, 0(3)
	FAIL 24
1:	CHECK 27, 0x30003000, 25
	CHECK 26, 0x42000000, 26
	MTMSR MSR_ME | MSR_IR | MSR_DR
	LI32 3, 0x00201ffe
	lhz 5, 0(3)
	CHECK 5, 0, 27

	/* 28-29: DBAT1, 128KB at 0x40000000 -> PA 0x300000; then 256KB (BL=1) */
	LI32 3, 0x40000002
	mtspr DBAT1U, 3
	LI32 3, 0x00300002
	mtspr DBAT1L, 3
	isync
	LI32 3, 0x40001234
	LI32 4, 0x12345678
	stw 4, 0(3)
	LDW 5, 0x00301234
	CHECK 5, 0x12345678, 28
	LI32 3, 0x40000006
	mtspr DBAT1U, 3
	isync
	LI32 3, 0x40020000
	LI32 4, 0x87654321
	stw 4, 0(3)
	LDW 5, 0x00320000
	CHECK 5, 0x87654321, 29

	/* 30-31: DBAT2 valid for problem state only (Vp): a supervisor access
	 * falls through to the segment, which has no PTE */
	LI32 3, 0x70000001
	mtspr DBAT2U, 3
	LI32 3, 0x00380002
	mtspr DBAT2L, 3
	isync
	EXPECT 1f
	LDW 5, 0x70000010
	FAIL 30
1:	CHECK 26, 0x40000000, 31
	MTMSR MSR_ME | MSR_IR | MSR_DR

	/* 32: the PP=0 page is open to the supervisor (key 0) */
	LDW 5, 0x30005000
	CHECK 5, 0, 32

	/* 33-37: problem state: DBAT2 maps (Vp), the PP=0 page is a protection
	 * DSI under key 1 */
	LI32 3, user_mmu
	mtspr SRR0, 3
	LI32 3, MSR_ME | MSR_PR | MSR_IR | MSR_DR
	mtspr SRR1, 3
	li 10, 0
	EXPECT 1f
	rfi
user_mmu:
	LI32 3, 0x70000010
	lwz 10, 0(3)
	LI32 3, 0x30005000
	lwz 11, 0(3)
	FAIL 33
1:	CHECK 10, 0x77777777, 34
	CHECK 30, 0x300, 35
	CHECK 26, 0x08000000, 36
	CHECK 28, MSR_ME | MSR_PR | MSR_IR | MSR_DR, 37
	MTMSR MSR_ME | MSR_IR | MSR_DR

	/* 38-39: fetch through a page translation; R set */
	li 3, 0
	LI32 4, 0x50000000
	mtctr 4
	bctrl
	CHECK 3, 0x77, 38
	LDW 5, 0x00100144
	CHECK 5, 0x00207102, 39

	/* 40-42: no fetch from a guarded page -> ISI, SRR1[3] */
	EXPECT 1f
	LI32 4, 0x50001000
	mtctr 4
	bctrl
	FAIL 40
1:	CHECK 30, 0x400, 41
	CHECK 29, 0x50001000, 42
	CHECK 28, 0x10000000 | MSR_ME | MSR_IR | MSR_DR, 43
	MTMSR MSR_ME | MSR_IR | MSR_DR

	/* 44-45: no fetch from an N=1 segment */
	EXPECT 1f
	LI32 4, 0x60000000
	mtctr 4
	bctrl
	FAIL 44
1:	CHECK 28, 0x10000000 | MSR_ME | MSR_IR | MSR_DR, 45
	MTMSR MSR_ME | MSR_IR | MSR_DR

	/* 46-48: fetch with no PTE -> ISI, SRR1[1] */
	EXPECT 1f
	LI32 4, 0x50002000
	mtctr 4
	bctrl
	FAIL 46
1:	CHECK 30, 0x400, 47
	CHECK 28, 0x40000000 | MSR_ME | MSR_IR | MSR_DR, 48
	MTMSR MSR_ME | MSR_IR | MSR_DR

	/* 49: fetch through IBAT1 (0x80000000 -> PA 0x200000, 128KB) */
	LI32 3, 0x80000002
	mtspr IBAT1U, 3
	LI32 3, 0x00200002
	mtspr IBAT1L, 3
	isync
	li 3, 0
	LI32 4, 0x80007000
	mtctr 4
	bctrl
	CHECK 3, 0x77, 49

	/* 50-54: lwzux with rB = rD into an unmapped page: DSI, and neither rA
	 * nor rD is written (the RTL cracks it add-first: core.sv t_upd_pair) */
	EXPECT 1f
	LI32 3, 0x30002000
	LI32 5, 0x1000
	lwzux 5, 3, 5
	FAIL 50
1:	CHECK 27, 0x30003000, 51
	CHECK 26, 0x40000000, 52
	CHECK 3, 0x30002000, 53
	CHECK 5, 0x1000, 54
	MTMSR MSR_ME | MSR_IR | MSR_DR

	/* 55-59: lwzu into the same unmapped page: DSI, and neither rA nor rD is
	 * written (cracked load-first: the pair retires as one, core.sv t_upd_pair) */
	EXPECT 1f
	LI32 3, 0x30002000
	li 5, 0x55
	lwzu 5, 0x1000(3)
	FAIL 55
1:	CHECK 27, 0x30003000, 56
	CHECK 26, 0x40000000, 57
	CHECK 3, 0x30002000, 58
	CHECK 5, 0x55, 59
	MTMSR MSR_ME | MSR_IR | MSR_DR

	/* tlbie / tlbsync run in supervisor state */
	LI32 3, 0x30001000
	tlbie 3
	sync
	tlbsync
	sync
	PASS
