#ifndef __INTERPRET_HH__
#define __INTERPRET_HH__

#include <cstdint>
#include <cstdlib>
#include <cstdio>
#include <ostream>
#include <cassert>
#include <string>
#include <utility>
#include <vector>

#include "sparse_mem.hh"

class state_t;

/* somerset: 32-bit PowerPC (604e-level) golden ISS.  Without --system it is
 * user level only (EA = PA, no supervisor state): an illegal instruction, trap
 * or unimplemented op halts in error mode, as the RTL without an OEA.  With
 * --system (state_t::oea) it adds the 604e OEA -- MSR and the supervisor
 * SPRs, exceptions and rfi, BATs + segments + the hashed page table walk,
 * DEC/TB -- and the minimal board's devices (SOMERSET_PLAN.md).
 *
 * Every architected integer-side register lives in ONE flat array indexed the
 * way the RTL's rename indexes its architectural registers, so the checker's
 * register compare covers them all.  CR is renamed by FIELD and CA apart from
 * the rest of XER (compilers keep booleans live in the callee-saved cr2-cr4
 * across calls, and carry chains and srawi should not serialize on SO/OV):
 *   AR_ZERO   0       always 0: the "(rA|0)" source (the RTL's physreg-0 guard)
 *   GPR n     1 + n   (r0 is an ordinary register, unlike SPARC %g0)
 *   AR_CR0+f  33 + f  CR field f, 4 bits: LT 8, GT 4, EQ 2, SO 1
 *   AR_CA     41      XER[CA], 1 bit
 *   AR_XER    42      XER without CA: SO 31, OV 30, byte count 6:0
 *   AR_LR     43
 *   AR_CTR    44 */
enum arch_reg : uint32_t {
  AR_ZERO = 0,
  AR_GPR0 = 1,
  AR_CR0 = 33,
  AR_CA = 41,
  AR_XER = 42,
  AR_LR = 43,
  AR_CTR = 44,
  N_ARCH_REGS = 48
};

#define XER_SO (1u << 31)
#define XER_OV (1u << 30)
#define XER_CA (1u << 29)
#define XER_BC_MASK 0x7fu

/* cache block size for dcbz: the 604's 32 bytes (Linux ppc32 assumes it) */
#define DCBZ_BLOCK 32

/* MSR (OEA, 32-bit; LSB numbering) */
#define MSR_POW (1u << 18)
#define MSR_ILE (1u << 16)
#define MSR_EE  (1u << 15)
#define MSR_PR  (1u << 14)
#define MSR_FP  (1u << 13)
#define MSR_ME  (1u << 12)
#define MSR_FE0 (1u << 11)
#define MSR_SE  (1u << 10)
#define MSR_BE  (1u << 9)
#define MSR_FE1 (1u << 8)
#define MSR_IP  (1u << 6)
#define MSR_IR  (1u << 5)
#define MSR_DR  (1u << 4)
#define MSR_RI  (1u << 1)
#define MSR_LE  (1u << 0)
/* the MSR bits an exception saves in SRR1 and rfi restores (PEM 6.4) */
#define MSR_SRR1_MASK 0x0000ff73u
/* the MSR bits mtmsr writes */
#define MSR_MTMSR_MASK (MSR_SRR1_MASK | MSR_ILE | MSR_POW)

/* the PVR: a 604e (version 9, revision 2.2), or with PPC_750 (machine.vh,
 * grepped by the Makefile) a 750 G3 (version 8, revision 2.2) */
#ifdef PPC_750
#define PVR_CPU 0x00080202u
#else
#define PVR_CPU 0x00090202u
#endif
/* PPC_750's THRM1/THRM2 bits (750 UM 2.1.2.x): TIN, TIV, V */
#define THRM_TIN (1u << 31)
#define THRM_TIV (1u << 30)
#define THRM_V   (1u << 0)

/* --system platform: the minimal board (SOMERSET_PLAN.md).  RAM from PA 0;
 * a 16550 UART (byte registers, no shift); a sim-control register whose
 * write ends the run with the written value as the exit code; and an
 * interrupt timer: a word written N > 0 raises the external interrupt line
 * after N instructions (ooo_core: N cycles), 0 drops it (the acknowledge). */
#define UART_PA   0xf0000000u
#define SIMCTL_PA 0xf0001000u
#define IRQTMR_PA 0xf0001004u

class uart16550_t;
class mac_board_t;

class state_t {
public:
  uint32_t pc = 0;
  uint32_t r[N_ARCH_REGS] = {0};
  uint64_t f[32] = {0};       /* FPRs, IEEE double bit patterns */
  uint32_t fpscr = 0;

  /* lwarx/stwcx. reservation */
  bool resv_valid = false;
  uint32_t resv_addr = 0;
  /* the checker: the RTL's stwcx. lost it after translating (top.cc resv_lost) */
  bool resv_lost_late = false;

  bool brk = false;           /* halted (exit syscall or error mode) */
  bool error_mode = false;
  int exit_code = 0;
  uint64_t icnt = 0;

  /* --user: emulate the Linux ppc32 syscall ABI (sc: number in r0, args in
   * r3-r8, result in r3, CR0.SO set on error) so the same static ELF runs
   * under qemu-ppc for comparison */
  bool user_emu = false;
  /* --user: the program break (brk) and the anonymous mmap2 bump pointer */
  uint32_t brk_base = 0;
  uint32_t brk_cur = 0;
  uint32_t mmap_cur = 0x60000000;
  /* --user: the host fd behind the guest's fd 1 (top.cc --guest-stdout keeps
   * the program's output apart from the testbench's) */
  int guest_stdout = 1;
  /* --user: the guest's argv after argv[0] (the binary's name) */
  std::vector<std::string> args;
  /* --user: the guest byte ranges (address, length) the last syscall wrote.
   * The RTL testbench, whose ISS runs each syscall once, copies them into the
   * RTL's memory */
  std::vector<std::pair<uint32_t, uint32_t>> sc_wr;

  /* --system: the OEA (supervisor state, exceptions, translation, the
   * platform's devices).  Off, every exception halts in error mode and the
   * supervisor instructions are unimplemented, as the RTL without an OEA */
  bool oea = false;
  uint32_t msr = 0;
  uint32_t srr0 = 0, srr1 = 0;
  uint32_t sprg[4] = {0};
  uint32_t dar = 0, dsisr = 0;
  uint32_t sdr1 = 0;
  uint32_t sr[16] = {0};
  uint32_t ibat[4][2] = {{0}};   /* [n][0] = upper, [n][1] = lower */
  uint32_t dbat[4][2] = {{0}};
  uint32_t hid0 = 0, hid1 = 0, pir = 0, ear = 0, iabr = 0, dabr = 0;
#ifdef PPC_750
  uint32_t l2cr = 0, ictc = 0, thrm[3] = {0, 0, 0};
#endif
  /* timebase and decrementer: one tick per instruction (and exception);
   * none with tb_ext, the Kansas SoC checker's: the RTL clocks them from its
   * cycle counter (machine.vh TB_CYCLES), and top.cc takes their values and
   * the decrementer interrupt from it */
  uint64_t tb = 0;
  uint32_t dec = 0;
  bool tb_ext = false;
  int32_t tb_read_rd = -1;   /* tb_ext: the GPR the last TB/DEC read wrote */
  bool dec_pending = false;
  uart16550_t *uart = nullptr;
  /* --mac: the Power Macintosh board (mac_board.hh) owns everything outside RAM */
  mac_board_t *mac = nullptr;
  /* the Mac SoC checker (top.cc KANSAS_SOC): the Mac's map without its board --
   * RAM below ram_top, the ROM from 0xff000000 (four copies of 0xffc00000);
   * everything else is a device: loads replay the RTL's (io_ld_hook), stores
   * are dropped (the RTL's board performs them) */
  uint32_t ram_top = 0;
  /* the CPU's external interrupt pin: --mac, Grand Central's; -s, the
   * minimal board's interrupt timer (IRQTMR_PA), which raises it at
   * icnt == irq_deadline */
  bool ext_int = false;
  uint64_t irq_deadline = ~0ull;
  /* --watchpa: report each store that writes this physical word */
  uint32_t watch_pa = ~0u;
  /* --watchva: report each load and store that touches this logical word */
  uint32_t watch_va = ~0u;
  /* --watchpc: before each of these PCs executes, report r1, r2, LR and the word at 20(r1) */
  std::vector<uint32_t> watch_pcs;
  /* the last execPPC took a synchronous exception (not an interrupt) */
  bool sync_exc = false;
  /* the RTL checker (top.cc): the devices are the RTL's.  A device load
   * returns the value the RTL's load read (io_ld_hook); a device store is
   * dropped, but for the sim-control exit */
  uint64_t (*io_ld_hook)(uint32_t pa, uint32_t size) = nullptr;
  /* set while ld_mem does a page-crossing access byte by byte, for the bytes
   * after the first: the hook's continuation of one RTL access, not a new one */
  bool io_ld_cont = false;
  /* the Kansas checker running the minimal board (kansas_core --sys): its
   * sim-control store above ram_top still ends the run (io_st) */
  bool sys_ctl = false;
  /* the RTL checker (top.cc) decides when an interrupt is taken (irq_ext):
   * only on a call with take_irq set to its vector (0x500, 0x900) */
  bool irq_ext = false;
  uint32_t take_irq = 0;
  /* exceptions taken, by vector offset >> 8 (0x100-0x1f00) */
  uint64_t exc_count[32] = {0};

  sparse_mem &mem;
  state_t(sparse_mem &m) : mem(m) {}
  ~state_t();

  uint32_t &gpr(uint32_t n) {
    return r[AR_GPR0 + n];
  }
  uint32_t gpr(uint32_t n) const {
    return r[AR_GPR0 + n];
  }
  /* the architected 32-bit CR, assembled from / scattered to the fields */
  uint32_t get_cr() const {
    uint32_t v = 0;
    for(uint32_t f = 0; f < 8; f++) {
      v |= (r[AR_CR0 + f] & 0xf) << (28 - 4 * f);
    }
    return v;
  }
  void set_cr(uint32_t v, uint32_t field_mask = 0xff) {
    for(uint32_t f = 0; f < 8; f++) {
      if(field_mask & (0x80 >> f)) {
	r[AR_CR0 + f] = (v >> (28 - 4 * f)) & 0xf;
      }
    }
  }
  /* the architected XER, CA merged in */
  uint32_t get_xer() const {
    return r[AR_XER] | (r[AR_CA] ? XER_CA : 0);
  }
  void set_xer(uint32_t v) {
    r[AR_XER] = v & (XER_SO | XER_OV | XER_BC_MASK);
    r[AR_CA] = (v & XER_CA) ? 1 : 0;
  }
  uint32_t &lr() {
    return r[AR_LR];
  }
  uint32_t &ctr() {
    return r[AR_CTR];
  }
  uint32_t &xer() {
    return r[AR_XER];
  }
};

std::ostream &operator<<(std::ostream &out, const state_t &s);

void initState(state_t *s);
void execPPC(state_t *s);
bool irq_next(const state_t *s);
/* the instruction at s->pc (translated when MSR[IR]); 0 when its fetch faults */
bool fetch_insn_word(state_t *s, uint32_t &inst);
void debug_va(state_t *s, uint32_t va);
void debug_pa(state_t *s, uint32_t pa);
uint32_t get_insn_word(state_t *s);
/* the gdb stub's memory access: false = faults or is a device */
bool dbg_rd8(state_t *s, uint32_t va, uint8_t &v);
bool dbg_wr8(state_t *s, uint32_t va, uint8_t v);
/* --user: one Linux ppc32 syscall (sc at s->pc; the caller advances pc) */
void emu_syscall(state_t *s);
/* --user: may syscall num write guest memory (emu_syscall's sc_wr), or end
 * the program?  The RTL testbench flushes the caches at the halt only then */
bool syscall_writes_memory(uint32_t num);

#endif
