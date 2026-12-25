/* mac_control.cc: Control, the 8600's built-in video (DingusPPC's
 * ControlVideo, AppleRamdac as RaDACal, AthensClocks' dot clock, DisplayID's
 * Apple sense lines), for ppc_iss --mac.  Nothing is drawn: what is modeled is
 * what the guest can read back and the VBL interrupt's timing. */
#include <cstdio>
#include <cstring>
#include <vector>
#include "mac_board.hh"

static const uint32_t VRAM_BE_APERTURE = 0x800000u;
static const uint32_t VRAM_SIZE = 4u << 20;   /* both banks */
static const uint32_t VRAM_WIDE_MODE = 1u << 6;
static const uint32_t SCAN_CONTROL = 1u << 0;
static const uint32_t RESET_TIMING = 1u << 3;
static const uint32_t DISABLE_TIMING = 1u << 10;
static const uint8_t VBL_IRQ_CLR = 1u << 3;
static const uint8_t VBL_IRQ_EN = 1u << 2;
static const uint8_t VBL_IRQ_STAT = 1u << 2;
static const uint32_t CONTROL_IRQ = 1u << 0x1a;

enum {
  CUR_LINE = 0x00, VFPEQ = 0x01, VFP = 0x02, VAL = 0x03, VBP = 0x04, VBPEQ = 0x05,
  VSYNC = 0x06, VHLINE = 0x07, PIPE_DELAY = 0x08, HPIX = 0x09, HFP = 0x0a, HAL = 0x0b,
  HBWAY = 0x0c, HSP = 0x0d, HEQ = 0x0e, HLFLN = 0x0f, HSERR = 0x10, CNTTST = 0x11,
  SWATCH_CTRL = 0x12, GBASE = 0x13, ROW_WORDS = 0x14, MON_SENSE = 0x15,
  MISC_ENABLES = 0x16, GSC_DIVIDE = 0x17, REFRESH_COUNT = 0x18, INT_ENABLE = 0x19,
  INT_STATUS = 0x1a
};

/* the monitor: HiRes12-14in (AppleVision1710's alias) */
static const uint8_t STD_SENSE = 6;
static const uint8_t EXT_SENSE = 0x2b;

static uint8_t read_monitor_sense(uint8_t levels, uint8_t dirs) {
  switch((dirs << 3) | levels)
    {
    case 0x23: return (EXT_SENSE & 0x30) >> 4;
    case 0x15: return ((EXT_SENSE & 0x08) >> 1) | ((EXT_SENSE & 0x04) >> 2);
    case 0x0e: return (EXT_SENSE & 0x03) << 1;
    default: return STD_SENSE;
    }
}

static uint32_t rd_be(const uint8_t *p, uint32_t size) {
  uint32_t v = 0;
  for(uint32_t i = 0; i < size; i++) {
    v = (v << 8) | p[i];
  }
  return v;
}

static void wr_be(uint8_t *p, uint32_t v, uint32_t size) {
  for(uint32_t i = 0; i < size; i++) {
    p[i] = static_cast<uint8_t>(v >> (8 * (size - 1 - i)));
  }
}

static uint32_t bswap_n(uint32_t v, uint32_t size) {
  return (size == 4) ? __builtin_bswap32(v) : (size == 2) ? __builtin_bswap16(static_cast<uint16_t>(v)) : v;
}

void mac_board_t::ctl_bar(int n) {
  uint32_t *ap = (n == 0) ? &ctl_io_base : (n == 1) ? &ctl_regs_base : (n == 2) ? &ctl_vram_base : nullptr;
  if(ap == nullptr) {
    return;
  }
  const uint32_t nv = control_dev.bars[n] & ((n == 0) ? ~3u : ~15u);
  if(*ap != nv) {
    *ap = nv;
    fprintf(stderr, "MAC: Control aperture[%d] at %08x\n", n, nv);
  }
}

/* ---- VRAM: big-endian aperture at +8MB (repeats every 16MB), little-endian
 * below it (bytes reversed within each pixel) ---- */
uint32_t mac_board_t::soc_vram_base() const {
  return ctl_vram_base;
}

bool mac_board_t::soc_vram_wide() const {
  return (ctl_enables & VRAM_WIDE_MODE) != 0;
}

uint32_t mac_board_t::ctl_vram_ld(uint32_t off, uint32_t size) {
  if(off & VRAM_BE_APERTURE) {
    if(ctl_enables & VRAM_WIDE_MODE) {
      return rd_be(&ctl_vram[off & 0x3fffffu], size);
    }
    /* both banks: 0, 1 mirror the standard bank, 3 is the optional one (sic,
     * DingusPPC's "& 0x1FFFFF + 0x200000" is "& 0x3fffff") */
    return rd_be(&ctl_vram[off & (((off >> 21) & 3) == 3 ? 0x3fffffu : 0x1fffffu)], size);
  }
  uint32_t v;
  switch(dac_pix_width())
    {
    case 8:
      return ctl_vram_ld(off | VRAM_BE_APERTURE, size);
    case 16:
      if(off & (size - 1)) {
	break;
      }
      v = ctl_vram_ld((off ^ (size == 1 ? 1 : 0)) | VRAM_BE_APERTURE, size);
      if(size == 2) {
	return __builtin_bswap16(static_cast<uint16_t>(v));
      }
      if(size == 4) {
	return (static_cast<uint32_t>(__builtin_bswap16(static_cast<uint16_t>(v >> 16))) << 16) |
	  __builtin_bswap16(static_cast<uint16_t>(v));
      }
      return v;
    case 32:
      if(off & (size - 1)) {
	break;
      }
      v = ctl_vram_ld((off ^ (4 - size)) | VRAM_BE_APERTURE, size);
      return bswap_n(v, size);
    default:
      return 0;
    }
  const uint32_t half = size >> 1;
  return (ctl_vram_ld(off, half) << (half * 8)) | ctl_vram_ld(off + half, half);
}

void mac_board_t::ctl_vram_st(uint32_t off, uint32_t size, uint32_t v) {
  if(off & VRAM_BE_APERTURE) {
    if(ctl_enables & VRAM_WIDE_MODE) {
      wr_be(&ctl_vram[off & 0x3fffffu], v, size);
      return;
    }
    switch((off >> 21) & 3)
      {
      case 0: case 1:
	wr_be(&ctl_vram[off & 0x1fffffu], v, size);
	wr_be(&ctl_vram[off & 0x3fffffu], v, size);
	return;
      case 2:
	wr_be(&ctl_vram[off & 0x1fffffu], v, size);
	return;
      default:
	wr_be(&ctl_vram[off & 0x3fffffu], v, size);
	return;
      }
  }
  switch(dac_pix_width())
    {
    case 8:
      ctl_vram_st(off | VRAM_BE_APERTURE, size, v);
      return;
    case 16:
      if(off & (size - 1)) {
	break;
      }
      off ^= (size == 1) ? 1 : 0;
      if(size == 2) {
	v = __builtin_bswap16(static_cast<uint16_t>(v));
      }
      else if(size == 4) {
	v = (static_cast<uint32_t>(__builtin_bswap16(static_cast<uint16_t>(v >> 16))) << 16) |
	  __builtin_bswap16(static_cast<uint16_t>(v));
      }
      ctl_vram_st(off | VRAM_BE_APERTURE, size, v);
      return;
    case 32:
      if(off & (size - 1)) {
	break;
      }
      off ^= 4 - size;
      ctl_vram_st(off | VRAM_BE_APERTURE, size, bswap_n(v, size));
      return;
    default:
      return;
    }
  const uint32_t half = size >> 1;
  ctl_vram_st(off, half, v >> (half * 8));
  ctl_vram_st(off + half, half, v);
}

/* ---- the registers: one every 16 bytes, little-endian ---- */
uint32_t mac_board_t::ctl_ld(uint32_t pa, uint32_t size) {
  if(ctl_vram_base and pa - ctl_vram_base < 0x4000000u) {
    return ctl_vram_ld(pa - ctl_vram_base, size);
  }
  if(not (ctl_regs_base and pa - ctl_regs_base < 0x1000u)) {
    return 0;   /* the I/O BAR */
  }
  const uint32_t off = pa - ctl_regs_base;
  const uint32_t r = off >> 4;
  uint32_t v = 0;
  if(r >= VFPEQ and r <= HSERR) {
    v = ctl_swatch[r - VFPEQ];
  }
  else {
    switch(r)
      {
      case SWATCH_CTRL: v = ctl_swatch_ctrl; break;
      case GBASE: v = ctl_fb_base; break;
      case ROW_WORDS: v = ctl_row_words; break;
      case MON_SENSE: v = (static_cast<uint32_t>(ctl_cur_mon_id) << 6) | ctl_mon_sense; break;
      case MISC_ENABLES: v = ctl_enables; break;
      case GSC_DIVIDE: v = ctl_clock_divider; break;
      case INT_STATUS: v = ctl_int_status; break;
      case INT_ENABLE: v = ctl_int_enable; break;
      default: v = 0; break;   /* CUR_LINE, CNTTST, REFRESH_COUNT, the rest */
      }
  }
  return pci_conv_rd(v, size, off & 3);
}

void mac_board_t::ctl_st(uint32_t pa, uint32_t size, uint32_t v) {
  if(ctl_vram_base and pa - ctl_vram_base < 0x4000000u) {
    ctl_vram_st(pa - ctl_vram_base, size, v);
    return;
  }
  if(not (ctl_regs_base and pa - ctl_regs_base < 0x1000u)) {
    return;
  }
  const uint32_t r = (pa - ctl_regs_base) >> 4;
  v = __builtin_bswap32(v);   /* sic, DingusPPC: whatever the size */
  if(r >= VFPEQ and r <= HSERR) {
    ctl_swatch[r - VFPEQ] = static_cast<uint16_t>(v & ((r == PIPE_DELAY) ? 0x3ffu : (r == HEQ) ? 0xffu : 0xfffu));
    if(ctl_display_enabled) {
      ctl_enable_display();
    }
    return;
  }
  switch(r)
    {
    case CNTTST:
      ctl_cnt_tst = static_cast<uint16_t>(v & 0xfffu);
      break;
    case SWATCH_CTRL:
      v &= 0x7ffu;
      if((ctl_swatch_ctrl ^ v) & DISABLE_TIMING) {
	ctl_swatch_ctrl = v;
	ctl_strobe = 0;
      }
      else if((ctl_swatch_ctrl ^ v) & RESET_TIMING) {
	ctl_swatch_ctrl = v;
	if(v & RESET_TIMING) {
	  ctl_strobe++;
	  if(ctl_strobe >= 2) {
	    if(v & DISABLE_TIMING) {
	      ctl_display_enabled = false;   /* disable_display: the CRTC only */
	    }
	    else {
	      ctl_enable_display();
	      ctl_display_enabled = true;
	    }
	  }
	}
      }
      else {
	ctl_swatch_ctrl = v;
      }
      break;
    case GBASE: {
      const uint32_t nv = v & 0x3fffe0u;
      if(nv != ctl_fb_base) {
	ctl_fb_base = nv;
	if(ctl_display_enabled) {
	  ctl_enable_display();
	}
      }
      break;
    }
    case ROW_WORDS:
      ctl_row_words = v & 0x7fe0u;
      if(ctl_display_enabled) {
	ctl_enable_display();
      }
      break;
    case MON_SENSE: {
      const uint8_t dirs = static_cast<uint8_t>(((v >> 3) & 7) ^ 7);
      const uint8_t levels = static_cast<uint8_t>(((v & 7) & dirs) | (dirs ^ 7));
      ctl_mon_sense = static_cast<uint8_t>(v & 0x3fu);
      ctl_cur_mon_id = read_monitor_sense(levels, dirs);
      break;
    }
    case MISC_ENABLES:
      ctl_enables = static_cast<uint16_t>(v & 0xfffu);
      break;
    case GSC_DIVIDE:
      ctl_clock_divider = v & 3u;
      if(ctl_display_enabled) {
	ctl_enable_display();
      }
      break;
    case REFRESH_COUNT:
      break;
    case INT_ENABLE:
      if((ctl_int_enable ^ v) & VBL_IRQ_CLR) {
	if(not (v & VBL_IRQ_CLR)) {
	  ctl_vbl(false);
	}
      }
      ctl_int_enable = static_cast<uint8_t>(v & 0x0fu);
      break;
    default:
      fprintf(stderr, "MAC: Control store of register %03x\n", (pa - ctl_regs_base) & 0xfffu);
      break;
    }
}

void mac_board_t::ctl_vbl(bool level) {
  if(level != ((ctl_int_status & VBL_IRQ_STAT) != 0)) {
    if(level) {
      ctl_int_status |= VBL_IRQ_STAT;
    }
    else {
      ctl_int_status &= ~VBL_IRQ_STAT;
    }
    if(ctl_int_enable & VBL_IRQ_EN) {
      gc_irq(CONTROL_IRQ, level);
    }
  }
}

void mac_board_t::ctl_stop_refresh() {
  if(ctl_refresh_timer.active) {
    cancel_timer(ctl_refresh_timer);
  }
  if(ctl_vbl_end_timer.active) {
    cancel_timer(ctl_vbl_end_timer);
  }
}

/* the timing from the Swatch parameters, Athens' dot clock and RaDACal's
 * divisor; with a valid mode, a VBL every frame (VideoCtrlBase's refresh task,
 * its float arithmetic kept so the period matches to the nanosecond) */
void mac_board_t::ctl_enable_display() {
  /* AthensClocks::get_dot_freq */
  const uint8_t *ar = cuda->athens_regs;
  int pix_clk = 50000000;
  if(ar[3] & 0x80) {
    pix_clk = 0;
  }
  else {
    float out_freq = 50000000.0f;
    const int d2 = ar[1];
    const int n2 = ar[2];
    const int post_div = 1 << (3 - (ar[3] & 3));
    switch((ar[3] >> 4) & 3)
      {
      case 0:
	out_freq = 31334400.0f * (static_cast<float>(n2) / static_cast<float>(d2 * post_div));
	break;
      case 2:
	out_freq = 31334400.0f / post_div;
	break;
      default:
	break;
      }
    pix_clk = static_cast<int>(out_freq + 0.5f);
  }
  const double pixel_clock = pix_clk;
  const int clk_div = dac_clock_div();
  int new_width = ctl_swatch[HFP - 1] - ctl_swatch[HAL - 1];
  int new_height = ctl_swatch[VFP - 1] - ctl_swatch[VAL - 1];
  new_width *= clk_div;
  if(ctl_enables & SCAN_CONTROL) {
    new_height >>= 1;
  }
  int hori_blank = ctl_swatch[HAL - 1] + (ctl_swatch[HSP - 1] - ctl_swatch[HFP - 1]);
  hori_blank *= clk_div;
  int vert_blank = ctl_swatch[VAL - 1] + (ctl_swatch[VSYNC - 1] - ctl_swatch[VFP - 1]);
  if(ctl_enables & SCAN_CONTROL) {
    vert_blank >>= 1;
  }
  ctl_width = new_width;
  ctl_height = new_height;
  ctl_pitch = static_cast<int>((ctl_enables & SCAN_CONTROL) ? ctl_row_words : (ctl_row_words >> 1));
  ctl_depth = dac_pix_width();
  const int hori_total = hori_blank + new_width;
  const int vert_total = vert_blank + new_height;
  ctl_stop_refresh();
  if(new_width > 0 and new_height > 0 and pixel_clock > 0) {
    float refresh_rate = static_cast<float>(pixel_clock / (hori_total * vert_total));
    if(not (ctl_enables & SCAN_CONTROL)) {
      refresh_rate *= 2;
    }
    const uint64_t refresh_interval = static_cast<uint64_t>(1.0f / refresh_rate * 1000000000 + 0.5);
    if(vert_blank == 0) {
      vert_blank = 25;
    }
    const uint64_t vbl_duration = static_cast<uint64_t>(static_cast<double>(hori_total) * vert_blank /
							pixel_clock * 1000000000 + 0.5);
    fprintf(stderr, "MAC: Control %dx%d, frame %llu ns, VBL %llu ns\n", new_width, new_height,
	    static_cast<unsigned long long>(refresh_interval), static_cast<unsigned long long>(vbl_duration));
    add_timer(ctl_refresh_timer, now() + refresh_interval, refresh_interval, [this, vbl_duration]() {
	ctl_vbl(true);
	if(ctl_vbl_end_timer.active) {
	  cancel_timer(ctl_vbl_end_timer);
	}
	/* from the time it fired, not its deadline: VideoCtrlBase's lambda names
	 * its first argument timeout_ns, but TimerManager passes time_now there */
	add_timer(ctl_vbl_end_timer, now() + vbl_duration, 0, [this]() {
	    ctl_vbl(false);
	  });
      });
  }
}

/* ---- RaDACal (IOBus 1): the address register, the CLUTs, the multipurpose
 * registers behind the address ---- */
uint16_t mac_board_t::dac_ld(uint32_t a) {
  switch(a)
    {
    case 2:
      switch(dac_addr)
	{
	case 0x20: return dac_cr;
	case 0x23: return dac_pll_cr;
	case 0x40: return 0x3c;   /* the vendor: Sierra */
	default: return 0;
	}
    case 3: {
      if(dac_comp == 0) {
	const uint32_t p = ctl_palette[dac_addr];
	dac_clut_color[0] = static_cast<uint8_t>(p >> 16);
	dac_clut_color[1] = static_cast<uint8_t>(p >> 8);
	dac_clut_color[2] = static_cast<uint8_t>(p);
      }
      const uint16_t r = dac_clut_color[dac_comp];
      if(++dac_comp >= 3) {
	dac_addr++;
	dac_comp = 0;
      }
      return r;
    }
    default:
      return 0;
    }
}

void mac_board_t::dac_st(uint32_t a, uint16_t v) {
  switch(a)
    {
    case 0:
      dac_addr = static_cast<uint8_t>(v);
      dac_comp = 0;
      break;
    case 1:
      dac_clut_color[dac_comp++] = static_cast<uint8_t>(v);
      if(dac_comp >= 3) {
	dac_cursor_clut[dac_addr & 7] = (static_cast<uint32_t>(dac_clut_color[0]) << 16) |
	  (static_cast<uint32_t>(dac_clut_color[1]) << 8) | dac_clut_color[2];
	dac_addr++;
	dac_comp = 0;
      }
      break;
    case 2:
      switch(dac_addr)
	{
	case 0x10:
	  dac_cursor_xpos = static_cast<uint16_t>((v << 8) | (dac_cursor_xpos & 0xff));
	  break;
	case 0x11:
	  dac_cursor_xpos = static_cast<uint16_t>((dac_cursor_xpos & 0xff00) | (v & 0xff));
	  break;
	case 0x20: {
	  const int old_w = dac_pix_width();
	  const int old_d = dac_clock_div();
	  dac_cr = static_cast<uint8_t>(v);
	  if((old_w != dac_pix_width() or old_d != dac_clock_div()) and ctl_display_enabled) {
	    ctl_enable_display();
	  }
	  break;
	}
	case 0x21: dac_dbl_buf_cr = static_cast<uint8_t>(v); break;
	case 0x22: dac_tst_cr = static_cast<uint8_t>(v); break;
	case 0x23: dac_pll_cr = static_cast<uint8_t>(v); break;
	case 0x24: dac_clk_m[0] = static_cast<uint8_t>(v); break;
	case 0x25: dac_clk_pn[0] = static_cast<uint8_t>(v); break;
	case 0x27: dac_clk_m[1] = static_cast<uint8_t>(v); break;
	case 0x28: dac_clk_pn[1] = static_cast<uint8_t>(v); break;
	default: break;
	}
      break;
    case 3:
      if(dac_comp == 0) {
	const uint32_t p = ctl_palette[dac_addr];
	dac_clut_color[0] = static_cast<uint8_t>(p >> 16);
	dac_clut_color[1] = static_cast<uint8_t>(p >> 8);
	dac_clut_color[2] = static_cast<uint8_t>(p);
      }
      dac_clut_color[dac_comp++] = static_cast<uint8_t>(v);
      if(dac_comp >= 3) {
	ctl_palette[dac_addr] = 0xff000000u | (static_cast<uint32_t>(dac_clut_color[0]) << 16) |
	  (static_cast<uint32_t>(dac_clut_color[1]) << 8) | dac_clut_color[2];
	dac_addr++;
	dac_comp = 0;
      }
      break;
    default:
      break;
    }
}

/* the visible frame as a binary PPM (VideoCtrlBase's convert_frame_* and
 * ControlVideo::update_fb_ptr), for looking at a headless run */
bool mac_board_t::fb_mode(int &width, int &height) const {
  width = ctl_width;
  height = ctl_height;
  return (ctl_width > 0) and (ctl_height > 0);
}

void mac_board_t::fb_row(int y, uint32_t *rgb, const uint8_t *vram, bool cursor) const {
  const uint8_t *v = vram ? vram : ctl_vram;
  uint32_t base = ctl_fb_base;
  bool has_cursor = false;
  if(ctl_swatch[HAL - 1] != ctl_swatch[PIPE_DELAY - 1] + 1 or ctl_depth == 32 or
     (ctl_depth == 16 and ctl_width == 1280)) {
    base += 16;   /* the hardware cursor's 16 bytes */
    has_cursor = true;
  }
  if(dac_dbl_buf_cr == 0) {
    base += 0x200000;   /* both banks populated */
  }
  const uint32_t row = base + static_cast<uint32_t>(y * ctl_pitch);
  for(int x = 0; x < ctl_width; x++) {
    if(ctl_depth == 8) {
      rgb[x] = ctl_palette[v[(row + x) & (VRAM_SIZE - 1)]];
    }
    else if(ctl_depth == 16) {
      const uint32_t a = (row + 2 * x) & (VRAM_SIZE - 2);
      const uint32_t c = (static_cast<uint32_t>(v[a]) << 8) | v[a + 1];
      rgb[x] = (((c << 9) & 0xf80000u) | ((c << 4) & 0x070000u)) | (((c << 6) & 0xf800u) | ((c << 1) & 0x0700u)) |
	(((c << 3) & 0xf8u) | ((c >> 2) & 0x07u));
    }
    else {
      const uint32_t a = (row + 4 * x) & (VRAM_SIZE - 4);
      rgb[x] = rd_be(&v[a], 4) & 0xffffffu;
    }
  }
  /* the hardware cursor (DingusPPC AppleRamdac::draw_hw_cursor): the 16 bytes
   * before each row are 32 pixels of 4 bits, drawn from x = the DAC's cursor
   * position, enabled by DAC control bit 1.  A pixel's bit 3 = opaque, in cursor
   * colour bits 2:0; else bit 0 = invert what is under it; else transparent */
  if(cursor and has_cursor and (dac_cr & 2)) {
    const uint32_t c = row - 16;
    for(int i = 0; i < 32; i++) {
      const int x = dac_cursor_xpos + i;
      if(x >= ctl_width) {
	break;
      }
      const uint8_t b = v[(c + i / 2) & (VRAM_SIZE - 1)];
      const uint8_t pix = (i & 1) ? (b & 15) : (b >> 4);
      if(pix & 8) {
	rgb[x] = dac_cursor_clut[pix & 7];
      }
      else if(pix & 1) {
	rgb[x] = (((rgb[x] >> 7) & 0x010101u) * 0xffu) ^ 0xffffffu;
      }
    }
  }
}

bool mac_board_t::fb_dump(const char *path) const {
  int w = 0, h = 0;
  if(not fb_mode(w, h)) {
    fprintf(stderr, "MAC: no display mode to dump\n");
    return false;
  }
  FILE *fp = fopen(path, "wb");
  if(fp == nullptr) {
    return false;
  }
  fprintf(fp, "P6\n%d %d\n255\n", w, h);
  std::vector<uint32_t> line(w);
  for(int y = 0; y < h; y++) {
    fb_row(y, line.data());
    for(int x = 0; x < w; x++) {
      const uint8_t px[3] = {static_cast<uint8_t>(line[x] >> 16), static_cast<uint8_t>(line[x] >> 8),
			     static_cast<uint8_t>(line[x])};
      fwrite(px, 3, 1, fp);
    }
  }
  fclose(fp);
  fprintf(stderr, "MAC: wrote %dx%d %d bpp frame to %s\n", w, h, ctl_depth, path);
  return true;
}

void mac_board_t::use_vram(uint8_t *p) {
  memcpy(p, ctl_vram, VRAM_SIZE);
  if(ctl_vram_owned) {
    delete[] ctl_vram;
  }
  ctl_vram = p;
  ctl_vram_owned = false;
}
