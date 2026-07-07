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

  // Status
  output logic        busy,          // live COMMAND bit15 as seen by the CPU
  output logic        blit_irq,      // set on completion (dma_done :627),
                                     // cleared on any COMMAND write (:715)
  output logic [15:0] dma_palette    // DMA_PALETTE reg -> wolf_mem vram_w
                                     // byte-lane fold (midtunit_v.cpp:265/283)
);

  // ---- pixel op codes (midtunit_v.h:57-59 op_type_t) ---------------------
  localparam logic [1:0] OP_SKIP  = 2'd0;
  localparam logic [1:0] OP_COLOR = 2'd1;
  localparam logic [1:0] OP_COPY  = 2'd2;

  // ---- Register file -----------------------------------------------------
  logic [15:0] regf [DMA_NREGS];
  logic        busy_r;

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
    S_IDLE, S_SETUP, S_ROWCHK,
    S_SKB0, S_SKB1, S_SKAPP,          // row-head skip byte (Skip=1)
    S_ROWPREP,                        // y-clip + startskip + endskip clamp
    S_PIX, S_PXB0, S_PXB1, S_WR,      // pixel loop
    S_ROWADV,                         // row advance (incl. scale ty math)
    S_SACHK, S_SAB0, S_SAB1, S_SAAPP, // Scale+Skip multi-row skip-ahead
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
  logic [7:0]         skipval_r;             // EXTRACTGEN(0xff) result
  logic [7:0]         px_r;                  // EXTRACTGEN(mask) result
  logic [31:0]        sa_cnt;                // remaining skip-ahead rows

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
  wire [15:0] win_now  = {src_data, b0_r};       // b1 arriving | b0 latched
  wire [15:0] win_sh   = win_now >> o_lo3;
  wire [7:0]  byte_now = win_sh[7:0];            // EXTRACTGEN(0xff)
  wire [8:0]  maskfull = (9'd1 << bpp_c) - 9'd1; // (1<<bpp)-1 (:442)
  wire [7:0]  pixmask  = maskfull[7:0];
  wire [7:0]  px_now   = byte_now & pixmask;     // EXTRACTGEN(mask)

  // S_SKAPP: row-head skip byte application (:461-476)
  wire [4:0]  presh_w   = {3'd0, preskip_c}  + 5'd8;  // '<< (preskip + 8)' (:465)
  wire [4:0]  postsh_w  = {3'd0, postskip_c} + 5'd8;  // '<< (postskip + 8)' (:474)
  wire [31:0] pre_fp_w  = {28'd0, skipval_r[3:0]} << presh_w;
  wire [31:0] post_fp_w = {28'd0, skipval_r[7:4]} << postsh_w;
  wire [31:0] tx_skip_w = pre_fp_w / xstep32;         // tx = pre / xstep (:466)
  wire [9:0]  tx_skip10 = tx_skip_w[9:0];             // hoisted for always_ff

  // S_ROWPREP: y clip (:480), startskip (:484-489), endskip clamp (:491-493)
  wire        y_clip_w  = (sy < topclip_c) || (sy > botclip_c);
  wire signed [31:0] ss_fp   = startskip_c <<< 8;     // startskip << 8 (:448)
  wire [31:0] ss_diff_w = $unsigned(ss_fp - ix);      // guarded by ix < ss_fp
  wire [31:0] tx2_w     = (ss_diff_w / xstep32) * xstep32; // :486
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
  wire [31:0]        w2_adv_w = (w2_ns > 32'sd0) ? ($unsigned(w2_ns) * bpp32) : 32'd0;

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
      S_IDLE:    if (trig_w) state_n = S_SETUP;
      // skipdma (:759-762) and mode 0 (draw_none, .ipp:50/66) draw nothing
      // but still complete (:834-835 schedules dma_done either way).
      S_SETUP:   if (skipdma_w || draw_none_w) state_n = S_DONE;
                 else                          state_n = S_ROWCHK;
      S_ROWCHK:  if (iy < height_fp) begin                         // :446
                   if (skip_c) state_n = S_SKB0; else state_n = S_ROWPREP;
                 end else state_n = S_DONE;
      S_SKB0:    if (src_ack) state_n = S_SKB1;
      S_SKB1:    if (src_ack) state_n = S_SKAPP;
      S_SKAPP:   state_n = S_ROWPREP;
      S_ROWPREP: if (y_clip_w) state_n = S_ROWADV; else state_n = S_PIX; // :480-481
      S_PIX:     if (!pix_remain)      state_n = S_ROWADV;         // :503
                 else if (!in_clip)    state_n = S_PIX;            // clipped: advance only
                 else if (need_px_c)   state_n = S_PXB0;
                 else                  state_n = S_WR;
      S_PXB0:    if (src_ack) state_n = S_PXB1;
      S_PXB1:    if (src_ack) state_n = S_WR;
      // Self-pace on fb_ack (yunit pattern): hold until the write is accepted.
      S_WR:      if (do_write_w && !fb_ack) state_n = S_WR; else state_n = S_PIX;
      S_ROWADV:  if (scale_c && skip_c && (ty_w != 32'd0)) state_n = S_SACHK;
                 else                                      state_n = S_ROWCHK; // :592
      S_SACHK:   if (sa_cnt == 32'd0) state_n = S_ROWCHK; else state_n = S_SAB0; // :597
      S_SAB0:    if (src_ack) state_n = S_SAB1;
      S_SAB1:    if (src_ack) state_n = S_SAAPP;
      S_SAAPP:   state_n = S_SACHK;
      S_DONE:    if (trig_w) state_n = S_SETUP; else state_n = S_IDLE;
      default:   state_n = S_IDLE;
    endcase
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

  // ---- registers -----------------------------------------------------------
  integer i;
  always_ff @(posedge clk) begin
    if (rst) begin
      state    <= S_IDLE;
      fb_we    <= 1'b0;
      blit_irq <= 1'b0;
      busy_r   <= 1'b0;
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
      ix <= 32'sd0; iy <= 32'sd0; width_fp <= 32'sd0;
      sx <= 10'd0; sy <= 9'd0;
      pre_r <= 32'sd0; post_r <= 32'sd0;
      b0_r <= 8'd0; skipval_r <= 8'd0; px_r <= 8'd0;
      sa_cnt <= 32'd0;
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
        S_SKAPP: begin
          pre_r    <= $signed(pre_fp_w);          // :465
          post_r   <= $signed(post_fp_w);         // :474
          // sx +- tx, & XPOSMASK (:467-470); 10-bit wrap == &0x3ff
          sx       <= xflip_c ? (sx - tx_skip10) : (sx + tx_skip10);
          ix       <= ix + $signed(tx_skip_w * xstep32); // :471
          width_fp <= width_fp - $signed(post_fp_w);     // :475
          o_r      <= o_r + 32'd8;                       // :462
        end

        // ---- y clip / start skip / end skip (:480-493) ---------------------
        S_ROWPREP: begin
          if (!y_clip_w) begin
            if (ix < ss_fp) begin                 // :484
              ix  <= ix + $signed(tx2_w);         // :487
              o_r <= o_r + ((tx2_w >> 8) * bpp32);// :488
            end
            if ((width_fp >>> 8) > we_lim)        // :492
              width_fp <= we_lim <<< 8;           // :493
          end
        end

        // ---- pixel loop: while (ix < width) (:503-559) ---------------------
        S_PIX: begin
          if (pix_remain && !in_clip) begin
            // clipped pixel: no read/write, pointers still advance (:541-559)
            sx <= xflip_c ? (sx - 10'd1) : (sx + 10'd1);
            if (!scale_c) begin
              ix  <= ix + 32'sd256;               // :550
              o_r <= o_r + bpp32;                 // :551
            end else begin
              ix  <= ix + xstep_s;                // :556
              o_r <= o_r + (dx_w * bpp32);        // :558
            end
          end
        end

        S_PXB0: if (src_ack) b0_r <= src_data;
        S_PXB1: if (src_ack) px_r <= px_now;      // EXTRACTGEN(mask) (:519)

        S_WR: begin
          if (do_write_w) begin
            fb_we    <= 1'b1;                     // held while awaiting fb_ack
            fb_addr  <= fb_addr_w;
            fb_wdata <= pix_data_w;
          end
          if (!do_write_w || fb_ack) begin        // accepted (or nothing) -> advance
            sx <= xflip_c ? (sx - 10'd1) : (sx + 10'd1); // :542-545
            if (!scale_c) begin
              ix  <= ix + 32'sd256;               // :550
              o_r <= o_r + bpp32;                 // :551
            end else begin
              ix  <= ix + xstep_s;                // :556
              o_r <= o_r + (dx_w * bpp32);        // :558
            end
          end
        end

        // ---- row advance (:562-608) ----------------------------------------
        S_ROWADV: begin
          sy <= yflip_c ? (sy - 9'd1) : (sy + 9'd1); // :564-567, & YPOSMASK
          if (!scale_c) begin
            iy <= iy + 32'sd256;                  // :570
            if (skip_c) offset_r <= offset_r + 32'd8 + w2_adv_w;      // :573-576
            else        offset_r <= offset_r + (width32 * bpp32);     // :580
          end else begin
            iy <= iy + $signed({16'd0, ystep_c}); // :586
            if (!skip_c)
              offset_r <= offset_r + (ty_w * width32 * bpp32);        // :590
            else if (ty_w != 32'd0) begin
              // first skipped row uses THIS row's fp pre/post (:594-596)
              o_r    <= offset_r + 32'd8 + w2_adv_w;
              sa_cnt <= ty_w - 32'd1;             // 'else if (ty--)' (:592)
            end
            // ty_w == 0: offset unchanged (source row re-drawn)
          end
        end

        // ---- Scale+Skip multi-row source skip-ahead (:592-607) --------------
        S_SACHK: if (sa_cnt == 32'd0) offset_r <= o_r;  // :606
        S_SAB0:  if (src_ack) b0_r <= src_data;
        S_SAB1:  if (src_ack) skipval_r <= byte_now;    // :599
        S_SAAPP: begin
          o_r    <= o_r + 32'd8                          // :600
                    + ((w3_ns > 32'sd0) ? ($unsigned(w3_ns) * bpp32) : 32'd0); // :604
          sa_cnt <= sa_cnt - 32'd1;                      // while (ty--) (:597)
        end

        // ---- completion (dma_done :624-628) ---------------------------------
        S_DONE: begin
          busy_r   <= 1'b0;   // COMMAND bit15 -> 0 (stored bit cleared below)
          blit_irq <= 1'b1;   // m_dma_irq_cb(ASSERT_LINE) (:627)
        end

        default: ;
      endcase

      // Register-file write port (CPU write or S_DONE bit15 clear); placed
      // LAST so a same-cycle CPU write wins over the internal clear.
      if (wr_en) regf[wr_idx] <= wr_val;

      // Every write landing on DMA_COMMAND clears the DMA IRQ (:715), trigger
      // or not; a bit15 write from IDLE/DONE starts a blit (:713-717).
      if (reg_we && (regnum_w == DMA_COMMAND)) begin
        blit_irq <= 1'b0;
        if (state == S_IDLE || state == S_DONE) busy_r <= wdata_trig;
      end
    end
  end

endmodule

`default_nettype wire
