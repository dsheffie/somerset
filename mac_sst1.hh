#ifndef __MAC_SST1_HH__
#define __MAC_SST1_HH__

/* A 3dfx Voodoo Graphics (SST-1) as a PCI card in the Power Macintosh: the
 * C reference model (./sst1ref, github.com/dsheffie/sst1ref) behind a
 * configuration header, a memory window and a vertical retrace.  The model
 * finishes every access at once, so the card always reads as idle. */

#include <cstdint>
#include <string>

#include "mac_board.hh"

struct sst1_t;

class mac_sst1_t : public pci_card_t {
public:
  /* dump_dir: if not empty, each displayed frame is written there */
  mac_sst1_t(mac_board_t *b, const std::string &dump_dir);
  ~mac_sst1_t();
  uint64_t ld(uint32_t off, uint32_t size) override;
  void st(uint32_t off, uint32_t size, uint64_t v) override;
private:
  mac_board_t *b;
  sst1_t *card;
  std::string dump_dir;
  uint32_t init_enable = 0;
  uint32_t n_frame = 0;
  /* the ICS5342 DAC behind dacData */
  uint8_t dac_rd = 0;
  uint8_t pll_idx = 0;
  bool pll_hi = false;
  uint16_t pll[16] = {0};
  bool trex_sense = false;
  uint32_t rd32(uint32_t word);
  void wr32(uint32_t word, uint32_t v, uint32_t mask);
  void dac_access(uint32_t v);
  void sense_triangle(uint32_t word, uint32_t v);
  uint32_t scan_line() const;
  void dump_frame();
};

#endif
