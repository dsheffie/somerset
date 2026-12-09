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

/* somerset: 32-bit PowerPC (604-level UISA) golden ISS.  User level only for
 * now: no MSR/SPR supervisor state, no MMU (EA = PA), no interrupts -- an
 * illegal instruction, trap or unimplemented op halts in error mode.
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

class state_t {
public:
  uint32_t pc = 0;
  uint32_t r[N_ARCH_REGS] = {0};
  uint64_t f[32] = {0};       /* FPRs, IEEE double bit patterns */
  uint32_t fpscr = 0;

  /* lwarx/stwcx. reservation */
  bool resv_valid = false;
  uint32_t resv_addr = 0;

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
/* --user: one Linux ppc32 syscall (sc at s->pc; the caller advances pc) */
void emu_syscall(state_t *s);
/* --user: may syscall num write guest memory (emu_syscall's sc_wr), or end
 * the program?  The RTL testbench flushes the caches at the halt only then */
bool syscall_writes_memory(uint32_t num);

#endif
