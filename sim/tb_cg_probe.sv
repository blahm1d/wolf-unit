// tb_cg_probe.sv — minimal repro: two cg reads at different lines against a preloaded
// DDR3 model, full signal visibility. Chasing: e2e shows 100% of cg reads serving wrong
// data through the fill path while src reads (incl. misses) are bit-exact.
`timescale 1ns/1ps
module tb_cg_probe;
  logic clk = 0; always #5 clk = ~clk;
  logic rst, sdram_por;

  logic        src_req = 0; logic [31:0] src_addr = 0; logic [7:0] src_data; logic src_ack;
  logic        cg_req = 0;  logic [25:0] cg_addr = 0;  logic [7:0] cg_data;  logic cg_ack;
  logic        dl_wr = 0;   logic [24:0] dl_addr = 0;  logic [7:0] dl_data = 0; logic dl_ack;
  logic [25:0] dbg_wbeats;  logic [15:0] dbg_srd, dbg_cgrd;

  logic [28:0] DA; logic [7:0] DB; logic DR, DW; logic [63:0] DD; logic [7:0] DBE;
  logic BUSY; logic [63:0] DOUT; logic DRDY;

  wolf_gfx_ddr_top dut (
    .clk(clk), .rst(rst), .sdram_por(sdram_por),
    .src_req(src_req), .src_addr(src_addr), .src_data(src_data), .src_ack(src_ack),
    .cg_req(cg_req), .cg_addr(cg_addr), .cg_data(cg_data), .cg_ack(cg_ack),
    .dl_wr(dl_wr), .dl_addr(dl_addr), .dl_data(dl_data), .dl_ack(dl_ack),
    .dbg_wbeats(dbg_wbeats), .dbg_srd(dbg_srd), .dbg_cgrd(dbg_cgrd),
    .ddram_addr(DA), .ddram_burstcnt(DB), .ddram_rd(DR), .ddram_we(DW),
    .ddram_din(DD), .ddram_be(DBE),
    .ddram_busy(BUSY), .ddram_dout(DOUT), .ddram_dout_ready(DRDY));

  ddr3_avalon_model #(.BASE(29'h6800000), .SW(20)) mdl (
    .clk(clk), .addr(DA), .burstcnt(DB), .rd(DR), .we(DW), .din(DD), .be(DBE),
    .busy(BUSY), .dout(DOUT), .dout_ready(DRDY),
    .cfg_busy(3'd2), .cfg_rlat(4'd3), .cfg_maxburst(8'd32), .cfg_gapevery(4'd7),
    .cfg_ignore_be(1'b1), .cfg_write_lat(8'd255));

  task automatic rd_cg(input [25:0] a);
    begin
      @(posedge clk); cg_addr <= a; cg_req <= 1'b1;
      @(posedge clk); while (!cg_ack) @(posedge clk);
      $display("[cg] addr=%h got=%h exp=%h  %s", a, cg_data, a[7:0] ^ 8'h5a,
               (cg_data === (a[7:0] ^ 8'h5a)) ? "OK" : "** WRONG **");
      cg_req <= 1'b0; @(posedge clk);
    end
  endtask

  int i;
  initial begin
    // preload the model region directly: byte at addr = addr[7:0]^0x5a
    sdram_por = 1; rst = 1;
    repeat (8) @(posedge clk); sdram_por <= 0;
    for (i = 0; i < 4096; i = i + 1)
      mdl.mem[i >> 3][(i & 7) * 8 +: 8] = i[7:0] ^ 8'h5a;
    repeat (20) @(posedge clk);
    rst <= 0;
    repeat (10) @(posedge clk);

    $display("--- two cg reads, different lines (both misses) ---");
    rd_cg(26'h0000050);
    rd_cg(26'h00000a0);
    $display("--- re-read same line (hit path) ---");
    rd_cg(26'h00000a1);
    $finish;
  end

  // trace the owner + serve internals every cycle once a request is live
  always @(posedge clk) if (cg_req || dut.cg_pend || dut.cg_done || cg_ack)
    $display("t=%0t ost=%0d cg_pend=%b cg_done=%b cg_ack=%b cg_hit=%b hit_q=%b qaddr=%h byteq=%h line_valid=%b tag=%h o_is_src=%b",
             $time, dut.ost, dut.cg_pend, dut.cg_done, cg_ack, dut.cg_hit, dut.cg_hit_q,
             dut.cg_qaddr, dut.cg_byte_q, dut.line_valid, dut.line_tag, dut.o_is_src);
endmodule
