// wolf_dma.sv — Midway T-unit / Wolf-unit (UMK3) SCALING DMA blitter.
//
// FORK of yunit_dma.sv: reuses its FSM shell, register-file + busy/blit_irq
// discipline, fb_ack self-pacing, Icarus-portability style (constant selects
// hoisted to continuous-assign wires) and default_nettype hygiene. The
// register decode and the ENTIRE draw engine are new — a faithful RTL
// transcription of MAME's templated T/Wolf scaling blitter.
//
// Gospel (vendored MAME, mame-gospel/midway/):
//   dma_w register decode + trigger + state fill : midtunit_v.cpp:695-836
//   dma_draw template (8.8 fixed-point engine)   : midtunit_v.cpp:431-610
//   EXTRACTGEN portable byte form                : midtunit_v.cpp:427
//   dispatch tables (mode -> Zero/NonZero/XFlip) : midtunit_v.ipp:11-81
//     (cross-checked against the log_bitmap map at midtunit_v.cpp:874-890 —
//      the two agree for every mode 0..15)
//   completion (dma_done)                        : midtunit_v.cpp:624-628
//   dma_r offset-0 -> register-1 quirk           : midtunit_v.cpp:638-645
//   DMA register enum                            : midtunit_v.h:88-108
//   XPOSMASK=0x3ff / YPOSMASK=0x1ff              : midtunit_v.h:76-77
//   op_type_t {SKIP=0,COLOR=1,COPY=2}            : midtunit_v.h:57-59
//
// gfx_rom_large: the Wolf-unit video device is LARGE — midwunit_video_device's
// constructor sets m_gfx_rom_large = true (midtunit_v.cpp:70; T-unit MK2 also
// sets it via set_gfx_rom_large(true), midtunit.cpp:656). Therefore the
// small-ROM fixup "gfxoffset >= 0x2000000 -> -= 0x2000000" (midtunit_v.cpp:
// 753-754) does NOT apply on Wolf. It is kept behind the GFX_ROM_LARGE
// parameter (default 1 = Wolf) so a T-unit host could reuse this module; at
// the default the branch is inert.
//
// Source port: byte-granular req/ack over the PACKED gfx ROM byte space.
// EXTRACTGEN (midtunit_v.cpp:427) reads base[o>>3] and base[(o>>3)+1] (o in
// BITS); we fetch BOTH bytes for every extract (two sequential single-byte
// fetches, states *B0 then *B1), even when (o&7)+bpp <= 8 would only need the
// first — exactly mirroring the portable EXTRACTGEN which always reads both.
// This keeps the TB stub trivial (combinational: ack=req, data=gfx[addr],
// out-of-range reads return 0). NOTE for the future SDRAM adapter: requests
// are issued back-to-back (req stays high across an address change from byte0
// to byte1); a registered slave must ack the CURRENT address, not a stale one.
//
// Faithfulness notes (transcribed, not "fixed"):
//  * The Skip-path preskip shift is '<< (preskip + 8)' at the row head
//    (midtunit_v.cpp:465) but '<< preskip' (no +8) in the Scale+Skip multi-row
//    source skip-ahead (midtunit_v.cpp:601). Both transcribed EXACTLY.
//  * sx wraps &0x3ff (:543-545) and the destination word index is d[sx] off
//    d = &videoram[sy*512] (:499) — sx in [512,0x3ff] therefore writes at
//    sy*512+sx WITHOUT re-masking sx to 511 (it bleeds into the next rows'
//    address space, exactly like MAME).
//  * dma_r does NOT go through register_map: it reads m_dma_register[offset]
//    raw, with offset 0 mapped to register 1 (:638-645). Reads of offsets
//    12/13 therefore always return TOPCLIP/BOTCLIP storage, whatever CONFIG
//    bit5 says.
//  * A skipdma (source offset out of range, :759-762) draws nothing but STILL
//    completes: MAME schedules dma_done even on the skipdma path (:834-835),
//    so busy falls, COMMAND bit15 clears and blit_irq asserts.
//  * Mode field 0 (and 0x10 = mode 0 + XFlip) dispatches dma_draw_none
//    (midtunit_v.ipp:50/66): no pixels, but the blit still completes.
//
// RTL-only divergences (impossible to express against MAME's CPU-synchronous
// blit, documented for honesty):
//  * MAME draws the whole blit inside the dma_w call; register writes during
//    our multi-cycle draw update the register file but cannot affect the
//    in-flight blit (all state is latched at S_SETUP) — observably identical
//    for any MAME-expressible sequence.
//  * A COMMAND trigger while busy is ignored (registers still written,
//    blit_irq still cleared per :715). Real software waits for bit15/IRQ.
//  * dma_done's 41ns-per-pixel timer (:835) is not modeled; busy falls when
//    the engine finishes (which is already slower than 41ns/pixel).
//  * busy is composed into COMMAND reads as bit15 (live), like yunit_dma;
//    the stored bit15 is also cleared at completion per dma_done (:626).
//
// Verified by sim/tb_wolf_dma.sv (Icarus, -g2012).

`default_nettype none

module wolf_dma
  import wolf_pkg::*;
#(
  // Wolf-unit: m_gfx_rom_large = true (midtunit_v.cpp:70). 0 = small (T-unit
  // MK1 etc.), enables the 0x2000000 fixup at midtunit_v.cpp:753-754.
  parameter bit GFX_ROM_LARGE = 1'b1
)
(
  input  logic        clk,
  input  logic        rst,           // sync, active-high

  // CPU register interface (addr = CPU-visible dma_w/dma_r offset 0..15).
  input  logic        reg_we,
  input  logic  [3:0] reg_addr,
  input  logic [15:0] reg_wdata,
  output logic [15:0] reg_rdata,

  // Packed-gfx source read: one BYTE at linear byte index src_addr.
  output logic        src_req,
  output logic [31:0] src_addr,
  input  logic  [7:0] src_data,
  input  logic        src_ack,

  // Frame-buffer write: 16-bit word at word index (sy*512 + sx), sx unmasked
  // beyond 511 (midtunit_v.cpp:499 + :543-545). Full 19-bit wolf address.
  output logic        fb_we,
  output logic [FB_ADDR_W-1:0] fb_addr,
  output logic [15:0] fb_wdata,
  input  logic        fb_ack,        // write accepted. Tie 1'b1 for BRAM; the
                                     // SDRAM path drives it multi-cycle so the
                                     // blitter self-paces (yunit_dma pattern).
  // HANDSHAKE FIX (2026-07-11): fb_ack means "write ACCEPTED into the DDR3 write-FIFO", NOT
  // "committed to VRAM". The game (NBA Hangtime MAIN.ASM:641 dirqdraw + UNZIP.ASM:217
  // movie_waitdma) WAITS for DMACTRL bit15/blit_irq before flipping the page, so a "done" that
  // fires while the FIFO is still draining -> the game flips a half-written page (cab: fights
  // draw incomplete, no characters). wr_busy = the write path is still draining (c_busy from
  // stv_vram_ddr_top). Hold busy + defer blit_irq until it clears => "done" means COMMITTED.
  // Tie 1'b0 for BRAM (instant commit).
  input  logic        wr_busy,

  // Status
  output logic        busy,          // live COMMAND bit15 as seen by the CPU
  output logic        blit_irq,      // set on completion (dma_done :627),
                                     // cleared on any COMMAND write (:715)
  output logic [15:0] dma_palette    // DMA_PALETTE reg -> wolf_mem vram_w
                                     // byte-lane fold (midtunit_v.cpp:265/283)
`ifdef DIAG_FLIP
  ,
  // BLIT-COMMAND CAPTURE (2026-07-12): raw taps at the blit trigger so wolf_top can track the
  // running-max source blit and diff it vs the MAME golden command trace. src={SAGH,SAGL}; if the
  // game issues the correct high-gfx source for character/portrait blits these reach deep, if a
  // reg-pair drop or state bug truncates them they stay low.
  output logic        dbg_blit_trig,   // blit triggered this cycle
  output logic [31:0] dbg_blit_src,    // {r_offhi, r_offlo} = source address of the triggering blit
  output logic [31:0] dbg_blit_wh,     // {r_width, r_height} of the triggering blit
  output logic [15:0] dbg_blit_cmd     // the triggering DMA_COMMAND value
`endif
);

  // ---- pixel op codes (midtunit_v.h:57-59 op_type_t) ---------------------
  localparam logic [1:0] OP_SKIP  = 2'd0;
  localparam logic [1:0] OP_COLOR = 2'd1;
  localparam logic [1:0] OP_COPY  = 2'd2;

  // ---- Register file -----------------------------------------------------
  logic [15:0] regf [DMA_NREGS];
  logic        busy_r;
  // DMACTRL STOP (W*2): NBA SYS.EQU:219-224 — COMMAND bit15 "0=STOP DMA (W*2)".
  // kill_cnt counts consecutive bit15=0 COMMAND writes while busy; the 2nd arms
  // abort_r, which drains the FSM to S_IDLE at a safe handshake boundary.
  logic [1:0]  kill_cnt;
  logic        abort_r;

  // Constant-select helpers (continuous assigns; safe on Icarus).
  wire [15:0] cmd_reg  = regf[DMA_COMMAND];
  wire [15:0] r_lrskip = regf[DMA_LRSKIP];
  wire [15:0] r_offlo  = regf[DMA_OFFSETLO];
  wire [15:0] r_offhi  = regf[DMA_OFFSETHI];
  wire [15:0] r_xstart = regf[DMA_XSTART];
  wire [15:0] r_ystart = regf[DMA_YSTART];
  wire [15:0] r_width  = regf[DMA_WIDTH];
  wire [15:0] r_height = regf[DMA_HEIGHT];
  wire [15:0] r_pal    = regf[DMA_PALETTE];
  wire [15:0] r_color  = regf[DMA_COLOR];
  wire [15:0] r_scalex = regf[DMA_SCALE_X];
  wire [15:0] r_scaley = regf[DMA_SCALE_Y];
  wire [15:0] r_top    = regf[DMA_TOPCLIP];
  wire [15:0] r_bot    = regf[DMA_BOTCLIP];
  wire [15:0] r_left   = regf[DMA_LEFTCLIP];
  wire [15:0] r_right  = regf[DMA_RIGHTCLIP];
  wire [15:0] r_config = regf[DMA_CONFIG];

  // regbank = (dma_register[DMA_CONFIG] >> 5) & 1 (midtunit_v.cpp:702);
  // regnum = register_map[regbank][offset] (:697-706) via wolf_pkg::dma_regmap.
  wire        cfg_bank  = r_config[5];
  wire [4:0]  regnum_w  = dma_regmap(cfg_bank, reg_addr);
  wire        wdata_trig = reg_wdata[DMA_CMD_TRIG_BIT];
  // Trigger ONLY when the write lands on DMA_COMMAND and the NEW command has
  // bit15 (:709-717; COMBINE_DATA with mem_mask=0xffff = full-word replace,
  // so the new command IS reg_wdata).
  wire        trig_w    = reg_we && (regnum_w == DMA_COMMAND) && wdata_trig;

`ifdef DIAG_FLIP
  assign dbg_blit_trig = trig_w;
  assign dbg_blit_src  = {r_offhi, r_offlo};   // {SAGH, SAGL} at the trigger
  assign dbg_blit_wh   = {r_width, r_height};
  assign dbg_blit_cmd  = reg_wdata;            // the triggering DMA_COMMAND (bit15 set)
`endif

  assign busy        = busy_r;
  assign dma_palette = r_pal;

  // dma_r: offset 0 reads as register 1 (midtunit_v.cpp:638-645); reads do
  // NOT use register_map. COMMAND reads get live busy in bit15 (yunit pattern).
  wire [3:0]  eff_raddr = (reg_addr == 4'd0) ? 4'd1 : reg_addr;
  wire [14:0] cmd_lo15  = cmd_reg[14:0];
  assign reg_rdata = (eff_raddr == 4'd1) ? {busy_r, cmd_lo15}
                                         : regf[{1'b0, eff_raddr}];

  // ---- FSM ---------------------------------------------------------------
  typedef enum logic [4:0] {
    S_IDLE, S_TRIG, S_SETUP, S_ROWCHK,   // S_TRIG (2026-07-12): 1-cycle wait so regf[COMMAND] is
    S_SKB0, S_SKB1, S_SKDIV, S_SKMUL, S_SKAPP, // row-head skip byte (Skip=1)
    S_ROWPREP,                        // y-clip + endskip clamp
    S_RPDIV, S_RPMUL, S_RPAPP,        // startskip: seq-divide, *xstep, apply
    S_PIX, S_PXB0, S_PXB1, S_WR,      // pixel loop
    S_RAMUL0, S_RAMUL1, S_ROWADV,     // row advance: reg operands, *bpp, apply
    S_SACHK, S_SAB0, S_SAB1,          // Scale+Skip multi-row skip-ahead
    S_SAMUL0, S_SAMUL1, S_SAAPP,      //   ... reg operand, *bpp, apply
    S_DONE
  } state_t;
  state_t state, state_n;

  // ---- Latched blit parameters (S_SETUP; dma_w:721-796) ------------------
  logic [3:0]         bpp_c;                 // (command>>12)&7, 0 => 8 (:722, .ipp:12)
  logic [1:0]         zero_c, nz_c;          // op table (.ipp:49-81)
  logic               need_px_c;             // pixel value needed by the ops
  logic               xflip_c, yflip_c, skip_c, scale_c;
  logic [1:0]         preskip_c, postskip_c; // :734-735
  logic [15:0]        xstep_c, ystep_c;      // :736-737 (0 -> 0x100)
  logic [9:0]         width_c, xpos_c;       // :725,:727
  logic [9:0]         height_c;              // :728
  logic [15:0]        pal16_c, color16_c;    // :729-730, dma_draw:437-438
  logic [8:0]         topclip_c, botclip_c;  // :740-741
  logic [9:0]         leftclip_c, rightclip_c; // :742-743
  logic signed [31:0] startskip_c, endskip_c;  // :787-796
  logic [31:0]        offset_r;              // row-base source offset, BITS (:436)
  logic [31:0]        o_r;                   // working source offset, BITS (:454)
  logic signed [31:0] ix, iy;                // 8.8 fixed-point cursors (:440,:452)
  logic signed [31:0] width_fp;              // width<<8, post/endskip-adjusted (:450)
  logic [9:0]         sx;                    // dest column, &XPOSMASK (:451)
  logic [8:0]         sy;                    // dest row, &YPOSMASK (:439)
  logic signed [31:0] pre_r, post_r;         // row skip-byte pre/post, fp (:465,:474)
  logic [7:0]         b0_r;                  // fetched byte base[o>>3]
  logic [7:0]         b1_r;                  // byte base[(o>>3)+1] (cache-hit path; the
                                             // fetch path still uses live src_data)
  // ---- W-THRU1: 2-entry src byte cache (fetch reduction) --------------------
  // The draw loop fetched TWO bytes per pixel unconditionally; the real UMK3
  // blits run bpp 4/6 where consecutive pixels SHARE source bytes, and a byte-
  // aligned field (o_lo3+bpp<=8) never needs byte1 at all. Cache the last two
  // distinct fetched bytes (gfx ROM is read-only: no invalidation hazard) and
  // skip handshakes on hits: 2x (bpp8) .. 4x (bpp4) fewer src round trips.
  // Field math is UNCHANGED — the window is just sourced from cache when valid.
  logic [31:0] bc_a0, bc_a1;   // byte addresses (most recent first)
  logic [7:0]  bc_d0, bc_d1;
  logic        bc_v0, bc_v1;
  logic [7:0]         skipval_r;             // EXTRACTGEN(0xff) result
  logic [7:0]         px_r;                  // EXTRACTGEN(mask) result
  logic [31:0]        sa_cnt;                // remaining skip-ahead rows

  // ---- shared sequential unsigned divider (radix-2 restoring, 32-cycle) ----
  // Replaces the two combinational '/' sites (tx_skip = pre/xstep :466 and
  // tx2 = (ss_diff/xstep)*xstep :486). A 32/32 COMBINATIONAL divide (~3800-cell
  // Div1) was the design Fmax bottleneck: a ~90ns cloud on the once-per-row
  // ix->o_r startskip path. Sequencing it costs ~32 idle cycles per skip/
  // startskip row-head (negligible vs a hundreds-of-cycle pixel loop) and is
  // bit-identical: floor(num/den) == Verilog '/' == the model's '//' (operands
  // are non-negative and den=xstep>=1 always, xstep_w :736 never 0).
  logic [4:0]         state_q1;              // previous state (div-start edge)
  logic               drun;                  // divider iterating
  logic [5:0]         dcnt;                  // remaining bit steps
  logic [31:0]        dnum, dden, drem, dquo;// dividend shift / divisor / rem / quo
  logic [31:0]        txm_r;                 // dquo*xstep, pre-multiplied (:471,:487)

  // ---- row-advance multiply pacing ----------------------------------------
  // The per-row source-pointer advances (:580,:590,:600 etc.) were combinational
  // multiplies fed by long compute chains (ty_w = f(iy,ystep), w2_ns/w3_ns) all
  // in one cycle. With the divide gone these became the Fmax bottleneck
  // (offset_r -10.7ns, o_r -6.1ns). They run ONCE PER ROW, so we sequence them:
  // S_SETUP precomputes rowbits = width*bpp (constant per blit); the pre-states
  // register the narrowed operands and then the *bpp products, so the apply
  // states (S_ROWADV / S_SAAPP) are pure adds. Bit-identical (bounded operands).
  logic               clip_gap;              // timing bubble: forces >=2 cycles between an
                                             // ix write and any clip-run o_r consume, making
                                             // the sdc ix->o_r multicycle-2 architecturally
                                             // safe (see S_PIX TIMING comment)
  logic [13:0]        rowbits_r;             // width_c * bpp_c (:580 factor)
  logic [8:0]         tyr_r;                 // ty_w, scale row count (<=256)
  logic [10:0]        w2p_r, w3p_r;          // (w2_ns/w3_ns > 0 ? : 0), <=width
  logic [31:0]        radv_r;                // tyr_r * rowbits_r (:590)
  logic [31:0]        w2adv_r, w3adv_r;      // w2p_r/w3p_r * bpp_c (:576,:604)

  // ---- S_SETUP decode (comb from regf; dma_w) -----------------------------
  wire [3:0]  mode_w     = cmd_reg[3:0];
  wire        xflip_w    = cmd_reg[4];         // XFlip enters the dispatch as
                                               // (command&0x1f) bit4 (.ipp:66-81)
  wire        yflip_w    = cmd_reg[5];         // :733
  wire        lrsplit_w  = cmd_reg[6];         // :787 (command & 0x40)
  wire        skip_w     = cmd_reg[7];         // :813/:822 (command & 0x80)
  wire [1:0]  preskip_w  = cmd_reg[9:8];       // :734
  wire [1:0]  postskip_w = cmd_reg[11:10];     // :735
  wire [3:0]  bpp_w      = dma_bpp(cmd_reg);   // :722 + .ipp:12 (bpp 0 => 8)
  wire [15:0] xstep_w    = (r_scalex == 16'd0) ? 16'h0100 : r_scalex; // :736
  wire [15:0] ystep_w    = (r_scaley == 16'd0) ? 16'h0100 : r_scaley; // :737
  wire        scale_w    = (xstep_w != 16'h0100) || (ystep_w != 16'h0100); // :811

  // mode -> (Zero, NonZero) per the dispatch-table construction,
  // midtunit_v.ipp:49-81 (confirmed identical to midtunit_v.cpp:874-890).
  logic [1:0] zero_w, nz_w;
  always_comb begin
    case (mode_w)
      4'h1:         begin zero_w = OP_COPY;  nz_w = OP_SKIP;  end // P0   (.ipp:51)
      4'h2:         begin zero_w = OP_SKIP;  nz_w = OP_COPY;  end // P1   (.ipp:52)
      4'h3:         begin zero_w = OP_COPY;  nz_w = OP_COPY;  end // P0P1 (.ipp:53)
      4'h4, 4'h5:   begin zero_w = OP_COLOR; nz_w = OP_SKIP;  end // C0   (.ipp:54-55)
      4'h6, 4'h7:   begin zero_w = OP_COLOR; nz_w = OP_COPY;  end // C0P1 (.ipp:56-57)
      4'h8, 4'hA:   begin zero_w = OP_SKIP;  nz_w = OP_COLOR; end // C1   (.ipp:58,60)
      4'h9, 4'hB:   begin zero_w = OP_COPY;  nz_w = OP_COLOR; end // P0C1 (.ipp:59,61)
      4'hC, 4'hD,
      4'hE, 4'hF:   begin zero_w = OP_COLOR; nz_w = OP_COLOR; end // C0C1 (.ipp:62-65)
      default:      begin zero_w = OP_SKIP;  nz_w = OP_SKIP;  end // 0 = none (.ipp:50/66)
    endcase
  end
  wire draw_none_w = (mode_w == 4'h0);
  // pixel value is read when the two ops differ (:519) or when both are COPY
  // (:513-514); both-COLOR never touches the source pixel (:511-512).
  wire need_px_w = (zero_w != nz_w) || (zero_w == OP_COPY);

  // gfxoffset determination (:745-763)
  wire [31:0] gfxoff0 = (mode_w == 4'hC) ? 32'd0                    // :749-750
                                         : {r_offhi, r_offlo};      // :746
  wire [31:0] gfxoff1 = ((GFX_ROM_LARGE == 1'b0) && (gfxoff0 >= 32'h0200_0000))
                        ? (gfxoff0 - 32'h0200_0000) : gfxoff0;      // :753-754 (inert on Wolf)
  wire [31:0] gfxoff2 = (gfxoff1 >= 32'hF800_0000)
                        ? (gfxoff1 - 32'hF800_0000) : gfxoff1;      // :755-756
  wire        skipdma_w = (gfxoff2 >= 32'h1000_0000);               // :757-762

  // startskip/endskip split on command&0x40 (:787-796)
  wire [31:0] startskip_w = lrsplit_w ? {24'd0, r_lrskip[7:0]}  : 32'd0;            // :789 / :794
  wire [31:0] endskip_w   = lrsplit_w ? {24'd0, r_lrskip[15:8]} : {16'd0, r_lrskip}; // :790 / :795

  // Constant part-selects hoisted out of always_ff (Icarus portability, per
  // the yunit_dma convention).
  wire [9:0] w_width10  = r_width[9:0];    // :727 (& 0x3ff)
  wire [9:0] w_height10 = r_height[9:0];   // :728 (& 0x3ff)
  wire [9:0] w_xpos10   = r_xstart[9:0];   // :725 (& XPOSMASK)
  wire [8:0] w_ypos9    = r_ystart[8:0];   // :726 (& YPOSMASK)
  wire [7:0] w_color8   = r_color[7:0];    // :730 (& 0xff)
  wire [8:0] w_top9     = r_top[8:0];      // :740 (& 0x1ff)
  wire [8:0] w_bot9     = r_bot[8:0];      // :741 (& 0x1ff)
  wire [9:0] w_left10   = r_left[9:0];     // :742 (& 0x3ff)
  wire [9:0] w_right10  = r_right[9:0];    // :743 (& 0x3ff)

  // ---- Draw-engine combinational helpers ----------------------------------
  wire [31:0] xstep32   = {16'd0, xstep_c};
  wire signed [31:0] xstep_s = $signed({16'd0, xstep_c});
  wire [31:0] bpp32     = {28'd0, bpp_c};
  wire [31:0] width32   = {22'd0, width_c};
  wire signed [31:0] height_fp = $signed({22'd0, height_c}) <<< 8;  // :434

  // EXTRACTGEN window (portable form, :427): bytes base[o>>3], base[(o>>3)+1].
  wire [31:0] o_byte0 = {3'b000, o_r[31:3]};
  wire [31:0] o_byte1 = o_byte0 + 32'd1;
  wire [2:0]  o_lo3   = o_r[2:0];
  // b1 side: live fetch during S_PXB1, else the cache-latched b1_r (don't-care
  // when !px_straddle — those bits are shifted/masked away below).
  // live during EVERY state that consumes the arriving byte1 (pixel, row-head
  // skip, scale skip-ahead); cache-latched b1_r otherwise.
  wire [7:0]  b1_eff   = ((state == S_PXB1) || (state == S_SKB1) || (state == S_SAB1))
                         ? src_data : b1_r;
  wire [15:0] win_now  = {b1_eff, b0_r};         // b1 | b0 latched
  wire [15:0] win_sh   = win_now >> o_lo3;
  wire [7:0]  byte_now = win_sh[7:0];            // EXTRACTGEN(0xff)
  wire [8:0]  maskfull = (9'd1 << bpp_c) - 9'd1; // (1<<bpp)-1 (:442)
  // W-THRU1: does the field spill into byte1? bpp_c is 1..8, o_lo3 0..7.
  wire        px_straddle = ({2'd0, o_lo3} + {1'b0, bpp_c}) > 5'd8;
  wire        hit0 = (bc_v0 && (bc_a0 == o_byte0)) || (bc_v1 && (bc_a1 == o_byte0));
  wire        hit1 = (bc_v0 && (bc_a0 == o_byte1)) || (bc_v1 && (bc_a1 == o_byte1));
  wire [7:0]  hitd0 = (bc_v0 && (bc_a0 == o_byte0)) ? bc_d0 : bc_d1;
  wire [7:0]  hitd1 = (bc_v0 && (bc_a0 == o_byte1)) ? bc_d0 : bc_d1;
  wire        need_f0 = !hit0;
  wire        need_f1 = px_straddle && !hit1;
  wire [7:0]  pixmask  = maskfull[7:0];
  // cache-only window (S_PIX -> S_WR direct path: both bytes from cache). Declared AFTER
  // hitd0/hitd1/pixmask (Questa FSE 25.1std enforces declaration-before-use for wires
  // referenced in another continuous assign — see wolf_top.sv's P0019 comment for the same
  // rule cited elsewhere in this project). Pure reorder; the synthesized combinational logic
  // is unchanged (no dependency cycle — hitd0/hitd1/pixmask never reference win_cache/px_cache).
  wire [15:0] win_cache = {hitd1, hitd0};
  wire [7:0]  px_cache  = (win_cache >> o_lo3) & {8'd0, pixmask};
  wire [7:0]  px_now   = byte_now & pixmask;     // EXTRACTGEN(mask)

  // S_SKAPP: row-head skip byte application (:461-476)
  wire [4:0]  presh_w   = {3'd0, preskip_c}  + 5'd8;  // '<< (preskip + 8)' (:465)
  wire [4:0]  postsh_w  = {3'd0, postskip_c} + 5'd8;  // '<< (postskip + 8)' (:474)
  wire [31:0] pre_fp_w  = {28'd0, skipval_r[3:0]} << presh_w;
  wire [31:0] post_fp_w = {28'd0, skipval_r[7:4]} << postsh_w;
  wire [9:0]  tx_skip10 = dquo[9:0];  // low bits of tx = pre/xstep quotient (:467)

  // S_ROWPREP: y clip (:480), startskip (:484-489), endskip clamp (:491-493)
  wire        y_clip_w  = (sy < topclip_c) || (sy > botclip_c);
  wire signed [31:0] ss_fp   = startskip_c <<< 8;     // startskip << 8 (:448)
  wire [31:0] ss_diff_w = $unsigned(ss_fp - ix);      // guarded by ix < ss_fp

  // Sequential-divider control. div_go is a 1-cycle pulse on entry to a divide
  // state; the dividend is muxed by which one (pre/xstep for skip, ss_diff/xstep
  // for startskip). div_busy holds the FSM until the quotient (dquo) is ready.
  wire        entering_skdiv = (state == S_SKDIV) && (state_q1 != S_SKDIV);
  wire        entering_rpdiv = (state == S_RPDIV) && (state_q1 != S_RPDIV);
  wire        div_go   = entering_skdiv | entering_rpdiv;
  wire [31:0] div_num  = entering_skdiv ? pre_fp_w : ss_diff_w;
  wire [31:0] div_den  = xstep32;
  wire        div_busy = drun | div_go;
  wire signed [31:0] we_lim = $signed(width32) - endskip_c; // width - endskip (:492)

  // S_PIX / S_WR: per-pixel clip (:506) and advance (:542-559)
  wire        pix_remain = (ix < width_fp);           // :503 (signed)
  wire        in_clip    = (sx >= leftclip_c) && (sx <= rightclip_c); // :506
  wire [31:0] ix_u = $unsigned(ix);
  wire [31:0] dx_w = ((ix_u + xstep32) >> 8) - (ix_u >> 8); // :555-557

  // S_WR: pixel op resolution (:508-538)
  wire [1:0]  op_eff_w   = (zero_c == nz_c) ? zero_c
                          : ((px_r != 8'd0) ? nz_c : zero_c);
  wire        do_write_w = (op_eff_w != OP_SKIP);
  // COLOR writes color=pal|color (:438,:512,:525); COPY writes pixel|pal
  // (:514,:527) — for a zero pixel that equals pal (:536).
  wire [15:0] pix_data_w = (op_eff_w == OP_COLOR) ? color16_c
                                                  : ({8'd0, px_r} | pal16_c);
  // d = &videoram[sy*512]; d[sx] (:499). sx NOT re-masked to 511.
  wire [FB_ADDR_W-1:0] fb_addr_w =
      ({{(FB_ADDR_W-9){1'b0}}, sy} << FB_ROWSHIFT) + {{(FB_ADDR_W-10){1'b0}}, sx};

  // S_ROWADV: row advance (:562-608)
  wire [31:0] iy_u = $unsigned(iy);
  wire [31:0] ty_w = ((iy_u + {16'd0, ystep_c}) >> 8) - (iy_u >> 8); // :585-587
  // width - ((pre + post) >> 8): shared by noscale+skip (:575) and the first
  // skip-ahead row (:595); pre/post are the fp-scaled row-head values.
  wire signed [31:0] w2_ns    = $signed(width32) - ((pre_r + post_r) >>> 8);

  // S_SAAPP: subsequent skip-ahead rows (:597-605). NOTE: '<< preskip' with
  // NO +8 here (:601-602) — transcribed exactly as MAME has it, do not
  // "normalize" to the row-head +8 form.
  wire [31:0]        pre2_w  = {28'd0, skipval_r[3:0]} << preskip_c;   // :601
  wire [31:0]        post2_w = {28'd0, skipval_r[7:4]} << postskip_c;  // :602
  wire signed [31:0] w3_ns   = $signed(width32) - $signed(pre2_w) - $signed(post2_w); // :603

  // ---- next-state ----------------------------------------------------------
  always_comb begin
    state_n = state;
    case (state)
      S_IDLE:    if (trig_w) state_n = S_TRIG;
      // S_TRIG: DEFECT-A FIX (2026-07-12) — regf[COMMAND] is written AT the trigger; S_SETUP consumes
      // the skipdma_w/draw_none_w cone (32-bit mux+add+compare) combinationally from cmd_reg. Going
      // straight S_IDLE->S_SETUP made regf[COMMAND]->state a REAL 1-cycle path that sdram.sdc:118
      // relaxes to multicycle-2 (true only for the 14 data regs, programmed early). The fitter was
      // licensed to ~20.8ns on a path that captures in one 10.4ns cycle -> silicon mis-capture ->
      // skipdma_w wrongly asserts on complex (sprite) cones -> S_SETUP->S_DONE = blit skipped, zero
      // writes (cab: portraits absent while fills draw). This wait state makes cmd_reg stable a full
      // cycle before S_SETUP, so the path is genuinely 2 cycles = the multicycle-2 license is honest.
      S_TRIG:    state_n = S_SETUP;
      // skipdma (:759-762) and mode 0 (draw_none, .ipp:50/66) draw nothing
      // but still complete (:834-835 schedules dma_done either way).
      S_SETUP:   if (skipdma_w || draw_none_w) state_n = S_DONE;
                 else                          state_n = S_ROWCHK;
      S_ROWCHK:  if (iy < height_fp) begin                         // :446
                   if (skip_c) state_n = S_SKB0; else state_n = S_ROWPREP;
                 end else state_n = S_DONE;
      S_SKB0:    if (src_ack) state_n = S_SKB1;
      S_SKB1:    if (src_ack) state_n = S_SKDIV;
      S_SKDIV:   if (!div_busy) state_n = S_SKMUL;  // wait: dquo = pre/xstep
      S_SKMUL:   state_n = S_SKAPP;                 // form txm_r = dquo*xstep
      S_SKAPP:   state_n = S_ROWPREP;
      S_ROWPREP: if (y_clip_w)        state_n = S_RAMUL0;  // :480-481 (row still advances)
                 else if (ix < ss_fp) state_n = S_RPDIV;   // startskip (:484)
                 else                 state_n = S_PIX;
      S_RPDIV:   if (!div_busy) state_n = S_RPMUL;  // wait: dquo = ss_diff/xstep
      S_RPMUL:   state_n = S_RPAPP;                 // form txm_r = dquo*xstep
      S_RPAPP:   state_n = S_PIX;
      S_PIX:     if (!pix_remain)      state_n = S_RAMUL0;        // :503 -> row advance
                 else if (!in_clip)    state_n = S_PIX;            // clipped: advance only
                 // W-THRU1: skip handshakes the cache can serve
                 else if (need_px_c && need_f0) state_n = S_PXB0;
                 else if (need_px_c && need_f1) state_n = S_PXB1;  // b0 cached, b1 not
                 else                  state_n = S_WR;             // fill/no-read or full hit
      S_PXB0:    if (src_ack) begin  // W-THRU1: byte1 only if needed
                   if (need_f1) state_n = S_PXB1; else state_n = S_WR;
                 end
      S_PXB1:    if (src_ack) state_n = S_WR;
      // Self-pace on fb_ack (yunit pattern): hold until the write is accepted.
      S_WR:      if (do_write_w && !fb_ack) state_n = S_WR; else state_n = S_PIX;
      S_RAMUL0:  state_n = S_RAMUL1;               // reg tyr_r, w2p_r
      S_RAMUL1:  state_n = S_ROWADV;               // reg radv_r, w2adv_r
      S_ROWADV:  if (scale_c && skip_c && (tyr_r != 9'd0)) state_n = S_SACHK;
                 else                                      state_n = S_ROWCHK; // :592
      S_SACHK:   if (sa_cnt == 32'd0) state_n = S_ROWCHK; else state_n = S_SAB0; // :597
      S_SAB0:    if (src_ack) state_n = S_SAB1;
      S_SAB1:    if (src_ack) state_n = S_SAMUL0;
      S_SAMUL0:  state_n = S_SAMUL1;               // reg w3p_r
      S_SAMUL1:  state_n = S_SAAPP;                // reg w3adv_r
      S_SAAPP:   state_n = S_SACHK;
      S_DONE:    if (wr_busy)      state_n = S_DONE;    // hold: writes still draining to VRAM
                 else if (trig_w) state_n = S_TRIG;     // DEFECT-A: same 1-cycle regf[COMMAND]->state
                 else             state_n = S_IDLE;      // hazard as S_IDLE; route through S_TRIG too
      default:   state_n = S_IDLE;
    endcase

    // ---- DMACTRL STOP (W*2) abort — REAL-HW semantic MAME cannot exhibit ---------
    // NBA SYS.EQU:219-224: COMMAND bit15 "0=STOP DMA (W*2), 1=START DMA (W)"; the
    // games' per-frame display pump KILLS any in-flight blit first (NDSP1.ASM
    // DISPLAY:1083-1085: two 0-writes to DMACTRL) then fires the new queue head.
    // MAME's blits are instantaneous (drawn inside dma_w) so a busy kill cannot
    // exist there and dma_w ignores bit15=0; our multi-cycle blit MUST honor it or
    // the zombie blit eats the next trigger (triggers only start from IDLE/DONE)
    // -> the queue-head object drops every frame (cab: 'IDWAY PRESENTS', missing
    // fighters). Abort exits ONLY at safe boundaries: never mid src/fb handshake
    // (level-held req protocol must not drop a req before its ack), and lets the
    // sequential divider drain. No S_DONE pass = no blit_irq from an abort (a
    // stopped DMA never completes; the pump fires the next blit explicitly).
`ifndef WOLF_NO_STOPW2
`ifdef WOLF_KILL_TRUNCATE
    // OLD P0025 (truncate, opt-in for A/B): the killed blit aborts to IDLE mid-draw, so ONLY the
    // rows drawn before the display-pump kill land — the missing-portraits/absent-sprites cab bug
    // (a large blit caught mid-draw by the per-frame DMACTRL bit15=0 kill; MAME's instant blit was
    // already complete so its kill is a no-op). Exit at safe boundaries only.
    if (abort_r) begin
      case (state)
        S_IDLE:                                    state_n = S_IDLE;
        S_SKB0, S_SKB1, S_PXB0, S_PXB1,
        S_SAB0, S_SAB1: if (src_ack)               state_n = S_IDLE;
        S_WR:           if (!do_write_w || fb_ack) state_n = S_IDLE;
        S_SKDIV, S_RPDIV: if (!div_busy)           state_n = S_IDLE;
        default:                                   state_n = S_IDLE;
      endcase
    end
`endif
    // DEFAULT (2026-07-13 LET-FINISH, port of STV yunit_dma 835f875): on a kill, do NOT truncate —
    // let the blit run to completion so ALL width×height pixels land, matching MAME (the blit already
    // finished instantly before the kill). All blit state is latched at S_SETUP (:62) so the next
    // blit's register writes during the finish cannot corrupt it; busy_r clears at the abort landing
    // (:822) and S_DONE fires the single done-IRQ (:783) — MAME's dma_done timer fires regardless of
    // the kill. This is the missing-portraits fix: truncated portraits (drawn to ~few% then cut) now
    // draw fully. gate: tb_wolf_dma_stopw2 — killed mid-draw blit writes ALL px (was truncated).
`endif
  end

  // source fetch request/address (byte-granular)
  assign src_req  = (state == S_SKB0) || (state == S_SKB1) ||
                    (state == S_PXB0) || (state == S_PXB1) ||
                    (state == S_SAB0) || (state == S_SAB1);
  assign src_addr = ((state == S_SKB1) || (state == S_PXB1) || (state == S_SAB1))
                    ? o_byte1 : o_byte0;

  // internal completion write: dma_done clears the stored COMMAND bit15
  // (:626). Routed through the same (variable-index) write port as CPU writes
  // so Icarus never sees a constant array-index write; the CPU write wins on a
  // same-cycle conflict (and if the CPU writes a DIFFERENT register on the
  // S_DONE cycle the stored-bit15 clear is lost — harmless: COMMAND reads
  // compose bit15 from busy_r, never from storage).
  wire        wr_en  = reg_we | (state == S_DONE);
  wire [4:0]  wr_idx = reg_we ? regnum_w : DMA_COMMAND;
  wire [15:0] wr_val = reg_we ? reg_wdata : {1'b0, cmd_lo15};

  // ---- sequential unsigned divider (radix-2 restoring, MSB-first) ---------
  // dquo <- floor(div_num / div_den) over 32 steps, started by the div_go pulse
  // (S_SKDIV / S_RPDIV entry) and consumed after div_busy falls. state_q1 holds
  // the prior state so div_go fires exactly once per divide. den = xstep >= 1
  // always, so no divide-by-zero. Bit-identical to the old combinational '/'.
  always_ff @(posedge clk) begin
    if (rst) begin
      state_q1 <= 5'd0;                        // S_IDLE
      drun <= 1'b0; dcnt <= 6'd0;
      dnum <= 32'd0; dden <= 32'd0; drem <= 32'd0; dquo <= 32'd0;
    end else begin
      state_q1 <= state;
      if (div_go) begin
        drun <= 1'b1; dcnt <= 6'd32;
        dnum <= div_num; dden <= div_den;
        drem <= 32'd0;   dquo <= 32'd0;
      end else if (drun) begin
        if ({drem[30:0], dnum[31]} >= dden) begin
          drem <= {drem[30:0], dnum[31]} - dden;
          dquo <= {dquo[30:0], 1'b1};
        end else begin
          drem <= {drem[30:0], dnum[31]};
          dquo <= {dquo[30:0], 1'b0};
        end
        dnum <= {dnum[30:0], 1'b0};
        dcnt <= dcnt - 6'd1;
        if (dcnt == 6'd1) drun <= 1'b0;
      end
    end
  end

  // ---- registers -----------------------------------------------------------
  integer i;
  always_ff @(posedge clk) begin
    if (rst) begin
      state    <= S_IDLE;
      fb_we    <= 1'b0;
      blit_irq <= 1'b0;
      busy_r   <= 1'b0;
      kill_cnt <= 2'd0;
      abort_r  <= 1'b0;
      for (i = 0; i < DMA_NREGS; i = i + 1) regf[i] <= 16'h0000;
      bpp_c <= 4'd0; zero_c <= OP_SKIP; nz_c <= OP_SKIP; need_px_c <= 1'b0;
      xflip_c <= 1'b0; yflip_c <= 1'b0; skip_c <= 1'b0; scale_c <= 1'b0;
      preskip_c <= 2'd0; postskip_c <= 2'd0;
      xstep_c <= 16'h0100; ystep_c <= 16'h0100;
      width_c <= 10'd0; height_c <= 10'd0; xpos_c <= 10'd0;
      pal16_c <= 16'd0; color16_c <= 16'd0;
      topclip_c <= 9'd0; botclip_c <= 9'd0;
      leftclip_c <= 10'd0; rightclip_c <= 10'd0;
      startskip_c <= 32'sd0; endskip_c <= 32'sd0;
      offset_r <= 32'd0; o_r <= 32'd0;
      ix <= 32'sd0; iy <= 32'sd0; width_fp <= 32'sd0; clip_gap <= 1'b1;
      sx <= 10'd0; sy <= 9'd0;
      pre_r <= 32'sd0; post_r <= 32'sd0;
      b0_r <= 8'd0; b1_r <= 8'd0; skipval_r <= 8'd0; px_r <= 8'd0;
      bc_a0 <= 32'hFFFFFFFF; bc_a1 <= 32'hFFFFFFFF; bc_d0 <= 8'd0; bc_d1 <= 8'd0;
      bc_v0 <= 1'b0; bc_v1 <= 1'b0;
      sa_cnt <= 32'd0; txm_r <= 32'd0;
      rowbits_r <= 14'd0; tyr_r <= 9'd0; w2p_r <= 11'd0; w3p_r <= 11'd0;
      radv_r <= 32'd0; w2adv_r <= 32'd0; w3adv_r <= 32'd0;
      fb_addr <= '0; fb_wdata <= 16'd0;
    end else begin
      state <= state_n;
      fb_we <= 1'b0;

      case (state)
        // ---- latch the whole dma_state (dma_w:721-796) --------------------
        S_SETUP: begin
          bpp_c       <= bpp_w;
          zero_c      <= zero_w;
          nz_c        <= nz_w;
          need_px_c   <= need_px_w;
          xflip_c     <= xflip_w;
          yflip_c     <= yflip_w;
          skip_c      <= skip_w;
          scale_c     <= scale_w;
          preskip_c   <= preskip_w;
          postskip_c  <= postskip_w;
          xstep_c     <= xstep_w;                 // :736
          ystep_c     <= ystep_w;                 // :737
          width_c     <= w_width10;               // :727 (& 0x3ff)
          rowbits_r   <= w_width10 * bpp_w;        // width*bpp, precomputed (:580,:590)
          height_c    <= w_height10;              // :728 (& 0x3ff)
          xpos_c      <= w_xpos10;                // :725 (& XPOSMASK)
          pal16_c     <= r_pal & 16'h7f00;        // :729
          color16_c   <= (r_pal & 16'h7f00) | {8'd0, w_color8}; // :730,:438
          topclip_c   <= w_top9;                  // :740 (& 0x1ff)
          botclip_c   <= w_bot9;                  // :741
          leftclip_c  <= w_left10;                // :742 (& 0x3ff)
          rightclip_c <= w_right10;               // :743
          startskip_c <= $signed(startskip_w);    // :787-796
          endskip_c   <= $signed(endskip_w);
          offset_r    <= gfxoff2;                 // :758 (bits)
          sy          <= w_ypos9;                 // :726 (& YPOSMASK), :439
          iy          <= 32'sd0;                  // :440
          pre_r       <= 32'sd0;
          post_r      <= 32'sd0;
        end

        // ---- outer loop head: while (iy < height) (:446) -------------------
        S_ROWCHK: begin
          if (iy < height_fp) begin
            width_fp <= $signed(width32) <<< 8;   // :450
            sx       <= xpos_c;                   // :451
            ix       <= 32'sd0;                   // :452
            o_r      <= offset_r;                 // :454
          end
        end

        // ---- Skip: leading EXTRACTGEN(0xff) byte (:459-477) ----------------
        S_SKB0: if (src_ack) b0_r <= src_data;
        S_SKB1: if (src_ack) skipval_r <= byte_now;
        // dquo (=pre/xstep) ready after S_SKDIV; pre-multiply by xstep here so
        // S_SKAPP's ix advance is a plain add (keeps the mul off the hot path).
        S_SKMUL: txm_r <= dquo[18:0] * xstep_c;   // tx * xstep (:471), == dquo*xstep32
        S_SKAPP: begin
          pre_r    <= $signed(pre_fp_w);          // :465
          post_r   <= $signed(post_fp_w);         // :474
          // sx +- tx, & XPOSMASK (:467-470); 10-bit wrap == &0x3ff
          sx       <= xflip_c ? (sx - tx_skip10) : (sx + tx_skip10);
          ix       <= ix + $signed(txm_r);               // :471
          width_fp <= width_fp - $signed(post_fp_w);     // :475
          o_r      <= o_r + 32'd8;                       // :462
        end

        // ---- y clip / end skip clamp (:480,:491-493). startskip (:484-488) is
        //      now sequenced through S_RPDIV/S_RPMUL/S_RPAPP (seq-divide). The
        //      clamp is independent of the ix/o_r startskip advance, so doing it
        //      here (before the divide) is equivalent to the fused :484-493.
        S_ROWPREP: begin
          if (!y_clip_w) begin
            if ((width_fp >>> 8) > we_lim)        // :492
              width_fp <= we_lim <<< 8;           // :493
          end
        end
        S_RPMUL: txm_r <= dquo[18:0] * xstep_c;   // tx2 = (ss_diff/xstep)*xstep
        S_RPAPP: begin
          ix  <= ix + $signed(txm_r);             // :487
          o_r <= o_r + ((txm_r >> 8) * bpp32);    // :488
          clip_gap <= 1'b1;                       // ix just changed -> bubble before any
                                                  // clip-advance consumes it (see TIMING)
        end

        // ---- pixel loop: while (ix < width) (:503-559) ---------------------
        // TIMING (measured, gfx5 STA): the ix -> dx_w -> *bpp -> o_r chain is ~11ns,
        // the single deepest cluster in the whole design (191 of the top 200 failing
        // paths at 96 MHz). Between REAL pixels the FSM spaces updates by >=2 cycles
        // (PXB0/PXB1/WR ack waits), but a CLIP RUN advanced every cycle — the one
        // back-to-back case. clip_gap forces every clip advance (and the first after
        // any other ix writer) onto every OTHER cycle, so rtl/sdram.sdc can declare
        // the chain multicycle-2 SAFELY. Cost: clipped pixels skip at half rate
        // (<=width extra cycles per clipped row-edge — noise vs the pixel loop).
        S_PIX: begin
          // W-THRU1 latches for the reduced-fetch paths (drawn pixel only)
          if (pix_remain && in_clip && need_px_c) begin
            if (hit0)                b0_r <= hitd0;   // cache serves byte0
            if (px_straddle && hit1) b1_r <= hitd1;   // cache serves byte1
            if (!need_f0 && !need_f1) px_r <= px_cache; // full hit: S_PIX -> S_WR direct
          end
          if (pix_remain && !in_clip) begin
            if (clip_gap) clip_gap <= 1'b0;       // bubble: let the o_r adder settle
            else begin
              // clipped pixel: no read/write, pointers still advance (:541-559)
              sx <= xflip_c ? (sx - 10'd1) : (sx + 10'd1);
              clip_gap <= 1'b1;
              if (!scale_c) begin
                ix  <= ix + 32'sd256;             // :550
                o_r <= o_r + bpp32;               // :551
              end else begin
                ix  <= ix + xstep_s;              // :556
                o_r <= o_r + (dx_w[8:0] * bpp_c); // :558 (narrowed: dx<=256, ==dx_w*bpp32)
              end
            end
          end
        end

        S_PXB0: if (src_ack) begin
          b0_r <= src_data;
          // W-THRU1: byte1 fully cached (or not needed) -> compute the pixel NOW
          // from {b1_r-or-dontcare, arriving b0}; S_PXB1 is skipped.
          if (!need_f1) px_r <= (({b1_r, src_data} >> o_lo3) & {8'd0, pixmask});
        end
        S_PXB1: if (src_ack) px_r <= px_now;      // EXTRACTGEN(mask) (:519)

        S_WR: begin
          if (do_write_w) begin
            fb_we    <= 1'b1;                     // held while awaiting fb_ack
            fb_addr  <= fb_addr_w;
            fb_wdata <= pix_data_w;
          end
          if (!do_write_w || fb_ack) begin        // accepted (or nothing) -> advance
            sx <= xflip_c ? (sx - 10'd1) : (sx + 10'd1); // :542-545
            clip_gap <= 1'b1;                     // bubble before a clip-advance consumes
                                                  // the ix written here (see S_PIX TIMING)
            if (!scale_c) begin
              ix  <= ix + 32'sd256;               // :550
              o_r <= o_r + bpp32;                 // :551
            end else begin
              ix  <= ix + xstep_s;                // :556
              o_r <= o_r + (dx_w[8:0] * bpp_c);   // :558 (narrowed: dx<=256, ==dx_w*bpp32)
            end
          end
        end

        // ---- row advance (:562-608): operands paced into registers so the
        //      apply is a pure add. S_RAMUL0 narrows/registers ty & w2 operands,
        //      S_RAMUL1 forms the *bpp products, S_ROWADV applies. -------------
        S_RAMUL0: begin
          tyr_r <= ty_w[8:0];                              // scale row count (:585)
          w2p_r <= (w2_ns > 32'sd0) ? w2_ns[10:0] : 11'd0; // :575 positive part
        end
        S_RAMUL1: begin
          radv_r  <= tyr_r * rowbits_r;   // ty*width*bpp (:590), operands registered
          w2adv_r <= w2p_r * bpp_c;       // w2*bpp (:576)
        end
        S_ROWADV: begin
          sy <= yflip_c ? (sy - 9'd1) : (sy + 9'd1); // :564-567, & YPOSMASK
          if (!scale_c) begin
            iy <= iy + 32'sd256;                  // :570
            if (skip_c) offset_r <= offset_r + 32'd8 + w2adv_r;       // :573-576
            else        offset_r <= offset_r + {18'd0, rowbits_r};    // :580 width*bpp
          end else begin
            iy <= iy + $signed({16'd0, ystep_c}); // :586
            if (!skip_c)
              offset_r <= offset_r + radv_r;                          // :590 ty*width*bpp
            else if (tyr_r != 9'd0) begin
              // first skipped row uses THIS row's fp pre/post (:594-596)
              o_r    <= offset_r + 32'd8 + w2adv_r;
              sa_cnt <= {23'd0, tyr_r} - 32'd1;  // 'else if (ty--)' (:592)
            end
            // ty == 0: offset unchanged (source row re-drawn)
          end
        end

        // ---- Scale+Skip multi-row source skip-ahead (:592-607) --------------
        S_SACHK: if (sa_cnt == 32'd0) offset_r <= o_r;  // :606
        S_SAB0:  if (src_ack) b0_r <= src_data;
        S_SAB1:  if (src_ack) skipval_r <= byte_now;    // :599
        S_SAMUL0: w3p_r   <= (w3_ns > 32'sd0) ? w3_ns[10:0] : 11'd0; // :603 positive part
        S_SAMUL1: w3adv_r <= w3p_r * bpp_c;                          // :604 w3*bpp
        S_SAAPP: begin
          o_r    <= o_r + 32'd8 + w3adv_r;                // :600,:604
          sa_cnt <= sa_cnt - 32'd1;                       // while (ty--) (:597)
        end

        // ---- completion (dma_done :624-628) ---------------------------------
        // GATED on the write path being drained: while wr_busy, hold busy_r=1 (COMMAND bit15
        // stays set) and DON'T assert blit_irq, so the game's DMACTRL/dirqdraw wait blocks until
        // VRAM is actually written. Fires exactly once when the FIFO drains (wr_busy falls).
        S_DONE: if (!wr_busy) begin
          busy_r   <= 1'b0;   // COMMAND bit15 -> 0 (stored bit cleared below)
          blit_irq <= 1'b1;   // m_dma_irq_cb(ASSERT_LINE) (:627)
        end

        default: ;
      endcase

      // W-THRU1 cache maintenance: every served src byte enters the 2-entry
      // cache (src_addr is this FSM's own request address, so it is exactly
      // the byte just served). Same-address refresh keeps entry order.
      if (src_req && src_ack) begin
        if (bc_v0 && (bc_a0 == src_addr)) bc_d0 <= src_data;
        else begin
          bc_a1 <= bc_a0; bc_d1 <= bc_d0; bc_v1 <= bc_v0;
          bc_a0 <= src_addr; bc_d0 <= src_data; bc_v0 <= 1'b1;
        end
      end

      // Register-file write port (CPU write or S_DONE bit15 clear); placed
      // LAST so a same-cycle CPU write wins over the internal clear.
      if (wr_en) regf[wr_idx] <= wr_val;

      // Every write landing on DMA_COMMAND clears the DMA IRQ (:715), trigger
      // or not; a bit15 write from IDLE/DONE starts a blit (:713-717).
      if (reg_we && (regnum_w == DMA_COMMAND)) begin
        blit_irq <= 1'b0;
        if (state == S_IDLE || state == S_DONE) busy_r <= wdata_trig;
      end

`ifndef WOLF_NO_STOPW2
      // DMACTRL STOP (W*2) arm/track (see the state_n override above)
      if (!busy_r) begin
        kill_cnt <= 2'd0;                       // nothing in flight to kill
        if (state == S_IDLE) abort_r <= 1'b0;   // abort completes when the FSM lands IDLE
      end else if (reg_we && (regnum_w == DMA_COMMAND)) begin
        if (!wdata_trig) begin
          kill_cnt <= kill_cnt + 2'd1;
          if (kill_cnt != 2'd0) abort_r <= 1'b1; // the SECOND consecutive 0-write arms
        end else kill_cnt <= 2'd0;               // a trigger write resets the count
      end
      if (abort_r && (state_n == S_IDLE)) busy_r <= 1'b0;  // abort landing: DMA idle, no irq
`endif
    end
  end

endmodule

`default_nettype wire
