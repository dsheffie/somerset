#ifndef __FP_ISS_HH__
#define __FP_ISS_HH__

#include <cstdint>

/* FPSCR bits, IBM numbering (bit 0 = MSB) */
#define FPSCR_BIT(n)   (1u << (31 - (n)))
#define FPSCR_FX       FPSCR_BIT(0)
#define FPSCR_FEX      FPSCR_BIT(1)
#define FPSCR_VX       FPSCR_BIT(2)
#define FPSCR_OX       FPSCR_BIT(3)
#define FPSCR_UX       FPSCR_BIT(4)
#define FPSCR_ZX       FPSCR_BIT(5)
#define FPSCR_XX       FPSCR_BIT(6)
#define FPSCR_VXSNAN   FPSCR_BIT(7)
#define FPSCR_VXISI    FPSCR_BIT(8)
#define FPSCR_VXIDI    FPSCR_BIT(9)
#define FPSCR_VXZDZ    FPSCR_BIT(10)
#define FPSCR_VXIMZ    FPSCR_BIT(11)
#define FPSCR_VXVC     FPSCR_BIT(12)
#define FPSCR_FR       FPSCR_BIT(13)
#define FPSCR_FI       FPSCR_BIT(14)
#define FPSCR_FPRF     (0x1fu << 12)   /* bits 15..19: C, then FPCC */
#define FPSCR_FPCC     (0xfu << 12)    /* bits 16..19: FL FG FE FU */
#define FPSCR_RSVD     FPSCR_BIT(20)   /* reserved: reads 0 */
#define FPSCR_VXSOFT   FPSCR_BIT(21)
#define FPSCR_VXSQRT   FPSCR_BIT(22)
#define FPSCR_VXCVI    FPSCR_BIT(23)
#define FPSCR_VE       FPSCR_BIT(24)
#define FPSCR_OE       FPSCR_BIT(25)
#define FPSCR_UE       FPSCR_BIT(26)
#define FPSCR_ZE       FPSCR_BIT(27)
#define FPSCR_XE       FPSCR_BIT(28)
#define FPSCR_NI       FPSCR_BIT(29)
#define FPSCR_RN       3u
/* every invalid-operation cause (VX is their OR) */
#define FPSCR_VX_ALL   (FPSCR_VXSNAN | FPSCR_VXISI | FPSCR_VXIDI | FPSCR_VXZDZ | FPSCR_VXIMZ | \
			FPSCR_VXVC | FPSCR_VXSOFT | FPSCR_VXSQRT | FPSCR_VXCVI)
/* the sticky exception bits: setting one from 0 sets FX */
#define FPSCR_EXC_ALL  (FPSCR_OX | FPSCR_UX | FPSCR_ZX | FPSCR_XX | FPSCR_VX_ALL)

/* the high word of an FPR that mffs / fctiw(z) write (architecturally undefined;
 * the 750's value) */
#define FPR_UNDEF_HI   0xfff8000000000000ull

enum class fp_op_t { add, sub, mul, div, sqrt, madd, msub, nmadd, nmsub, frsp, fres, frsqrte };

struct fp_out_t {
  uint64_t v;        /* the new frD (when write) */
  uint32_t fpscr;    /* the whole new FPSCR */
  bool write;        /* false: an enabled invalid / zero-divide leaves frD alone */
  bool unimpl;       /* OE/UE enabled and hit: scaled results are not modeled */
};

/* frA op frB, frA * frC [+-] frB, or op(frB): PowerPC's NaN rules, FPSCR flags,
 * FPRF; single rounds once to single (and the result is held as a double) */
fp_out_t fp_arith(fp_op_t op, bool single, uint64_t a, uint64_t b, uint64_t c, uint32_t fpscr);
/* fctiw (rz = false) / fctiwz */
fp_out_t fp_fctiw(uint64_t b, bool rz, uint32_t fpscr);
/* fcmpu / fcmpo: updates FPCC (and exception bits) in *fpscr, returns the CR field */
uint32_t fp_fcmp(uint64_t a, uint64_t b, bool ordered, uint32_t *fpscr);
/* VX and FEX recomputed from the other bits */
uint32_t fpscr_summary(uint32_t f);
/* lfs / stfs: exact bit moves (an SNaN stays signalling; stfs truncates) */
uint64_t fp_single_to_double(uint32_t w);
uint32_t fp_double_to_single(uint64_t d);

#endif
