-- ppc_resv.m -- lwarx/stwcx. against a DMA write (somerset core.sv r_resv, l2.sv snoop,
-- kansas dma_snoop_shim.sv).  Cache abstraction from r9999_dma.m (one contended line A,
-- inclusive L2, evictions at any time), with the line split into two words and the DMA
-- write split into its real steps: PRE snoop, DRAM write, POST snoop.
--
-- The CPU loops lwarx / stwcx. (an increment) on A.w0 or on another line X, may store to
-- A.w1 (PLAIN), and may have a wrong-path fill of A or X on the L1D's one miss port (SPEC).
-- The device writes A.w0 (FULL=1: both words).  Stores commit in order, after retirement.
--
-- Checked
--   atomic  a successful stwcx. writes over exactly the value its lwarx read
--   lost    with no DMA write or stwcx. under way, A.w0 descends from the last DMA write
--   w1      (FULL=0) the CPU's store to A.w1 is never lost
--   live    from every state the DMA can finish, and the store queue can drain
--           (Rumur liveness: a path exists; it finds deadlocks that spec fills would mask)
--
-- Knobs
--   SNPCLR  1 = a completed snoop clears the reservation (somerset 413d486)
--   HOLD    0 none; 1 the L2 takes no snoop while a successful stwcx. is unwritten;
--           2 also the stwcx. asks first, and decides only once the L2 grants: hold seen,
--           no snoop in flight;
--           3 no hold: the L1D defers the probe from the serialize point until the store is
--           written; 4 as 3, but only from the decision, and the stwcx. succeeds only if its
--           line is in the L1D and no older store is queued (the line then stays put);
--           5 as 4, but a stwcx. whose line is missing waits for the fill instead of failing
--   HOLD_POST  1 = HOLD applies to the POST snoop too; 0 = to PRE only
--   WIN     what happens from PRE's accept to POST's done: 0 nothing; 1 no reservation can
--           be made; 2 the L2 holds L1 requests for A; 3 the L2 holds every L1 request
--   POST_DROP  1 = POST discards a dirty copy instead of writing it back
--   BUG_STALE_GRANT  a stwcx. may use the grant left over from the one before
const
  NDMA: 2;
  NCNT: 2;
  SNPCLR: 1;
  HOLD: 0;
  HOLD_POST: 1;
  WIN: 0;
  POST_DROP: 0;
  PLAIN: 1;
  FULL: 0;
  SPEC: 1;
  BUG_STALE_GRANT: 0;
type
  Val: record dma: 0..NDMA; cnt: 0..NCNT; end;
  LineD: record w0: Val; w1: 0..NCNT; end;
  Copy: record v: boolean; dirty: boolean; d: LineD; end;
  LineId: enum {LA, LX};
  Op: enum {O_SC, O_ST};
  SQE: record v: boolean; op: Op; l: LineId; base: Val; end;
  Req: enum {R_NONE, R_REQ, R_MEM};
  L2St: enum {L_IDLE, L_SNP, L_SWB, L_SDONE};
  DSt: enum {D_IDLE, D_PRE, D_PREW, D_FWD, D_POST, D_POSTW};
  CSt: enum {C_IDLE, C_LD, C_RESV, C_ASK};
var
  mem: LineD;
  l1: Copy; l2: Copy; wb: Copy;          -- wb: an L1D writeback in transit to the L2
  rq: Req; rql: LineId;                  -- the L1D's one miss port
  l2s: L2St; sd: Copy;
  dma: DSt; nd: 0..NDMA;
  cpu: CSt; cl: LineId; cv: Val; hdsnp: boolean;
  resv: boolean;
  sq: array[0..1] of SQE;
  hold: boolean; holdq: boolean;         -- holdq: the L2's registered copy
  grant: boolean;
  xhit: boolean;                         -- X is in the L1D
  lat1: 0..NCNT;

function win(): boolean;
begin return dma = D_PREW | dma = D_FWD | dma = D_POST | dma = D_POSTW; end;
function sc_pend(): boolean;
begin return (sq[0].v & sq[0].op = O_SC) | (sq[1].v & sq[1].op = O_SC); end;
procedure push(op: Op; l: LineId; b: Val);
var i: 0..1;
begin
  i := 0;
  if sq[0].v then i := 1; endif;
  sq[i].v := true; sq[i].op := op; sq[i].l := l; sq[i].base := b;
end;
procedure pop();
begin sq[0] := sq[1]; undefine sq[1]; sq[1].v := false; end;
procedure kill(var c: Copy);
begin undefine c; c.v := false; end;

------------------------------------------------------------------ L1D / L2
ruleset l: LineId do
  rule "miss: load, store or wrong path"
    rq = R_NONE & (l = LA ? (!l1.v) : !xhit) &
    (SPEC = 1 | (HOLD = 5 & cpu = C_ASK & cl = l) | (cpu = C_IDLE & !sq[0].v) | (sq[0].v & sq[0].l = l))
  ==> begin rq := R_REQ; rql := l; end;
end;
rule "L2 takes a fill request"
  rq = R_REQ & l2s = L_IDLE & !wb.v & !(WIN = 3 & win()) & !(WIN = 2 & win() & rql = LA)
==>
begin
  if rql = LX then xhit := true; rq := R_NONE; undefine rql;
  else
    if l2.v then
      l1.v := true; l1.dirty := false; l1.d := l2.d; rq := R_NONE; undefine rql;
    else rq := R_MEM; endif;
  endif;
end;
rule "DRAM answers the fill"
  rq = R_MEM
==>
begin
  l2.v := true; l2.dirty := false; l2.d := mem;
  l1.v := true; l1.dirty := false; l1.d := mem;
  rq := R_NONE; undefine rql;
end;
rule "L1D evicts A"
  l1.v & !wb.v & !(HOLD >= 4 & sc_pend())
==>
begin
  if l1.dirty then wb := l1; endif;
  kill(l1);
end;
rule "L1D evicts X" xhit & !(HOLD >= 4 & sc_pend()) ==> begin xhit := false; end;
rule "L2 takes the writeback"
  wb.v & l2s = L_IDLE & rq != R_MEM
==> begin l2.d := wb.d; l2.v := true; l2.dirty := true; kill(wb); end;
rule "L2 evicts A (the L1D does not hold it)"
  l2.v & !l1.v & !wb.v & l2s = L_IDLE & rq != R_MEM
==> begin if l2.dirty then mem := l2.d; endif; kill(l2); end;

------------------------------------------------------------------ the snoop
rule "L2 takes the snoop"
  (dma = D_PRE | dma = D_POST) & l2s = L_IDLE & rq != R_MEM &
  !((HOLD = 1 | HOLD = 2) & holdq & (dma = D_PRE | HOLD_POST = 1))
==>
begin
  l2s := L_SNP;
  if dma = D_PRE then dma := D_PREW; else dma := D_POSTW; endif;
end;
rule "the snoop's probe: newest copy out of L1D, writeback in transit, L2"
  l2s = L_SNP &
  !(HOLD = 3 & l1.v & (cpu = C_ASK | sc_pend())) & !(HOLD >= 4 & l1.v & sc_pend())
==>
begin
  if l1.v & l1.dirty then sd := l1;
  elsif wb.v then sd := wb;
  elsif l2.v & l2.dirty then sd := l2; endif;
  kill(l1); kill(wb); kill(l2);
  l2s := L_SWB;
end;
rule "the snoop's writeback"
  l2s = L_SWB
==>
begin
  if sd.v & !(POST_DROP = 1 & dma = D_POSTW) then mem := sd.d; endif;
  kill(sd);
  l2s := L_SDONE;
end;
rule "snoop_done"
  l2s = L_SDONE
==>
begin
  l2s := L_IDLE;
  if SNPCLR = 1 & cl = LA then
    if cpu = C_LD then hdsnp := true; endif;
    resv := false;
  endif;
  if dma = D_PREW then dma := D_FWD; else dma := D_IDLE; endif;
end;

------------------------------------------------------------------ the device
rule "DMA write starts" dma = D_IDLE & nd < NDMA ==> begin dma := D_PRE; end;
rule "DMA data reaches DRAM"
  dma = D_FWD
==>
begin
  nd := nd + 1;
  mem.w0.dma := nd; mem.w0.cnt := 0;
  if FULL = 1 then mem.w1 := 0; endif;
  dma := D_POST;
end;

------------------------------------------------------------------ the CPU
ruleset l: LineId do
  rule "lwarx takes its data"
    cpu = C_IDLE & (l = LA ? l1.v : xhit) & !sc_pend()
  ==>
  begin
    cpu := C_LD; cl := l; hdsnp := false;
    if l = LA then cv := l1.d.w0; else cv.dma := 0; cv.cnt := 0; endif;
  end;
end;
rule "lwarx retires"
  cpu = C_LD
==>
begin
  resv := !hdsnp & !(WIN = 1 & win() & cl = LA);
  hdsnp := false;
  cpu := C_RESV;
end;
rule "stwcx. reaches the serialize point"
  cpu = C_RESV & (HOLD != 2 | BUG_STALE_GRANT = 1 | !grant)
==> begin cpu := C_ASK; if HOLD = 2 then hold := true; endif; end;
rule "stwcx. decides"
  cpu = C_ASK & !sq[1].v & (HOLD != 2 | grant) &
  (HOLD != 5 | !resv | (!sq[0].v & (cl = LA ? l1.v : xhit)))
==>
begin
  if resv & (cl = LX | cv.cnt < NCNT) &
     (HOLD < 4 | (!sq[0].v & (cl = LA ? l1.v : xhit))) then
    push(O_SC, cl, cv);
    hold := (HOLD = 1 | HOLD = 2);
  else hold := false; endif;
  resv := false; cpu := C_IDLE; undefine cl; cl := LX; undefine cv;
  cv.dma := 0; cv.cnt := 0;
end;
rule "store to A.w1"
  PLAIN = 1 & cpu != C_ASK & !sc_pend() & !sq[1].v & lat1 < NCNT
==> var z: Val; begin z.dma := 0; z.cnt := 0; push(O_ST, LA, z); end;
rule "the oldest store is written into the L1D"
  sq[0].v & (sq[0].l = LA ? l1.v : xhit)
==>
begin
  if sq[0].l = LA then
    if sq[0].op = O_SC then
      assert l1.d.w0.dma = sq[0].base.dma & l1.d.w0.cnt = sq[0].base.cnt
        "atomic: a successful stwcx. wrote over a value its lwarx did not read";
      l1.d.w0.cnt := l1.d.w0.cnt + 1;
    elsif lat1 < NCNT then
      lat1 := lat1 + 1; l1.d.w1 := lat1;
    endif;
    l1.dirty := true;
  endif;
  if sq[0].op = O_SC then hold := false; endif;
  pop();
end;

------------------------------------------------------------------ hold / grant flops
rule "the L2 registers hold" holdq != hold ==> begin holdq := hold; end;
rule "the L2 registers grant"
  HOLD = 2 & grant != (holdq & !((dma = D_PREW | (HOLD_POST = 1 & dma = D_POSTW)) & l2s != L_IDLE))
==>
begin
  grant := !grant;
end;

------------------------------------------------------------------ start, properties
startstate
begin
  undefine mem; mem.w0.dma := 0; mem.w0.cnt := 0; mem.w1 := 0;
  kill(l1); kill(l2); kill(wb); kill(sd);
  rq := R_NONE; undefine rql; l2s := L_IDLE; dma := D_IDLE; nd := 0;
  cpu := C_IDLE; cl := LX; cv.dma := 0; cv.cnt := 0; hdsnp := false; resv := false;
  for i: 0..1 do undefine sq[i]; sq[i].v := false; endfor;
  hold := false; holdq := false; grant := false; xhit := false; lat1 := 0;
end;

invariant "lost: a finished DMA write was overwritten by older data"
  (dma = D_IDLE & !sc_pend()) ->
  ((l1.v ? l1.d.w0.dma : (wb.v ? wb.d.w0.dma : (l2.v ? l2.d.w0.dma : mem.w0.dma))) = nd);
invariant "w1: the CPU's store to the other word was lost"
  (FULL = 0 & l2s = L_IDLE) ->
  ((l1.v ? l1.d.w1 : (wb.v ? wb.d.w1 : (l2.v ? l2.d.w1 : mem.w1))) = lat1);
liveness "live: the DMA write can finish" dma = D_IDLE;
liveness "live: the store queue can drain" !sq[0].v;
liveness "live: a stwcx. can finish" cpu != C_ASK;
-- not vacuous
cover "a stwcx. built on a DMA write" l1.v & l1.d.w0.dma = 1 & l1.d.w0.cnt = 1;
cover "PRE waits while a stwcx. is unwritten" dma = D_PRE & l2s = L_IDLE & sc_pend();
cover "a stwcx. to X is pending inside the window" win() & sc_pend();
cover "a request for A waits inside the window" win() & l2s = L_IDLE & rq = R_REQ & rql = LA;
cover "a stwcx. fails" cpu = C_ASK & !resv & (HOLD != 2 | grant);
