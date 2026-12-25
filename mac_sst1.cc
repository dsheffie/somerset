#include "mac_sst1.hh"

#include <cstdio>
#include <vector>

extern "C" {
#include "sst1ref/sst1ref.h"
}

/* registers (word offsets) and PCI configuration registers */
static const uint32_t REG_STATUS = 0x000 >> 2;
static const uint32_t REG_TRIANGLE_CMD = 0x080 >> 2;
static const uint32_t REG_FBZ_COLOR_PATH = 0x104 >> 2;
static const uint32_t REG_COLOR1 = 0x148 >> 2;
static const uint32_t REG_VRETRACE = 0x204 >> 2;
static const uint32_t REG_VIDEO_DIMENSIONS = 0x20c >> 2;
static const uint32_t REG_FBI_INIT2 = 0x218 >> 2;
static const uint32_t REG_DAC_DATA = 0x22c >> 2;
static const uint32_t REG_TREX_INIT1 = 0x320 >> 2;
static const uint32_t CFG_INIT_ENABLE = 0x40;
static const uint32_t CFG_STATUS = 0x4c;

/* 640x480 at 60 Hz: 525 lines, the last 45 of them blank */
/* the texture board's strapping, as the driver senses it: TREX revision 1, one
 * TREX, clock code 2 */
static const uint32_t TREX_CONFIG = 0x11;

static const uint64_t FRAME_NS = 16666667;
static const uint32_t FRAME_LINES = 525, VISIBLE_LINES = 480;

mac_sst1_t::mac_sst1_t(mac_board_t *b, const std::string &dump_dir) : b(b), dump_dir(dump_dir) {
  card = sst1_create();
  /* the clock settings Glide knows this DAC by (sst1InitDacDetectICS) */
  pll[0x1] = 0x55;
  pll[0x7] = 0x71;
  pll[0xb] = 0x79;
  pci.vendor = 0x121a;
  pci.device = 1;
  pci.class_rev = 0x04000002;   /* multimedia video, revision 2 */
  pci.command_cfg = 2;          /* memory access enable is all there is */
  pci.irq_pin = 1;
  pci.bars_cfg[0] = 0xff000000u;
  pci.on_bar = [this](int n) {
    fprintf(stderr, "SST1: BAR %d = %08x\n", n, pci.bars[n]);
  };
  pci.dev_cfg_read = [this](uint32_t reg) {
    return (reg == CFG_INIT_ENABLE) ? init_enable : (reg == CFG_STATUS) ? rd32(REG_STATUS) : 0u;
  };
  pci.dev_cfg_write = [this](uint32_t reg, uint32_t v) {
    if(reg == CFG_INIT_ENABLE) {
      init_enable = v;
    }
    sst1_cfg_write(card, reg, v, 4);
  };
}

mac_sst1_t::~mac_sst1_t() {
  sst1_destroy(card);
}

/* the monitor's beam, from the guest's time: drivers wait for the retrace to
 * start and to end, and the model has none */
uint32_t mac_sst1_t::scan_line() const {
  return static_cast<uint32_t>((b->now() % FRAME_NS) * FRAME_LINES / FRAME_NS);
}

uint32_t mac_sst1_t::rd32(uint32_t word) {
  if(word < (0x400000u >> 2)) {
    const uint32_t r = word & 0xffu;
    if(r == REG_STATUS) {
      const uint32_t st = sst1_read(card, word);
      return (scan_line() >= VISIBLE_LINES) ? (st & ~(1u << 6)) : st;
    }
    if(r == REG_VRETRACE) {
      return scan_line();
    }
    /* initEnable bit 2: the DAC's read data in place of fbiInit2 */
    if(r == REG_FBI_INIT2 and (init_enable & 4u)) {
      return dac_rd;
    }
  }
  return sst1_read(card, word);
}

/* dacData: bits 7:0 data, 10:8 the DAC's register, 11 read.  Only the clock
 * registers matter to a driver: 4 and 7 set the index for writes and reads, 5
 * is the data, low byte first */
void mac_sst1_t::dac_access(uint32_t v) {
  const uint32_t reg = (v >> 8) & 7u;
  const bool rd = (v >> 11) & 1u;
  if(reg == 5) {
    uint16_t &p = pll[pll_idx];
    const uint32_t sh = pll_hi ? 8 : 0;
    if(rd) {
      dac_rd = static_cast<uint8_t>(p >> sh);
    }
    else {
      p = static_cast<uint16_t>((p & ~(0xffu << sh)) | ((v & 0xffu) << sh));
    }
    if(pll_hi) {
      pll_idx = (pll_idx + 1) & 0xfu;
    }
    pll_hi = not pll_hi;
  }
  else if(rd) {
    dac_rd = 0;
  }
  else if(reg == 4 or reg == 7) {
    pll_idx = v & 0xfu;
    pll_hi = false;
  }
}

/* trexInit1 bit 18: the TREX sends its configuration in place of a texel, and
 * the driver draws a triangle to read it (sst1init's getTmuConfigData).
 * sst1ref has no such mode; the same triangle in a constant colour is it */
void mac_sst1_t::sense_triangle(uint32_t word, uint32_t v) {
  const uint32_t path = sst1_read(card, REG_FBZ_COLOR_PATH);
  const uint32_t c1 = sst1_read(card, REG_COLOR1);
  sst1_write(card, REG_FBZ_COLOR_PATH, 2, ~0u);   /* color1, passed through */
  sst1_write(card, REG_COLOR1, TREX_CONFIG, ~0u);
  sst1_write(card, word, v, ~0u);
  sst1_write(card, REG_FBZ_COLOR_PATH, path, ~0u);
  sst1_write(card, REG_COLOR1, c1, ~0u);
}

void mac_sst1_t::wr32(uint32_t word, uint32_t v, uint32_t mask) {
  if(word < (0x400000u >> 2)) {
    const uint32_t r = word & 0xffu, chip = (word >> 8) & 0xfu;
    if(r == REG_DAC_DATA) {
      dac_access(v);
    }
    else if(r == REG_TREX_INIT1 and (chip == 0 or (chip & 2u))) {
      trex_sense = (v >> 18) & 1u;
    }
    else if(r == REG_TRIANGLE_CMD and trex_sense) {
      sense_triangle(word, v);
      return;
    }
  }
  const uint32_t front = sst1_front(card);
  sst1_write(card, word, v, mask);
  if(sst1_front(card) != front) {
    if(not dump_dir.empty()) {
      dump_frame();
    }
    n_frame++;
  }
}

/* PCI is little-endian and Bandit keeps byte addresses: the byte the CPU puts
 * at address a travels in lane a & 3, bits 8 * (a & 3) and up of the word */
uint64_t mac_sst1_t::ld(uint32_t off, uint32_t size) {
  uint64_t v = 0;
  uint32_t w = 0;
  for(uint32_t i = 0; i < size; i++) {
    const uint32_t a = off + i;
    if(i == 0 or (a & 3u) == 0) {
      w = rd32(a >> 2);
    }
    v = (v << 8) | ((w >> (8 * (a & 3u))) & 0xffu);
  }
  return v;
}

void mac_sst1_t::st(uint32_t off, uint32_t size, uint64_t v) {
  uint32_t w = 0, mask = 0;
  for(uint32_t i = 0; i < size; i++) {
    const uint32_t a = off + i, sh = 8 * (a & 3u);
    w |= static_cast<uint32_t>((v >> (8 * (size - 1 - i))) & 0xffu) << sh;
    mask |= 0xffu << sh;
    if(i == size - 1 or (a & 3u) == 3u) {
      wr32(a >> 2, w, mask);
      w = mask = 0;
    }
  }
}

void mac_sst1_t::dump_frame() {
  /* videoDimensions: width - 1, height; 640x480 until the driver sets it */
  const uint32_t dim = sst1_read(card, REG_VIDEO_DIMENSIONS);
  const uint32_t width = dim ? (dim & 0x3ffu) + 1 : 640;
  const uint32_t height = dim ? (dim >> 16) & 0x3ffu : 480;
  char name[32];
  snprintf(name, sizeof(name), "/sst1_%04u.ppm", n_frame);
  FILE *fp = fopen((dump_dir + name).c_str(), "wb");
  if(fp == nullptr) {
    return;
  }
  fprintf(fp, "P6\n%u %u\n255\n", width, height);
  std::vector<uint8_t> line(3 * width);
  for(uint32_t y = 0; y < height; y++) {
    for(uint32_t x = 0; x < width; x++) {
      const uint32_t p = sst1_pixel(card, sst1_front(card), x, y);
      const uint32_t r = p >> 11, g = (p >> 5) & 0x3fu, bl = p & 0x1fu;
      line[3 * x] = static_cast<uint8_t>((r << 3) | (r >> 2));
      line[3 * x + 1] = static_cast<uint8_t>((g << 2) | (g >> 4));
      line[3 * x + 2] = static_cast<uint8_t>((bl << 3) | (bl >> 2));
    }
    fwrite(line.data(), 1, line.size(), fp);
  }
  fclose(fp);
}
