#ifndef __MAC_ESCC_HH__
#define __MAC_ESCC_HH__

#include <cstdint>

/* DingusPPC's EsccController + EsccChannel (devices/serial/escc.cpp): the
 * Z85C30 behind Grand Central, both channels on the null back end (nothing
 * is ever received, transmitted bytes vanish).  No interrupts, no DMA: the
 * reference raises neither.  Registers are in MacRISC order (escc_read and
 * escc_write's reg); mac_board.cc maps the compatible addressing onto it. */
class mac_escc_t {
public:
  mac_escc_t();
  uint8_t read(uint8_t reg);
  void write(uint8_t reg, uint8_t v);
  static const uint8_t COMPAT_TO_MACRISC[6];

private:
  struct channel_t {
    uint8_t read_regs[16] = {0};
    uint8_t write_regs[17] = {0};   /* WR0..WR15, then WR7' */
    uint8_t enh_reg = 0;
    void reset(bool hw);
    uint8_t read_reg(int r);
    void write_reg(int r, uint8_t v);
    uint8_t receive_byte();
  };
  channel_t ch_a, ch_b;
  int reg_ptr = 0;
  uint8_t master_int_cntrl = 0, int_vec = 0, recovery_counter = 8;
  uint8_t start_a = 0, start_b = 0, detect_ab = 0;
  void reset();
  uint8_t read_internal(channel_t &ch);
  void write_internal(channel_t &ch, uint8_t v);
};

#endif
