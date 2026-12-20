#ifndef __MAC_SCSI_HH__
#define __MAC_SCSI_HH__

#include <cstdint>
#include <cstdio>
#include <functional>
#include <map>
#include <string>
#include "mac_board.hh"

/* ppc_iss --mac: DingusPPC's SCSI stack, ported as is so the guest sees the
 * same thing at the same instruction: the bus (ScsiBus), a target's physical
 * layer (ScsiPhysDevice), the CD-ROM (ScsiCdrom with ScsiCdromCmds,
 * ScsiBlockCmds, ScsiCommonCmds, CdromDrive and BlockStorageDevice folded into
 * one class), and the two controllers of the 8600: Curio's 53C94 (the external
 * bus, Grand Central subdevice 0) and MESH (the internal bus, subdevice 8,
 * with the sequencer of ScsiBusController).  The timer delays are
 * DingusPPC's. */

enum {
  SCSI_CTRL_IO  = 1 << 0,
  SCSI_CTRL_CD  = 1 << 1,
  SCSI_CTRL_MSG = 1 << 2,
  SCSI_CTRL_ATN = 1 << 3,
  SCSI_CTRL_ACK = 1 << 4,
  SCSI_CTRL_REQ = 1 << 5,
  SCSI_CTRL_SEL = 1 << 13,
  SCSI_CTRL_BSY = 1 << 14,
  SCSI_CTRL_RST = 1 << 15,
};

enum scsi_phase_t : int {
  PH_BUS_FREE = 0, PH_ARBITRATION, PH_SELECTION, PH_RESELECTION, PH_COMMAND,
  PH_DATA_IN, PH_DATA_OUT, PH_STATUS, PH_MESSAGE_IN, PH_MESSAGE_OUT, PH_RESET,
};

enum scsi_notif_t : int {
  CONFIRM_SEL = 1,
  BUS_PHASE_CHANGE,
};

static const uint64_t BUS_SETTLE_DELAY = 400;
static const uint64_t BUS_FREE_DELAY   = 800;
static const uint64_t BUS_CLEAR_DELAY  = 800;
static const uint64_t ARB_DELAY        = 2400;
static const uint64_t SEL_TIME_OUT     = 250000000;
static const int SCSI_MAX_DEVS = 8;

class scsi_bus_t;

/* the other end of a DBDMA channel (DingusPPC's DmaDevice): xfer_from fills
 * buf (an INPUT command), xfer_to takes it (OUTPUT); both return what
 * DingusPPC's return */
class mac_dma_dev_t {
public:
  virtual ~mac_dma_dev_t() {}
  virtual int xfer_from(uint8_t *buf, int len) {
    (void)buf;
    return len;
  }
  virtual int xfer_to(uint8_t *buf, int len) {
    (void)buf;
    return len;
  }
  /* the most it moves at a time: the channel offers no more */
  virtual int dma_max() const {
    return 1 << 24;
  }
};

/* ScsiPhysDevice (and ScsiPhysInterface) */
class scsi_phys_dev_t {
public:
  scsi_phys_dev_t(mac_board_t *b, int id) : board(b), scsi_id(id) {}
  virtual ~scsi_phys_dev_t() {}
  void set_bus(scsi_bus_t *b) {
    bus = b;
  }
  virtual void notify(int notif, int param);
  virtual void next_step();
  virtual void prepare_xfer();
  virtual void switch_phase(int new_phase);
  virtual bool allow_phase_change();
  virtual bool has_data() {
    return data_size != 0;
  }
  /* bytes it gives (DATA IN) or takes (DATA OUT) before it needs its image */
  int gives() const {
    return data_size;
  }
  int wants() const {
    return incoming_size - data_size;
  }
  virtual int xfer_data();
  virtual int send_data(uint8_t *dst, int count);
  virtual int rcv_data(const uint8_t *src, int count);
  virtual void process_command() = 0;
  virtual void process_message();
  /* the block device's read_more_data / write_more_data */
  virtual bool read_more_data(int *dsize, uint8_t **dptr) {
    (void)dsize;
    (void)dptr;
    return false;
  }
  virtual bool write_more_data(int *dsize, uint8_t **dptr) {
    (void)dsize;
    (void)dptr;
    return false;
  }

protected:
  mac_board_t *board;
  uint8_t cmd_buf[16] = {0};
  uint8_t msg_buf[16] = {0};
  int scsi_id;
  int initiator_id = 0;
  int cur_phase = PH_BUS_FREE;
  uint8_t *data_ptr = nullptr;
  uint8_t *buf_ptr = nullptr;   /* set_buffer */
  int xfer_len = 0;
  int data_size = 0;
  int incoming_size = 0;
  uint8_t status = 0;
  bool eject_allowed = true;
  bool last_selection_has_attention = false;
  uint8_t last_selection_message = 0;
  scsi_bus_t *bus = nullptr;
  int *seq_steps = nullptr;
  std::function<void()> post_xfer_action;
  mac_timer_t bus_settle_timer;
};

/* ScsiBus */
class scsi_bus_t {
public:
  void register_device(int id, scsi_phys_dev_t *d);
  int current_phase() const {
    return cur_phase;
  }
  int get_initiator_id() const {
    return initiator_id;
  }
  void assert_ctrl_line(int id, uint16_t mask);
  void release_ctrl_line(int id, uint16_t mask);
  void release_ctrl_lines(int id) {
    release_ctrl_line(id, 0xffff);
  }
  uint16_t test_ctrl_lines(uint16_t mask);
  uint8_t get_data_lines() const {
    return data_lines;
  }
  int switch_phase(int id, int new_phase);
  bool begin_arbitration(int id);
  bool end_arbitration(int id);
  bool begin_selection(int init_id, int targ_id, bool atn);
  void confirm_selection(int targ_id);
  bool end_selection(int init_id, int targ_id) {
    (void)init_id;
    return target_id == targ_id;
  }
  void disconnect(int dev_id);
  bool pull_data(int id, uint8_t *dst, int size);
  bool push_data(int id, const uint8_t *src, int size);
  int target_xfer_data();
  /* the IDs a device answers, but for id's own */
  uint8_t present(int id) const {
    uint8_t m = 0;
    for(int i = 0; i < SCSI_MAX_DEVS; i++) {
      m |= static_cast<uint8_t>(((devices[i] != nullptr) and (i != id)) ? (1 << i) : 0);
    }
    return m;
  }
  scsi_phys_dev_t *target() {
    return devices[target_id];
  }
  void target_next_step();
  /* the last TRACE_N bus events, always on: read with gdb (p bus->trace_buf,
   * trace_pos) when a disk wedges.  kind: 'P' phase (a = new phase),
   * 'A' arbitration, 'S' select (a = target), 'C' selection confirmed,
   * 'D' disconnect (a = new phase), 'K' 53C94 command (a = opcode),
   * 'I' 53C94 irq (a = level, b = int_status) */
  struct trace_t {
    uint32_t seq;
    char kind;
    int8_t id;
    uint8_t a, b;
  };
  static const int TRACE_N = 256;
  trace_t trace_buf[TRACE_N] = {};
  uint32_t trace_pos = 0;
  /* the first bus reset that finds the bus held prints the ring (stderr):
   * the history before the driver's recovery overwrites it */
  bool trace_frozen = false;
  void freeze_trace() {
    if(trace_frozen) {
      return;
    }
    trace_frozen = true;
    fprintf(stderr, "MAC: SCSI bus reset with the bus held: last %d bus events\n", TRACE_N);
    for(uint32_t i = trace_pos > TRACE_N ? trace_pos - TRACE_N : 0; i < trace_pos; i++) {
      const trace_t &e = trace_buf[i % TRACE_N];
      fprintf(stderr, "MAC: SCSI trace %u %c id %d a %02x b %02x\n", e.seq, e.kind, e.id, e.a, e.b);
    }
  }
  /* --scsi-log: what the driver and the chip did, one line each, the guest
   * time (ns) first.  R / W register value, I interrupt level, Q DREQ level,
   * D / U bytes by DMA to / from memory, X id CDB, C DBDMA register value */
  FILE *log = nullptr;
  void log_ev(uint64_t t, char kind, uint32_t a, uint32_t b) {
    if(log) {
      fprintf(log, "%llu %c %x %x\n", static_cast<unsigned long long>(t), kind, a, b);
    }
  }
  void trace(char kind, int id, uint8_t a, uint8_t b) {
    trace_buf[trace_pos % TRACE_N] = {trace_pos, kind, static_cast<int8_t>(id), a, b};
    trace_pos++;
  }

private:
  scsi_phys_dev_t *devices[SCSI_MAX_DEVS] = {nullptr};
  uint16_t dev_ctrl_lines[SCSI_MAX_DEVS] = {0};
  uint16_t ctrl_lines = 0;
  int cur_phase = PH_BUS_FREE;
  int arb_winner_id = -1;
  int initiator_id = -1;
  int target_id = -1;
  uint8_t data_lines = 0;
  void change_bus_phase(int init_id);
};

/* ScsiCdrom (a SONY CDU-8003A reading a 2048 byte/block image) or, with hd,
 * ScsiHardDisk (DingusPPC's "QUANTUM Emulated Disk": 512 byte blocks,
 * writable).  One class: they share ScsiBlockCmds and ScsiCommonCmds. */
class scsi_disk_t : public scsi_phys_dev_t {
public:
  scsi_disk_t(mac_board_t *b, int id, bool hd);
  ~scsi_disk_t();
  bool insert_image(const std::string &path);
  void process_command() override;
  bool read_more_data(int *dsize, uint8_t **dptr) override;
  bool write_more_data(int *dsize, uint8_t **dptr) override;

private:
  uint8_t data_buf[2048] = {0};
  /* ScsiCommonCmds */
  uint8_t sense_key = 0, asc = 0, ascq = 0;
  bool field_ptr_valid = false, bit_ptr_valid = false, is_cdb_err = false;
  uint8_t bit_ptr = 0;
  uint16_t field_ptr = 0;
  /* CdromDrive / BlockStorageDevice */
  const bool hd;
  /* the CD's logical block size: MODE SELECT's block descriptor sets it (512 or 2048) */
  uint32_t BLOCK_SIZE, CACHE_BLOCKS;
  FILE *img = nullptr;
  uint64_t size_bytes = 0, size_blocks = 0, cur_fpos = 0;
  uint32_t remain_size = 0, write_size = 0;
  mac_timer_t phase_switch_timer;
  uint8_t *cache = nullptr;
  struct track_t {
    uint8_t trk_num, adr_ctrl;
    uint32_t start_lba;
  };
  track_t tracks[100] = {};
  int num_tracks = 0;
  uint8_t drive_locked = 0;
  bool media_change_pending = false;
  uint16_t cur_rd_speed = 706;
  bool medium_present() const {
    return img != nullptr;
  }
  void fill_cache(int nblocks);
  int read_begin(int nblocks);
  int read_more();
  int write_begin(int nblocks);
  int write_more();
  void write_cache();
  void set_status(uint8_t st) {
    status = st;
  }
  /* the command handlers */
  void cdrom_cmds();
  void block_cmds();
  void common_cmds();
  int verify_cdb();
  bool ready_for_command(bool force_check = false);
  int test_unit_ready();
  int inquiry();
  int request_sense();
  int mode_sense();
  int read_toc();
  int read();
  int write();
  int format_unit();
  int read_buffer();
  int start_stop_unit();
  int read_capacity();
  int get_one_page(uint8_t ctrl, uint8_t page, uint8_t subpage, uint8_t *out, int avail);
  int get_page(uint8_t page, uint8_t ctrl, uint8_t subpage, uint8_t *out, int avail);
  uint8_t get_lun();
  uint32_t get_xfer_len();
  uint32_t get_lba();
  void reset_sense();
  void invalid_lun();
  void invalid_cdb();
  void invalid_command();
  void illegal_request(uint8_t a, uint8_t aq, bool is_cdb = true);
  void set_field_pointer(uint16_t fp) {
    field_ptr = fp;
    field_ptr_valid = true;
  }
  void set_bit_pointer(uint8_t bp) {
    bit_ptr = bp;
    bit_ptr_valid = true;
  }
};

/* what the board holds as Curio's SCSI cell: sc53c94_t or ncr53c94_t
 * (mac_53c94.hh).  drq_cb: the DMA request into its channel's status */
class scsi_chip_t : public scsi_phys_dev_t, public mac_dma_dev_t {
public:
  scsi_chip_t(mac_board_t *b, int id) : scsi_phys_dev_t(b, id) {}
  virtual uint8_t read(uint8_t reg) = 0;
  virtual void write(uint8_t reg, uint8_t v) = 0;
  /* nothing under way, no interrupt: what to write to another one for it to go on */
  virtual bool idle_regs(std::vector<std::pair<uint8_t, uint8_t>> *) const {
    return false;
  }
  std::function<void(uint8_t)> drq_cb;
  mac_dma_chan_t *channel = nullptr;
  /* debug: hold a rising interrupt this long (ns), as a slow bus would (the
   * NeXTSTEP ESP deadlock came from an interrupt a few us late); sc53c94_t only */
  uint64_t irq_delay_ns = 0;
};

/* Sc53C94: Curio's SCSI cell.  irq: Grand Central's SCSI_CURIO input */
class sc53c94_t : public scsi_chip_t {
public:
  sc53c94_t(mac_board_t *b, scsi_bus_t *bus_obj, uint32_t irq_bit);
  uint8_t read(uint8_t reg) override;
  void write(uint8_t reg, uint8_t v) override;
  void notify(int notif, int param) override;
  bool has_data() override {
    return data_fifo_pos != 0;
  }
  int send_data(uint8_t *dst, int count) override;
  void process_command() override {}
  int xfer_from(uint8_t *buf, int len) override;
  int xfer_to(uint8_t *buf, int len) override;
  bool idle_regs(std::vector<std::pair<uint8_t, uint8_t>> *r) const override {
    if(cmd_fifo_pos or irq or int_status or my_timer.active or
       seq_timer.active or irq_hold_timer.active) {
      return false;
    }
    *r = {{0, static_cast<uint8_t>(set_xfer_count)}, {1, static_cast<uint8_t>(set_xfer_count >> 8)}, {4, target_id},
	  {5, sel_timeout}, {6, sync_period}, {7, sync_offset}, {8, static_cast<uint8_t>(config1 | 7)}, {9, clk_factor},
	  {0xb, config2}, {0xc, config3}, {0xd, config4}};
    for(int i = 0; i < data_fifo_pos; i++) {
      r->push_back({2, data_fifo[i]});
    }
    if(on_reset) {
      r->insert(r->begin(), {3, 0x02});   /* Reset Device: it waits for a NOP */
    }
    return true;
  }

private:
  struct seq_desc_t {
    int step_num, expected_phase, next_state, status;
  };
  static const int DATA_FIFO_MAX = 16;
  uint32_t irq_bit;
  uint8_t chip_id = 12, my_bus_id = 7;
  mac_timer_t my_timer, seq_timer, irq_hold_timer;
  uint8_t cmd_fifo[2] = {0};
  uint8_t data_fifo[DATA_FIFO_MAX] = {0};
  int cmd_fifo_pos = 0, data_fifo_pos = 0, bytes_out = 0;
  bool on_reset = false;
  uint32_t xfer_count = 0, set_xfer_count = 0;
  uint8_t status53 = 0, target_id = 0, int_status = 0, seq_step = 0;
  uint8_t sel_timeout = 0, sync_period = 5, sync_offset = 0, clk_factor = 0;
  uint8_t config1 = 0, config2 = 0, config3 = 0, config4 = 0;
  bool phase_latch_closed = false;
  uint8_t phase_latch = 0;
  uint32_t cur_state = 0, next_state = 0;
  const seq_desc_t *cmd_steps = nullptr;
  bool is_initiator = false;
  uint8_t cur_cmd = 0;
  bool is_dma_cmd = false, is_dma_xfer = false;
  int cur_bus_phase = 0;
  uint8_t cur_step = 0;
  uint8_t irq = 0;
  uint64_t dbg_irq_at = 0, dbg_first_poll = 0, dbg_polls = 0, dbg_other = 0;   /* SCSI_DBG */
  void reset_device();
  void update_command_reg(uint8_t cmd);
  void update_phase_latch();
  void exec_command();
  void exec_next_command();
  void fifo_push(uint8_t d);
  uint8_t fifo_pop();
  void sequencer();
  void seq_defer_state(uint64_t delay_ns);
  bool rcv_data53();
  void update_irq();
  void set_irq_line(uint8_t new_irq);
};

/* ScsiBusController + MeshController (TNT: chip id 0xe2) */
class mesh_t : public scsi_phys_dev_t, public mac_dma_dev_t {
public:
  mesh_t(mac_board_t *b, scsi_bus_t *bus_obj, uint32_t irq_bit);
  uint8_t read(uint8_t reg);
  void write(uint8_t reg, uint8_t v);
  void notify(int notif, int param) override;
  bool has_data() override {
    return false;
  }
  int send_data(uint8_t *dst, int count) override;
  void process_command() override {}
  int xfer_from(uint8_t *buf, int len) override;

private:
  static const int DATA_FIFO_DEPTH = 16;
  uint32_t irq_bit;
  uint8_t chip_id = 0xe2;
  uint8_t src_id = 7, dst_id = 0;
  bool is_dma_cmd = false, is_initiator = true, assert_atn = false;
  int fifo_pos = 0, to_xfer = 0;
  uint32_t xfer_count = 0;
  uint8_t data_fifo[DATA_FIFO_DEPTH] = {0};
  mac_timer_t seq_timer;
  uint32_t cur_state = 0, next_state = 0;
  int cur_bus_phase = 0;
  uint8_t irq = 0, int_mask = 0, int_stat = 0;
  uint8_t sync_params = 0, cur_cmd = 0, exception = 0;
  uint16_t bus_stat = 0;
  bool check_parity = true;
  void reset(bool hard);
  void perform_command(uint8_t cmd);
  void update_bus_status(uint16_t new_stat);
  void step_completed();
  void report_error(int error);
  void sequencer();
  void seq_defer_state(uint64_t delay_ns);
  bool rcv_data_ctl();
  void update_irq();
  void fifo_push(uint8_t d);
  uint8_t fifo_pop();
};

#endif
