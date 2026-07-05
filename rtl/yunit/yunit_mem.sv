// yunit_mem.sv — Williams Y-unit memory controller / bit-address decoder.
//
// Slave on the TMS34010 core's request-valid memory interface (birdybro
// TMS34010_sv): bit-addressed, `mem_size` = field width in bits (1..32).
// Implements the same bit-field access semantics as the core's reference
// sim_memory_model (the store the core's 122 instruction TBs pass against):
// a field of 1..32 bits at ANY bit address, straddling at most three 16-bit
// words, read-modify-write for writes. See docs/HARDWARE-REFERENCE.md §3.
//
// Address model (confirmed): word_idx = mem_addr[31:4], bit_off = mem_addr[3:0].
// MAME's midyunit map values ARE these bit-addresses directly (e.g. ROM region
// 0xFF800000-0xFFFFFFFF = 0x80000 words = the 1MB program region). No shift.
//
// Phase 1 scope: ROM (maindata) + main RAM are backed and field-exact. The
// other regions (VRAM/PAL/CMOS/DMA/INPUT/PROT/SOUND/CTRL/GFX) are DECODED but
// stubbed (reads return 0, writes dropped) — they are wired to real blocks in
// Phase 2-3. The I/O register space (0xC0000000) is serviced INSIDE the core,
// so it never reaches this module.
//
// Verified by sim/tb_yunit_mem.sv (Icarus): reset-vector read, first-instr
// read, and cross-16-bit-word field RMW (de-risks birdybro A0005).
//
// NOTE: this is a functional model (single-cycle 3-word window). The real HW
// memory controller (SDRAM, multi-cycle) is Phase 6; the field semantics here
// are the contract it must preserve.

`default_nettype none

module yunit_mem
  import yunit_pkg::*;
#(
  parameter int ROM_WORDS  = 32'h20000,  // 256 KB program (0x20000 x 16b)
  parameter int RAM_WORDS  = 32'h20000,  // sim main RAM (mirrored)
  parameter int VRAM_WORDS = 32'h40000,  // frame buffer PIXELS (512x512): each 34010 VRAM
                                         // word maps to 2 pixels (MAME local_videoram, offset*2)
  parameter int PAL_WORDS  = 32'h2000,   // palette RAM: region 0x01800000-0x0181FFFF = 0x2000 words
                                         // (8192 words; only low 4096 are live colors at 6bpp)
  parameter int CMOS_WORDS = 32'h8000,   // battery NVRAM
  parameter int GFX_PIXELS = 32'h180000, // unpacked gfx-ROM pixels (real data; rest fill)
  parameter     ROM_HEX    = "smashtv_maindata.hex",
  parameter     GFX_HEX    = "build/smashtv_gfx.hex" // unpacked 1 byte/pixel (make_gfx_hex.py)
)(
  input  logic        clk,
  input  logic        rst,

  input  logic        mem_req,
  input  logic        mem_we,
  input  logic [31:0] mem_addr,          // bit address
  input  logic  [5:0] mem_size,          // field width 1..32
  input  logic [31:0] mem_wdata,
  output logic [31:0] mem_rdata,
  output logic        mem_ack,

  // Blitter VRAM write port (yunit_dma fb_*): writes a full 16-bit
  // {palette,pixel} local_videoram word at a PIXEL index, bypassing the
  // videobank byte-lane (matches MAME dma_draw's direct local_videoram store).
  input  logic                  fb_we,
  input  logic [FB_ADDR_W-1:0]  fb_addr,
  input  logic [15:0]           fb_wdata,
  // Blitter DMA_PALETTE reg — the CPU vram_w byte-lane folds this into the
  // plane it is NOT writing (MAME midyunit_v.cpp:140-142). 0 until wired.
  input  logic [15:0]           dma_palette,
  // Player inputs (Phase 4). Packed {DSW, IN2, IN1, IN0}, all ACTIVE-LOW
  // (idle = all-ones). Read at 0x01C00000 region (MAME input_r): offset 0=IN0
  // (twin-stick), 1=IN1 (coins/start/service/tilt), 2=IN2, 3=DSW (coinage/dips).
  input  logic [63:0]           inputs,

  // Sound latch (Phase 5) -> williams_cvsd_board. Decoded per MAME
  // cvsd_sound_w (midyunit_m.cpp:650): a write of D to 0x01E00000 does
  // reset_write(~D[8]) and write((D&0xff)|((D&0x200)>>1)) — i.e. the board
  // sees select = D[7:0], CB1 trig = D[9], and reset asserted while D[8]=0.
  output logic [7:0]            snd_select,
  output logic                  snd_trig,
  output logic                  snd_reset
);

  // ---- Region encoding --------------------------------------------------
  localparam logic [3:0] R_NONE=4'd0, R_VRAM=4'd1, R_RAM=4'd2, R_CMOS=4'd3,
                         R_PAL=4'd4, R_DMA=4'd5, R_INPUT=4'd6, R_PROT=4'd7,
                         R_SOUND=4'd8, R_CTRL=4'd9, R_GFX=4'd10, R_ROM=4'd11;

  // Region-base word indices (base >> 4).
  localparam logic [27:0] WB_RAM  = 28'(YMAP_RAM_BASE      >> 4); // 0x0100000
  localparam logic [27:0] WB_ROM  = 28'(YMAP_MAINDATA_BASE >> 4); // 0x0FF80000
  localparam logic [27:0] WB_VRAM = 28'(YMAP_VRAM_BASE     >> 4); // 0x0000000
  localparam logic [27:0] WB_PAL  = 28'(YMAP_PAL_BASE      >> 4); // 0x0180000
  localparam logic [27:0] WB_CMOS = 28'(YMAP_CMOS_BASE     >> 4); // 0x0140000
  localparam logic [27:0] WB_INPUT= 28'(YMAP_INPUT_BASE    >> 4); // 0x01C0000
  localparam logic [27:0] WB_GFX  = 28'(YMAP_GFX_BASE      >> 4); // 0x0200000
  localparam logic [27:0] ROM_PROG_OFF = 28'h60000;          // program sits at region word 0x60000

  // ---- Backing stores ---------------------------------------------------
  logic [15:0] rom  [0:ROM_WORDS-1];
  logic [15:0] ram  [0:RAM_WORDS-1];
  logic [15:0] vram [0:VRAM_WORDS-1];    // local_videoram: 512x512 pixels, {palette_hi, pixel_lo}
  logic [15:0] pal  [0:PAL_WORDS-1];     // palette RAM (xRGB1555)
  logic  [7:0] gfx  [0:GFX_PIXELS-1];    // unpacked gfx ROM (1 byte/pixel, 6bpp); CPU window @0x02000000

  // Y-unit VRAM planar access state (MAME midyunit_v.cpp control_w / vram_r/w).
  logic        videobank = 1'b0;         // CONTROL bit 5: 1 = pixel plane, 0 = palette-base plane
  logic  [1:0] cmos_page = 2'd0;         // CONTROL bits 7:6: CMOS page (× 0x1000 words)
  logic        autoerase = 1'b0;         // CONTROL ~bit 4: per-frame VRAM auto-erase enable
  logic [15:0] nvram [0:CMOS_WORDS-1];   // battery NVRAM ('cmos' is a Verilog gate-primitive keyword)
  initial begin
    // sim-only preload; ROM_HEX is generated from the user's ROM (see sim/).
    // Zero the writable stores so words the TB hasn't written read back as 0, not
    // X — matching sim_memory_model. (Uninitialized X in an unread window word
    // otherwise X-propagates through the shift/mask under Icarus.)
    for (int i = 0; i < RAM_WORDS;  i++) ram[i]  = 16'h0000;
    for (int i = 0; i < VRAM_WORDS; i++) vram[i] = 16'h0000;
    for (int i = 0; i < PAL_WORDS;  i++) pal[i]  = 16'h0000;
    for (int i = 0; i < CMOS_WORDS; i++) nvram[i] = 16'h0000;
    for (int i = 0; i < GFX_PIXELS; i++) gfx[i]  = 8'h00;
    $readmemh(ROM_HEX, rom);
    $readmemh(GFX_HEX, gfx);   // unpacked gfx ROM; harmless no-op if the file is absent
  end

  // ---- Request latch / FSM ---------------------------------------------
  typedef enum logic [0:0] { M_IDLE, M_ACK } mstate_t;
  mstate_t state;

  logic [31:0] a_q;
  logic        we_q;
  logic [31:0] wd_q;
  logic  [5:0] sz_q;

  // region + geometry from the latched address
  wire [27:0] widx  = a_q[31:4];
  wire  [3:0] boff  = a_q[3:0];
  wire  [5:0] sz    = sz_q;

  logic [3:0] region;
  always_comb begin
    // decode on high bits of the bit-address (see HARDWARE-REFERENCE §3)
    unique casez (a_q[31:20])
      12'h000, 12'h001:            region = R_VRAM;      // 0x00000000-0x001FFFFF
      12'h010:                     region = R_RAM;       // 0x01000000-0x010FFFFF
      12'h014:                     region = R_CMOS;      // 0x01400000
      12'h018:                     region = R_PAL;       // 0x01800000
      12'h01a:                     region = R_DMA;       // 0x01A00000
      12'h01c:                     region = (a_q[7:4] >= 4'd6) ? R_PROT : R_INPUT; // input 0..5, prot 0x60-0x7f
      12'h01e:                     region = R_SOUND;     // 0x01E00000
      12'h01f:                     region = R_CTRL;      // 0x01F00000
      12'h020,12'h021,12'h022,12'h023,12'h024,12'h025,12'h026,12'h027,
      12'h028,12'h029,12'h02a,12'h02b,12'h02c,12'h02d,12'h02e,12'h02f,
      12'h030,12'h031,12'h032,12'h033,12'h034,12'h035,12'h036,12'h037,
      12'h038,12'h039,12'h03a,12'h03b,12'h03c,12'h03d,12'h03e,12'h03f,
      12'h040,12'h041,12'h042,12'h043,12'h044,12'h045,12'h046,12'h047,
      12'h048,12'h049,12'h04a,12'h04b,12'h04c,12'h04d,12'h04e,12'h04f,
      12'h050,12'h051,12'h052,12'h053,12'h054,12'h055,12'h056,12'h057,
      12'h058,12'h059,12'h05a,12'h05b,12'h05c,12'h05d,12'h05e,12'h05f:
                                   region = R_GFX;       // 0x02000000-0x05FFFFFF
      12'hff8,12'hff9,12'hffa,12'hffb,12'hffc,12'hffd,12'hffe,12'hfff:
                                   region = R_ROM;       // 0xFF800000-0xFFFFFFFF
      default:                     region = R_NONE;
    endcase
  end

  // Read one word from the selected region at global word index gw (backed
  // regions only; others / OOB return 0). Function form (continuous-assign
  // call) — inlining these array reads into an always_comb makes iverilog
  // build a huge structure over the 0x20000-word ROM and hang. This is the
  // functional model; the HW controller replaces it in Phase 6.
  localparam logic [27:0] ROMW  = ROM_WORDS[27:0];
  localparam logic [27:0] RAMW  = RAM_WORDS[27:0];
  localparam logic [27:0] VRAMW = VRAM_WORDS[27:0];
  localparam logic [27:0] PALW  = PAL_WORDS[27:0];
  localparam logic [27:0] CMOSW = CMOS_WORDS[27:0];
  localparam logic [27:0] GFXPIXW = GFX_PIXELS[27:0];

  function automatic logic [15:0] read_word(input logic [3:0] rgn, input logic [27:0] gw);
    logic [27:0] rel;
    begin
      read_word = 16'h0000;
      if (rgn == R_ROM) begin
        rel = gw - WB_ROM;                           // region-relative word
        if (rel >= ROM_PROG_OFF && (rel - ROM_PROG_OFF) < ROMW)
          read_word = rom[rel - ROM_PROG_OFF];
      end else if (rgn == R_RAM) begin
        rel = gw - WB_RAM;   if (rel < RAMW)  read_word = ram[rel];
      end else if (rgn == R_VRAM) begin
        // MAME vram_r: each 34010 word offset -> 2 pixels; byte-lane per videobank.
        rel = gw - WB_VRAM;                        // 34010 VRAM word offset
        if (((rel << 1) + 28'd1) < VRAMW) begin
          if (videobank)                           // pixel plane: the two pixel low-bytes
            read_word = {vram[(rel<<1)+1][7:0], vram[rel<<1][7:0]};
          else                                     // palette-base plane: the two high-bytes
            read_word = {vram[(rel<<1)+1][15:8], vram[rel<<1][15:8]};
        end
      end else if (rgn == R_PAL) begin
        rel = gw - WB_PAL;   if (rel < PALW)  read_word = pal[rel];
      end else if (rgn == R_CMOS) begin
        // CMOS/NVRAM, paged: index = cmos_page*0x1000 + (offset within page).
        rel = gw - WB_CMOS;  if (rel < CMOSW) read_word = nvram[{cmos_page, rel[11:0]}];
      end else if (rgn == R_INPUT) begin
        // MAME input_r: offset 0=IN0, 1=IN1, 2=IN2, 3=DSW (all active-low).
        rel = gw - WB_INPUT;
        case (rel[1:0])
          2'd0: read_word = inputs[15:0];    // IN0 (twin-stick)
          2'd1: read_word = inputs[31:16];   // IN1 (coins/start/service/tilt)
          2'd2: read_word = inputs[47:32];   // IN2
          2'd3: read_word = inputs[63:48];   // DSW (coinage/dips)
          default: read_word = 16'hFFFF;
        endcase
        if (rel > 28'd3) read_word = 16'hFFFF; // UNK0/UNK1: idle (active-low)
      // R_PROT: protection is inert for Smash T.V. (init_smashtv m_prot_data=nullptr),
      // so protection_r returns 0 — the default read_word value. No case needed.
      end else if (rgn == R_GFX) begin
        // MAME gfxrom_r (midyunit_v.cpp:116): offset*=2 (word->byte-pair);
        // return gfx[2*rel] | gfx[2*rel+1]<<8. Unpacked 1 byte/pixel.
        rel = gw - WB_GFX;
        if (((rel << 1) + 28'd1) < GFXPIXW)
          read_word = {gfx[(rel << 1) + 28'd1], gfx[rel << 1]};
      end
    end
  endfunction

  // Field masks (no array dependency -> safe as continuous assigns).
  wire [47:0] rmask = (48'd1 << sz) - 48'd1;         // sz low bits
  wire [47:0] smask = rmask << boff;                 // field in place
  wire [5:0]  lastb = boff + sz - 6'd1;              // top bit (<=46)

  // The 48-bit window and merged write value are computed SEQUENTIALLY inside
  // M_ACK (below), NOT as continuous assigns: a continuous assign that reads a
  // memory via read_word() does not re-evaluate when the array is written, so a
  // read at the same word index as the previous access would return a stale
  // value. Sampling in the clocked block reads the committed memory each cycle.
  logic [47:0] win_s, merged_s;
  logic [27:0] wrel;                                  // region-relative write base

  // ---- sequential ------------------------------------------------------
  // Plain `always` (not `always_ff`) so `ram` can also be driven by the sim-only
  // `initial` zeroing above without violating SV's "one driving process per
  // variable" rule for always_ff (Questa vopt-7061). Same reason as birdybro's
  // sim_memory_model. This is the functional model; the synthesizable HW memory
  // controller (Phase 6) drops the initial and uses always_ff.
  always @(posedge clk) begin
    if (rst) begin
      state     <= M_IDLE;
      mem_ack   <= 1'b0;
      mem_rdata <= 32'h0;
      snd_select <= 8'h00;
      snd_trig   <= 1'b0;
      snd_reset  <= 1'b1;   // board held in reset until the game's first
                            // latch write with D[8]=1 releases it (MAME model)
    end else begin
      // Blitter VRAM write (independent of the CPU access FSM). The blitter
      // never writes the same pixel the CPU is mid-accessing (the CPU polls
      // the blitter and leaves VRAM alone while a blit runs), so a plain
      // per-index store is safe in this functional model.
      if (fb_we) vram[fb_addr] <= fb_wdata;

      unique case (state)
        M_IDLE: begin
          mem_ack <= 1'b0;
          if (mem_req && !mem_ack) begin
            a_q   <= mem_addr;
            we_q  <= mem_we;
            wd_q  <= mem_wdata;
            sz_q  <= mem_size;
            state <= M_ACK;
          end
        end
        M_ACK: begin
          mem_ack <= 1'b1;
          // Sample the 3-word window FRESH from committed memory this cycle.
          win_s    = {read_word(region, widx + 28'd2),
                      read_word(region, widx + 28'd1),
                      read_word(region, widx)};
          merged_s = (win_s & ~smask) | (({16'h0, wd_q} << boff) & smask);
          if (we_q) begin
            // Writable regions: RAM / VRAM / palette / CMOS. ROM read-only; the
            // register regions (DMA/INPUT/CTRL/SOUND/PROT) are routed elsewhere
            // (Phase 3) and dropped here. 3-word straddle RMW per region.
            unique case (region)
              R_RAM: begin
                wrel = widx - WB_RAM;
                if (wrel < RAMW)                        ram[wrel]     <= merged_s[15:0];
                if (lastb >= 6'd16 && (wrel+1) < RAMW)  ram[wrel + 1] <= merged_s[31:16];
                if (lastb >= 6'd32 && (wrel+2) < RAMW)  ram[wrel + 2] <= merged_s[47:32];
              end
              R_VRAM: begin
                // MAME vram_w byte-lane: each 34010 word offset -> 2 pixels
                // (offset*2, +1); videobank picks pixel vs palette-base plane.
                // CRITICAL: apply only the ACCESSED byte lane(s). A single 8-bit
                // pixel write (the PIXBLT binary color-expand runs psize=8, one
                // pixel per mem op) must NOT touch the neighbouring pixel — the
                // old code always wrote both, so wd_q[15:8]=0 corrupted the odd
                // pixel and garbled non-uniform content (text). Solid fills hid it.
                if (sz <= 6'd8) begin
                  // one pixel, selected by the bit offset (boff 0 -> even, 8 -> odd)
                  wrel = (widx<<1) + {27'b0, boff[3]};
                  if (wrel < VRAMW) begin
                    if (videobank)
                      vram[wrel] <= {(boff[3] ? dma_palette[15:8] : dma_palette[7:0]), wd_q[7:0]};
                    else
                      vram[wrel] <= {wd_q[7:0], vram[wrel][7:0]};
                  end
                end else begin
                // Low 16-bit sub-word (2 pixels) at offset widx:
                if (((widx<<1)+28'd1) < VRAMW) begin
                  if (videobank) begin
                    vram[ widx<<1     ] <= {dma_palette[7:0],  wd_q[7:0]};
                    vram[(widx<<1)+1  ] <= {dma_palette[15:8], wd_q[15:8]};
                  end else begin
                    vram[ widx<<1     ] <= {wd_q[7:0],  vram[ widx<<1   ][7:0]};
                    vram[(widx<<1)+1  ] <= {wd_q[15:8], vram[(widx<<1)+1][7:0]};
                  end
                end
                // High 16-bit sub-word (only on a 32-bit access) at offset widx+1:
                if (sz > 6'd16 && (((widx+1)<<1)+28'd1) < VRAMW) begin
                  if (videobank) begin
                    vram[ (widx+1)<<1   ] <= {dma_palette[7:0],  wd_q[23:16]};
                    vram[((widx+1)<<1)+1] <= {dma_palette[15:8], wd_q[31:24]};
                  end else begin
                    vram[ (widx+1)<<1   ] <= {wd_q[23:16], vram[ (widx+1)<<1   ][7:0]};
                    vram[((widx+1)<<1)+1] <= {wd_q[31:24], vram[((widx+1)<<1)+1][7:0]};
                  end
                end
                end // sz > 8 (2/4-pixel word write)
              end
              R_PAL: begin
                wrel = widx - WB_PAL;
                if (wrel < PALW)                        pal[wrel]     <= merged_s[15:0];
                if (lastb >= 6'd16 && (wrel+1) < PALW)  pal[wrel + 1] <= merged_s[31:16];
                if (lastb >= 6'd32 && (wrel+2) < PALW)  pal[wrel + 2] <= merged_s[47:32];
              end
              R_CMOS: begin
                // Paged: index = cmos_page*0x1000 + (offset within page). MAME's
                // cmos_w is ungated (it does not check the cmos_w_enable latch).
                wrel = widx - WB_CMOS;
                if (wrel < CMOSW)                       nvram[{cmos_page, wrel[11:0]}]         <= merged_s[15:0];
                if (lastb >= 6'd16 && (wrel+1) < CMOSW) nvram[{cmos_page, wrel[11:0]} + 14'd1] <= merged_s[31:16];
                if (lastb >= 6'd32 && (wrel+2) < CMOSW) nvram[{cmos_page, wrel[11:0]} + 14'd2] <= merged_s[47:32];
              end
              default: ; // ROM / register regions: drop
            endcase
            // CONTROL register write (0x01F00000, MAME control_w): videobank
            // (bit 5, VRAM byte-lane plane), CMOS page (bits 7:6 × 0x1000), and
            // autoerase enable (~bit 4). The field write lands wd_q at boff, but
            // the CPU writes CONTROL as an aligned word, so bits 4-7 are in wd_q.
            if (region == R_CTRL) begin
              videobank <= wd_q[5];
              cmos_page <= wd_q[7:6];
              autoerase <= ~wd_q[4];
            end
            // SOUND latch write (0x01E00000, MAME cvsd_sound_w): board sees
            // select = D[7:0], CB1 trig = D[9], reset while D[8] = 0.
            if (region == R_SOUND) begin
              snd_select <= wd_q[7:0];
              snd_trig   <= wd_q[9];
              snd_reset  <= ~wd_q[8];
            end
            mem_rdata <= 32'h0;
          end else begin
            mem_rdata <= 32'((win_s >> boff) & rmask);
          end
          state <= M_IDLE;
        end
        default: begin
          state   <= M_IDLE;
          mem_ack <= 1'b0;
        end
      endcase
    end
  end

endmodule

`default_nettype wire
