#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <iostream>
#include <string>
#include <vector>
#include <cerrno>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>

#include "interpret.hh"
#include "disassemble.hh"
#include "helper.hh"
#include "globals.hh"

/* somerset PowerPC user-level ISS (see interpret.hh).  Instruction fields use
 * the PowerPC books' big-endian bit numbering only in comments; the code
 * shifts from the LSB end. */

state_t::~state_t() {}

void initState(state_t *s) {
  s->pc = 0;
  for(uint32_t i = 0; i < N_ARCH_REGS; i++) {
    s->r[i] = 0;
  }
  for(uint32_t i = 0; i < 32; i++) {
    s->f[i] = 0;
  }
  s->fpscr = 0;
  s->resv_valid = false;
  s->brk = false;
  s->error_mode = false;
  s->icnt = 0;
}

std::ostream &operator<<(std::ostream &out, const state_t &s) {
  out << std::hex;
  out << "pc " << s.pc << "\n";
  for(uint32_t i = 0; i < 32; i++) {
    out << "r" << std::dec << i << std::hex << " " << s.gpr(i) << ((i % 4 == 3) ? "\n" : "  ");
  }
  out << "cr " << s.get_cr() << "  lr " << s.r[AR_LR] << "  ctr " << s.r[AR_CTR]
      << "  xer " << s.get_xer() << "\n";
  out << std::dec;
  return out;
}

/* memory: sparse_mem holds the big-endian image */
static inline uint8_t be(uint8_t x) {
  return x;
}
static inline uint16_t be(uint16_t x) {
  return __builtin_bswap16(x);
}
static inline uint32_t be(uint32_t x) {
  return __builtin_bswap32(x);
}
static inline uint64_t be(uint64_t x) {
  return __builtin_bswap64(x);
}
template <typename T>
static T ld_mem(state_t *s, uint32_t ea) {
  return be(s->mem.get<T>(ea));
}
template <typename T>
static void st_mem(state_t *s, uint32_t ea, T v) {
  s->mem.set<T>(ea, be(v));
}

static inline uint32_t sext16(uint32_t x) {
  return static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(x)));
}
static inline uint32_t sext8(uint32_t x) {
  return static_cast<uint32_t>(static_cast<int32_t>(static_cast<int8_t>(x)));
}

/* MASK(mb, me) of rlwinm & co: bits mb..me in IBM numbering, wrapping when mb > me */
static inline uint32_t rot_mask(uint32_t mb, uint32_t me) {
  const uint32_t a = 0xffffffffu >> mb;
  const uint32_t b = 0xffffffffu << (31 - me);
  return (mb <= me) ? (a & b) : (a | b);
}
static inline uint32_t rotl32(uint32_t x, uint32_t n) {
  n &= 31;
  return (n == 0) ? x : ((x << n) | (x >> (32 - n)));
}

/* CR field f (field 0 = the architected CR's bits 31:28) */
static inline void set_crf(state_t *s, uint32_t f, uint32_t v4) {
  s->r[AR_CR0 + f] = v4 & 0xf;
}
static inline uint32_t get_crf(state_t *s, uint32_t f) {
  return s->r[AR_CR0 + f] & 0xf;
}
/* CR bit b in IBM numbering (0 = CR0[LT]): field b/4, bit 3 - b%4 of it */
static inline uint32_t get_crb(state_t *s, uint32_t b) {
  return (get_crf(s, b >> 2) >> (3 - (b & 3))) & 1;
}
static inline void set_crb(state_t *s, uint32_t b, uint32_t v) {
  const uint32_t m = 1u << (3 - (b & 3));
  const uint32_t old = get_crf(s, b >> 2);
  set_crf(s, b >> 2, v ? (old | m) : (old & ~m));
}
/* the CR field a signed compare against 0 makes, plus XER.SO (record forms) */
static inline uint32_t cmp_bits(state_t *s, int32_t a, int32_t b) {
  const uint32_t so = (s->xer() & XER_SO) ? 1 : 0;
  return ((a < b) ? 8 : (a > b) ? 4 : 2) | so;
}
static inline uint32_t cmpl_bits(state_t *s, uint32_t a, uint32_t b) {
  const uint32_t so = (s->xer() & XER_SO) ? 1 : 0;
  return ((a < b) ? 8 : (a > b) ? 4 : 2) | so;
}
static inline void record(state_t *s, uint32_t v) {
  set_crf(s, 0, cmp_bits(s, static_cast<int32_t>(v), 0));
}
static inline void set_ca(state_t *s, bool ca) {
  s->r[AR_CA] = ca ? 1 : 0;
}
static inline uint32_t get_ca(state_t *s) {
  return s->r[AR_CA] & 1;
}
/* OE=1 forms: OV = this result's overflow, SO |= OV */
static inline void set_ov(state_t *s, bool ov) {
  if(ov) {
    s->xer() |= (XER_OV | XER_SO);
  }
  else {
    s->xer() &= ~XER_OV;
  }
}

/* a + b + cin: the sum, with CA and signed overflow */
static inline uint32_t add3(uint32_t a, uint32_t b, uint32_t cin, bool *ca, bool *ov) {
  const uint64_t w = static_cast<uint64_t>(a) + b + cin;
  const uint32_t r = static_cast<uint32_t>(w);
  *ca = (w >> 32) != 0;
  *ov = ((~(a ^ b) & (a ^ r)) >> 31) != 0;
  return r;
}

static void halt_error(state_t *s, const char *why, uint32_t insn) {
  std::cerr << "ISS: " << why << " at pc " << std::hex << s->pc << ": insn " << insn
	    << " " << getAsmString(insn, s->pc) << std::dec << "\n";
  s->brk = true;
  s->error_mode = true;
}

/* --user: a guest NUL-terminated string */
static std::string guest_str(state_t *s, uint32_t a) {
  std::string r;
  for(char c = static_cast<char>(s->mem.get<uint8_t>(a)); c != 0; c = static_cast<char>(s->mem.get<uint8_t>(++a))) {
    r.push_back(c);
  }
  return r;
}

/* --user: host struct statx -> the guest's (big-endian, same layout) */
static void put_statx(state_t *s, uint32_t a, const struct statx &x) {
  for(uint32_t i = 0; i < 256; i++) {
    s->mem.set<uint8_t>(a + i, 0);
  }
  st_mem<uint32_t>(s, a + 0, x.stx_mask);
  st_mem<uint32_t>(s, a + 4, x.stx_blksize);
  st_mem<uint64_t>(s, a + 8, x.stx_attributes);
  st_mem<uint32_t>(s, a + 16, x.stx_nlink);
  st_mem<uint32_t>(s, a + 20, x.stx_uid);
  st_mem<uint32_t>(s, a + 24, x.stx_gid);
  st_mem<uint16_t>(s, a + 28, x.stx_mode);
  st_mem<uint64_t>(s, a + 32, x.stx_ino);
  st_mem<uint64_t>(s, a + 40, x.stx_size);
  st_mem<uint64_t>(s, a + 48, x.stx_blocks);
  st_mem<uint64_t>(s, a + 56, x.stx_attributes_mask);
  const struct statx_timestamp *ts[4] = {&x.stx_atime, &x.stx_btime, &x.stx_ctime, &x.stx_mtime};
  for(uint32_t i = 0; i < 4; i++) {
    st_mem<uint64_t>(s, a + 64 + 16 * i, static_cast<uint64_t>(ts[i]->tv_sec));
    st_mem<uint32_t>(s, a + 72 + 16 * i, ts[i]->tv_nsec);
  }
  st_mem<uint32_t>(s, a + 128, x.stx_rdev_major);
  st_mem<uint32_t>(s, a + 132, x.stx_rdev_minor);
  st_mem<uint32_t>(s, a + 136, x.stx_dev_major);
  st_mem<uint32_t>(s, a + 140, x.stx_dev_minor);
}

/* --user: the ppc32 open flags the host spells differently (O_DIRECTORY,
 * O_NOFOLLOW, O_LARGEFILE, O_DIRECT); the low ones and O_CLOEXEC agree */
static int host_open_flags(uint32_t f) {
  int h = static_cast<int>(f & (03 | 0100 | 0200 | 0400 | 01000 | 02000 | 04000 | 010000 | 02000000));
  if(f & 040000) {
    h |= O_DIRECTORY;
  }
  if(f & 0100000) {
    h |= O_NOFOLLOW;
  }
  return h;
}

/* --user: Linux ppc32 syscall emulation, enough for static glibc and gfortran
 * programs (CFP95).  Number in r0, args in r3-r8, result in r3; an error
 * returns the positive errno with CR0.SO set.  File descriptors are the
 * host's (0-2 shared).  A 64-bit argument takes an aligned register pair. */
bool syscall_writes_memory(uint32_t num) {
  switch(num)
    {
    case 1:     /* exit, exit_group: the final memory compare */
    case 234:
    case 3:     /* read */
    case 140:   /* _llseek */
    case 383:   /* statx */
    case 45:    /* brk */
    case 192:   /* mmap2 */
    case 173:   /* rt_sigaction */
    case 190:   /* ugetrlimit */
    case 359:   /* getrandom */
      return true;
    default:
      return false;
    }
}

void emu_syscall(state_t *s) {
  s->sc_wr.clear();
  const uint32_t num = s->gpr(0);
  const uint32_t a0 = s->gpr(3), a1 = s->gpr(4), a2 = s->gpr(5), a3 = s->gpr(6);
  const uint32_t a4 = s->gpr(7);
  int64_t r = 0;   /* host-style: negative = -errno */
  auto host = [](int64_t v) {
    return (v < 0) ? -static_cast<int64_t>(errno) : v;
  };
  switch(num)
    {
    case 1:     /* exit */
    case 234:   /* exit_group */
      s->exit_code = static_cast<int32_t>(a0);
      s->brk = true;
      return;
    case 3: {   /* read */
      std::vector<uint8_t> b(a2);
      r = host(read(static_cast<int>(a0), b.data(), a2));
      for(int64_t i = 0; i < r; i++) {
	s->mem.set<uint8_t>(a1 + i, b[i]);
      }
      if(r > 0) {
	s->sc_wr.emplace_back(a1, static_cast<uint32_t>(r));
      }
      break;
    }
    case 4: {   /* write */
      std::vector<uint8_t> b(a2);
      for(uint32_t i = 0; i < a2; i++) {
	b[i] = s->mem.get<uint8_t>(a1 + i);
      }
      if(a0 == 1) {
	fflush(stdout);
      }
      r = host(write((a0 == 1) ? s->guest_stdout : static_cast<int>(a0), b.data(), a2));
      break;
    }
    case 6:     /* close */
      r = (a0 <= 2) ? 0 : host(close(static_cast<int>(a0)));
      break;
    case 286:   /* openat */
      r = host(openat(static_cast<int32_t>(a0) == -100 ? AT_FDCWD : static_cast<int>(a0),
		      guest_str(s, a1).c_str(), host_open_flags(a2), a3));
      break;
    case 140: { /* _llseek(fd, hi, lo, *result, whence) */
      const off_t off = static_cast<off_t>((static_cast<uint64_t>(a1) << 32) | a2);
      r = host(lseek(static_cast<int>(a0), off, static_cast<int>(a4)));
      if(r >= 0) {
	st_mem<uint64_t>(s, a3, static_cast<uint64_t>(r));
	s->sc_wr.emplace_back(a3, 8);
	r = 0;
      }
      break;
    }
    case 194:   /* ftruncate64(fd, pad, hi, lo) */
      r = host(ftruncate(static_cast<int>(a0), static_cast<off_t>((static_cast<uint64_t>(a2) << 32) | a3)));
      break;
    case 383: { /* statx(dirfd, path, flags, mask, *buf) */
      struct statx x;
      r = host(statx(static_cast<int32_t>(a0) == -100 ? AT_FDCWD : (a0 == 1) ? s->guest_stdout : static_cast<int>(a0),
		     guest_str(s, a1).c_str(), static_cast<int>(a2), a3, &x));
      if(r == 0) {
	put_statx(s, a4, x);
	s->sc_wr.emplace_back(a4, 256);
      }
      break;
    }
    case 54:    /* ioctl: no terminals here */
      r = -ENOTTY;
      break;
    case 296:   /* readlinkat (/proc/self/exe for gfortran's backtrace) */
      r = -ENOENT;
      break;
    case 45:    /* brk: grow or shrink, never below the image */
      if(a0 >= s->brk_base) {
	for(uint32_t p = s->brk_cur; p < a0; p++) {
	  s->mem.set<uint8_t>(p, 0);
	}
	if(a0 > s->brk_cur) {
	  s->sc_wr.emplace_back(s->brk_cur, a0 - s->brk_cur);
	}
	s->brk_cur = a0;
      }
      r = s->brk_cur;
      break;
    case 192: { /* mmap2: anonymous only, a bump allocator */
      if(static_cast<int32_t>(a4) != -1) {
	r = -ENODEV;
	break;
      }
      const uint32_t len = (a1 + 4095) & ~4095u;
      const uint32_t at = (a3 & 0x10) ? a0 : s->mmap_cur;   /* MAP_FIXED */
      for(uint32_t i = 0; i < len; i++) {
	s->mem.set<uint8_t>(at + i, 0);
      }
      s->sc_wr.emplace_back(at, len);
      if(not (a3 & 0x10)) {
	s->mmap_cur += len;
      }
      r = at;
      break;
    }
    case 91:    /* munmap */
    case 125:   /* mprotect */
    case 300:   /* set_robust_list */
      r = 0;
      break;
    case 232:   /* set_tid_address */
      r = 1000;
      break;
    case 173:   /* rt_sigaction: no handlers; the old action reads as default */
      if(a2 != 0) {
	for(uint32_t i = 0; i < 20; i++) {
	  s->mem.set<uint8_t>(a2 + i, 0);
	}
	s->sc_wr.emplace_back(a2, 20);
      }
      r = 0;
      break;
    case 174:   /* rt_sigprocmask */
      r = 0;
      break;
    case 190:   /* ugetrlimit: unlimited, an 8MB stack */
      st_mem<uint32_t>(s, a1, (a0 == 3) ? (8u << 20) : ~0u);
      st_mem<uint32_t>(s, a1 + 4, ~0u);
      s->sc_wr.emplace_back(a1, 8);
      r = 0;
      break;
    case 359:   /* getrandom: deterministic bytes */
      for(uint32_t i = 0; i < a1; i++) {
	s->mem.set<uint8_t>(a0 + i, static_cast<uint8_t>(0xa5 ^ (i * 13)));
      }
      s->sc_wr.emplace_back(a0, a1);
      r = a1;
      break;
    default:
      fprintf(stderr, "ISS: unimplemented syscall %u at pc 0x%x\n", num, s->pc);
      r = -ENOSYS;
      break;
    }
  const bool err = (r < 0) and (r > -4096);
  s->gpr(3) = err ? static_cast<uint32_t>(-r) : static_cast<uint32_t>(r);
  /* CR0.SO is the error flag; the kernel leaves the rest of CR0 alone */
  set_crf(s, 0, err ? (get_crf(s, 0) | 1) : (get_crf(s, 0) & ~1u));
}

/* tw/twi: does TO trap a vs b? */
static bool trap_cond(uint32_t to, uint32_t a, uint32_t b) {
  const int32_t sa = static_cast<int32_t>(a), sb = static_cast<int32_t>(b);
  return ((to & 0x10) and sa < sb) or ((to & 0x08) and sa > sb) or ((to & 0x04) and a == b) or
    ((to & 0x02) and a < b) or ((to & 0x01) and a > b);
}

/* bc/bclr/bcctr: the BO test (decrements CTR when BO[2] is clear) */
static bool branch_taken(state_t *s, uint32_t bo, uint32_t bi) {
  bool ctr_ok = true;
  if(not (bo & 0x04)) {
    s->ctr() = s->ctr() - 1;
    ctr_ok = ((s->ctr() != 0) != ((bo & 0x02) != 0));
  }
  const bool cond_ok = (bo & 0x10) or (get_crb(s, bi) == ((bo >> 3) & 1));
  return ctr_ok and cond_ok;
}

/* opcode 31 */
static bool exec_x31(state_t *s, uint32_t insn, uint32_t *npc) {
  const uint32_t rd = (insn >> 21) & 31, ra = (insn >> 16) & 31, rb = (insn >> 11) & 31;
  const bool rc = (insn & 1) != 0;
  const bool oe = ((insn >> 10) & 1) != 0;
  const uint32_t xo = (insn >> 1) & 0x3ff;
  const uint32_t a0 = (ra == 0) ? 0 : s->gpr(ra);   /* (rA|0) */
  const uint32_t va = s->gpr(ra), vb = s->gpr(rb), vs = s->gpr(rd);
  (void)npc;

  /* XO-form arithmetic: 9-bit XO, OE in bit 21 (IBM) */
  switch(xo & 0x1ff)
    {
    case 266: case 10: case 138: case 234: case 202:
    case 40: case 8: case 136: case 232: case 200: case 104: {
      uint32_t x = 0, y = 0, cin = 0;
      bool carry = false;   /* writes CA */
      switch(xo & 0x1ff)
	{
	case 266: x = va; y = vb; cin = 0; break;                          /* add */
	case 10:  x = va; y = vb; cin = 0; carry = true; break;            /* addc */
	case 138: x = va; y = vb; cin = get_ca(s); carry = true; break;    /* adde */
	case 234: x = va; y = 0xffffffffu; cin = get_ca(s); carry = true; break;  /* addme */
	case 202: x = va; y = 0; cin = get_ca(s); carry = true; break;     /* addze */
	case 40:  x = ~va; y = vb; cin = 1; break;                         /* subf */
	case 8:   x = ~va; y = vb; cin = 1; carry = true; break;           /* subfc */
	case 136: x = ~va; y = vb; cin = get_ca(s); carry = true; break;   /* subfe */
	case 232: x = ~va; y = 0xffffffffu; cin = get_ca(s); carry = true; break; /* subfme */
	case 200: x = ~va; y = 0; cin = get_ca(s); carry = true; break;    /* subfze */
	case 104: x = ~va; y = 0; cin = 1; break;                          /* neg */
	default: break;
	}
      bool ca = false, ov = false;
      const uint32_t res = add3(x, y, cin, &ca, &ov);
      if(carry) {
	set_ca(s, ca);
      }
      if(oe) {
	set_ov(s, ov);
      }
      s->gpr(rd) = res;
      if(rc) {
	record(s, res);
      }
      return true;
    }
    case 235: {   /* mullw */
      const int64_t p = static_cast<int64_t>(static_cast<int32_t>(va)) * static_cast<int32_t>(vb);
      const uint32_t res = static_cast<uint32_t>(p);
      if(oe) {
	set_ov(s, p != static_cast<int64_t>(static_cast<int32_t>(res)));
      }
      s->gpr(rd) = res;
      if(rc) {
	record(s, res);
      }
      return true;
    }
    case 75: {    /* mulhw (no OE form) */
      const int64_t p = static_cast<int64_t>(static_cast<int32_t>(va)) * static_cast<int32_t>(vb);
      const uint32_t res = static_cast<uint32_t>(static_cast<uint64_t>(p) >> 32);
      s->gpr(rd) = res;
      if(rc) {
	record(s, res);
      }
      return true;
    }
    case 11: {    /* mulhwu */
      const uint64_t p = static_cast<uint64_t>(va) * vb;
      const uint32_t res = static_cast<uint32_t>(p >> 32);
      s->gpr(rd) = res;
      if(rc) {
	record(s, res);
      }
      return true;
    }
    case 491: {   /* divw: the undefined cases (x/0, INT_MIN/-1) give 0 here -- TBD: match the RTL */
      const bool undef = (vb == 0) or (va == 0x80000000u and vb == 0xffffffffu);
      const uint32_t res = undef ? 0 :
	static_cast<uint32_t>(static_cast<int32_t>(va) / static_cast<int32_t>(vb));
      if(oe) {
	set_ov(s, undef);
      }
      s->gpr(rd) = res;
      if(rc) {
	record(s, res);
      }
      return true;
    }
    case 459: {   /* divwu */
      const bool undef = (vb == 0);
      const uint32_t res = undef ? 0 : (va / vb);
      if(oe) {
	set_ov(s, undef);
      }
      s->gpr(rd) = res;
      if(rc) {
	record(s, res);
      }
      return true;
    }
    default:
      break;
    }

  uint32_t res = 0;
  switch(xo)
    {
      /* compares */
    case 0:     /* cmp */
      set_crf(s, rd >> 2, cmp_bits(s, static_cast<int32_t>(va), static_cast<int32_t>(vb)));
      return true;
    case 32:    /* cmpl */
      set_crf(s, rd >> 2, cmpl_bits(s, va, vb));
      return true;
    case 4:     /* tw */
      if(trap_cond(rd, va, vb)) {
	halt_error(s, "trap (tw)", insn);
      }
      return true;

      /* logical: rS is the rd field, the result goes to rA */
    case 28:  res = vs & vb; goto logical;           /* and */
    case 60:  res = vs & ~vb; goto logical;          /* andc */
    case 124: res = ~(vs | vb); goto logical;        /* nor */
    case 284: res = ~(vs ^ vb); goto logical;        /* eqv */
    case 316: res = vs ^ vb; goto logical;           /* xor */
    case 412: res = vs | ~vb; goto logical;          /* orc */
    case 444: res = vs | vb; goto logical;           /* or */
    case 476: res = ~(vs & vb); goto logical;        /* nand */
    case 26:  res = (vs == 0) ? 32 : __builtin_clz(vs); goto logical;   /* cntlzw */
    case 922: res = sext16(vs); goto logical;        /* extsh */
    case 954: res = sext8(vs); goto logical;         /* extsb */
    case 24: {  /* slw */
      const uint32_t n = vb & 0x3f;
      res = (n >= 32) ? 0 : (vs << n);
      goto logical;
    }
    case 536: { /* srw */
      const uint32_t n = vb & 0x3f;
      res = (n >= 32) ? 0 : (vs >> n);
      goto logical;
    }
    case 792: { /* sraw */
      const uint32_t n = vb & 0x3f;
      const int32_t sv = static_cast<int32_t>(vs);
      if(n >= 32) {
	res = (sv < 0) ? 0xffffffffu : 0;
	set_ca(s, sv < 0);
      }
      else {
	res = static_cast<uint32_t>(sv >> n);
	set_ca(s, (sv < 0) and n != 0 and (vs & ((1u << n) - 1)) != 0);
      }
      goto logical;
    }
    case 824: { /* srawi */
      const uint32_t n = rb;
      const int32_t sv = static_cast<int32_t>(vs);
      res = static_cast<uint32_t>(sv >> n);
      set_ca(s, (sv < 0) and n != 0 and (vs & ((1u << n) - 1)) != 0);
      goto logical;
    }

      /* special registers */
    case 19:    /* mfcr */
      s->gpr(rd) = s->get_cr();
      return true;
    case 144:   /* mtcrf */
      s->set_cr(vs, (insn >> 12) & 0xff);
      return true;
    case 512: { /* mcrxr */
      set_crf(s, rd >> 2, s->get_xer() >> 28);
      s->set_xer(s->get_xer() & 0x0fffffffu);
      return true;
    }
    case 339:   /* mfspr */
    case 467: { /* mtspr */
      const uint32_t spr = ra | (rb << 5);
      if(spr != 1 and spr != 8 and spr != 9) {
	halt_error(s, "unimplemented spr", insn);
	return true;
      }
      if(xo == 339) {
	s->gpr(rd) = (spr == 1) ? s->get_xer() : (spr == 8) ? s->lr() : s->ctr();
      }
      else if(spr == 1) {
	s->set_xer(vs);
      }
      else if(spr == 8) {
	s->lr() = vs;
      }
      else {
	s->ctr() = vs;
      }
      return true;
    }

      /* loads and stores, X-form */
    case 23:  s->gpr(rd) = ld_mem<uint32_t>(s, a0 + vb); return true;          /* lwzx */
    case 87:  s->gpr(rd) = ld_mem<uint8_t>(s, a0 + vb); return true;           /* lbzx */
    case 279: s->gpr(rd) = ld_mem<uint16_t>(s, a0 + vb); return true;          /* lhzx */
    case 343: s->gpr(rd) = sext16(ld_mem<uint16_t>(s, a0 + vb)); return true;  /* lhax */
    case 534: s->gpr(rd) = __builtin_bswap32(ld_mem<uint32_t>(s, a0 + vb)); return true;  /* lwbrx */
    case 790: s->gpr(rd) = __builtin_bswap16(ld_mem<uint16_t>(s, a0 + vb)); return true;  /* lhbrx */
    case 151: st_mem<uint32_t>(s, a0 + vb, vs); return true;                   /* stwx */
    case 215: st_mem<uint8_t>(s, a0 + vb, static_cast<uint8_t>(vs)); return true;    /* stbx */
    case 407: st_mem<uint16_t>(s, a0 + vb, static_cast<uint16_t>(vs)); return true;  /* sthx */
    case 662: st_mem<uint32_t>(s, a0 + vb, __builtin_bswap32(vs)); return true;      /* stwbrx */
    case 918: st_mem<uint16_t>(s, a0 + vb, __builtin_bswap16(static_cast<uint16_t>(vs))); return true; /* sthbrx */
    case 55: case 119: case 311: case 375:
    case 183: case 247: case 439: {   /* lwzux lbzux lhzux lhaux stwux stbux sthux */
      const bool is_ld = (xo == 55 or xo == 119 or xo == 311 or xo == 375);
      if(ra == 0 or (is_ld and ra == rd)) {
	halt_error(s, "invalid update form", insn);
	return true;
      }
      const uint32_t ea = va + vb;
      switch(xo)
	{
	case 55:  s->gpr(rd) = ld_mem<uint32_t>(s, ea); break;
	case 119: s->gpr(rd) = ld_mem<uint8_t>(s, ea); break;
	case 311: s->gpr(rd) = ld_mem<uint16_t>(s, ea); break;
	case 375: s->gpr(rd) = sext16(ld_mem<uint16_t>(s, ea)); break;
	case 183: st_mem<uint32_t>(s, ea, vs); break;
	case 247: st_mem<uint8_t>(s, ea, static_cast<uint8_t>(vs)); break;
	case 439: st_mem<uint16_t>(s, ea, static_cast<uint16_t>(vs)); break;
	default: break;
	}
      s->gpr(ra) = ea;
      return true;
    }
    case 20: {  /* lwarx */
      const uint32_t ea = a0 + vb;
      s->gpr(rd) = ld_mem<uint32_t>(s, ea);
      s->resv_valid = true;
      s->resv_addr = ea;
      return true;
    }
    case 150: { /* stwcx. */
      const uint32_t ea = a0 + vb;
      /* the reservation's address is not compared (the architecture leaves a
       * mismatch undefined): as the RTL (core.sv r_resv), not qemu */
      const bool ok = s->resv_valid;
      if(ok) {
	st_mem<uint32_t>(s, ea, vs);
      }
      s->resv_valid = false;
      set_crf(s, 0, (ok ? 2 : 0) | ((s->xer() & XER_SO) ? 1 : 0));
      return true;
    }
    case 533: case 597: {   /* lswx lswi */
      uint32_t ea = (xo == 597) ? a0 : (a0 + vb);
      uint32_t n = (xo == 597) ? ((rb == 0) ? 32 : rb) : (s->xer() & XER_BC_MASK);
      uint32_t r = rd;
      uint32_t word = 0, k = 0;
      while(n != 0) {
	word |= static_cast<uint32_t>(ld_mem<uint8_t>(s, ea)) << (24 - 8 * k);
	ea++;
	n--;
	k++;
	if(k == 4 or n == 0) {
	  s->gpr(r) = word;
	  r = (r + 1) & 31;
	  word = 0;
	  k = 0;
	}
      }
      return true;
    }
    case 661: case 725: {   /* stswx stswi */
      uint32_t ea = (xo == 725) ? a0 : (a0 + vb);
      uint32_t n = (xo == 725) ? ((rb == 0) ? 32 : rb) : (s->xer() & XER_BC_MASK);
      uint32_t r = rd, k = 0;
      while(n != 0) {
	st_mem<uint8_t>(s, ea, static_cast<uint8_t>(s->gpr(r) >> (24 - 8 * k)));
	ea++;
	n--;
	k++;
	if(k == 4) {
	  r = (r + 1) & 31;
	  k = 0;
	}
      }
      return true;
    }

      /* FP loads/stores, X-form (no FP arithmetic yet) */
    case 535: case 567: case 599: case 631:
    case 663: case 695: case 727: case 759: case 983: {
      const bool upd = (xo == 567 or xo == 631 or xo == 695 or xo == 759);
      if(upd and ra == 0) {
	halt_error(s, "invalid update form", insn);
	return true;
      }
      const uint32_t ea = (upd ? va : a0) + vb;
      switch(xo)
	{
	case 535: case 567: {   /* lfsx lfsux */
	  const uint32_t w = ld_mem<uint32_t>(s, ea);
	  float fv;
	  memcpy(&fv, &w, 4);
	  const double dv = fv;
	  memcpy(&s->f[rd], &dv, 8);
	  break;
	}
	case 599: case 631:     /* lfdx lfdux */
	  s->f[rd] = ld_mem<uint64_t>(s, ea);
	  break;
	case 663: case 695: {   /* stfsx stfsux */
	  double dv;
	  memcpy(&dv, &s->f[rd], 8);
	  const float fv = static_cast<float>(dv);
	  uint32_t w;
	  memcpy(&w, &fv, 4);
	  st_mem<uint32_t>(s, ea, w);
	  break;
	}
	case 727: case 759:     /* stfdx stfdux */
	  st_mem<uint64_t>(s, ea, s->f[rd]);
	  break;
	case 983:               /* stfiwx */
	  st_mem<uint32_t>(s, ea, static_cast<uint32_t>(s->f[rd]));
	  break;
	default:
	  break;
	}
      if(upd) {
	s->gpr(ra) = ea;
      }
      return true;
    }

      /* cache and ordering ops: no caches in the ISS */
    case 54: case 86: case 246: case 278: case 470: case 982:   /* dcbst dcbf dcbtst dcbt dcbi icbi */
    case 598: case 854:                                         /* sync eieio */
      return true;
    case 1014: {   /* dcbz */
      const uint32_t ea = (a0 + vb) & ~(DCBZ_BLOCK - 1u);
      for(uint32_t i = 0; i < DCBZ_BLOCK; i += 4) {
	st_mem<uint32_t>(s, ea + i, 0);
      }
      return true;
    }
    default:
      return false;
    }

logical:
  s->gpr(ra) = res;
  if(rc) {
    record(s, res);
  }
  return true;
}

/* opcode 19: CR logical and branch-to-register */
static bool exec_x19(state_t *s, uint32_t insn, uint32_t *npc) {
  const uint32_t bt = (insn >> 21) & 31, ba = (insn >> 16) & 31, bb = (insn >> 11) & 31;
  const uint32_t xo = (insn >> 1) & 0x3ff;
  const bool lk = (insn & 1) != 0;
  const uint32_t a = get_crb(s, ba), b = get_crb(s, bb);
  switch(xo)
    {
    case 0:     /* mcrf */
      set_crf(s, bt >> 2, get_crf(s, ba >> 2));
      return true;
    case 16: {  /* bclr */
      const uint32_t target = s->lr() & ~3u;
      if(branch_taken(s, bt, ba)) {
	*npc = target;
      }
      if(lk) {
	s->lr() = s->pc + 4;
      }
      return true;
    }
    case 528: { /* bcctr */
      if(not (bt & 0x04)) {
	halt_error(s, "bcctr with BO[2] clear", insn);
	return true;
      }
      const uint32_t target = s->ctr() & ~3u;
      if(branch_taken(s, bt, ba)) {
	*npc = target;
      }
      if(lk) {
	s->lr() = s->pc + 4;
      }
      return true;
    }
    case 257: set_crb(s, bt, a & b); return true;          /* crand */
    case 129: set_crb(s, bt, a & ~b & 1); return true;     /* crandc */
    case 289: set_crb(s, bt, ~(a ^ b) & 1); return true;   /* creqv */
    case 225: set_crb(s, bt, ~(a & b) & 1); return true;   /* crnand */
    case 33:  set_crb(s, bt, ~(a | b) & 1); return true;   /* crnor */
    case 449: set_crb(s, bt, a | b); return true;          /* cror */
    case 417: set_crb(s, bt, (a | ~b) & 1); return true;   /* crorc */
    case 193: set_crb(s, bt, a ^ b); return true;          /* crxor */
    case 150:   /* isync */
      return true;
    default:
      return false;
    }
}

void execPPC(state_t *s) {
  const uint32_t insn = ld_mem<uint32_t>(s, s->pc);
  uint32_t npc = s->pc + 4;
  const uint32_t opcd = insn >> 26;
  const uint32_t rd = (insn >> 21) & 31, ra = (insn >> 16) & 31;
  const uint32_t uimm = insn & 0xffff, simm = sext16(insn);
  const uint32_t a0 = (ra == 0) ? 0 : s->gpr(ra);   /* (rA|0) */
  const uint32_t va = s->gpr(ra), vs = s->gpr(rd);
  bool ok = true;

  if(globals::trace_retirement) {
    std::cout << std::hex << s->pc << " " << insn << " " << getAsmString(insn, s->pc) << std::dec << "\n";
  }

  switch(opcd)
    {
    case 3:     /* twi */
      if(trap_cond(rd, va, simm)) {
	halt_error(s, "trap (twi)", insn);
      }
      break;
    case 7: {   /* mulli */
      const int64_t p = static_cast<int64_t>(static_cast<int32_t>(va)) * static_cast<int32_t>(simm);
      s->gpr(rd) = static_cast<uint32_t>(p);
      break;
    }
    case 8: {   /* subfic */
      bool ca, ov;
      s->gpr(rd) = add3(~va, simm, 1, &ca, &ov);
      set_ca(s, ca);
      break;
    }
    case 10:    /* cmpli */
      set_crf(s, rd >> 2, cmpl_bits(s, va, uimm));
      break;
    case 11:    /* cmpi */
      set_crf(s, rd >> 2, cmp_bits(s, static_cast<int32_t>(va), static_cast<int32_t>(simm)));
      break;
    case 12:    /* addic */
    case 13: {  /* addic. */
      bool ca, ov;
      const uint32_t res = add3(va, simm, 0, &ca, &ov);
      s->gpr(rd) = res;
      set_ca(s, ca);
      if(opcd == 13) {
	record(s, res);
      }
      break;
    }
    case 14:    /* addi */
      s->gpr(rd) = a0 + simm;
      break;
    case 15:    /* addis */
      s->gpr(rd) = a0 + (uimm << 16);
      break;
    case 16: {  /* bc */
      const uint32_t bd = static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(insn & 0xfffc)));
      const uint32_t target = ((insn & 2) ? 0 : s->pc) + bd;
      if(branch_taken(s, rd, ra)) {
	npc = target;
      }
      if(insn & 1) {
	s->lr() = s->pc + 4;
      }
      break;
    }
    case 17:    /* sc */
      if(s->user_emu) {
	emu_syscall(s);
      }
      else {
	halt_error(s, "sc", insn);
      }
      break;
    case 18: {  /* b */
      uint32_t li = insn & 0x03fffffcu;
      if(li & 0x02000000u) {
	li |= 0xfc000000u;
      }
      npc = ((insn & 2) ? 0 : s->pc) + li;
      if(insn & 1) {
	s->lr() = s->pc + 4;
      }
      break;
    }
    case 19:
      ok = exec_x19(s, insn, &npc);
      break;
    case 20: {  /* rlwimi */
      const uint32_t sh = (insn >> 11) & 31, mb = (insn >> 6) & 31, me = (insn >> 1) & 31;
      const uint32_t m = rot_mask(mb, me);
      const uint32_t res = (rotl32(vs, sh) & m) | (va & ~m);
      s->gpr(ra) = res;
      if(insn & 1) {
	record(s, res);
      }
      break;
    }
    case 21:    /* rlwinm */
    case 23: {  /* rlwnm */
      const uint32_t sh = (opcd == 21) ? ((insn >> 11) & 31) : (s->gpr((insn >> 11) & 31) & 31);
      const uint32_t mb = (insn >> 6) & 31, me = (insn >> 1) & 31;
      const uint32_t res = rotl32(vs, sh) & rot_mask(mb, me);
      s->gpr(ra) = res;
      if(insn & 1) {
	record(s, res);
      }
      break;
    }
    case 24: s->gpr(ra) = vs | uimm; break;                 /* ori */
    case 25: s->gpr(ra) = vs | (uimm << 16); break;         /* oris */
    case 26: s->gpr(ra) = vs ^ uimm; break;                 /* xori */
    case 27: s->gpr(ra) = vs ^ (uimm << 16); break;         /* xoris */
    case 28: s->gpr(ra) = vs & uimm; record(s, s->gpr(ra)); break;           /* andi. */
    case 29: s->gpr(ra) = vs & (uimm << 16); record(s, s->gpr(ra)); break;   /* andis. */
    case 31:
      ok = exec_x31(s, insn, &npc);
      break;

      /* D-form loads and stores */
    case 32: s->gpr(rd) = ld_mem<uint32_t>(s, a0 + simm); break;           /* lwz */
    case 34: s->gpr(rd) = ld_mem<uint8_t>(s, a0 + simm); break;            /* lbz */
    case 40: s->gpr(rd) = ld_mem<uint16_t>(s, a0 + simm); break;           /* lhz */
    case 42: s->gpr(rd) = sext16(ld_mem<uint16_t>(s, a0 + simm)); break;   /* lha */
    case 36: st_mem<uint32_t>(s, a0 + simm, vs); break;                    /* stw */
    case 38: st_mem<uint8_t>(s, a0 + simm, static_cast<uint8_t>(vs)); break;     /* stb */
    case 44: st_mem<uint16_t>(s, a0 + simm, static_cast<uint16_t>(vs)); break;   /* sth */
    case 33: case 35: case 41: case 43:          /* lwzu lbzu lhzu lhau */
    case 37: case 39: case 45: {                 /* stwu stbu sthu */
      const bool is_ld = (opcd == 33 or opcd == 35 or opcd == 41 or opcd == 43);
      if(ra == 0 or (is_ld and ra == rd)) {
	halt_error(s, "invalid update form", insn);
	break;
      }
      const uint32_t ea = va + simm;
      switch(opcd)
	{
	case 33: s->gpr(rd) = ld_mem<uint32_t>(s, ea); break;
	case 35: s->gpr(rd) = ld_mem<uint8_t>(s, ea); break;
	case 41: s->gpr(rd) = ld_mem<uint16_t>(s, ea); break;
	case 43: s->gpr(rd) = sext16(ld_mem<uint16_t>(s, ea)); break;
	case 37: st_mem<uint32_t>(s, ea, vs); break;
	case 39: st_mem<uint8_t>(s, ea, static_cast<uint8_t>(vs)); break;
	case 45: st_mem<uint16_t>(s, ea, static_cast<uint16_t>(vs)); break;
	default: break;
	}
      s->gpr(ra) = ea;
      break;
    }
    case 46: {  /* lmw: rA in the range rD..r31 is an invalid form, rA = 0 included */
      if(ra >= rd) {
	halt_error(s, "invalid lmw (rA in range)", insn);
	break;
      }
      uint32_t ea = a0 + simm;
      for(uint32_t r = rd; r < 32; r++, ea += 4) {
	s->gpr(r) = ld_mem<uint32_t>(s, ea);
      }
      break;
    }
    case 47: {  /* stmw */
      uint32_t ea = a0 + simm;
      for(uint32_t r = rd; r < 32; r++, ea += 4) {
	st_mem<uint32_t>(s, ea, s->gpr(r));
      }
      break;
    }

      /* FP loads/stores, D-form */
    case 48: case 49: case 50: case 51:
    case 52: case 53: case 54: case 55: {
      const bool upd = (opcd & 1) != 0;
      if(upd and ra == 0) {
	halt_error(s, "invalid update form", insn);
	break;
      }
      const uint32_t ea = (upd ? va : a0) + simm;
      switch(opcd & ~1u)
	{
	case 48: {   /* lfs */
	  const uint32_t w = ld_mem<uint32_t>(s, ea);
	  float fv;
	  memcpy(&fv, &w, 4);
	  const double dv = fv;
	  memcpy(&s->f[rd], &dv, 8);
	  break;
	}
	case 50:     /* lfd */
	  s->f[rd] = ld_mem<uint64_t>(s, ea);
	  break;
	case 52: {   /* stfs */
	  double dv;
	  memcpy(&dv, &s->f[rd], 8);
	  const float fv = static_cast<float>(dv);
	  uint32_t w;
	  memcpy(&w, &fv, 4);
	  st_mem<uint32_t>(s, ea, w);
	  break;
	}
	case 54:     /* stfd */
	  st_mem<uint64_t>(s, ea, s->f[rd]);
	  break;
	default:
	  break;
	}
      if(upd) {
	s->gpr(ra) = ea;
      }
      break;
    }
    default:
      ok = false;
      break;
    }

  if(not ok) {
    halt_error(s, "unimplemented instruction", insn);
  }
  if(s->error_mode) {
    return;   /* the pc stays on the offending instruction */
  }
  s->pc = npc;
  s->icnt++;
}
