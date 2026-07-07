// wolf_memsys.sv — Midway Wolf-unit (UMK3) memory subsystem: wolf_mem + wolf_dma
// glued into one slave on the TMS34010 core's request-valid memory interface.
//
// FORK of yunit/yunit_memsys.sv. Same structural role: this is the block the CPU
// talks to. It routes
//   - the DMA blitter register region (0x01A00000, mirror +0x80000) -> wolf_dma
//   - everything else                                               -> wolf_mem
// and wires the blitter back into VRAM: wolf_dma.fb_* -> wolf_mem VRAM write port,
// wolf_dma.dma_palette -> wolf_mem CPU vram_w byte-lane fold.
//
// WOLF DELTAS vs the Y-unit donor (all cited to wolf_pkg / wolf_mem / wolf_dma):
//  - DMA register FSM decode is the SAME address scheme (reg offset = addr[7:4],
//    32-bit field write splits into reg N low + reg N+1 high). wolf_dma applies the
//    Wolf/T-unit dma_regmap (DMA_CONFIG[5] bank) + trigger internally, so the FSM
//    here is unchanged except reg_addr is a raw 0..15 offset (wolf_dma maps it).
//  - wolf_mem exposes DIFFERENT register taps than yunit_mem: DCS byte sound latch
//    (snd_data_wr/snd_data_o/snd_reset + snd_rdata/snd_stat), MIDWAY_SERIAL_PIC
//    security (pic_wr/pic_wdata/pic_reset + pic_rdata/pic_status), watchdog_kick,
//    and CONTROL gfxbank_o. These are surfaced as ports; the top ties the sound/PIC
//    inputs to sane constants during CMOS-gated bring-up (per wolf_mem header).
//  - src_addr is 32-bit (wolf_dma packed-gfx byte index is [31:0], vs Y-unit [23:0]).
//  - autoerase is RETAINED INERT in wolf_mem (Wolf has no autoerase_line); the
//    erase_* ports are kept for structural parity and left drivable by the top.
//
// Interrupts (P0016 semantics, inherited): DMA-done ASSERTS wolf_dma.blit_irq (MAME
// dma_callback), any DMA COMMAND write CLEARS it (MAME dma_w). That is
// wolf_dma.blit_irq -> the int1 output -> tms34010_core.lint1_in. The game's
// blit-queue pump ISR (INT1 vector) depends on it.

`default_nettype none

// Mirror wolf_mem's synthesis auto-defines so the guarded ports/wiring here match.
`ifdef SYNTHESIS
  `ifndef USE_EXT_GFX
    `define USE_EXT_GFX
  `endif
  `ifndef USE_EXT_ROM
    `define USE_EXT_ROM
  `endif
  `ifndef USE_SDRAM_VRAM
    `define USE_SDRAM_VRAM
  `endif
  `ifndef USE_HW_RAM
    `define USE_HW_RAM
  `endif
`endif
`ifdef USE_EXT_GFX
  `define YM_EXT_RD
`endif
`ifdef USE_EXT_ROM
  `ifndef YM_EXT_RD
    `define YM_EXT_RD
  `endif
`endif

module wolf_memsys
  import wolf_pkg::*;
#(
  // Program-ROM sizing (the wolf boot TB pins the umk3_maindata layout: the whole
  // 0xFF800000-0xFFFFFFFF window is 0x80000 words == the maincpu region, mapped 1:1,
  // so ROM_WORDS=0x80000 and ROM_PROG_OFF=0). Defaults keep tb_wolf_mem-style hosts.
  parameter int          ROM_WORDS    = 32'h80000,
  parameter logic [27:0] ROM_PROG_OFF = 28'h0,
  parameter              ROM_HEX      = "umk3_maindata.hex",
  parameter              GFX_HEX      = "build/umk3_gfx.hex",
  parameter              CMOS_HEX     = "build/umk3_cmos.hex" // sim-only warm-CMOS seed
                                                              // (only used under `ifdef WOLF_CMOS_SEED)
)(
  input  logic        clk,
  input  logic        rst,

  // CPU (TMS34010 core) request-valid memory interface.
  input  logic        mem_req,
  input  logic        mem_we,
  input  logic [31:0] mem_addr,          // bit address
  input  logic  [5:0] mem_size,          // field width 1..32
  input  logic [31:0] mem_wdata,
  output logic [31:0] mem_rdata,
  output logic        mem_ack,

  // Unpacked-gfx source (to external gfx ROM / SDRAM): 1 byte/pixel. 32-bit byte
  // index (wolf_dma packed-gfx offset space is 32-bit, vs Y-unit 24).
  output logic        src_req,
  output logic [31:0] src_addr,
  input  logic  [7:0] src_data,
  input  logic        src_ack,

  // Player inputs: packed {port3, port2, port1, port0}, all ACTIVE-LOW.
  input  logic [63:0] inputs,

  // DMA-done interrupt line -> TMS34010 LINT1 (wolf_dma.blit_irq; P0016 semantics).
  output logic        int1,

  // ---- Sound: DCS byte latch (0x01680000 sound_r/w) ----------------------------
  output logic        snd_data_wr,       // 1-clk strobe: data_w(snd_data_o)
  output logic [7:0]  snd_data_o,        // sound command byte (D[7:0])
  output logic        snd_reset,         // DCS reset (io_w case1: reset_w(~D[4]))
  input  logic [7:0]  snd_rdata,         // dcs.data_r()    -> R_SOUND read
  input  logic [15:0] snd_stat,          // dcs.control_r() -> io_r case4 low bits

  // ---- Security: MIDWAY_SERIAL_PIC (0x01600000 security_r/w) --------------------
  output logic        pic_wr,            // 1-clk strobe: pic.write(pic_wdata)
  output logic [7:0]  pic_wdata,         // security_w D[7:0]
  output logic        pic_reset,         // io_w case1 bit5
  input  logic [7:0]  pic_rdata,         // pic.read()     -> R_SECURITY read
  input  logic [3:0]  pic_status,        // pic.status_r() -> io_r case4 bits 15:12

  // ---- Watchdog (io_w case3 strobe) --------------------------------------------
  output logic        watchdog_kick,

  // ---- CONTROL taps ------------------------------------------------------------
  output logic [1:0]  gfxbank_o,         // control[9:8]: 8MB gfx quadrant select

  // Autoerase sweep trigger (retained INERT on Wolf; drivable by the top).
  input  logic        erase_start,
  input  logic [8:0]  erase_row0,
  input  logic [9:0]  erase_lines,
  output logic        erase_busy,

  // Observability
  output logic        blit_busy
`ifdef YM_EXT_RD
  // CPU read-only external port (gfx/ROM in SDRAM) — exposed to the top controller.
  , output logic        cpu_gfx_rd
  , output logic [23:0] cpu_gfx_raddr
  , input  logic [7:0]  cpu_gfx_rdata
  , input  logic        cpu_gfx_rack
`endif
`ifdef USE_SDRAM_VRAM
  // VRAM SDRAM channel + video scanout read port — exposed to the top controller/video.
  , input  logic        scan_req
  , input  logic [17:0] scan_addr
  , output logic [15:0] scan_data
  , output logic        scan_ack
  , output logic [24:0] vsd_addr
  , output logic [15:0] vsd_din
  , output logic [1:0]  vsd_be
  , output logic        vsd_rd
  , output logic        vsd_wr
  , input  logic [15:0] vsd_dout
  , input  logic        vsd_ack
`endif
`ifdef USE_HW_RAM
  // Palette write-tap -> video scanout mirror (wolf_palram, in wolf_top).
  , output logic        palv_we_a
  , output logic [14:0] palv_aa
  , output logic [15:0] palv_awd
  , output logic        palv_we_b
  , output logic [14:0] palv_ba
  , output logic [15:0] palv_bwd
`endif
);

  // ---- DMA-region detect (0x01A00000 and its 0x080000 mirror) -----------
  // Both 0x01A00000 and 0x01A80000 live under top-12-bits == 0x01a (wolf_mem's
  // decode also routes 0x01a -> R_DMA). Same key as the Y-unit donor.
  wire is_dma_now = (mem_addr[31:20] == 12'h01A);

  // ---- wolf_mem (all non-DMA regions) -----------------------------------
  logic        mem_req_m;
  logic [31:0] mem_rdata_m;
  logic        mem_ack_m;

  // ---- wolf_dma blitter -------------------------------------------------
  logic        dma_reg_we;
  logic  [3:0] dma_reg_addr;
  logic [15:0] dma_reg_wdata;
  logic [15:0] dma_reg_rdata;
  logic        dma_fb_we;
  logic [FB_ADDR_W-1:0] dma_fb_addr;
  logic [15:0] dma_fb_wdata;
  logic [15:0] dma_palette;

  // blitter fb write completion: SDRAM path drives it from wolf_mem; BRAM path = 1-cycle.
`ifdef USE_SDRAM_VRAM
  logic mem_fb_ack;
  wire  dma_fb_ack = mem_fb_ack;
`else
  wire  dma_fb_ack = 1'b1;
`endif

  wolf_mem #(
    .ROM_WORDS(ROM_WORDS), .ROM_PROG_OFF(ROM_PROG_OFF),
    .ROM_HEX(ROM_HEX), .GFX_HEX(GFX_HEX), .CMOS_HEX(CMOS_HEX)
  ) u_mem (
    .clk(clk), .rst(rst),
    .mem_req(mem_req_m), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata_m), .mem_ack(mem_ack_m),
    .fb_we(dma_fb_we), .fb_addr(dma_fb_addr), .fb_wdata(dma_fb_wdata),
    .dma_palette(dma_palette),
    .inputs(inputs),
    .snd_data_wr(snd_data_wr), .snd_data_o(snd_data_o), .snd_reset(snd_reset),
    .snd_rdata(snd_rdata), .snd_stat(snd_stat),
    .pic_wr(pic_wr), .pic_wdata(pic_wdata), .pic_reset(pic_reset),
    .pic_rdata(pic_rdata), .pic_status(pic_status),
    .watchdog_kick(watchdog_kick), .gfxbank_o(gfxbank_o),
    .erase_start(erase_start), .erase_row0(erase_row0),
    .erase_lines(erase_lines), .erase_busy(erase_busy)
`ifdef YM_EXT_RD
    , .gfx_rd(cpu_gfx_rd), .gfx_raddr(cpu_gfx_raddr),
      .gfx_rdata(cpu_gfx_rdata), .gfx_rack(cpu_gfx_rack)
`endif
`ifdef USE_SDRAM_VRAM
    , .fb_ack(mem_fb_ack)
    , .scan_req(scan_req), .scan_addr(scan_addr), .scan_data(scan_data), .scan_ack(scan_ack)
    , .vsd_addr(vsd_addr), .vsd_din(vsd_din), .vsd_be(vsd_be), .vsd_rd(vsd_rd), .vsd_wr(vsd_wr)
    , .vsd_dout(vsd_dout), .vsd_ack(vsd_ack)
`endif
`ifdef USE_HW_RAM
    , .palv_we_a(palv_we_a), .palv_aa(palv_aa), .palv_awd(palv_awd)
    , .palv_we_b(palv_we_b), .palv_ba(palv_ba), .palv_bwd(palv_bwd)
`endif
  );

  wolf_dma u_dma (
    .clk(clk), .rst(rst),
    .reg_we(dma_reg_we), .reg_addr(dma_reg_addr),
    .reg_wdata(dma_reg_wdata), .reg_rdata(dma_reg_rdata),
    .src_req(src_req), .src_addr(src_addr), .src_data(src_data), .src_ack(src_ack),
    .fb_we(dma_fb_we), .fb_addr(dma_fb_addr), .fb_wdata(dma_fb_wdata),
    .fb_ack(dma_fb_ack),   // SDRAM: wolf_mem.fb_ack (blitter self-paces); BRAM: 1'b1
    .busy(blit_busy), .blit_irq(int1), .dma_palette(dma_palette)   // P0016: -> LINT1
  );

  // ---- DMA register access FSM ------------------------------------------
  // The DMA registers are 16-bit at word-aligned bit addresses (reg offset =
  // addr[7:4]). The 34010 memory system splits a >16-bit field write into
  // consecutive word writes, so a 32-bit field write to offset N updates offset N
  // (low word) AND N+1 (high word) — MAME calls dma_w twice. wolf_dma maps the
  // raw offset (0..15) to a regnum via dma_regmap(DMA_CONFIG[5]) and triggers on a
  // DMA_COMMAND write with bit15; the FSM here only sequences the two word writes.
  typedef enum logic [1:0] { D_IDLE, D_LO, D_HI, D_ACKR } dstate_t;
  dstate_t dstate;
  logic [31:0] d_addr_q;
  logic        d_we_q;
  logic [31:0] d_wd_q;
  logic  [5:0] d_sz_q;
  logic        dma_ack;

  wire d_second = (dstate == D_HI);
  assign dma_reg_addr  = d_second ? (d_addr_q[7:4] + 4'd1) : d_addr_q[7:4];
  assign dma_reg_wdata = d_second ? d_wd_q[31:16]          : d_wd_q[15:0];
  assign dma_reg_we    = (dstate == D_LO) || (dstate == D_HI); // only entered on writes

  always_ff @(posedge clk) begin
    if (rst) begin
      dstate  <= D_IDLE;
      dma_ack <= 1'b0;
    end else begin
      unique case (dstate)
        D_IDLE: begin
          dma_ack <= 1'b0;
          if (mem_req && is_dma_now && !mem_ack) begin
            d_addr_q <= mem_addr;
            d_we_q   <= mem_we;
            d_wd_q   <= mem_wdata;
            d_sz_q   <= mem_size;
            dstate   <= mem_we ? D_LO : D_ACKR;
          end
        end
        D_LO:   dstate <= (d_sz_q > 6'd16) ? D_HI : D_ACKR; // reg offset written this edge
        D_HI:   dstate <= D_ACKR;                           // reg offset+1 written this edge
        D_ACKR: begin dma_ack <= 1'b1; dstate <= D_IDLE; end
        default: dstate <= D_IDLE;
      endcase
    end
  end

  // ---- output mux -------------------------------------------------------
  // Route the request: DMA region -> the DMA FSM (mem_req_m held low so
  // wolf_mem ignores it); everything else -> wolf_mem.
  assign mem_req_m = mem_req && !is_dma_now;
  assign mem_ack   = is_dma_now ? dma_ack : mem_ack_m;
  assign mem_rdata = is_dma_now ? {16'h0000, dma_reg_rdata} : mem_rdata_m;

endmodule

`default_nettype wire
