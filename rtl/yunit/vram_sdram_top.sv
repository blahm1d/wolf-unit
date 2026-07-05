// vram_sdram_top.sv — Phase 6 W1f: the whole VRAM-in-SDRAM subsystem behind ONE 16-bit
// SDRAM channel. Multiplexes the VRAM accessors — CPU field RMW (vram_sdram), the blitter
// fb write (fire-and-forget -> given an fb_ack so the blitter self-paces), and (added next)
// the autoerase row-copy — via a grant-held transaction arbiter. Swaps in for yunit_mem's
// 2-port BRAM VRAM engine once proven. Priority: CPU field > fb write (they are time-
// disjoint in practice — the CPU polls, not draws, during blits).
`timescale 1ns/1ps
`default_nettype none
module vram_sdram_top #(
  parameter int VRAMW     = 32'h40000,
  parameter int SD_AW     = 21,
  parameter [SD_AW-1:0] VRAM_BASE = '0
)(
  input  logic         clk,
  input  logic         rst,
  // CPU field access (passthrough to vram_sdram)
  input  logic         req,
  input  logic         we,
  input  logic [27:0]  widx,
  input  logic [3:0]   boff,
  input  logic [5:0]   sz,
  input  logic [31:0]  wd,
  input  logic         videobank,
  input  logic [15:0]  dma_palette,
  output logic [31:0]  rdata,
  output logic         done,
  // blitter framebuffer write (fire req; wait for fb_ack before the next)
  input  logic         fb_we,
  input  logic [17:0]  fb_addr,
  input  logic [15:0]  fb_wdata,
  output logic         fb_ack,
  // shared single-word SDRAM channel
  output logic [SD_AW-1:0] sd_addr,
  output logic [15:0]  sd_din,
  output logic [1:0]   sd_be,
  output logic         sd_rd,
  output logic         sd_wr,
  input  logic [15:0]  sd_dout,
  input  logic         sd_ack
);
  // ---- CPU field engine ----
  logic [SD_AW-1:0] c_addr; logic [15:0] c_din; logic [1:0] c_be; logic c_rd, c_wr, c_active;
  vram_sdram #(.VRAMW(VRAMW), .SD_AW(SD_AW), .VRAM_BASE(VRAM_BASE)) u_cpu (
    .clk(clk), .rst(rst), .req(req), .we(we), .widx(widx), .boff(boff), .sz(sz),
    .wd(wd), .videobank(videobank), .dma_palette(dma_palette), .rdata(rdata), .done(done),
    .active(c_active),
    .sd_addr(c_addr), .sd_din(c_din), .sd_be(c_be), .sd_rd(c_rd), .sd_wr(c_wr),
    .sd_dout(sd_dout), .sd_ack(c_ack_i));

  // ---- blitter fb writer: buffer ONE fb_we, write it, ack ----
  logic [17:0] f_a; logic [15:0] f_d; logic f_pending;
  always_ff @(posedge clk) begin
    if (rst) begin f_pending <= 1'b0; fb_ack <= 1'b0; end
    else begin
      fb_ack <= 1'b0;
      if (!f_pending) begin
        if (fb_we) begin f_a <= fb_addr; f_d <= fb_wdata; f_pending <= 1'b1; end
      end else if (f_ack_i) begin
        f_pending <= 1'b0; fb_ack <= 1'b1;
      end
    end
  end

  // ---- grant-held transaction arbiter (CPU field > fb) ----
  wire cpu_req = c_rd | c_wr;
  wire fb_req  = f_pending;
  logic [1:0] gnt; logic gnt_held; logic [1:0] gnt_r;
  always_comb begin
    if (gnt_held)      gnt = gnt_r;
    else if (cpu_req)  gnt = 2'd1;
    else if (fb_req)   gnt = 2'd2;
    else               gnt = 2'd0;
  end
  always_ff @(posedge clk) begin
    if (rst) begin gnt_held <= 1'b0; gnt_r <= 2'd0; end
    else if (!gnt_held) begin
      if (gnt != 2'd0) begin gnt_held <= 1'b1; gnt_r <= gnt; end
    end else if (sd_ack) begin
      gnt_held <= 1'b0;                 // transaction complete -> re-arbitrate
    end
  end

  // ---- route the granted requester to the shared SDRAM port; ack back to it only ----
  logic c_ack_i, f_ack_i;
  always_comb begin
    sd_addr = '0; sd_din = 16'h0; sd_be = 2'b00; sd_rd = 1'b0; sd_wr = 1'b0;
    c_ack_i = 1'b0; f_ack_i = 1'b0;
    case (gnt)
      2'd1: begin                        // CPU field
        sd_addr = c_addr; sd_din = c_din; sd_be = c_be; sd_rd = c_rd; sd_wr = c_wr;
        c_ack_i = sd_ack;
      end
      2'd2: begin                        // fb write (full-word)
        sd_addr = VRAM_BASE + {{(SD_AW-18){1'b0}}, f_a}; sd_din = f_d; sd_be = 2'b11; sd_wr = f_pending;
        f_ack_i = sd_ack;
      end
      default: ;
    endcase
  end
endmodule
`default_nettype wire
