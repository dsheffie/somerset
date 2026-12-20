#ifndef __MAC_53C94_HH__
#define __MAC_53C94_HH__

#include "mac_scsi.hh"

/* Curio's 53C94 as an explicit state machine (MAME ncr53c90.cpp's structure):
 * the reference for the RTL one.  ppc_iss --scsi-fsm; sc53c94_t (mac_scsi.cc)
 * is the other model.  Initiator only.  Data moves in beats of up to the 16
 * byte FIFO rather than a byte per REQ/ACK, the counts exact to the byte.
 *
 * Everything the chip needs of a target goes through scsi_port_t, which is
 * what the ARM's mailbox will provide in hardware. */
class scsi_port_t {
public:
  scsi_port_t(scsi_bus_t *bus, int my_id) : bus(bus), my_id(my_id) {}
  /* a target is connected and asks for a transfer in phase() */
  bool req();
  int phase() const {
    return bus->current_phase();
  }
  /* how many bytes it gives or takes now; take and give move at most that many */
  int avail();
  int take(uint8_t *dst, int n);
  int give(const uint8_t *src, int n);
  /* it has the CDB and has not said what comes next */
  bool deciding() const {
    return taken and phase() == PH_COMMAND and last_phase == PH_COMMAND;
  }
  void atn(bool on);
  /* the initiator drops the ACK it held on a MESSAGE IN byte */
  void ack();
  /* the target reads its message or CDB out of this (scsi_phys_dev_t::xfer_data) */
  int pull(uint8_t *dst, int n);
  void connected();

private:
  scsi_bus_t *bus;
  int my_id;
  uint8_t buf[16] = {0};
  int len = 0, rd = 0;     /* the message or CDB so far */
  bool taken = false;      /* the target has it and has not changed phase yet */
  bool ack_held = false;
  int last_phase = PH_BUS_FREE;
  int need() const;
};

class ncr53c94_t : public scsi_chip_t {
public:
  ncr53c94_t(mac_board_t *b, scsi_bus_t *bus_obj, uint32_t irq_bit);
  uint8_t read(uint8_t reg) override;
  void write(uint8_t reg, uint8_t v) override;
  void notify(int notif, int param) override;
  void process_command() override {}
  int send_data(uint8_t *dst, int count) override {
    return port.pull(dst, count);
  }
  int xfer_from(uint8_t *buf, int len) override;
  int xfer_to(uint8_t *buf, int len) override;
  int dma_max() const override {
    return FIFO_SZ;
  }

private:
  enum state_t {
    IDLE,
    BUS_RESET,       /* RST asserted */
    ARB_WAIT_FREE, ARB, ARB_WON,
    SEL_WAIT,        /* SEL asserted: an answer or the timeout */
    SEL_MSG,         /* connected: send the message bytes */
    SEL_CDB,         /* send the CDB until the phase changes */
    XFER, XFER_DRAIN,
    PAD, PAD_END,
    CPL_STATUS, CPL_MSG,
    ACCEPT_WAIT,     /* Message Accepted: the next REQ or bus free */
  };
  enum dma_dir_t { DMA_NONE, DMA_IN, DMA_OUT };
  static const int FIFO_SZ = 16;
  scsi_port_t port;
  uint32_t irq_bit;
  mac_timer_t timer;
  state_t state = IDLE;
  bool initiator = false;      /* connected */
  uint8_t command[2] = {0};
  int n_command = 0;
  bool need_nop = false;       /* after Reset Device */
  uint8_t fifo[FIFO_SZ] = {0};
  int n_fifo = 0;
  uint32_t tcount = 0, tcounter = 0;
  bool dma_command = false;
  dma_dir_t dma_dir = DMA_NONE;
  int xfr_phase = 0;
  bool xfer_moved = false;     /* XFER: this command has moved a byte */
  int n_msg = 0;               /* SEL_MSG: message bytes still to send */
  uint8_t status = 0, istatus = 0, seq = 0, seq_held = 0;
  uint8_t dest_id = 0, sel_timeout = 0, sync_period = 5, sync_offset = 0, clock_conv = 2;
  uint8_t config1 = 7, config2 = 0, config3 = 0, config4 = 0;
  bool latched = false;
  uint8_t phase_latch = 0;
  bool irq = false, drq = false;

  void step();
  void step_xfer();
  void wait(uint64_t ns);
  void kick();
  void write_command(uint8_t cmd);
  void start_command();
  void pop_command();
  bool valid(uint8_t cmd) const;
  void complete(uint8_t why);
  void disconnected();
  void reset_chip();
  void set_seq(uint8_t s) {
    seq = seq_held = s;
  }
  void load_tcounter();
  void count(int n);
  uint8_t live_phase();
  void push(const uint8_t *src, int n);
  void pop(int n);
  void fill_by_dma();
  void drain_by_dma();
  void update_irq();
  void update_drq();
};

#endif
