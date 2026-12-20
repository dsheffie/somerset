#ifndef __GC_RTL_HH__
#define __GC_RTL_HH__
/* gc_rtl.hh: the ARM side of Grand Central's interrupt controller when it is
 * RTL (kansas rtl/gc_intc.sv), one source for kansas_arm and the kansas_core
 * testbench.  The board's devices raise and drop their levels through it, and
 * it does the register accesses that still come through the window.
 *
 * The SoC serves a register access itself only while every window record has
 * been served (arm_window's drained); otherwise the access is a record too.
 * So the order between the CPU's accesses to a device here and to the
 * controller is the CPU's, if what a record does to the controller reaches it
 * before the record is consumed: the caller's writes must arrive in order.
 *
 * A raise waits for the DMA before it (flush()): with the level up, the CPU may
 * look at the data.  A drop goes at once -- the CPU that read it out of the
 * device may clear the event next, and in the 68k-style mode a late drop would
 * latch it again -- but not ahead of the same bit's waiting raise. */
#include <cstdint>
#include <deque>
#include <functional>

struct gc_hw_t {
  std::function<void(uint32_t, uint32_t)> cmd;   /* (data, cmd): data first */
  std::function<uint32_t(int)> stat;             /* 0 events, 1 mask, 2 levels */
  std::function<void(uint32_t)> base;            /* Grand Central's BAR 0 */
  std::function<bool()> dma_pending;             /* DMA that has not landed */
};

class gc_rtl_t {
public:
  enum {OP_RAISE = 0, OP_DROP = 1, OP_MASK = 2, OP_CLEAR = 3, OP_EVENTS = 4};
  gc_rtl_t(const gc_hw_t &hw) : hw(hw) {}

  /* the controller's state, from a board that ran without it (--ff) */
  void handoff(uint32_t base, uint32_t events, uint32_t mask, uint32_t levels) {
    op(OP_MASK, 0);
    op(OP_RAISE, levels);
    op(OP_EVENTS, events);
    op(OP_MASK, mask);
    hw.base(base);
  }
  void irq(uint32_t bit, bool level) {
    bool queued = false;
    for(const lvl_t &l : q) {
      queued |= (l.bit == bit);
    }
    if(queued or (level and hw.dma_pending())) {
      q.push_back({bit, level});
      return;
    }
    op(level ? OP_RAISE : OP_DROP, bit);
  }
  /* once the DMA has landed, before the next record */
  void flush() {
    while(not q.empty()) {
      op(q.front().level ? OP_RAISE : OP_DROP, q.front().bit);
      q.pop_front();
    }
  }
  bool waiting() const {
    return not q.empty();
  }
  void op(uint32_t o, uint32_t data) {
    ++seq;
    ++n_ops;
    hw.cmd(data, (seq << 8) | o);
  }
  uint32_t stat(int i) const {
    return hw.stat(i);
  }
  void set_base(uint32_t base) {
    hw.base(base);
  }
  uint64_t n_ops = 0;

private:
  struct lvl_t {
    uint32_t bit;
    bool level;
  };
  gc_hw_t hw;
  std::deque<lvl_t> q;
  uint32_t seq = 0;
};

#endif
