#ifndef __DBDMA_RTL_HH__
#define __DBDMA_RTL_HH__
/* dbdma_rtl.hh: the ARM side of a DBDMA channel whose engine is RTL
 * (kansas rtl/dbdma_engine.sv), one source for kansas_arm and the kansas_core
 * testbench.  It is what the device holds as its channel (mac_dma_chan_t) and
 * what the board hands the guest's channel-register accesses to.
 *
 * The engine does one command at a time, {data, {seq, op}}, and then walks
 * descriptors until it blocks; it does nothing between commands.  So the state
 * read back after a command holds until the next one, and the guest sees the
 * register writes in order with the device's.
 *
 * Commands are queued, not waited for: the engine snoops the core's caches,
 * which the L2 cannot serve while the core waits on the load being answered.
 * The caller runs step() between window records until busy() is false -- and
 * NACKs the core's held load meanwhile (win_nack_held) -- before it serves the
 * next record or raises the interrupt output: the CPU then never sees a
 * transfer's end before its data. */
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <deque>
#include <functional>
#include <vector>
#include "mac_board.hh"
#include "mac_scsi.hh"
#include "win_service.h"

/* Curio's staging buffers (dbdma_engine.sv IN_PA, OUT_PA), from WIN_STG_PA */
static const uint32_t DMA_STG_IN = 0x800000, DMA_STG_OUT = 0xc00000;

struct dbdma_hw_t {
  std::function<void(uint32_t, uint32_t)> cmd;   /* (data, cmd): data first */
  std::function<uint32_t(int)> stat;             /* stat0 .. stat5 */
  uint8_t *in = nullptr, *out = nullptr;         /* the staging buffers */
};

class dbdma_rtl_t : public mac_dma_chan_t {
public:
  dbdma_rtl_t(mac_board_t *b, mac_dma_dev_t *d, uint32_t irq_bit, const dbdma_hw_t &hw) :
    board(b), dev(d), irq_bit(irq_bit), hw(hw) {}

  /* ---- the board: the guest's channel registers ---- */
  uint32_t reg_read(uint32_t off, uint32_t size) const {
    uint32_t r = 0;
    switch(off & ~3u)
      {
      case 0x00: r = 0; break;
      case 0x04: r = ch_stat; break;
      case 0x0c: r = cmd_ptr; break;
      case 0x10: case 0x14: case 0x18: r = sel[((off >> 2) & 7) - 4]; break;
      default:
	fprintf(stderr, "MAC: DBDMA read of register %02x\n", off);
	break;
      }
    return dbdma_reg_lanes(r, off, size);
  }
  void reg_write(uint32_t off, uint32_t size, uint32_t v) {
    if(size != 4) {
      fprintf(stderr, "MAC: DBDMA %u byte register write\n", size);
      return;
    }
    v = __builtin_bswap32(v);
    switch(off)
      {
      case 0x00: case 0x0c:
	q.push_back({off, v});
	break;
      case 0x04: case 0x08:
	break;
      case 0x10: case 0x14: case 0x18:
	v &= 0xff00ffu;
	sel[(off >> 2) - 4] = v;
	q.push_back({off, v});
	break;
      default:
	fprintf(stderr, "MAC: DBDMA write of register %02x\n", off);
	break;
      }
  }
  /* the testbench's --ff: the ISS's channel, idle, goes on in the RTL */
  bool handoff(const mac_dbdma_t::regs_t &r) {
    if(r.stat & 0x0400u) {
      return false;
    }
    sel[0] = r.int_select;
    sel[1] = r.branch_select;
    sel[2] = r.wait_select;
    q.push_back({0x0c, r.cmd_ptr});
    for(uint32_t i = 0; i < 3; i++) {
      q.push_back({0x10 + 4 * i, sel[i]});
    }
    q.push_back({OP_STAT, 0xffff0000u | r.stat});
    return true;
  }

  /* ---- the device ---- */
  void set_stat(uint8_t v) override {
    q.push_back({OP_STAT, 0x00ff0000u | v});
  }
  bool dma_is_ready() const override {
    return active() and (dir != 0) and data_cmd;
  }
  void xfer_retry() override {
    if((len == 0) and not busy()) {
      moved(0);   /* stalled on its wait condition: try again */
    }
    service();
  }

  /* ---- the main loop ---- */
  bool busy() const {
    return issued or not q.empty();
  }
  /* one poll of the engine, or its next command */
  void step() {
    if(issued) {
      const uint32_t s0 = hw.stat(0);
      if((s0 >> 8) != seq) {
	return;
      }
      win_rmb();
      issued = false;
      done(s0);
    }
    if(not q.empty()) {
      const op_t o = q.front();
      q.pop_front();
      seq = (seq + 1) & 0xffffffu;
      issued = true;
      moves -= (o.op == OP_MOVED) ? 1 : 0;
      ++n_cmds;
      win_wmb();
      hw.cmd(o.data, (seq << 8) | o.op);
    }
  }
  uint64_t n_cmds = 0, n_in = 0, n_out = 0, n_quads = 0;

private:
  static const uint32_t OP_STAT = 0x40, OP_MOVED = 0x44, OP_QUAD = 0x48;
  struct op_t {
    uint32_t op, data;
  };
  mac_board_t *board;
  mac_dma_dev_t *dev;
  uint32_t irq_bit;
  dbdma_hw_t hw;
  std::deque<op_t> q;
  bool issued = false;
  uint32_t seq = 0;
  /* the engine's state after its last command */
  uint16_t ch_stat = 0;
  uint32_t cmd_ptr = 0;
  uint32_t sel[3] = {0};           /* interrupt, branch, wait */
  /* what the current command still moves, less the moves already queued */
  int dir = 0;                     /* 1: to the device, 2: from it */
  bool data_cmd = false;           /* the current command is an INPUT or OUTPUT */
  uint32_t len = 0, boff = 0;
  uint32_t moves = 0;              /* OP_MOVEDs queued, not yet issued */
  bool in_service = false;
  mac_timer_t interrupt_timer;

  bool active() const {
    return (ch_stat & 0x0c00u) == 0x0400u;
  }
  void moved(uint32_t n) {
    ++moves;
    q.push_back({OP_MOVED, n});
  }
  void done(uint32_t s0) {
    const uint32_t s1 = hw.stat(1);
    const bool newx = (s0 & 0x20) != 0;
    ch_stat = static_cast<uint16_t>(hw.stat(2) >> 16);
    cmd_ptr = hw.stat(3);
    data_cmd = (s0 & 0x40) != 0;
    if(newx) {
      dir = 0;
      if(s0 & 3) {
	dir = (s0 & 1) ? 2 : 1;
	len = s1 & 0xffff;
	boff = (s1 >> 16) & 15;
      }
    }
    else if((s0 & 3) == 0) {
      len = 0;          /* stopped, paused or stalled */
    }
    else if(moves == 0) {
      len = s1 & 0xffff;   /* resumed: the engine kept count */
    }
    /* (an RTL interrupt controller has the engine's interrupt already) */
    if((s0 & 0x10) and not board->gc_rtl and not interrupt_timer.active) {
      board->add_timer(interrupt_timer, 0, 0, [this]() {
	  board->gc_irq(irq_bit, true);
	});
    }
    if(s0 & 0xc) {
      /* a LOAD/STORE_QUAD of a device register, as mac_dbdma_t::xfer_quad */
      const uint32_t a = hw.stat(4), size = s1 & 7;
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
      q.push_front({OP_QUAD, v});
    }
    else if(newx) {
      service();
    }
  }
  /* the device moves what it can of the current command */
  void service() {
    if(in_service or (len == 0) or not active()) {
      return;
    }
    in_service = true;
    int got = 0;
    /* zeroed: a target may answer short and still count the whole length */
    std::vector<uint8_t> buf(len);
    if(dir == 2) {
      got = dev->xfer_from(buf.data(), static_cast<int>(len));
      if(got > 0) {
	memcpy(hw.in + boff, buf.data(), got);
	n_in += got;
	win_flush();
      }
    }
    else {
      memcpy(buf.data(), hw.out + boff, len);
      got = dev->xfer_to(buf.data(), static_cast<int>(len));
      n_out += (got > 0) ? got : 0;
    }
    if(got > 0) {
      len -= got;
      boff += got;
      moved(got);
    }
    in_service = false;
  }
};

#endif
