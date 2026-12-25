/* mac_board.cc: ppc_iss --mac, the Power Macintosh 8600 (mac_board.hh).
 * Each device follows what Apple's ROM expects of it; DingusPPC's model of the
 * same machine (~/code/dingusppc) is the reference the ROM's run is diffed
 * against, instruction by instruction, so where its timing is arbitrary (the
 * Cuda handshake delays, when events run) it is copied exactly. */
#include <cstdio>
#include <cstring>
#include <set>
#include <utility>
#include "mac_board.hh"
#include "dbdma_rtl.hh"
#include "gc_rtl.hh"
#include "scsi_rtl.hh"
#include "mac_scsi.hh"
#include "mac_53c94.hh"
#include "mac_swim3.hh"
#include "mac_mace.hh"
#include "mac_escc.hh"
#include "interpret.hh"

static const uint64_t NS_PER_SEC = 1000000000ull;

/* (a * b) >> 32 for a 32 x 64 bit product (DingusPPC's _u32xu64 high part) */
static inline uint64_t mul_hi32(uint32_t a, uint64_t b) {
  return static_cast<uint64_t>((static_cast<unsigned __int128>(a) * b) >> 32);
}

mac_board_t::mac_board_t(state_t *s) : s(s) {
  cuda = new mac_cuda_t(this);
  /* Bandit: device id 1, revision 3, bridge 1 */
  bandit_dev.bandit = true;
  bandit_dev.device = 1;
  bandit_dev.class_rev = 0x06000000u | 3;
  bandit_dev.cache_ln = 8;
  bandit_dev.command = 0x16;
  bandit_dev.addr_mask = 3u << 2;
  bandit_dev.mode_ctrl = (1u << 2) | 3;
  bandit_dev.rd_hold_off = 8;
  /* Grand Central: 128KB of registers at BAR 0 */
  gc_dev.device = 2;
  gc_dev.class_rev = (0xffu << 24) | 2;
  gc_dev.status = 0x0200;
  gc_dev.cache_ln = 8;
  gc_dev.bars_cfg[0] = 0xfffe0000u;
  gc_dev.on_bar = [this](int n) {
    if(n == 0 and gc_base != (gc_dev.bars[0] & ~0xfu)) {
      gc_base = gc_dev.bars[0] & ~0xfu;
      if(gc_rtl) {
	gc_rtl->set_base(gc_base);
      }
      fprintf(stderr, "MAC: Grand Central at %08x\n", gc_base);
    }
  };
  bandit.dev[11] = &bandit_dev;
  bandit.dev[16] = &gc_dev;
  /* Control: an I/O BAR (4 bytes), 4KB of registers, 64MB of VRAM */
  control_dev.device = 3;
  control_dev.bars_cfg[0] = 0xffffffffu;
  control_dev.bars_cfg[1] = 0xfffff000u;
  control_dev.bars_cfg[2] = 0xfc000000u;
  control_dev.on_bar = [this](int n) {
    ctl_bar(n);
  };
  ctl_vram = new uint8_t[4u << 20]();
  chaos.dev[11] = &control_dev;
  snd_out_dma = new mac_dbdma_t(this, 1u << 8);
  snd_out_dma->start_cb = [this]() {
    snd_out_start();
  };
  snd_out_dma->stop_cb = [this]() {
    snd_out_stop();
  };
  /* SCSI (grandcentral.cpp's order: MESH's DMA, then Curio's).  IRQs:
   * SCSI_CURIO 0x0c, SCSI_MESH 0x0d; DMA channels' 0x00 and 0x0a */
  scsi_curio_bus = new scsi_bus_t();
  scsi_mesh_bus = new scsi_bus_t();
  mesh = new mesh_t(this, scsi_mesh_bus, 1u << 0x0d);
  curio = new sc53c94_t(this, scsi_curio_bus, 1u << 0x0c);
  swim3 = new mac_swim3_t(this, 1u << 0x13);
  escc = new mac_escc_t();
  escc->tx = [this](int ch, uint8_t v) {
    if(serial_out) {
      serial_out(ch, v);
    }
  };
  /* IRQs: SCCA 0x0f, SCCB 0x10 */
  escc->irq = [this](int ch, bool level) {
    gc_irq(1u << (ch == 0 ? 0x0f : 0x10), level);
  };
  floppy_dma = new mac_dbdma_t(this, 1u << 0x01);
  mesh_dma = new mac_dbdma_t(this, 1u << 0x0a);
  mesh_dma->dev = mesh;
  curio_dma = new mac_dbdma_t(this, 1u << 0x00);
  curio_dma->dev = curio;
  curio->channel = curio_dma;
  /* grandcentral.cpp: MACE on both Ethernet channels, IRQs 0x02 and 0x03 */
  mace = new mac_mace_t();
  enet_tx_dma = new mac_dbdma_t(this, 1u << 0x02);
  enet_tx_dma->dev = mace;
  mace->tx_drq = [this]() {
    enet_tx_dma->set_stat(0x20);
  };
  enet_rx_dma = new mac_dbdma_t(this, 1u << 0x03);
  enet_rx_dma->dev = mace;
  curio->drq_cb = [this](uint8_t drq) {
    scsi_curio_bus->log_ev(now(), 'Q', drq & 1, 0);
    curio->channel->set_stat(static_cast<uint8_t>((drq & 1) << 5));
  };
  /* main.cpp: the host event poll, every 11ms from time zero */
  add_timer(event_timer, 11000000ull, 11000000ull, [this]() {
      cuda->autopoll();
    });
}

mac_board_t::~mac_board_t() {
  snd_wav_close();
  delete cuda;
  delete snd_out_dma;
  if(ctl_vram_owned) {
    delete[] ctl_vram;
  }
  delete curio_dma;
  delete curio_rtl;
  delete gc_rtl;
  delete mesh_dma;
  delete enet_tx_dma;
  delete enet_rx_dma;
  delete mace;
  delete curio;
  delete swim3;
  delete escc;
  delete floppy_dma;
  delete mesh;
  delete cdrom;
  delete hd;
  if(scsi_curio_bus->log) {
    fclose(scsi_curio_bus->log);
  }
  delete scsi_curio_bus;
  delete scsi_mesh_bus;
}

/* DingusPPC's cdr_config ScsiCurio:3: the drive is always there; path ""
 * leaves it empty */
bool mac_board_t::attach_cdrom(const std::string &path) {
  cdrom = new scsi_disk_t(this, 3, false);
  scsi_curio_bus->register_device(3, cdrom);
  return path.empty() or cdrom->insert_image(path);
}

/* DingusPPC's hdd_img: the first free ID on Curio's (external) bus, 0 */
bool mac_board_t::attach_hd(const std::string &path) {
  hd = new scsi_disk_t(this, 0, true);
  scsi_curio_bus->register_device(0, hd);
  return hd->insert_image(path);
}

uint8_t mac_board_t::dma_rd8(uint32_t a) {
  if(a >= 0xff000000u) {
    return s->mem.get<uint8_t>(0xffc00000u | (a & 0x3fffffu));
  }
  if(a < ram_size) {
    return s->mem.get<uint8_t>(a);
  }
  fprintf(stderr, "MAC: DMA read of unmapped %08x\n", a);
  return 0xff;
}

uint8_t mac_board_t::peek8(uint32_t a) {
  if(dma_mirror and a < ram_size) {
    return dma_mirror->mem.get<uint8_t>(a);
  }
  return dma_rd8(a);
}

void mac_board_t::dma_wr8(uint32_t a, uint8_t v) {
  if(((a ^ s->watch_pa) & ~3u) == 0) {
    fprintf(stderr, "WATCH dma pa %08x val %02x icnt %llu\n", a, v, static_cast<unsigned long long>(s->icnt));
  }
  if(a < ram_size) {
    if(dma_wr_hook) {
      dma_wr_hook(a, v);
    }
    else {
      s->mem.set<uint8_t>(a, v);
    }
    if(dma_mirror) {
      dma_mirror->mem.set<uint8_t>(a, v);
    }
  }
}

void mac_board_t::serial_in(int ch, uint8_t v) {
  escc->rx_push(ch, v);
}

bool mac_board_t::nvram_open(const std::string &path) {
  nvram_path = path;
  FILE *fp = fopen(path.c_str(), "rb");
  if(fp == nullptr) {
    return true;   /* a new file: written at exit */
  }
  const size_t n = fread(nvram, 1, sizeof(nvram), fp);
  fclose(fp);
  return n == sizeof(nvram);
}

void mac_board_t::nvram_save() const {
  if(nvram_path.empty()) {
    return;
  }
  FILE *fp = fopen(nvram_path.c_str(), "wb");
  if(fp == nullptr) {
    fprintf(stderr, "MAC: cannot write NVRAM %s\n", nvram_path.c_str());
    return;
  }
  fwrite(nvram, 1, sizeof(nvram), fp);
  fclose(fp);
}

void mac_board_t::power_off(bool restart) {
  fprintf(stderr, "MAC: Cuda %s: stopping\n", restart ? "restart" : "power down");
  power_request = true;
  s->brk = true;
}

bool mac_board_t::load_rom(const std::string &path) {
  FILE *fp = fopen(path.c_str(), "rb");
  if(fp == nullptr) {
    return false;
  }
  uint8_t buf[4096];
  uint32_t a = 0xffc00000u;
  size_t n;
  while((n = fread(buf, 1, sizeof(buf), fp)) > 0) {
    for(size_t i = 0; i < n; i++) {
      s->mem.set<uint8_t>(a + i, buf[i]);
    }
    a += n;
  }
  fclose(fp);
  /* the ROM checksum (the first word): Apple Network Server ROM 1.1.22 */
  if(__builtin_bswap32(s->mem.get<uint32_t>(0xffc00000u)) == 0x962f6c13u) {
    board_reg1 |= 0x0800;
    ans = true;
  }
  return a == 0u;   /* exactly 4MB: wrapped to 0 */
}

/* ---- the event scheduler (DingusPPC's TimerManager and process_events) ----
 * An access inside an instruction sees the time before it (icnt << icnt_shift ns); the
 * events run after an instruction when the count before it reaches
 * max_cycles, or when a timer was added or cancelled during it (outside a
 * timer callback), at the time after it.  A synchronous exception does not
 * count, runs no events, and zeroes max_cycles (DingusPPC longjmps out of its
 * inner loop, whose local that is). */
uint64_t mac_board_t::now() const {
  return s->icnt << icnt_shift;
}

void mac_board_t::add_timer(mac_timer_t &t, uint64_t timeout, uint64_t interval, std::function<void()> cb) {
  t.timeout = timeout;
  t.interval = interval;
  t.active = true;
  t.cb = cb;
  queue.push_back(&t);
  if(not cb_active) {
    exec_timer = true;
  }
}

void mac_board_t::cancel_timer(mac_timer_t &t) {
  for(size_t i = 0; i < queue.size(); i++) {
    if(queue[i] == &t) {
      queue.erase(queue.begin() + i);
      break;
    }
  }
  t.active = false;
  if(not cb_active) {
    exec_timer = true;
  }
}

/* the earliest; a tie goes to the lower address, as DingusPPC's comparator
 * (whose addresses are its own, so a tie may still order differently) */
mac_timer_t *mac_board_t::top() const {
  mac_timer_t *t = nullptr;
  for(mac_timer_t *q : queue) {
    if(t == nullptr or q->timeout < t->timeout or (q->timeout == t->timeout and q < t)) {
      t = q;
    }
  }
  return t;
}

uint64_t mac_board_t::process_timers() {
  const uint64_t tnow = now();
  mac_timer_t *t = top();
  while(t != nullptr and t->timeout <= tnow) {
    cancel_timer(*t);   /* cb_active is false: sets exec_timer, cleared below */
    const uint64_t due = t->timeout;
    if(t->interval) {
      uint64_t nt = t->timeout + t->interval;
      if(nt <= tnow) {
	nt += ((tnow - nt) / t->interval + 1) * t->interval;
      }
      t->timeout = nt;
      t->active = true;
      queue.push_back(t);
    }
    cb_active = true;
    cb_time = due;
    t->cb();
    cb_active = false;
    t = top();
  }
  return t ? t->timeout : 0;
}

uint64_t mac_board_t::process_events() {
  const uint64_t next = process_timers();
  exec_timer = false;
  return ((next ? next : now() + 500000ull) >> icnt_shift) + 1;
}

void mac_board_t::after_insn(bool insn, bool sync_exc) {
  if(sync_exc) {
    max_cycles = 0;
    return;
  }
  if(not insn) {
    return;
  }
  if((s->icnt - 1) >= max_cycles or exec_timer) {
    max_cycles = process_events();
  }
}

/* ---- the timebase and the decrementer: 12.5 MHz from the time ---- */
static const uint32_t TB_FREQ_GHZ = static_cast<uint32_t>((12500000ull << 32) / NS_PER_SEC);
static const uint64_t TB_PERIOD_NS = (NS_PER_SEC << 32) / 12500000ull;

uint64_t mac_board_t::tb_read() {
  return tb_wr_value + mul_hi32(TB_FREQ_GHZ, now() - tb_wr_ts);
}

void mac_board_t::tb_write(uint64_t mask, uint64_t v) {
  tb_wr_value = (tb_read() & mask) | v;
  tb_wr_ts = now();
}

uint32_t mac_board_t::dec_read() {
  dec_spr = dec_wr_value - static_cast<uint32_t>(mul_hi32(TB_FREQ_GHZ, now() - dec_wr_ts));
  return dec_spr;
}

void mac_board_t::dec_write(uint32_t v) {
  const uint32_t cur = dec_wr_value - static_cast<uint32_t>(mul_hi32(TB_FREQ_GHZ, now() - dec_wr_ts));
  update_dec(true, cur, v);
  dec_spr = v;
}

/* the decrementer exception: requested now; execPPC takes it before the next
 * instruction if MSR[EE], else when EE is set */
void mac_board_t::dec_fire() {
  s->dec_pending = true;
}

void mac_board_t::update_dec(bool stamp, uint32_t oldv, uint32_t newv) {
  if(stamp) {
    dec_wr_value = newv;
    dec_wr_ts = now();
  }
  s->dec_pending = false;
  if(dec_timer.active) {
    cancel_timer(dec_timer);
  }
  if(((oldv ^ newv) >> 31) and (newv >> 31)) {
    add_timer(dec_timer, 0, 0, [this]() {
	update_dec(false, dec_spr, dec_spr);
	dec_fire();
      });
    return;
  }
  /* a count of zero times out after one tick */
  if(newv != 0xffffffffu) {
    newv += 1;
  }
  add_oneshot(dec_timer, mul_hi32(newv, TB_PERIOD_NS), [this]() {
      /* DingusPPC reloads -1 (its "new_val >= 0" test on an unsigned) */
      update_dec(true, 0xffffffffu, 0xffffffffu);
      dec_fire();
    });
}

/* ---- Hammerhead (the TNT memory controller and ARBus arbiter) ----
 * Byte-wide registers 16 bytes apart; a wider load sees the byte in its top
 * lane.  Values as the pm8600: TNT machine ID, VCI0 (Chaos) present, no second
 * PCI bridge, burst ROM, 50 MHz bus, this CPU primary, no L2 */
static const uint32_t HH_PA = 0xf8000000u;
static const uint32_t HH_SIZE = 0x500u;

uint64_t mac_board_t::hh_ld(uint32_t off, uint32_t size) {
  uint32_t r = 0;
  if(off >= 0x1c0u and off <= 0x4f0u) {
    const uint32_t k = (off - 0x1c0u) >> 4;
    const uint16_t b = hh_bank_base[k >> 1];
    r = (k & 1) ? (b & 0xffu) : (b >> 8);
  }
  else {
    switch(off)
      {
      case 0x00: r = (3u << 4) | (1u << 3) | 1u; break;   /* CPU_ID: RISC, extended, TNT */
      case 0x20: r = ((ans ? 2u : 4u) << 5) | (1u << 4); break;   /* MOTHERBOARD_ID: VCI0 (ANS: PCI2), burst ROM */
      case 0x30: r = 3u << 5; break;                      /* CPU_SPEED: 50 MHz bus */
      case 0x90: r = hh_arb_config; break;
      case 0xb0: r = (1u << 1) << 3; break;               /* WHO_AM_I: primary CPU */
      case 0xe0: r = 0; break;                            /* L2_CACHE_CONFIG: none */
      default:
	fprintf(stderr, "MAC: Hammerhead load of unknown register %03x\n", off);
	return 0;
      }
  }
  return static_cast<uint64_t>(r) << (8 * (size - 1));
}

void mac_board_t::hh_st(uint32_t off, uint32_t size, uint64_t v) {
  const uint32_t b = static_cast<uint32_t>(v >> (8 * (size - 1))) & 0xffu;
  if(off >= 0x1c0u and off <= 0x4f0u) {
    const uint32_t k = (off - 0x1c0u) >> 4;
    uint16_t &w = hh_bank_base[k >> 1];
    w = (k & 1) ? ((w & 0xff00u) | b) : ((w & 0x00ffu) | (b << 8));
    return;
  }
  switch(off)
    {
    case 0x50: case 0x60: case 0x70: case 0x80:   /* memory, refresh, ROM timing */
      break;
    case 0x90:
      hh_arb_config = static_cast<uint8_t>(b);
      break;
    default:
      fprintf(stderr, "MAC: Hammerhead store of unknown register %03x = %02x\n", off, b);
      break;
    }
}

/* ---- PCI ---- */
uint32_t mac_pci_dev_t::cfg_read(uint32_t reg) {
  if(bandit and reg >= 64) {
    switch(reg)
      {
      case 0x48: return addr_mask;
      case 0x50: return mode_ctrl;
      case 0x58: return rd_hold_off;
      default: return 0;
      }
  }
  if(dev_cfg_read and reg >= 64) {
    return dev_cfg_read(reg);
  }
  switch(reg)
    {
    case 0x00: return (static_cast<uint32_t>(device) << 16) | vendor;
    case 0x04: return (static_cast<uint32_t>(status) << 16) | command;
    case 0x08: return class_rev;
    case 0x0c: return (static_cast<uint32_t>(lat_timer) << 8) | cache_ln;
    case 0x10: case 0x14: case 0x18: case 0x1c: case 0x20: case 0x24:
      return bars[(reg - 0x10) >> 2];
    case 0x3c: return (static_cast<uint32_t>(irq_pin) << 8) | irq_line;
    default: return 0;
    }
}

void mac_pci_dev_t::cfg_write(uint32_t reg, uint32_t v) {
  if(bandit and reg >= 64) {
    switch(reg)
      {
      case 0x48: addr_mask = v; break;
      case 0x50: mode_ctrl = v; break;
      case 0x58: rd_hold_off = v & 0x1fu; break;
      default: break;
      }
    return;
  }
  if(dev_cfg_write and reg >= 64) {
    dev_cfg_write(reg, v);
    return;
  }
  switch(reg)
    {
    case 0x04:
      status &= ~(0xf900u & (v >> 16));
      if(not bandit) {   /* Bandit's command register ignores writes */
	command = static_cast<uint16_t>(v & command_cfg);
      }
      break;
    case 0x0c:
      lat_timer = static_cast<uint8_t>(v >> 8);
      if(not bandit) {
	cache_ln = static_cast<uint8_t>(v);
      }
      break;
    case 0x10: case 0x14: case 0x18: case 0x1c: case 0x20: case 0x24: {
      const int n = (reg - 0x10) >> 2;
      const uint32_t cfg = bars_cfg[n];
      if(cfg == 0) {
	break;
      }
      /* 32 bit I/O and memory BARs only */
      if(cfg & 1u) {
	bars[n] = (v & cfg & ~3u) | (cfg & 3u);
      }
      else {
	bars[n] = (v & cfg & ~0xfu) | (cfg & 0xfu);
      }
      if(v != 0xffffffffu and on_bar) {
	on_bar(n);
      }
      break;
    }
    case 0x3c:
      irq_line = static_cast<uint8_t>(v >> 24);   /* sic, DingusPPC */
      break;
    default:
      break;
    }
}

/* the byte lanes of a config access of size at offset (DingusPPC's
 * pci_conv_rd_data / pci_conv_wr_data, little-endian registers) */
uint32_t pci_conv_rd(uint32_t v, uint32_t size, uint32_t off) {
  const uint64_t w = (static_cast<uint64_t>(v) << 32) | v;
  const uint32_t x = static_cast<uint32_t>(w >> (8 * off));
  switch(size)
    {
    case 1: return x & 0xffu;
    case 2: return __builtin_bswap16(static_cast<uint16_t>(x));
    default: return __builtin_bswap32(x);
    }
}

static uint32_t pci_conv_wr(uint32_t old, uint32_t v, uint32_t size, uint32_t off) {
  switch((size << 2) | off)
    {
    case 0x04: return (old & ~0xffu) | (v & 0xffu);
    case 0x05: return (old & ~0xff00u) | ((v & 0xffu) << 8);
    case 0x06: return (old & ~0xff0000u) | ((v & 0xffu) << 16);
    case 0x07: return (old & 0x00ffffffu) | ((v & 0xffu) << 24);
    case 0x08: return (old & ~0xffffu) | __builtin_bswap16(static_cast<uint16_t>(v));
    case 0x09: return (old & ~0xffff00u) | (static_cast<uint32_t>(__builtin_bswap16(static_cast<uint16_t>(v))) << 8);
    case 0x0a: return (old & 0x0000ffffu) | (static_cast<uint32_t>(__builtin_bswap16(static_cast<uint16_t>(v))) << 16);
    case 0x0b: return (old & 0x00ffff00u) | ((v & 0xff00u) << 16) | (v & 0xffu);
    case 0x10: return __builtin_bswap32(v);
    case 0x11: {
      const uint32_t b = __builtin_bswap32(v);
      return (b << 8) | (b >> 24);
    }
    case 0x12: {
      const uint32_t b = __builtin_bswap32(v);
      return (b << 16) | (b >> 16);
    }
    default: {
      const uint32_t b = __builtin_bswap32(v);
      return (b << 24) | (b >> 8);
    }
    }
}

void mac_board_t::attach_card(pci_card_t *c) {
  card = c;
  bandit.dev[13] = &c->pci;
}

/* a type 0 cycle: IDSEL (one bit of 11..31) picks the device */
mac_pci_dev_t *mac_board_t::pci_cfg_dev(pci_host_t &h, uint32_t &reg) {
  reg = h.config_addr & 0xfcu;
  if(h.config_addr & 1u) {
    return nullptr;   /* type 1: no bridges behind */
  }
  const uint32_t idsel = h.config_addr & 0xfffff800u;
  if(idsel == 0 or (idsel & (idsel - 1))) {
    return nullptr;
  }
  if((h.config_addr >> 8) & 7u) {
    return nullptr;   /* function 0 only */
  }
  return h.dev[__builtin_ctz(idsel)];
}

/* a host's window: 0..0x7fffff PCI I/O (no devices), 0x800000 CONFIG_ADDR,
 * 0xc00000 CONFIG_DATA */
uint64_t mac_board_t::pci_host_ld(pci_host_t &h, uint32_t off, uint32_t size) {
  switch(off >> 21)
    {
    case 4: case 5:
      return __builtin_bswap32(h.config_addr);
    case 6: {
      uint32_t reg;
      mac_pci_dev_t *d = pci_cfg_dev(h, reg);
      if(d) {
	return pci_conv_rd(d->cfg_read(reg), size, off & 3);
      }
      return 0xffffffffu;
    }
    default:
      break;
    }
  unknown("load", h.base + off, size, 0);
  return 0;
}

void mac_board_t::pci_host_st(pci_host_t &h, uint32_t off, uint32_t size, uint64_t v) {
  switch(off >> 21)
    {
    case 4: case 5:
      h.config_addr = __builtin_bswap32(static_cast<uint32_t>(v));
      return;
    case 6: {
      uint32_t reg;
      mac_pci_dev_t *d = pci_cfg_dev(h, reg);
      if(d) {
	if(size == 4 and (off & 3) == 0) {
	  d->cfg_write(reg, __builtin_bswap32(static_cast<uint32_t>(v)));
	}
	else {
	  const uint32_t old = d->cfg_read(reg);
	  d->cfg_write(reg, pci_conv_wr(old, static_cast<uint32_t>(v), size, off & 3));
	}
      }
      return;
    }
    default:
      break;
    }
  unknown("store", h.base + off, size, v);
}

/* ---- Sixty6 (the video out, IOBus 2): register storage only ---- */
uint16_t mac_board_t::s66_ld(uint32_t a) {
  uint16_t v = 0;
  switch(a & 3)
    {
    case 0:
      v = s66_clut[s66_clut_addr][s66_comp];
      if(++s66_comp >= 3) {
	s66_clut_addr++;
	s66_comp = 0;
      }
      break;
    case 1: v = s66_clut_addr; break;
    case 2: v = (s66_control_addr == 0x97) ? s66_regs[0x97] : 0; break;
    default: v = s66_control_addr; break;
    }
  return v;
}

void mac_board_t::s66_st(uint32_t a, uint16_t v) {
  switch(a & 3)
    {
    case 0:
      s66_clut[s66_clut_addr][s66_comp] = static_cast<uint8_t>(v);
      if(++s66_comp >= 3) {
	s66_clut_addr++;
	s66_comp = 0;
      }
      break;
    case 1:
      s66_clut_addr = static_cast<uint8_t>(v);
      s66_comp = 0;
      break;
    case 2:
      if(s66_control_addr == 0x97 or s66_control_addr == 0x98) {
	fprintf(stderr, "MAC: Sixty6 control %02x = %02x (display not modeled)\n", s66_control_addr, v);
      }
      s66_regs[s66_control_addr] = static_cast<uint8_t>(v);
      break;
    default:
      s66_control_addr = static_cast<uint8_t>(v);
      break;
    }
}

/* ---- Grand Central (the I/O controller, mac-io at 0xf3000000) ----
 * 0x10000 up: the devices, 4KB each; the VIA is devices 6 and 7, its
 * registers 512 bytes apart (a load of any width returns the byte); 9 the
 * Ethernet address ROM; 0xa-0xf the IOBus (0xd the NVRAM's high address, 0xf
 * its data, 16 bytes per byte; the rest absent, reading 0).  0x8000 up: the
 * DMA channels.  Below: the interrupt controller, little-endian registers.
 * Anything else reads 0 (DingusPPC). */
static const uint32_t GC_SIZE = 0x20000u;
static const uint8_t ENET_ROM[8] = {0x08, 0x00, 0x07, 0x44, 0x55, 0x66, 0x00, 0x00};

static uint32_t bswap_sz(uint32_t v, uint32_t size) {
  return (size == 4) ? __builtin_bswap32(v) : (size == 2) ? __builtin_bswap16(static_cast<uint16_t>(v)) : v;
}

uint64_t mac_board_t::gc_ld(uint32_t off, uint32_t size) {
  snd_acc_check(off, size);
  if(off & 0x10000u) {
    const uint32_t dev = (off >> 12) & 0xfu;
    if(dev == 6 or dev == 7) {
      return cuda->read((off >> 9) & 0xf);
    }
    if(dev == 0) {
      return curio->read((off >> 4) & 0xf);
    }
    if(dev == 1) {
      return mace->read((off >> 4) & 0x1f);
    }
    if(dev == 8) {
      return mesh->read((off >> 4) & 0xf);
    }
    if(dev == 5) {
      return swim3->read((off >> 4) & 0xf);
    }
    if(dev == 2 or dev == 3) {   /* ESCC, compatible or MacRISC addressing */
      if(dev == 2 and (off & 0xffu) < 0x0c) {
	return escc->read(mac_escc_t::COMPAT_TO_MACRISC[(off >> 1) & 0xf]);
      }
      if(dev == 2 and (off & 0xffu) < 0x60) {
	fprintf(stderr, "MAC: ESCC compatible read @%x\n", off);
	return 0;
      }
      return escc->read((off >> 4) & 0xf);
    }
    if(dev == 4) {
      return snd_rtl ? curio_scsi->awacs_read(off & 0xff) : awacs_ld(off & 0xff);
    }
    if(dev == 9) {
      return ENET_ROM[(off >> 4) & 7];
    }
    if(dev >= 0xa) {
      uint16_t r = 0;
      if(dev == 0xa) {
	r = board_reg1;
      }
      else if(dev == 0xb) {
	r = dac_ld((off >> 4) & 0x1f);
      }
      else if(dev == 0xc) {
	r = s66_ld((off >> 4) & 0x1f);
      }
      else if(dev == 0xe) {
	r = 0xffff;   /* board register 66: no S-video, no composite */
      }
      else if(dev == 0xd) {
	r = nvram_addr_hi;
      }
      else if(dev == 0xf) {
	r = nvram[((nvram_addr_hi << 5) + ((off >> 4) & 0x1f)) & 0x1fff];
      }
      /* the 16 bit value repeated, then the lanes as DingusPPC */
      const uint64_t w = static_cast<uint64_t>(r) | (static_cast<uint64_t>(r) << 32);
      const uint32_t lane = static_cast<uint32_t>(w >> ((off & 3) * 8));
      return (size == 1) ? (lane & 0xffu) : bswap_sz((size == 2) ? (lane & 0xffffu) : lane, size);
    }
  }
  else if(off & 0x8000u) {
    const uint32_t ch = (off >> 8) & 0x7f;
    if(ch == 8) {
      return snd_rtl ? curio_scsi->snd_reg_read(off & 0xff, size) : snd_out_dma->reg_read(off & 0xff, size);
    }
    if(ch == 0) {
      return curio_scsi ? curio_scsi->reg_read(off & 0xff, size) :
	curio_rtl ? curio_rtl->reg_read(off & 0xff, size) : curio_dma->reg_read(off & 0xff, size);
    }
    if(ch == 1) {
      return floppy_dma->reg_read(off & 0xff, size);
    }
    if(ch == 2) {
      return enet_tx_dma->reg_read(off & 0xff, size);
    }
    if(ch == 3) {
      return enet_rx_dma->reg_read(off & 0xff, size);
    }
    if(ch == 0xa) {
      return mesh_dma->reg_read(off & 0xff, size);
    }
  }
  else {
    if(off >= 0x20 and off <= 0x2c and (gc_int_levels & (1u << 0x0c))) {
      dbg_gc_reads++;
    }
    gc_sync();
    switch(off)
      {
      case 0x20: return bswap_sz(gc_int_events & gc_int_mask, size);
      case 0x24: return bswap_sz(gc_int_mask, size);
      case 0x28: return 0;
      case 0x2c: return bswap_sz(gc_int_levels | (1u << 0x0b), size);
      default: break;
      }
  }
  unknown("load", gc_base + off, size, 0);
  return 0;
}

void mac_board_t::gc_st(uint32_t off, uint32_t size, uint64_t v) {
  snd_acc_check(off, size);
  if(off & 0x10000u) {
    const uint32_t dev = (off >> 12) & 0xfu;
    if(dev == 6 or dev == 7) {
      cuda->write((off >> 9) & 0xf, static_cast<uint8_t>(v));
      return;
    }
    if(dev == 0) {
      curio->write((off >> 4) & 0xf, static_cast<uint8_t>(v));
      return;
    }
    if(dev == 1) {
      mace->write((off >> 4) & 0x1f, static_cast<uint8_t>(v));
      return;
    }
    if(dev == 8) {
      mesh->write((off >> 4) & 0xf, static_cast<uint8_t>(v));
      return;
    }
    if(dev == 5) {
      swim3->write((off >> 4) & 0xf, static_cast<uint8_t>(v));
      return;
    }
    if(dev == 2 or dev == 3) {
      if(dev == 2 and (off & 0xffu) < 0x0c) {
	escc->write(mac_escc_t::COMPAT_TO_MACRISC[(off >> 1) & 0xf], static_cast<uint8_t>(v));
	return;
      }
      if(dev == 2 and (off & 0xffu) < 0x60) {
	fprintf(stderr, "MAC: ESCC compatible write @%x\n", off);
	return;
      }
      escc->write((off >> 4) & 0xf, static_cast<uint8_t>(v));
      return;
    }
    if(dev == 4) {
      if(snd_rtl) {
        curio_scsi->awacs_write(off & 0xff, static_cast<uint32_t>(v));
      }
      else {
        awacs_st(off & 0xff, static_cast<uint32_t>(v));
      }
      return;
    }
    if(dev >= 0xa) {
      const uint16_t val = (size == 1) ? static_cast<uint8_t>(v) :
	static_cast<uint16_t>(bswap_sz(static_cast<uint32_t>(v), size));
      if(dev == 0xb) {
	dac_st((off >> 4) & 0x1f, val);
      }
      else if(dev == 0xc) {
	s66_st((off >> 4) & 0x1f, val);
      }
      else if(dev == 0xd) {
	nvram_addr_hi = val;
      }
      else if(dev == 0xf) {
	nvram[((nvram_addr_hi << 5) + ((off >> 4) & 0x1f)) & 0x1fff] = static_cast<uint8_t>(val);
      }
      return;
    }
  }
  else if(off & 0x8000u) {
    const uint32_t ch = (off >> 8) & 0x7f;
    if(ch == 8) {
      if(snd_rtl) {
        curio_scsi->snd_reg_write(off & 0xff, size, static_cast<uint32_t>(v));
      }
      else {
        snd_out_dma->reg_write(off & 0xff, size, static_cast<uint32_t>(v));
      }
      return;
    }
    if(ch == 0) {
      scsi_curio_bus->log_ev(now(), 'C', off & 0xff, static_cast<uint32_t>(v));
      if(curio_scsi) {
	curio_scsi->reg_write(off & 0xff, size, static_cast<uint32_t>(v));
      }
      else if(curio_rtl) {
	curio_rtl->reg_write(off & 0xff, size, static_cast<uint32_t>(v));
      }
      else {
	curio_dma->reg_write(off & 0xff, size, static_cast<uint32_t>(v));
      }
      return;
    }
    if(ch == 1) {
      floppy_dma->reg_write(off & 0xff, size, static_cast<uint32_t>(v));
      return;
    }
    if(ch == 2) {
      enet_tx_dma->reg_write(off & 0xff, size, static_cast<uint32_t>(v));
      return;
    }
    if(ch == 3) {
      enet_rx_dma->reg_write(off & 0xff, size, static_cast<uint32_t>(v));
      return;
    }
    if(ch == 0xa) {
      mesh_dma->reg_write(off & 0xff, size, static_cast<uint32_t>(v));
      return;
    }
  }
  else {
    const uint32_t val = bswap_sz(static_cast<uint32_t>(v), size);
    switch(off)
      {
      case 0x24:
	if(gc_rtl) {
	  gc_rtl->op(gc_rtl_t::OP_MASK, val);
	  return;
	}
	gc_int_mask = val;
	gc_clear_cpu_int();
	gc_signal_cpu_int();
	return;
      case 0x28:
	if(gc_rtl) {
	  gc_rtl->op(gc_rtl_t::OP_CLEAR, val);
	  return;
	}
	if((gc_int_mask & 0x80000000u) and (val & 0x80000000u)) {
	  gc_int_events = 0;
	  gc_clear_cpu_int();
	}
	else {
	  gc_int_events &= ~(val & 0x7fffffffu);
	  gc_clear_cpu_int();
	  /* the DMA bits: in the 68k-style mode a level clearing is an event */
	  const uint32_t dma = val & 0x7ffu;
	  if(dma) {
	    if(gc_int_mask & 0x80000000u) {
	      gc_int_events |= gc_int_levels & dma;
	      gc_int_levels &= ~dma;
	      gc_signal_cpu_int();
	    }
	    else {
	      gc_int_levels &= ~dma;
	    }
	  }
	}
	return;
      case 0x2c:
	return;
      default:
	break;
      }
  }
  unknown("store", gc_base + off, size, v);
}

/* ---- Grand Central's interrupt controller ----
 * A source's level sets its event bit on a 0 -> 1 edge (and on 1 -> 0 too in
 * the 68k-style mode, MASK[31]); events latch until cleared; the CPU's pin is
 * events & mask, raised on a change (DingusPPC's ack_int_common) */
void mac_board_t::gc_irq(uint32_t bit, bool level) {
  if(gc_rtl) {
    gc_rtl->irq(bit, level);
    return;
  }
  const uint32_t old_levels = gc_int_levels;
  const uint32_t old_events = gc_int_events;
  if(level) {
    gc_int_levels |= bit;
  }
  else {
    gc_int_levels &= ~bit;
  }
  if(level != ((old_levels & bit) != 0) and (level or (gc_int_mask & 0x80000000u))) {
    gc_int_events |= bit;
    if(old_events != gc_int_events) {
      gc_signal_cpu_int();
    }
  }
}

/* the state is the RTL's: copy it here to read */
void mac_board_t::gc_sync() {
  if(gc_rtl) {
    gc_int_events = gc_rtl->stat(0);
    gc_int_mask = gc_rtl->stat(1);
    gc_int_levels = gc_rtl->stat(2);
  }
}

void mac_board_t::gc_signal_cpu_int() {
  if((gc_int_events & gc_int_mask) and not gc_cpu_int_latch) {
    gc_cpu_int_latch = true;
    s->ext_int = true;
  }
}

void mac_board_t::gc_clear_cpu_int() {
  if(not (gc_int_events & gc_int_mask) and gc_cpu_int_latch) {
    gc_cpu_int_latch = false;
    s->ext_int = false;
  }
}

/* ---- sound out: AWACS (as DingusPPC's Screamer) and its DMA ---- */
static const uint32_t SCREAMER_RATES[8] = {44100, 29400, 22050, 17640, 14700, 11025, 8820, 7350};

uint32_t mac_board_t::awacs_ld(uint32_t off) {
  switch(off)
    {
    case 0x00: return awacs_snd_ctrl;
    case 0x10: return awacs_codec_ctrl;
    case 0x20: return (0x40u << 8) | (1u << 16) | (3u << 20);   /* available, Crystal, Screamer */
    case 0x30: {
      const uint32_t v = awacs_clip;
      awacs_clip = 0;
      return v;
    }
    case 0x40: return awacs_byte_swap ? 0 : 1;
    case 0x50: return awacs_frame_count;
    default:
      fprintf(stderr, "MAC: AWACS load of register %02x\n", off);
      return 0;
    }
}

void mac_board_t::awacs_st(uint32_t off, uint32_t v) {
  switch(off)
    {
    case 0x00:
      awacs_snd_ctrl = __builtin_bswap32(v);
      snd_cur_rate = SCREAMER_RATES[(awacs_snd_ctrl >> 8) & 7];
      break;
    case 0x10:
      awacs_codec_ctrl = v | (((v >> 14) & 3) << 22);
      awacs_shadow[(v >> 20) & 7] = static_cast<uint16_t>(((v >> 8) & 0xf00) | ((v >> 24) & 0xff));
      break;
    case 0x30: awacs_clip = __builtin_bswap32(v); break;
    case 0x40: awacs_byte_swap = __builtin_bswap32(v); break;
    case 0x50: awacs_frame_count = __builtin_bswap32(v); break;
    default:
      fprintf(stderr, "MAC: AWACS store of register %02x\n", off);
      break;
    }
}

/* the deterministic sound server: while the stream is open, every 10ms the
 * whole of the channel's queued output is taken */
void mac_board_t::snd_out_start() {
  if(snd_out_ready and snd_out_rate != snd_cur_rate) {
    snd_out_stop();
  }
  if(not snd_out_ready) {
    snd_out_rate = snd_cur_rate;
    snd_out_ready = true;
  }
  if(not snd_poll_timer.active) {
    add_timer(snd_poll_timer, now() + 10000000ull, 10000000ull, [this]() {
	snd_drain();
      });
  }
}

/* one 10ms tick of the sound server: the whole queue (DingusPPC's), or with
 * --snd-paced rate / 100 frames of it.  A frame is 4 bytes (16-bit stereo) */
void mac_board_t::snd_drain() {
  if(not snd_out_dma->is_active()) {
    return;
  }
  uint8_t buf[1024];
  uint32_t budget = 0xffffffffu;
  if(snd_paced) {
    snd_acc += snd_out_rate;
    budget = (snd_acc / 100u) * 4u;
    snd_acc %= 100u;
  }
  while(budget) {
    const uint32_t want = (budget < sizeof(buf)) ? budget : static_cast<uint32_t>(sizeof(buf));
    const uint32_t n = snd_out_dma->pull_to(snd_wav ? buf : nullptr, want);
    if(n == 0) {
      break;
    }
    budget -= n;
    snd_wav_put(buf, n, snd_out_rate);
  }
}

uint32_t mac_board_t::snd_rate(uint32_t code) {
  return SCREAMER_RATES[code & 7];
}

void mac_board_t::snd_wav_put(uint8_t *buf, uint32_t n, uint32_t rate) {
  if(snd_wav == nullptr) {
    return;
  }
  if(snd_wav_rate == 0) {
    snd_wav_rate = rate;
  }
  else if(rate != snd_wav_rate) {
    fprintf(stderr, "MAC: sound rate %u, the .wav is at %u\n", rate, snd_wav_rate);
  }
  /* the stream is big-endian 16-bit; a .wav is little-endian */
  for(uint32_t i = 0; i + 1 < n; i += 2) {
    std::swap(buf[i], buf[i + 1]);
  }
  fwrite(buf, 1, n, snd_wav);
  snd_wav_bytes += n;
}

void mac_board_t::snd_wav_close() {
  if(snd_wav) {
    snd_wav_header();
    fclose(snd_wav);
    snd_wav = nullptr;
  }
}

bool mac_board_t::snd_wav_open(const std::string &path) {
  snd_wav = fopen(path.c_str(), "wb");
  if(snd_wav == nullptr) {
    return false;
  }
  snd_wav_header();
  return true;
}

/* a 44-byte RIFF header for 16-bit stereo PCM; rewritten at close with the sizes */
void mac_board_t::snd_wav_header() {
  const uint32_t rate = snd_wav_rate ? snd_wav_rate : 22050u;
  const uint32_t data = static_cast<uint32_t>(snd_wav_bytes);
  uint8_t h[44];
  auto put32 = [&h](int o, uint32_t v) {
    for(int i = 0; i < 4; i++) {
      h[o + i] = static_cast<uint8_t>(v >> (8 * i));
    }
  };
  auto put16 = [&h](int o, uint16_t v) {
    h[o] = static_cast<uint8_t>(v);
    h[o + 1] = static_cast<uint8_t>(v >> 8);
  };
  memcpy(h, "RIFF", 4);
  put32(4, 36 + data);
  memcpy(h + 8, "WAVEfmt ", 8);
  put32(16, 16);
  put16(20, 1);
  put16(22, 2);
  put32(24, rate);
  put32(28, rate * 4);
  put16(32, 4);
  put16(34, 16);
  memcpy(h + 36, "data", 4);
  put32(40, data);
  const long pos = ftell(snd_wav);
  fseek(snd_wav, 0, SEEK_SET);
  fwrite(h, 1, sizeof(h), snd_wav);
  if(pos > 44) {
    fseek(snd_wav, pos, SEEK_SET);
  }
}

void mac_board_t::snd_out_stop() {
  if(snd_out_ready) {
    if(snd_poll_timer.active) {
      cancel_timer(snd_poll_timer);
    }
    snd_out_ready = false;
  }
}

/* ---- the dispatch ---- */
void mac_board_t::unknown(const char *what, uint32_t pa, uint32_t size, uint64_t v) {
  /* each address once, so a polling loop does not flood the log */
  static std::set<uint64_t> seen;
  n_unknown++;
  if(seen.insert((static_cast<uint64_t>(what[0]) << 32) | pa).second) {
    fprintf(stderr, "MAC: unmapped %s pa %08x size %u val %llx at pc %08x icnt %llu\n",
	    what, pa, size, static_cast<unsigned long long>(v), s->pc,
	    static_cast<unsigned long long>(s->icnt));
  }
}

int mac_board_t::acc_region(uint32_t pa) const {
  if(ctl_vram_base and pa - ctl_vram_base < 0x4000000u) {
    /* the big-endian aperture (mac_control.cc VRAM_BE_APERTURE) or the
     * little-endian one, which swaps bytes within a pixel */
    return ((pa - ctl_vram_base) & 0x800000u) ? ACC_VRAM : ACC_VRAM_LE;
  }
  if((ctl_regs_base and pa - ctl_regs_base < 0x1000u) or (ctl_io_base and pa - ctl_io_base < 4u)) {
    return ACC_CTL;
  }
  if(pa - HH_PA < HH_SIZE) {
    return ACC_HH;
  }
  if(gc_base and pa - gc_base < GC_SIZE) {
    const uint32_t off = pa - gc_base;
    if(off & 0x10000u) {
      return ACC_GC_DEV + ((off >> 12) & 0xf);
    }
    return (off & 0x8000u) ? ACC_DBDMA : ACC_GC_INT;
  }
  if(pa - bandit.base < 0x1000000u) {
    return ACC_BANDIT;
  }
  if(not ans and pa - chaos.base < 0x1000000u) {
    return ACC_CHAOS;
  }
  if(card and card->hit(pa)) {
    return ACC_CARD;
  }
  return ACC_UNMAPPED;
}

uint64_t mac_board_t::ld(uint32_t pa, uint32_t size) {
  /* DingusPPC splits a doubleword device access into two words */
  if(size == 8) {
    n_acc[acc_region(pa)][0]--;   /* counted once, below */
    const uint64_t hi = ld(pa, 4);
    return (hi << 32) | ld(pa + 4, 4);
  }
  n_acc[acc_region(pa)][0]++;
  if((gc_int_levels & (1u << 0x0c)) or dbg_since_ack) {
    dbg_ld_pa[dbg_ld_n++ & 3] = pa;
  }
  if(dbg_post_ack) {
    const uint32_t keep = dbg_post_ack - 1;
    dbg_post_ack = 0;
    n_acc[acc_region(pa)][0]--;
    dbg_ld_n--;
    const uint64_t v = ld(pa, size);
    fprintf(stderr, "SCSI:   post-ack load pa %08x size %u = %llx pc %08x lr %08x\n", pa, size, static_cast<unsigned long long>(v), static_cast<uint32_t>(s->pc), static_cast<uint32_t>(s->lr()));
    dbg_post_ack = keep;
    return v;
  }
  if((ctl_regs_base and pa - ctl_regs_base < 0x1000u) or
     (ctl_vram_base and pa - ctl_vram_base < 0x4000000u) or
     (ctl_io_base and pa - ctl_io_base < 4u)) {
    return ctl_ld(pa, size);
  }
  if(pa - HH_PA < HH_SIZE) {
    return hh_ld(pa - HH_PA, size);
  }
  if(gc_base and pa - gc_base < GC_SIZE) {
    return gc_ld(pa - gc_base, size);
  }
  if(pa - bandit.base < 0x1000000u) {
    return pci_host_ld(bandit, pa - bandit.base, size);
  }
  if(not ans and pa - chaos.base < 0x1000000u) {
    return pci_host_ld(chaos, pa - chaos.base, size);
  }
  if(card and card->hit(pa)) {
    return card->ld(pa - (card->pci.bars[0] & ~0xfu), size);
  }
  const uint64_t ones = (size == 8) ? ~0ull : ((1ull << (8 * size)) - 1);
  unknown("load", pa, size, ones);
  return ones;
}

void mac_board_t::st(uint32_t pa, uint32_t size, uint64_t v) {
  if(size == 8) {
    n_acc[acc_region(pa)][1]--;   /* counted once, below */
    st(pa, 4, v >> 32);
    st(pa + 4, 4, v & 0xffffffffu);
    return;
  }
  n_acc[acc_region(pa)][1]++;
  if((ctl_regs_base and pa - ctl_regs_base < 0x1000u) or
     (ctl_vram_base and pa - ctl_vram_base < 0x4000000u) or
     (ctl_io_base and pa - ctl_io_base < 4u)) {
    ctl_st(pa, size, static_cast<uint32_t>(v));
    return;
  }
  if(pa - HH_PA < HH_SIZE) {
    hh_st(pa - HH_PA, size, v);
    return;
  }
  if(gc_base and pa - gc_base < GC_SIZE) {
    gc_st(pa - gc_base, size, v);
    return;
  }
  if(pa - bandit.base < 0x1000000u) {
    pci_host_st(bandit, pa - bandit.base, size, v);
    return;
  }
  if(not ans and pa - chaos.base < 0x1000000u) {
    pci_host_st(chaos, pa - chaos.base, size, v);
    return;
  }
  if(card and card->hit(pa)) {
    card->st(pa - (card->pci.bars[0] & ~0xfu), size, v);
    return;
  }
  unknown("store", pa, size, v);
}

void mac_board_t::report() const {
  fprintf(stderr, "MAC: %llu unmapped accesses\n", static_cast<unsigned long long>(n_unknown));
  if(n_snd_odd) {
    fprintf(stderr, "MAC: %llu AWACS / sound channel accesses not one word at a register\n", static_cast<unsigned long long>(n_snd_odd));
  }
  static const char *GC_DEV[16] = {
    "53c94", "mace", "escc", "escc-macrisc", "awacs", "swim3", "via/cuda", "via/cuda",
    "mesh", "enet-rom", "board-reg1", "radacal", "sixty6", "nvram-addr", "board-reg66", "nvram"
  };
  for(int r = 0; r < ACC_N; r++) {
    if(n_acc[r][0] == 0 and n_acc[r][1] == 0) {
      continue;
    }
    const char *name = (r == ACC_VRAM) ? "vram (BE)" : (r == ACC_VRAM_LE) ? "vram (LE)" : (r == ACC_CTL) ? "control regs" :
      (r == ACC_HH) ? "hammerhead" : (r == ACC_GC_INT) ? "gc intc" : (r == ACC_DBDMA) ? "dbdma" :
      (r == ACC_BANDIT) ? "bandit" : (r == ACC_CHAOS) ? "chaos" : (r == ACC_CARD) ? "pci card" : (r == ACC_UNMAPPED) ? "unmapped" :
      GC_DEV[r - ACC_GC_DEV];
    fprintf(stderr, "MAC: acc %-14s ld %12llu st %12llu\n", name,
	    static_cast<unsigned long long>(n_acc[r][0]), static_cast<unsigned long long>(n_acc[r][1]));
  }
}

/* ---- --input: scripted host input ----
 * One command per line ('#' starts a comment), run in order between
 * instructions:
 *   wait N[k|M|G]   run N more instructions
 *   move X Y        steer the mouse to screen point (X, Y); waits until there
 *   down | up       the mouse button
 *   click | dclick  down, 2M insns, up, 2M insns (twice for dclick)
 *   key HEX | keydown HEX | keyup HEX   an ADB key code
 *   fbdump PATH     write the screen now
 *   pos             print the cursor position
 *   stop            end the run
 * The file may be a FIFO: each line is read when the previous one is done,
 * so a run can be steered live and the same lines replay it exactly. */
bool mac_board_t::input_open(const std::string &path) {
  input_fp = fopen(path.c_str(), "r");
  input_wake = 0;
  return input_fp != nullptr;
}

void mac_board_t::input_step() {
  static const uint64_t MOVE_POLL = 100000, MOVE_LIMIT = 500000000;
  if(input_moving) {
    if(cuda->mouse_at_target()) {
      input_moving = false;
    }
    else if(s->icnt >= input_move_deadline) {
      int x, y;
      cuda->mouse_pos(x, y);
      fprintf(stderr, "INPUT %llu: move gave up at (%d, %d)\n", static_cast<unsigned long long>(s->icnt), x, y);
      input_moving = false;
    }
    else {
      input_wake = s->icnt + MOVE_POLL;
      return;
    }
  }
  for(;;) {
    std::string line;
    if(not input_pending.empty()) {
      line = input_pending.front();
      input_pending.pop_front();
    }
    else {
      char buf[512];
      if(input_fp == nullptr or fgets(buf, sizeof(buf), input_fp) == nullptr) {
	input_wake = ~0ull;
	return;
      }
      line = buf;
    }
    const size_t hash = line.find('#');
    if(hash != std::string::npos) {
      line.resize(hash);
    }
    char cmd[32] = {0}, arg[480] = {0};
    const int n = sscanf(line.c_str(), "%31s %479[^\n]", cmd, arg);
    if(n < 1) {
      continue;
    }
    fprintf(stderr, "INPUT %llu: %s %s\n", static_cast<unsigned long long>(s->icnt), cmd, arg);
    const std::string c = cmd;
    if(c == "wait") {
      char *end = nullptr;
      uint64_t v = strtoull(arg, &end, 0);
      switch(*end)
	{
	case 'k': v *= 1000ull; break;
	case 'M': v *= 1000000ull; break;
	case 'G': v *= 1000000000ull; break;
	default: break;
	}
      input_wake = s->icnt + v;
      return;
    }
    else if(c == "move") {
      int x = 0, y = 0;
      sscanf(arg, "%d %d", &x, &y);
      cuda->mouse_target(x, y);
      if(cuda->mouse_rel) {
	/* open loop: no RawMouse to wait on */
	continue;
      }
      input_moving = true;
      input_move_deadline = s->icnt + MOVE_LIMIT;
      input_wake = s->icnt + MOVE_POLL;
      return;
    }
    else if(c == "down" or c == "up") {
      cuda->mouse_button(c == "down");
    }
    else if(c == "click" or c == "dclick") {
      const int times = (c == "click") ? 1 : 2;
      for(int i = 0; i < times; i++) {
	for(const char *l : {"down", "wait 2M", "up", "wait 2M"}) {
	  input_pending.push_back(l);
	}
      }
    }
    else if(c == "key" or c == "keydown" or c == "keyup") {
      const uint8_t code = static_cast<uint8_t>(strtoul(arg, nullptr, 16));
      if(c != "keyup") {
	cuda->key_event(code, false);
      }
      if(c != "keydown") {
	cuda->key_event(code, true);
      }
    }
    else if(c == "fbdump") {
      fb_dump(arg);
    }
    else if(c == "serial") {
      /* a line typed on the modem port (Open Firmware's ttya), then return */
      for(const char *p = arg; *p; p++) {
	escc->rx_push(0, static_cast<uint8_t>(*p));
      }
      escc->rx_push(0, '\r');
    }
    else if(c == "serialb") {
      /* a line typed on the printer port, channel B (AIX's console), then return */
      for(const char *p = arg; *p; p++) {
	escc->rx_push(1, static_cast<uint8_t>(*p));
      }
      escc->rx_push(1, '\r');
    }
    else if(c == "pos") {
      int x, y;
      cuda->mouse_pos(x, y);
      fprintf(stderr, "INPUT %llu: cursor at (%d, %d)\n", static_cast<unsigned long long>(s->icnt), x, y);
    }
    else if(c == "stop") {
      s->brk = true;
      input_wake = ~0ull;
      return;
    }
    else {
      fprintf(stderr, "INPUT: unknown command '%s'\n", cmd);
    }
  }
}

void mac_board_t::scsi_irq_delay(uint64_t ns) {
  curio->irq_delay_ns = ns;
}

void mac_board_t::scsi_fsm() {
  ncr53c94_t *c = new ncr53c94_t(this, scsi_curio_bus, 1u << 0x0c);
  c->drq_cb = curio->drq_cb;
  c->channel = curio->channel;
  curio_dma->dev = c;
  delete curio;
  curio = c;
}

bool mac_board_t::scsi_log_open(const std::string &path) {
  scsi_curio_bus->log = fopen(path.c_str(), "w");
  return scsi_curio_bus->log != nullptr;
}

uint32_t mac_board_t::gc_mask_dbg() const {
  return gc_int_mask;
}

uint32_t mac_board_t::gc_events_dbg() const {
  return gc_int_events;
}

bool mac_board_t::curio_dma_rtl(const dbdma_hw_t &hw) {
  curio_rtl = new dbdma_rtl_t(this, curio, 1u << 0x00, hw);
  curio->channel = curio_rtl;
  return curio_rtl->handoff(curio_dma->regs());
}

bool mac_board_t::curio_idle() const {
  std::vector<std::pair<uint8_t, uint8_t>> r;
  return curio->idle_regs(&r) and (scsi_curio_bus->current_phase() == PH_BUS_FREE) and
    not (curio_dma->regs().stat & 0x0400u) and not (gc_int_levels & (1u << 0x0c));
}

bool mac_board_t::curio_scsi_rtl(const scsi_hw_t &hw) {
  std::vector<std::pair<uint8_t, uint8_t>> r;
  if(not curio->idle_regs(&r) or scsi_curio_bus->current_phase() != PH_BUS_FREE) {
    return false;
  }
  /* sound goes with it only while its channel is idle */
  const bool snd = hw.snd and not snd_out_dma->is_active();
  if(hw.snd and not snd) {
    fprintf(stderr, "MAC: the sound channel is active: sound stays the model's\n");
  }
  delete curio;
  delete curio_rtl;
  curio_rtl = nullptr;
  curio = curio_scsi = new scsi_rtl_t(this, scsi_curio_bus, hw, snd);
  curio_scsi->handoff(r, curio_dma->regs());
  if(snd) {
    /* the values as the CPU stored them (awacs_st's v) */
    curio_scsi->awacs_write(0x00, __builtin_bswap32(awacs_snd_ctrl));
    curio_scsi->awacs_write(0x10, awacs_codec_ctrl);
    curio_scsi->awacs_write(0x30, __builtin_bswap32(awacs_clip));
    curio_scsi->awacs_write(0x40, __builtin_bswap32(awacs_byte_swap));
    curio_scsi->awacs_write(0x50, __builtin_bswap32(awacs_frame_count));
    curio_scsi->snd_handoff(snd_out_dma->regs());
    snd_out_stop();
    snd_rtl = true;
  }
  return true;
}

void mac_board_t::gc_intc_rtl(const gc_hw_t &hw) {
  gc_rtl = new gc_rtl_t(hw);
  gc_rtl->handoff(gc_base, gc_int_events, gc_int_mask, gc_int_levels);
  gc_cpu_int_latch = false;
  s->ext_int = false;   /* the pin is the RTL's */
}
