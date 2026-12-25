#ifndef __MAC_BOARD_HH__
#define __MAC_BOARD_HH__

#include <cstdint>
#include <functional>
#include <string>
#include <vector>
#include <deque>

class state_t;
class mac_board_t;
class mac_dma_dev_t;
class scsi_bus_t;
class scsi_disk_t;
class scsi_chip_t;
class mesh_t;
class mac_swim3_t;
class mac_escc_t;
class mac_mace_t;

/* ppc_iss --mac: an Old World Power Macintosh 8600 (the TNT family: Hammerhead
 * memory controller, Bandit PCI, Grand Central I/O, Chaos/control video) booting
 * Apple's own ROM.  Devices are brought up one by one as the ROM touches them,
 * against DingusPPC's pm8600 as the reference (an instruction trace diff).
 *
 * Physical map (Hammerhead):
 *   0 .. ram_size-1         RAM
 *   0xff000000..0xffffffff  the 4MB ROM, seen four times (0xffc00000 is the copy
 *                           the reset vector runs from)
 *   0xf8000000..0xf80004ff  Hammerhead's registers
 *   0xf3000000..0xf301ffff  Grand Central (so far: the VIA and Cuda)
 *   anything else           unmapped: loads read all ones, stores are dropped
 *                           (as DingusPPC); each new one is logged
 *
 * Time is DingusPPC's deterministic time: 16 ns per instruction, so the trace
 * diff holds through polling loops.  The timebase runs at 12.5 MHz from it.
 * Device timers fire between instructions exactly when DingusPPC's would
 * (mac_board_t::after_insn). */

/* a device timer (DingusPPC's TimerInfo) */
struct mac_timer_t {
  uint64_t timeout = 0;
  uint64_t interval = 0;   /* 0: one-shot */
  bool active = false;
  std::function<void()> cb;
};

/* the VIA (a 6522 cell in Grand Central) and Cuda, the 68HC05 behind its shift
 * register: ADB, PRAM, the real-time clock, power.  The VIA's timers count at
 * 783.36 kHz */
class mac_cuda_t {
public:
  explicit mac_cuda_t(mac_board_t *b) : board(b) {}
  uint8_t read(int reg);
  void write(int reg, uint8_t v);
  void autopoll();   /* the 11ms host event poll's post handler */
  /* host input (iss --input): the mouse is steered to an absolute screen
   * point by relative moves, closed loop on the guest's RawMouse low-memory
   * global (0x82c, {v, h}); keys are ADB key codes, bit 7 = released */
  void mouse_target(int x, int y);
  bool mouse_at_target();
  void mouse_button(bool down);
  void key_event(uint8_t code, bool up);
  void mouse_pos(int &x, int &y);
  /* kansas_arm --mouse-rel: a guest without RawMouse (Rhapsody) -- the host
   * pointer's motion goes out as ADB moves, open loop (the guest's own
   * acceleration applies) */
  bool mouse_rel = false;

private:
  mac_board_t *board;
  /* VIA */
  uint8_t portb = 0, porta = 0, ddrb = 0, ddra = 0, sr = 0, acr = 0, pcr = 0;
  uint8_t ifr = 0, ier = 0;
  uint8_t t1ll = 0xff, t1lh = 0xff, t2ll = 0;
  uint16_t t1_counter = 0xffff, t2_counter = 0xffff;
  uint64_t t1_start = 0, t2_start = 0;
  mac_timer_t t1_timer, t2_timer, sr_timer, treq_timer;
  uint16_t counter_val(uint16_t last, uint64_t start);
  void activate_t1(uint64_t start);
  void activate_t2(uint64_t start);
  void check_t2();
  void set_ifr(uint8_t bits);
  void update_irq();
  void schedule_sr_int(uint64_t delay_ns);

  /* Cuda */
  bool old_tip = true, old_byteack = true, treq = true;
  bool sync_state = false;
  uint8_t in_buf[259] = {0};
  int in_count = 0;
  uint8_t out_buf[16] = {0};
  int out_count = 0, out_pos = 0;
  bool open_ended = false;
  enum class out_t { null, buf, pram, i2c };
  out_t out_handler = out_t::null, next_out_handler = out_t::null;
  uint8_t pram[256] = {0};
  uint32_t cur_pram_addr = 0;
  bool autopoll_enabled = false;
  uint8_t poll_rate = 11;
  uint16_t device_mask = 0;
  uint8_t one_sec_mode = 0;
  bool one_sec_first_pkt = true, one_sec_missed = false;
  uint32_t last_time = 0, time_offset = 0;
  bool file_server = false, power_messages = false, mono_stable = false;
  uint8_t tickle = 0;
  /* the ADB bus: a mouse (300 dpi, 3 buttons), then an extended keyboard.
   * Without --input neither ever has data and autopoll stays quiet, as
   * DingusPPC --deterministic */
  struct adb_dev_t {
    bool kbd;
    uint8_t addr, handler, exc, srq;
  };
  adb_dev_t adb[2] = {{false, 3, 1, 1, 1}, {true, 2, 2, 1, 0}};
  uint8_t kbd_led = 7;
  uint8_t adb_out[8] = {0};
  int adb_out_count = 0;
  bool mouse_steer = false, mouse_changed = false;
  int mouse_tx = 0, mouse_ty = 0;
  int mouse_hx = -1, mouse_hy = -1, mouse_dx = 0, mouse_dy = 0;   /* mouse_rel */
  uint8_t mouse_buttons = 0;
  std::deque<uint8_t> kbd_events;
  bool mouse_reg0(const adb_dev_t &d);
  bool kbd_reg0(adb_dev_t &d);
  uint8_t adb_command(const uint8_t *in, int n);
  bool adb_talk(adb_dev_t &d, uint8_t reg);
  void adb_listen(adb_dev_t &d, uint8_t reg, const uint8_t *in, int n);
  /* the I2C bus behind Cuda: the Athens clock generator (0x28, Control's) and
   * the SAA7187 video encoder (0x44, Sixty6's) */
public:
  uint8_t athens_regs[8] = {0, 2, 2, 0x62, 0, 0, 0, 0};   /* Control's dot clock reads them */
private:
  uint8_t saa_regs[0x80] = {0};
  uint8_t i2c_reg = 0, i2c_cur = 0;
  int i2c_pos = 0;
  bool i2c_start(uint8_t dev);
  bool i2c_send(uint8_t dev, uint8_t v);
  uint8_t i2c_receive(uint8_t dev);
  void i2c_simple(uint8_t dev, const uint8_t *buf, int n);
  void i2c_comb(uint8_t dev, uint8_t sub, uint8_t dev1, const uint8_t *buf, int n);
  void handshake(uint8_t new_state);
  void out_byte();
  void response_header(uint8_t type, uint8_t flag);
  void error_response(uint8_t err);
  void append(uint8_t v) {
    out_buf[out_count++] = v;
  }
  void disable_async();
  void process_packet();
  void pseudo_command();
  uint32_t real_time();
};

/* a config register's byte lanes for a load (DingusPPC's pci_conv_rd_data) */
uint32_t pci_conv_rd(uint32_t v, uint32_t size, uint32_t off);

/* a PCI device's type 0 configuration header (DingusPPC's PCIBase/PCIDevice):
 * IDs, command/status, BARs (a write of all ones sizes, another value maps;
 * on_bar is told of the latter) */
struct mac_pci_dev_t {
  uint16_t vendor = 0x106b, device = 0;
  uint32_t class_rev = 0;
  uint16_t command = 0, status = 0;
  uint16_t command_cfg = 0xffff - (1 << 3) - (1 << 7);
  uint8_t cache_ln = 0, lat_timer = 0, irq_line = 0;
  uint32_t bars_cfg[6] = {0};
  uint32_t bars[6] = {0};
  /* Bandit's own: the bridge registers above 64 */
  bool bandit = false;
  uint32_t addr_mask = 0, mode_ctrl = 0, rd_hold_off = 0;
  std::function<void(int)> on_bar;
  uint8_t irq_pin = 0;
  /* a device's own registers, 64 and up */
  std::function<uint32_t(uint32_t)> dev_cfg_read;
  std::function<void(uint32_t, uint32_t)> dev_cfg_write;
  uint32_t cfg_read(uint32_t reg);
  void cfg_write(uint32_t reg, uint32_t v);
};

/* a card in one of Bandit's PCI slots: one memory window, at BAR 0, that
 * answers once the command register enables it.  off is a byte offset into
 * the window and v is as the CPU has it (big-endian: its most significant byte
 * is the one at off) */
struct pci_card_t {
  mac_pci_dev_t pci;
  virtual ~pci_card_t() {}
  virtual uint64_t ld(uint32_t off, uint32_t size) = 0;
  virtual void st(uint32_t off, uint32_t size, uint64_t v) = 0;
  bool hit(uint32_t pa) const {
    const uint32_t base = pci.bars[0] & ~0xfu;
    return base and (pci.command & 2u) and pa - base < (~(pci.bars_cfg[0] & ~0xfu) + 1);
  }
};

/* what a device holds as its DBDMA channel: the reference engine
 * (mac_dbdma_t) or the ARM side of the RTL one, dbdma_rtl_t
 * (dbdma_rtl.hh).  set_stat: the device status bits [7:0] (Curio DREQ =
 * bit 5); dma_is_ready: the channel wants data; xfer_retry: data appeared */
class mac_dma_chan_t {
public:
  virtual ~mac_dma_chan_t() {}
  virtual void set_stat(uint8_t v) = 0;
  virtual bool dma_is_ready() const = 0;
  virtual void xfer_retry() = 0;
};

struct dbdma_hw_t;
class dbdma_rtl_t;
struct gc_hw_t;
class gc_rtl_t;
class scsi_rtl_t;
struct scsi_hw_t;

/* a channel register (little-endian) as the CPU's access of size bytes sees it */
static inline uint32_t dbdma_reg_lanes(uint32_t r, uint32_t off, uint32_t size) {
  if((off & 3) or size != 4) {
    const uint32_t v = r >> ((off & 3) * 8);
    return (size == 2) ? __builtin_bswap16(static_cast<uint16_t>(v)) : (size == 1) ? (v & 0xffu) : __builtin_bswap32(v);
  }
  return __builtin_bswap32(r);
}

/* a DBDMA channel (DingusPPC's DMAChannel, ported as is): the registers, the
 * command interpreter.  No device on the other end yet: an OUTPUT command's
 * data waits for pull() (the sound drain), an INPUT's for nothing */
class mac_dbdma_t : public mac_dma_chan_t {
public:
  mac_dbdma_t(mac_board_t *b, uint32_t irq_bit) : board(b), irq_bit(irq_bit) {}
  std::function<void()> start_cb, stop_cb;
  uint32_t reg_read(uint32_t off, uint32_t size);
  void reg_write(uint32_t off, uint32_t size, uint32_t v);
  bool is_active() const {
    return (ch_stat & 0x0800u) == 0 and (ch_stat & 0x0400u) != 0;
  }
  /* takes up to len bytes of an OUTPUT command's data; false: none left */
  bool pull(uint32_t len);
  /* the same, and the bytes into buf when it is not null; the count taken */
  uint32_t pull_to(uint8_t *buf, uint32_t len);
  /* the device on the other end (DingusPPC's DmaDevice), if any */
  mac_dma_dev_t *dev = nullptr;
  bool dma_is_ready() const override {
    return is_active() and xfer_dir != 0 and cur_cmd < 6;
  }
  void xfer_retry() override;
  void set_stat(uint8_t v) override {
    ch_stat = static_cast<uint16_t>((ch_stat & 0xff00u) | v);
  }
  /* the registers, for the testbench's --ff (dbdma_rtl_t::handoff) */
  struct regs_t {
    uint16_t stat;
    uint32_t cmd_ptr, int_select, branch_select, wait_select;
  };
  regs_t regs() const {
    return {ch_stat, cmd_ptr, int_select, branch_select, wait_select};
  }

private:
  mac_board_t *board;
  uint32_t irq_bit;
  uint16_t ch_stat = 0;
  uint32_t cmd_ptr = 0, int_select = 0, branch_select = 0, wait_select = 0;
  /* the command in progress */
  uint32_t cur_addr = 0;   /* its descriptor */
  bool cur_writable = false;
  uint8_t cur_cmd = 0;
  bool cmd_in_progress = false;
  uint32_t queue_addr = 0, queue_len = 0;
  uint16_t res_count = 0;
  int xfer_dir = 0;   /* 1: to the device, 2: from it */
  bool is_paused = false;
  mac_timer_t interrupt_timer;
  /* waiting for the testbench's snoop of what it is about to read
   * (mac_board_t::dma_rd_ready) */
  bool snoop_waiting = false;
  mac_timer_t snoop_timer;
  bool snoop_wait(uint32_t a, uint32_t len);
  void xfer_from_device();
  void xfer_to_device();
  void interpret_cmd();
  void interpret_until_blocked();
  void update_cmd();
  void finish_cmd();
  void xfer_quad(bool store);
  void update_irq(uint8_t cmd_bits);
  void start();
};

class mac_board_t {
public:
  static const uint32_t RESET_PC = 0xfff00100u;
  uint32_t ram_size = 64u << 20;

  explicit mac_board_t(state_t *s);
  ~mac_board_t();
  /* a card in the first PCI slot (A1, Bandit's device 13); not owned */
  void attach_card(pci_card_t *c);
  /* loads the ROM image into the guest's memory at 0xffc00000 */
  bool load_rom(const std::string &path);
  /* a physical access outside RAM and ROM */
  uint64_t ld(uint32_t pa, uint32_t size);
  void st(uint32_t pa, uint32_t size, uint64_t v);
  void report() const;
  bool fb_dump(const char *path) const;   /* mac_control.cc */
  /* the screen for a live display (kansas_arm's x_display): the mode, false
   * if none yet; then row y as 0x00RRGGBB pixels (width of them), from vram
   * (another mapping of the same 4MB; nullptr: the board's own) */
  bool fb_mode(int &width, int &height) const;
  /* cursor: draw the RaDACal hardware cursor over the row (kansas_arm's
   * --display; fb_dump leaves it out) */
  void fb_row(int y, uint32_t *rgb, const uint8_t *vram = nullptr, bool cursor = false) const;
  /* a CD-ROM image on the external bus, SCSI ID 3 */
  bool attach_cdrom(const std::string &path);
  bool attach_hd(const std::string &path);
  /* --nvram: the 8KB NVRAM (Open Firmware's variables among it) from this
   * file, if it exists (else all zeros, as before), and back to it at exit
   * (nvram_save) */
  bool nvram_open(const std::string &path);
  /* the ESCC's serial ports (channel 0 = A, the modem port: Open Firmware's
   * ttya): what the Mac transmits, if set; and a byte for it to receive */
  std::function<void(int, uint8_t)> serial_out;
  void serial_in(int ch, uint8_t v);
  void nvram_save() const;
  /* Cuda's restart / power-down pseudo commands: the run stops (s->brk) and
   * the caller saves NVRAM, so a relaunch with the same --nvram is the
   * restart (Rhapsody's installer sets boot-device, then restarts) */
  bool power_request = false;
  void power_off(bool restart);

  /* after each execPPC: run the device events due (DingusPPC's
   * ppc_exec_inner / process_events).  insn = an instruction completed;
   * sync_exc = it took a synchronous exception instead */
  void after_insn(bool insn, bool sync_exc);
  /* --input: a script of host input, run between instructions (mac_board.cc,
   * input_step).  input_wake is the instruction count of the next step */
  bool input_open(const std::string &path);
  void input_step();
  uint64_t input_wake = ~0ull;
  /* live host input (kansas_arm's x_display), as the script's: an ADB key
   * code, the mouse steered to a screen point, its button */
  void host_key(uint8_t code, bool up) {
    cuda->key_event(code, up);
  }
  void host_mouse(int x, int y) {
    cuda->mouse_target(x, y);
  }
  bool host_mouse_at_target() {
    return cuda->mouse_at_target();
  }
  void host_mouse_rel(bool rel) {
    cuda->mouse_rel = rel;
  }
  void scsi_irq_delay(uint64_t ns);
  /* Curio's 53C94 is the state machine (mac_53c94.hh); before the guest runs */
  void scsi_fsm();
  bool scsi_log_open(const std::string &path);
  /* Curio's DBDMA channel is RTL (kansas dbdma_engine.sv), run through hw: the
   * caller steps curio_rtl between window records (dbdma_rtl.hh).  false: the
   * channel is active (it changes hands only when idle) */
  bool curio_dma_rtl(const dbdma_hw_t &hw);
  dbdma_rtl_t *curio_rtl = nullptr;
  /* ... and then the 53C94 with it (curio_scsi.sv, scsi_rtl.hh), after
   * curio_dma_rtl and once curio_rtl is quiet.  false: the chip is not idle */
  bool curio_scsi_rtl(const scsi_hw_t &hw);
  bool curio_idle() const;
  scsi_rtl_t *curio_scsi = nullptr;
  /* pa is a register of Curio's 53C94 or of its DMA channel, or with snd_rtl
   * of AWACS or the sound channel (8): *op is the RTL's load op for it
   * (curio_regs.sv) */
  bool curio_reg(uint32_t pa, uint32_t *op) const {
    const uint32_t off = pa - gc_base;
    if(gc_base == 0) {
      return false;
    }
    if((off >> 12) == 0x10) {
      *op = 0xc0u | ((off >> 4) & 0xf);
      return true;
    }
    if((off >> 8) == 0x80) {
      *op = 0x40u | (off & 0x1c);
      return true;
    }
    if(snd_rtl and (off >> 12) == 0x14) {
      *op = 0xe0u | ((off >> 4) & 7);
      return true;
    }
    if(snd_rtl and (off >> 8) == 0x88) {
      *op = 0x60u | (off & 0x1c);
      return true;
    }
    return false;
  }
  /* sound out (AWACS and channel 8) is RTL too (kansas gc_sound.sv), behind
   * curio_scsi: set by curio_scsi_rtl */
  bool snd_rtl = false;
  /* add n bytes of the sound stream (big-endian 16-bit stereo, as it is in
   * memory) at rate to the --snd-wav file, if one is open */
  void snd_wav_put(uint8_t *buf, uint32_t n, uint32_t rate);
  static uint32_t snd_rate(uint32_t code);
  /* ... and Grand Central's interrupt controller (gc_rtl.hh): the caller flushes
   * gc_rtl once the DMA has landed, before the next record */
  void gc_intc_rtl(const gc_hw_t &hw);
  gc_rtl_t *gc_rtl = nullptr;
  uint32_t gc_mask_dbg() const;
  uint32_t gc_events_dbg() const;
  uint32_t dbg_post_ack = 0;   /* SCSI_DBG: print this many device loads after a 53C94 ack */
  bool dbg_since_ack = false;
  uint64_t dbg_ld_n = 0;
  uint32_t dbg_ld_pa[4] = {0};
  uint64_t dbg_gc_reads = 0;   /* SCSI_DBG: GC interrupt-register reads while the 53C94 interrupt is up */
  void host_button(bool down) {
    cuda->mouse_button(down);
  }

  /* the timebase and the decrementer (DingusPPC's calc_tbr_value etc) */
  uint64_t tb_read();
  void tb_write(uint64_t mask, uint64_t v);
  uint32_t dec_read();
  void dec_write(uint32_t v);

  /* guest physical memory for DMA (RAM, the ROM and its mirrors) */
  uint8_t dma_rd8(uint32_t a);
  void dma_wr8(uint32_t a, uint8_t v);
  bool dma_writable(uint32_t a) const {
    return a < ram_size;
  }
  /* the Mac SoC testbench (top.cc KANSAS_SOC): DMA writes land in this state's
   * memory too (the checker ISS's); and what the ARM tells kansas_soc.sv --
   * Control's VRAM BAR (0: not yet set), its wide mode, and the VRAM itself
   * (kansas_soc's lane 0 serves the big-endian aperture from it) */
  state_t *dma_mirror = nullptr;
  /* ... and once the RTL runs, a DMA write to RAM goes to the testbench
   * (snooped out of the RTL's caches before it lands) instead of memory */
  std::function<void(uint32_t, uint8_t)> dma_wr_hook;
  /* outbound: a DMA engine reads [a, a + len) of RAM only once this says the
   * range is clean (snooped out of the RTL's caches since it asked); without
   * the hook, always.  And the host-input helpers' reads of guest memory (not
   * a device's: no snoop) take the coherent copy, the checker's */
  std::function<bool(uint32_t, uint32_t)> dma_rd_ready_hook;
  bool dma_rd_ready(uint32_t a, uint32_t len) {
    return not dma_rd_ready_hook or dma_rd_ready_hook(a, len);
  }
  uint8_t peek8(uint32_t a);
  uint32_t soc_vram_base() const;
  bool soc_vram_wide() const;
  uint8_t *soc_vram() const {
    return ctl_vram;
  }
  /* kansas_arm: Control's VRAM is the FPGA's DDR (kansas_soc VRAM_DDR), which
   * the core's lane 0 serves; the board keeps using it through ctl_vram */
  void use_vram(uint8_t *p);
  /* Grand Central's interrupt inputs (DingusPPC's ack_int_common) */
  void gc_irq(uint32_t bit, bool level);

  /* the timers */
  uint64_t now() const;
  void add_timer(mac_timer_t &t, uint64_t timeout, uint64_t interval, std::function<void()> cb);
  /* a callback schedules from its own timer's due time, not from now(): on
   * the board (wall-clock time, timers run between window records) now() can
   * be well past the due time, and a chain of deferred steps (bus free ->
   * arbitrate -> done) would advance one step per mac_tick instead of
   * completing on schedule.  kansas_arm only (sched_from_due): the ISS keeps
   * DingusPPC's now()-relative re-arm, so the lockstep trace diff holds */
  void add_oneshot(mac_timer_t &t, uint64_t delay, std::function<void()> cb) {
    add_timer(t, ((cb_active and sched_from_due) ? cb_time : now()) + delay, 0, cb);
  }
  void cancel_timer(mac_timer_t &t);

private:
  state_t *s;
  mac_cuda_t *cuda;
  FILE *input_fp = nullptr;
  std::deque<std::string> input_pending;   /* click/dclick expansions */
  bool input_moving = false;
  uint64_t input_move_deadline = 0;

  /* the event scheduler */
  std::vector<mac_timer_t *> queue;
  bool cb_active = false;
  uint64_t cb_time = 0;   /* the due time of the timer whose callback is running */
public:
  bool sched_from_due = false;
private:
  bool exec_timer = false;
  uint64_t max_cycles = 0;
public:
  /* the guest time of one instruction, 1 << icnt_shift ns (DingusPPC's
   * icnt_factor, 4 by default: 62.5 MIPS).  Rhapsody calibrates the timebase
   * against VIA timer 1 over a 1.25M-iteration loop (DetermineClockSpeeds);
   * at 16 ns per instruction that is 180 ms, the 16-bit VIA count wraps, and
   * the kernel concludes a ~16x faster timebase -- every timeout runs ~16x
   * long.  2 (4 ns, a ~250 MHz 604e) keeps the loop under one VIA wrap */
  uint32_t icnt_shift = 4;
private:
  mac_timer_t event_timer;   /* the 11ms host event poll */
  mac_timer_t *top() const;
  uint64_t process_timers();
  uint64_t process_events();

  /* TB / DEC */
  uint64_t tb_wr_value = 0, tb_wr_ts = 0;
  uint32_t dec_wr_value = 0, dec_spr = 0xffffffffu;
  uint64_t dec_wr_ts = 0;
  mac_timer_t dec_timer;
  void update_dec(bool stamp, uint32_t oldv, uint32_t newv);
  void dec_fire();

  /* Hammerhead */
  uint8_t hh_arb_config = 0;
  uint16_t hh_bank_base[26] = {0};
  uint64_t hh_ld(uint32_t off, uint32_t size);
  void hh_st(uint32_t off, uint32_t size, uint64_t v);

  /* a Bandit-style host bridge (DingusPPC's BanditHost): CONFIG_ADDR /
   * CONFIG_DATA in a 16MB window.  Bandit (PCI bus 1, 0xf2000000) has itself
   * (device 11) and Grand Central (16); Chaos (the video bus, 0xf0000000)
   * has Control (11) */
  struct pci_host_t {
    uint32_t base;
    uint32_t config_addr = 0;
    mac_pci_dev_t *dev[32] = {nullptr};
  };
  pci_host_t bandit{0xf2000000u}, chaos{0xf0000000u};
  uint32_t gc_base = 0;   /* Grand Central's BAR 0: 0 until the ROM maps it */
  /* Grand Central board register 1: PRSNT pulled up, no factory test, video
   * out, fast SCSI.  load_rom sets 0x0800 for the Apple Network Server ROM:
   * its Open Firmware goes little-endian when that bit is clear (an ANS strap,
   * by what the ROM does; not checked on hardware). */
  uint16_t board_reg1 = 0xc13f;
  /* the Apple Network Server (load_rom): no Chaos/Control video bus at
   * 0xf0000000 and a second PCI bridge (Hammerhead MOTHERBOARD_ID); with VCI0
   * reported, its OF runs install-kaos, whose FCode the ANS ROM lacks, and the
   * failed load leaves the config words compiled into the half-made node */
  bool ans = false;
  uint8_t s66_clut[256][3] = {{0}};
  mac_pci_dev_t bandit_dev, gc_dev, control_dev;
  pci_card_t *card = nullptr;
  /* Control (mac_control.cc, DingusPPC's ControlVideo): 4MB of VRAM in both
   * banks, an AppleVision 1710 (sense 6 / 0x2b), the RaDACal DAC on IOBus 1 */
  uint8_t *ctl_vram = nullptr;
  bool ctl_vram_owned = true;
  uint32_t ctl_io_base = 0, ctl_regs_base = 0, ctl_vram_base = 0;
  uint32_t ctl_swatch_ctrl = 0, ctl_clock_divider = 0, ctl_row_words = 0, ctl_fb_base = 0;
  bool ctl_display_enabled = false;
  uint16_t ctl_swatch[16] = {0};
  uint16_t ctl_cnt_tst = 0;
  int ctl_strobe = 0;
  uint8_t ctl_cur_mon_id = 0, ctl_mon_sense = 0;
  uint16_t ctl_enables = 0;
  uint8_t ctl_int_enable = 0, ctl_int_status = 0;
  mac_timer_t ctl_refresh_timer, ctl_vbl_end_timer;
  uint32_t ctl_palette[256] = {0};
  uint8_t dac_addr = 0, dac_cr = 0, dac_dbl_buf_cr = 0, dac_tst_cr = 0, dac_pll_cr = 0;
  uint8_t dac_comp = 0, dac_clut_color[3] = {0};
  uint8_t dac_clk_m[2] = {0}, dac_clk_pn[2] = {0};
  uint16_t dac_cursor_xpos = 0;
  uint32_t dac_cursor_clut[8] = {0};
  void ctl_bar(int n);
  uint32_t ctl_ld(uint32_t pa, uint32_t size);
  void ctl_st(uint32_t pa, uint32_t size, uint32_t v);
  uint32_t ctl_vram_ld(uint32_t off, uint32_t size);
  void ctl_vram_st(uint32_t off, uint32_t size, uint32_t v);
  void ctl_enable_display();
  void ctl_stop_refresh();
  void ctl_vbl(bool level);
  /* the mode as enable_display last set it, for fb_dump */
  int ctl_width = 0, ctl_height = 0, ctl_pitch = 0, ctl_depth = 0;
  uint16_t dac_ld(uint32_t a);
  void dac_st(uint32_t a, uint16_t v);
  int dac_pix_width() const {
    return 1 << (((dac_cr >> 2) & 3) + 3);
  }
  int dac_clock_div() const {
    return 1 << (((dac_cr >> 6) + 1) & 3);
  }
  uint64_t pci_host_ld(pci_host_t &h, uint32_t off, uint32_t size);
  void pci_host_st(pci_host_t &h, uint32_t off, uint32_t size, uint64_t v);
  mac_pci_dev_t *pci_cfg_dev(pci_host_t &h, uint32_t &reg);
  /* Sixty6 (IOBus 2): only its registers' values */
  uint8_t s66_clut_addr = 0, s66_comp = 0, s66_control_addr = 0;
  uint8_t s66_regs[256] = {0};
  uint16_t s66_ld(uint32_t a);
  void s66_st(uint32_t a, uint16_t v);
  /* Grand Central: the interrupt controller (not yet wired to the CPU), the
   * NVRAM (8KB, 32 bytes per page of its high address register) */
  uint32_t gc_int_events = 0, gc_int_mask = 0, gc_int_levels = 0;
  bool gc_cpu_int_latch = false;
  void gc_sync();
  void gc_signal_cpu_int();
  void gc_clear_cpu_int();
  /* sound out: DMA channel 8 into AWACS (the Screamer's registers), drained
   * every 10ms while it runs (DingusPPC's deterministic sound server) */
  mac_dbdma_t *snd_out_dma;
  uint32_t awacs_snd_ctrl = 0, awacs_codec_ctrl = 0, awacs_clip = 0, awacs_byte_swap = 0;
  uint32_t awacs_frame_count = 0;
  uint16_t awacs_shadow[8] = {0};
  uint32_t snd_cur_rate = 0, snd_out_rate = 0;
  bool snd_out_ready = false;
  mac_timer_t snd_poll_timer;
  uint32_t awacs_ld(uint32_t off);
  void awacs_st(uint32_t off, uint32_t v);
  void snd_out_start();
  void snd_out_stop();
  void snd_drain();
  /* --snd-wav: the samples taken, as a .wav (16-bit stereo; the rate is the
   * stream's first) */
  FILE *snd_wav = nullptr;
  uint32_t snd_wav_rate = 0;
  uint64_t snd_wav_bytes = 0;
  uint32_t snd_acc = 0;          /* --snd-paced: frames owed x 100 */
  void snd_wav_header();
public:
  /* --snd-paced: each 10ms tick takes rate / 100 frames (4 bytes each), as the
   * RTL sink (kansas gc_sound.sv), not the whole queue (DingusPPC's server) */
  bool snd_paced = false;
  bool snd_wav_open(const std::string &path);
  void snd_wav_close();
private:
  uint16_t nvram_addr_hi = 0;
  uint8_t nvram[8192] = {0};
  std::string nvram_path;
  uint64_t gc_ld(uint32_t off, uint32_t size);
  void gc_st(uint32_t off, uint32_t size, uint64_t v);

  /* SCSI: Curio's 53C94 on the external bus (DMA channel 0), MESH on the
   * empty internal one (channel 10) */
  scsi_bus_t *scsi_curio_bus, *scsi_mesh_bus;
  scsi_chip_t *curio;
  mesh_t *mesh;
  mac_dbdma_t *curio_dma, *mesh_dma;
  scsi_disk_t *cdrom = nullptr;
  scsi_disk_t *hd = nullptr;
  /* SWIM3 (subdevice 5, DMA channel 1): no floppy */
  mac_swim3_t *swim3;
  mac_escc_t *escc;
  mac_dbdma_t *floppy_dma;
  /* MACE Ethernet: registers only (mac_mace.hh); DMA channels 2 (transmit), 3 (receive) */
  mac_mace_t *mace;
  mac_dbdma_t *enet_tx_dma, *enet_rx_dma;

  /* device accesses by region, [region][0 load, 1 store], for sizing the
   * SoC's ARM window (report()); a doubleword counts once */
  enum {
    ACC_VRAM, ACC_VRAM_LE, ACC_CTL, ACC_HH, ACC_GC_INT, ACC_DBDMA, ACC_GC_DEV,
    ACC_BANDIT = ACC_GC_DEV + 16, ACC_CHAOS, ACC_CARD, ACC_UNMAPPED, ACC_N
  };
  uint64_t n_acc[ACC_N][2] = {};
  int acc_region(uint32_t pa) const;

  /* unmapped / not yet modeled accesses */
  uint64_t n_unknown = 0;
  /* AWACS or sound-channel accesses that are not one word at a register's
   * start: the RTL (kansas gc_sound.sv) decodes only those */
  uint64_t n_snd_odd = 0;
  void snd_acc_check(uint32_t off, uint32_t size) {
    const bool awacs = (off & 0x1f000u) == 0x14000u;
    const bool ch8 = (off & 0x1ff00u) == 0x8800u;
    if((awacs and (size != 4 or (off & 0xfu) != 0)) or (ch8 and (size != 4 or (off & 3u) != 0))) {
      ++n_snd_odd;
    }
  }
  void unknown(const char *what, uint32_t pa, uint32_t size, uint64_t v);
};

#endif
