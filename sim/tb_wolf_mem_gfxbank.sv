// tb_wolf_mem_gfxbank.sv — discriminating gate for the USE_DDR3_GFX gfxbank offset
// on the CPU gfx-window (R_GFX) external fetch in wolf_mem.sv:
//
//   ext_base = {gfxbank, 23'd0} + 26'((widx - WB_GFX) << 1)
//
// Gospel: midwunit_gfxrom_r (mame-gospel/midway/midtunit_v.cpp:244-248) reads
// &m_gfxrom[m_gfxbank_offset[0]]; midwunit_control_w (midtunit_v.cpp:381) sets
// m_gfxbank_offset[0] = 0x800000 * ((control >> 8) & 3). gfxbank = CONTROL[9:8],
// CONTROL @ 0x01B00000 (R_CTRL).
//
// This branch is compiled by NO other gate (the Questa boot smoke builds without
// USE_DDR3_GFX). Compile: -DUSE_EXT_GFX -DUSE_DDR3_GFX (USE_EXT_GFX turns on the
// YM_EXT_RD external-fetch port; USE_DDR3_GFX enables the bank term under test).
//
// Method (mirrors tb_yunit_gfx driving style + tb_wolf_mem xfer protocol):
//   1. CPU 16-bit WRITE to CONTROL sets gfxbank.
//   2. CPU 16-bit READ from R_GFX @ 0x02000000 + K*16 runs the 6-byte M_GFX fetch.
//   3. The behavioral gfx server logs every acked gfx_raddr; after the read we check
//      ALL SIX addresses == bank*0x800000 + K*2 + i (i = 0..5)  [direct address gate]
//      and mem_rdata == the field extracted from the 6 served bytes, which are a
//      function of the FULL 26-bit banked address              [data-path gate].
//   Banks exercised: 0 (reset default, no CONTROL write), 2, 3, 1, then back to 0
//   via an explicit CONTROL write (proves the capture updates, not just resets).
//
// Would this gate FAIL if the change were reverted?  YES: with the bank term
// deleted (ext_base = (widx-WB_GFX)<<1 only), every bank!=0 case fails both the
// address check (exp has +bank<<23) and the data check (bytes served from the
// wrong 26-bit address). Proven by the mutation run in run_wolf_mem_gfxbank.sh
// (MUTATE=1). No tolerance, no skipped case.

`default_nettype none
`timescale 1ns/1ps

module tb_wolf_mem_gfxbank;
  import wolf_pkg::*;
  localparam logic [27:0] WB_GFX = 28'(WMAP_GFX_BASE >> 4);

  logic clk = 0, rst = 1;
  always #5 clk = ~clk;

  // CPU request port (TMS34010 req/ack protocol, as in tb_wolf_mem)
  logic        mem_req = 0, mem_we = 0;
  logic [31:0] mem_addr = 0, mem_wdata = 0;
  logic  [5:0] mem_size = 0;
  logic [31:0] mem_rdata;
  logic        mem_ack;

  // external gfx/ROM fetch port (YM_EXT_RD)
  logic        gfx_rd;
  logic [25:0] gfx_raddr;
  logic  [7:0] gfx_rdata;
  logic        gfx_rack;

  // unused DUT taps
  logic        snd_data_wr, snd_reset, pic_wr, pic_reset, watchdog_kick;
  logic  [7:0] snd_data_o, pic_wdata;
  logic  [1:0] gfxbank_o;

  wolf_mem #(.ROM_WORDS(256), .RAM_WORDS(256), .VRAM_WORDS(256),
             .PAL_WORDS(256), .CMOS_WORDS(256), .GFX_PIXELS(256),
             .ROM_HEX("nonexistent.hex"), .GFX_HEX("nonexistent.hex")) dut (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .fb_we(1'b0), .fb_addr(19'h0), .fb_wdata(16'h0), .dma_palette(16'h0),
    .inputs(64'hFFFF_FFFF_FFFF_FFFF),
    .snd_data_wr(snd_data_wr), .snd_data_o(snd_data_o), .snd_reset(snd_reset),
    .snd_rdata(8'h00), .snd_stat(16'h0000),
    .pic_wr(pic_wr), .pic_wdata(pic_wdata), .pic_reset(pic_reset),
    .pic_rdata(8'h00), .pic_status(4'h0),
    .watchdog_kick(watchdog_kick), .gfxbank_o(gfxbank_o),
    .erase_start(1'b0), .erase_row0(9'h0), .erase_lines(10'h0), .erase_busy(),
    .gfx_rd(gfx_rd), .gfx_raddr(gfx_raddr), .gfx_rdata(gfx_rdata), .gfx_rack(gfx_rack)
  );

  // ---- behavioral gfx server (mirrors tb_yunit_gfx: 1-cycle latency, one ack
  // pulse per gfx_rd rising edge; byte value is a function of the FULL 26-bit
  // address, so a wrong bank corrupts the served data too) ----------------------
  function automatic logic [7:0] gfxbyte(input logic [25:0] a);
    gfxbyte = a[7:0] ^ a[15:8] ^ a[23:16] ^ {6'd0, a[25:24]};
  endfunction

  // per-CPU-read address log: the DUT fetches exactly 6 bytes per R_GFX read
  logic [25:0] addr_log [0:7];
  int          n_fetch = 0;

  logic gfx_rd_d = 0;
  always @(posedge clk) begin
    gfx_rd_d <= gfx_rd;
    gfx_rack <= 1'b0;
    if (gfx_rd & ~gfx_rd_d) begin
      gfx_rdata <= gfxbyte(gfx_raddr);
      gfx_rack  <= 1'b1;
      if (n_fetch < 8) addr_log[n_fetch] = gfx_raddr;
      n_fetch   <= n_fetch + 1;
    end
  end

  // ---- CPU protocol tasks (verbatim style from tb_wolf_mem) --------------------
  task automatic xfer(input logic we, input [31:0] addr, input [5:0] size,
                      input [31:0] wdata, output [31:0] rdata);
    begin
      @(posedge clk);
      mem_req <= 1'b1; mem_we <= we; mem_addr <= addr; mem_size <= size; mem_wdata <= wdata;
      @(posedge clk);
      while (!mem_ack) @(posedge clk);
      rdata = mem_rdata;
      mem_req <= 1'b0; mem_we <= 1'b0;
      @(posedge clk);
    end
  endtask
  task automatic wr(input [31:0] addr, input [5:0] size, input [31:0] d);
    logic [31:0] dump; begin xfer(1'b1, addr, size, d, dump); end
  endtask

  int errors = 0;

  // one banked gfx-window read + full check (6 fetch addresses + extracted data)
  task automatic gfx_read_check(input [1:0] bank, input [27:0] k, input string nm);
    logic [31:0] addr, got;
    logic [25:0] exp_base;
    logic [47:0] win, mask;
    logic  [3:0] boff;
    logic [31:0] exp_data;
    begin
      addr     = 32'(WMAP_GFX_BASE) + 32'(k << 4);      // widx = WB_GFX + k, boff = 0
      exp_base = ({24'd0, bank} << 23) + 26'(k << 1);   // bank*0x800000 + k*2
      n_fetch  = 0;
      xfer(1'b0, addr, 6'd16, 32'h0, got);
      // (a) DIRECT address gate: exactly 6 fetches at exp_base+0..5
      if (n_fetch !== 6) begin
        $display("FAIL %-12s bank=%0d k=%07x: n_fetch=%0d expected 6", nm, bank, k, n_fetch);
        errors++;
      end else begin
        for (int i = 0; i < 6; i++) begin
          if (addr_log[i] !== exp_base + 26'(i)) begin
            $display("FAIL %-12s bank=%0d k=%07x: fetch[%0d] raddr=%07x expected %07x",
                     nm, bank, k, i, addr_log[i], exp_base + 26'(i));
            errors++;
          end
        end
      end
      // (b) data gate: 16-bit field @ boff 0 from the 6-byte window at the BANKED base
      boff = addr[3:0];
      win  = {gfxbyte(exp_base+26'd5), gfxbyte(exp_base+26'd4), gfxbyte(exp_base+26'd3),
              gfxbyte(exp_base+26'd2), gfxbyte(exp_base+26'd1), gfxbyte(exp_base+26'd0)};
      mask = (48'd1 << 16) - 48'd1;
      exp_data = 32'((win >> boff) & mask);
      if (got !== exp_data) begin
        $display("FAIL %-12s bank=%0d k=%07x: rdata=%08x expected %08x", nm, bank, k, got, exp_data);
        errors++;
      end
      if (errors == 0)
        $display("ok:  %-12s bank=%0d k=%07x base=%07x rdata=%08x", nm, bank, k, exp_base, got);
    end
  endtask

  // CONTROL write setting gfxbank = CONTROL[9:8] (midtunit_v.cpp:381), then verify
  // the DUT's own captured-bank tap before using it.
  task automatic set_bank(input [1:0] bank);
    begin
      wr(32'h01B00000, 6'd16, {22'd0, bank, 8'h00});
      if (gfxbank_o !== bank) begin
        $display("FAIL set_bank: gfxbank_o=%0d expected %0d", gfxbank_o, bank);
        errors++;
      end
    end
  endtask

  localparam logic [27:0] K = 28'h0001234;   // window word offset under test

  initial begin
    repeat (4) @(posedge clk);
    rst <= 0;
    @(posedge clk);

    // bank 0 by RESET default (no CONTROL write yet): no offset
    gfx_read_check(2'd0, K,        "bank0_reset");
    gfx_read_check(2'd0, 28'd0,    "bank0_k0");

    // bank 2 (the task's primary case): +0x1000000
    set_bank(2'd2);
    gfx_read_check(2'd2, K,        "bank2");
    gfx_read_check(2'd2, 28'd0,    "bank2_k0");

    // bank 3: +0x1800000
    set_bank(2'd3);
    gfx_read_check(2'd3, K,        "bank3");

    // bank 1: +0x0800000 (the NBA DIAG IROMCHIPS1_8MEG consumer)
    set_bank(2'd1);
    gfx_read_check(2'd1, K,        "bank1");

    // back to bank 0 via an explicit CONTROL write (capture updates, not just reset)
    set_bank(2'd0);
    gfx_read_check(2'd0, K,        "bank0_rewrite");

    if (errors == 0) $display("PASS: tb_wolf_mem_gfxbank (all checks)");
    else             $display("RESULT: %0d error(s)", errors);
    $finish;
  end

  initial begin #500000; $display("FAIL: global timeout"); $finish; end

endmodule

`default_nettype wire
