#ifndef __SCSI_RTL_HH__
#define __SCSI_RTL_HH__
/* scsi_rtl.hh: the ARM side of Curio's SCSI when the 53C94 and its DBDMA channel
 * are RTL (kansas rtl/curio_scsi.sv): one source for kansas_arm, the unit test
 * (tb/scsi_tb.cc) and the kansas_core testbench.  It is device 7 of the board's
 * SCSI bus, where the chip model would be, and does two things:
 *
 *   the targets: the chip asks (req: select, the next phase, bus reset) and
 *   gets {phase, count} back, the bytes in the staging buffers.  The bus and
 *   the targets are the model's, behind the model's own scsi_port_t.
 *
 *   the register accesses that came through the window: they go into the same
 *   queue as the CPU's direct ones.  A store is in the RTL's queue before its
 *   record is consumed, so no direct access passes it.  While that queue is not
 *   quiet() the next record waits and the CPU's held load is NACKed, as for
 *   dbdma_rtl.hh: a queued store may be waiting for the engine, and the engine
 *   for a snoop (kansas formal/curio_mmio.m, BUG_NO_NACK).  Then a load of a
 *   register is prepare()d, and its record served once busy() is false; from
 *   prepare() on it must not be NACKed (win_hold), since the read has happened.
 *
 * It also does the channel's LOAD/STORE_QUAD of a device register.
 *
 * With snd (kansas gc_sound.sv), AWACS and the sound channel (8) are the RTL's
 * as well, on the same queue: op bit 5 marks them (curio_regs.sv). */
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <algorithm>
#include <deque>
#include <functional>
#include "mac_board.hh"
#include "mac_scsi.hh"
#include "mac_53c94.hh"
#include "win_service.h"

struct scsi_hw_t {
  std::function<void(uint32_t, uint32_t)> cmd;   /* (data, cmd): data first */
  std::function<uint32_t()> ack;                 /* {7'd0, the queue is empty, seq} */
  std::function<uint32_t()> ack_data;
  std::function<uint32_t()> req;
  std::function<void(uint32_t)> ans;
  std::function<void(uint32_t)> ctl;             /* {snd, hw, present[7:0]} */
  std::function<uint32_t(int)> stat;             /* the engine's stat0 .. stat5 */
  uint8_t *in = nullptr, *out = nullptr;         /* the staging buffers */
  bool snd = false;                              /* sound out too, if its channel is idle */
};

class scsi_rtl_t : public scsi_chip_t {
public:
  scsi_rtl_t(mac_board_t *b, scsi_bus_t *bus_obj, const scsi_hw_t &hw, bool snd)
    : scsi_chip_t(b, 7), port(bus_obj, 7), hw(hw) {
    bus_obj->register_device(7, this);
    req_seq = hw.req() >> 24;
    seq = quad_seq = hw.stat(0) >> 8;   /* (the engine's last op, if the ARM ran it before) */
    hw.ctl((snd ? 0x200u : 0u) | 0x100u | bus_obj->present(7));
  }

  /* ---- the guest's registers, from the window ---- */
  uint8_t read(uint8_t reg) override {
    return static_cast<uint8_t>(loaded(0xc0u | reg));
  }
  void write(uint8_t reg, uint8_t v) override {
    put(0x80u | reg, v);
  }
  uint32_t reg_read(uint32_t off, uint32_t size) {
    return dbdma_reg_lanes(loaded(0x40u | (off & 0x1c)), off, size);
  }
  void reg_write(uint32_t off, uint32_t size, uint32_t v) {
    if(size != 4 or off > 0x18) {
      fprintf(stderr, "MAC: DBDMA %u byte write of register %02x\n", size, off);
      return;
    }
    put(off, __builtin_bswap32(v));
  }
  /* sound out: AWACS's registers (a word every 16 bytes; v as awacs_st gets
   * it, and as awacs_ld returns it) and the sound channel's */
  uint32_t awacs_read(uint32_t off) {
    return __builtin_bswap32(loaded(0xe0u | ((off >> 4) & 7)));
  }
  void awacs_write(uint32_t off, uint32_t v) {
    if((off & 0xf) != 0 or (off >> 4) > 5) {
      fprintf(stderr, "MAC: AWACS store of register %02x\n", off);
      return;
    }
    put(0xa0u | (off >> 4), __builtin_bswap32(v));
  }
  uint32_t snd_reg_read(uint32_t off, uint32_t size) {
    return dbdma_reg_lanes(loaded(0x60u | (off & 0x1c)), off, size);
  }
  void snd_reg_write(uint32_t off, uint32_t size, uint32_t v) {
    if(size != 4 or off > 0x18) {
      fprintf(stderr, "MAC: DBDMA %u byte write of sound register %02x\n", size, off);
      return;
    }
    put(0x20u | off, __builtin_bswap32(v));
  }
  /* the model's idle sound channel goes on in the RTL */
  void snd_handoff(const mac_dbdma_t::regs_t &ch) {
    put(0x2c, ch.cmd_ptr);
    put(0x30, ch.int_select);
    put(0x34, ch.branch_select);
    put(0x38, ch.wait_select);
  }
  /* op: the load op of the register (mac_board_t::curio_reg) */
  void prepare(uint32_t op) {
    if(op != prepared) {
      prepared = op;
      put(op, 0);
    }
  }

  /* ---- the main loop ---- */
  bool busy() const {
    return issued or not q.empty();
  }
  /* every store, the CPU's direct ones too, has taken effect */
  bool quiet() const {
    return not busy() and ((hw.ack() >> 24) & 1);
  }
  /* the window's side: the next access, or whether the last is done */
  void step() {
    if(quad) {
      return;   /* (the command registers are its) */
    }
    if(issued) {
      if((hw.ack() & 0xffffffu) != seq) {
	return;
      }
      issued = false;
      if(is_load) {
	win_rmb();
	load_val = hw.ack_data();
      }
    }
    if(not q.empty()) {
      const op_t o = q.front();
      q.pop_front();
      last = o;
      issue(o);
      issued = true;
      is_load = (o.op & 0x40u) != 0;
      ++n_accs;
    }
  }
  /* the targets' side; true if it did something */
  bool target() {
    const uint32_t r = hw.req();
    bool did = quad_step(((r >> 17) & 1) != 0);
    if((r >> 24) != req_seq) {
      win_rmb();
      req_seq = r >> 24;
      ++n_reqs;
      request((r >> 22) & 3, (r >> 19) & 7, (r >> 18) & 1, r & 0x1ffffu);
      did = true;
    }
    return (pending and answer()) or did;
  }
  void notify(int notif, int param) override {
    if(notif == CONFIRM_SEL and pending and not connected) {
      (void)param;
      connected = true;
      port.connected();
      bus->release_ctrl_line(7, SCSI_CTRL_SEL);
    }
  }
  void process_command() override {}
  int send_data(uint8_t *dst, int count) override {
    return port.pull(dst, count);
  }

  /* the testbench's --ff: the model's chip and channel, idle, go on in the RTL */
  void handoff(const std::vector<std::pair<uint8_t, uint8_t>> &regs, const mac_dbdma_t::regs_t &ch) {
    for(const std::pair<uint8_t, uint8_t> &r : regs) {
      put(0x80u | r.first, r.second);
    }
    put(0x0c, ch.cmd_ptr);
    put(0x10, ch.int_select);
    put(0x14, ch.branch_select);
    put(0x18, ch.wait_select);
  }
  /* what to do about the window's next record (kansas_arm's loop, top.cc's) */
  enum next_t {
    GO,        /* serve it */
    GO_LOAD,   /* serve it now: the read it wants has happened */
    WAIT,      /* that read is under way: call again, and start no snoop */
    NACK       /* stores have not taken effect: NACK a held load, call again */
  };
  next_t next(win_svc_t *w) {
    if(loading) {
      step();
      loading = busy();
      return loading ? WAIT : GO_LOAD;
    }
    if(busy()) {
      return NACK;
    }
    uint64_t pa;
    uint32_t op;
    if(win_peek_read(w, &pa) and board->curio_reg(static_cast<uint32_t>(pa), &op)) {
      if(not quiet()) {
	return NACK;
      }
      win_hold(w);
      loading = true;
      prepare(op);
      return WAIT;
    }
    return GO;
  }
  uint64_t n_accs = 0, n_reqs = 0, n_in = 0, n_out = 0, n_quads = 0;

private:
  enum {OP_SELECT = 1, OP_NEXT = 2, OP_RESET = 3};
  static const int STG_MAX = 65536;
  struct op_t {
    uint32_t op, data;
  };
  scsi_port_t port;
  scsi_hw_t hw;
  std::deque<op_t> q;
  op_t last = {0, 0};
  bool issued = false, is_load = false;
  bool loading = false;       /* the next record's read is prepared */
  bool quad = false;          /* a register quad is done, the engine not yet told so */
  uint32_t quad_seq = 0;
  uint32_t seq = 0, prepared = 0, load_val = 0;
  uint32_t req_seq = 0;
  bool pending = false;       /* a request is unanswered */
  bool connected = false;
  int staged_phase = PH_BUS_FREE;

  /* at once if it can be: the record it came from is consumed next */
  void put(uint32_t op, uint32_t data) {
    q.push_back({op, data});
    if(not issued) {
      step();
    }
  }
  void issue(const op_t &o) {
    seq = (seq + 1) & 0xffffffu;
    win_wmb();
    hw.cmd(o.data, (seq << 8) | o.op);
  }
  /* a LOAD/STORE_QUAD of a device register (dbdma_rtl.hh).  Its answer uses the
   * command registers while an access may still wait there for room in a queue
   * that waits for this quad: that access is written again after it, with its own
   * seq, which the RTL ignores if it had taken it */
  bool quad_step(bool want) {
    if(quad) {
      if((hw.stat(0) >> 8) != quad_seq) {
	return false;
      }
      quad = false;
      if(issued) {
	win_wmb();
	hw.cmd(last.data, (seq << 8) | last.op);
      }
      return true;
    }
    const uint32_t s0 = want ? hw.stat(0) : 0;
    if(not (s0 & 0xc)) {
      return false;
    }
    win_rmb();
    const uint32_t a = hw.stat(4), size = hw.stat(1) & 7;
    uint32_t v = 0;
    if(s0 & 8) {
      v = static_cast<uint32_t>(board->ld(a, size));
    }
    else {
      const uint32_t arg = hw.stat(5);
      board->st(a, size, (size == 4) ? __builtin_bswap32(arg) :
		(size == 2) ? __builtin_bswap16(static_cast<uint16_t>(arg)) : (arg & 0xffu));
    }
    ++n_quads;
    /* (the old quad's command first: the RTL must not take the waiting access
     * with this one's data) */
    hw.cmd(last.data, (quad_seq << 8) | 0x48u);
    win_wmb();
    quad_seq = (quad_seq + 1) & 0xffffffu;
    hw.cmd(v, (quad_seq << 8) | 0x48u);
    quad = true;
    return true;
  }
  uint32_t loaded(uint32_t op) {
    if(op != prepared) {
      /* (a channel program reading its own chip: no driver seen) */
      fprintf(stderr, "MAC: RTL register load %02x was not prepared\n", op);
      return 0;
    }
    prepared = 0;
    return load_val;
  }
  void respond(bool free, int lines, uint32_t count) {
    pending = false;
    win_wmb();
    hw.ans((req_seq << 24) | (static_cast<uint32_t>(free) << 23) | (static_cast<uint32_t>(lines) << 20) | count);
  }
  void request(uint32_t op, int id, bool atn, uint32_t n) {
    pending = true;
    switch(op)
      {
      case OP_SELECT:
	connected = false;
	if(not bus->begin_arbitration(7) or not bus->end_arbitration(7) or
	   not bus->begin_selection(7, id, atn)) {
	  fprintf(stderr, "MAC: SCSI select of %d with the bus busy\n", id);
	}
	break;
      case OP_NEXT:
	port.atn(atn);
	if(staged_phase == PH_MESSAGE_IN) {
	  port.ack();
	}
	else if(n) {
	  for(uint32_t i = 0; i < n; ) {
	    const int k = port.give(hw.out + i, static_cast<int>(n - i));
	    if(k <= 0) {
	      fprintf(stderr, "MAC: SCSI target took %u of %u bytes\n", i, n);
	      break;
	    }
	    i += k;
	  }
	  n_out += n;
	}
	break;
      case OP_RESET:
	if(bus->test_ctrl_lines(SCSI_CTRL_BSY)) {
	  bus->freeze_trace();
	}
	connected = false;
	bus->release_ctrl_lines(7);
	bus->assert_ctrl_line(7, SCSI_CTRL_RST);
	bus->release_ctrl_line(7, SCSI_CTRL_RST);
	respond(true, 0, 0);
	break;
      default:
	fprintf(stderr, "MAC: 53C94 request %u\n", op);
	break;
      }
  }
  /* answer the request if the target has decided */
  bool answer() {
    if(not connected) {
      return false;
    }
    const bool rq = port.req();
    const int p = port.phase();
    if(p == PH_BUS_FREE) {
      connected = false;
      bus->release_ctrl_lines(7);
      staged_phase = p;
      respond(true, 0, 0);
      return true;
    }
    if(not rq) {
      return false;
    }
    const int lines = bus->test_ctrl_lines(SCSI_CTRL_MSG | SCSI_CTRL_CD | SCSI_CTRL_IO);
    int n = std::min(port.avail(), STG_MAX);
    if(lines & SCSI_CTRL_IO) {
      n = port.take(hw.in, n);
      n_in += n;
      if(n > 0) {
	win_flush();
      }
    }
    staged_phase = p;
    respond(false, lines, static_cast<uint32_t>(n));
    return true;
  }
};

#endif
