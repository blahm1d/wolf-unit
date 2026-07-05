// tb_yunit_hwram.sv — Phase 6 W1c: verify the clocked BRAM field engine
// (USE_HW_RAM) for RAM/PAL/CMOS is byte-identical to the field-RMW contract.
// Compile with +define+USE_HW_RAM. Drives field writes + reads (aligned, boff,
// straddling 2 & 3 words) and self-checks every read against an independent
// TB-side window RMW reference model (the same math as read_word/merged_s).
`timescale 1ns/1ps
`default_nettype none
module tb_yunit_hwram;
  import yunit_pkg::*;
  localparam logic [27:0] WB_RAM  = 28'(YMAP_RAM_BASE  >> 4);
  localparam logic [27:0] WB_PAL  = 28'(YMAP_PAL_BASE  >> 4);
  localparam logic [27:0] WB_CMOS = 28'(YMAP_CMOS_BASE >> 4);

  logic clk=0, rst=1; always #5 clk=~clk;
  logic mem_req=0, mem_we=0; logic [31:0] mem_addr=0; logic [5:0] mem_size=0;
  logic [31:0] mem_wdata=0, mem_rdata; logic mem_ack;

  yunit_mem u (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr), .mem_size(mem_size),
    .mem_wdata(mem_wdata), .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .fb_we(1'b0), .fb_addr('0), .fb_wdata('0), .dma_palette('0),
    .inputs('1), .snd_select(), .snd_trig(), .snd_reset(),
    .erase_start(1'b0), .erase_row0('0), .erase_lines('0), .erase_busy());

  // ---- independent reference: flat word arrays + window RMW (matches contract) --
  localparam int NR = 4096;                          // reference window (indices 0..NR-1)
  logic [15:0] refr [0:NR-1];                        // RAM ref
  logic [15:0] refp [0:NR-1];                        // PAL ref
  logic [15:0] refc [0:NR-1];                        // CMOS ref (page 0 only in test)
  initial begin for (int i=0;i<NR;i++) begin refr[i]=0; refp[i]=0; refc[i]=0; end end

  function automatic logic [15:0] rget(input int sel, input int k);
    if (k<0 || k>=NR) rget=16'h0;
    else rget = (sel==0)?refr[k] : (sel==1)?refp[k] : refc[k];
  endfunction
  task automatic rput(input int sel, input int k, input logic [15:0] v);
    if (k>=0 && k<NR) begin
      if (sel==0) refr[k]=v; else if (sel==1) refp[k]=v; else refc[k]=v;
    end
  endtask
  // reference field write (window RMW) into the selected ref array at rel word k0
  task automatic ref_write(input int sel, input int k0, input logic [3:0] boff,
                           input logic [5:0] sz, input logic [31:0] data);
    logic [47:0] win, smask, merged; logic [5:0] lastb;
    win   = {rget(sel,k0+2), rget(sel,k0+1), rget(sel,k0)};
    smask = ((48'd1<<sz)-48'd1) << boff;
    lastb = boff + sz - 6'd1;
    merged= (win & ~smask) | (({16'h0,data}<<boff) & smask);
    rput(sel,k0,   merged[15:0]);
    if (lastb>=6'd16) rput(sel,k0+1, merged[31:16]);
    if (lastb>=6'd32) rput(sel,k0+2, merged[47:32]);
  endtask
  function automatic logic [31:0] ref_read(input int sel, input int k0,
                                           input logic [3:0] boff, input logic [5:0] sz);
    logic [47:0] win, mask;
    win  = {rget(sel,k0+2), rget(sel,k0+1), rget(sel,k0)};
    mask = (48'd1<<sz)-48'd1;
    ref_read = 32'((win>>boff) & mask);
  endfunction

  // ---- DUT drivers ----
  function automatic logic [31:0] mkaddr(input int sel, input int k0, input logic [3:0] boff);
    logic [27:0] wb;
    wb = (sel==0)?WB_RAM : (sel==1)?WB_PAL : WB_CMOS;
    mkaddr = {(wb + k0[27:0]), boff};
  endfunction
  task automatic do_write(input int sel, input int k0, input logic [3:0] boff,
                          input logic [5:0] sz, input logic [31:0] data);
    @(posedge clk);
    mem_addr <= mkaddr(sel,k0,boff); mem_size <= sz; mem_wdata <= data;
    mem_we <= 1'b1; mem_req <= 1'b1;
    @(posedge clk); mem_req <= 1'b0; mem_we <= 1'b0;
    while (!mem_ack) @(posedge clk);
    @(posedge clk);
    ref_write(sel,k0,boff,sz,data);
  endtask

  int errs=0, nchk=0;
  task automatic do_read_chk(input int sel, input int k0, input logic [3:0] boff,
                             input logic [5:0] sz, input string nm);
    logic [31:0] got, exp;
    @(posedge clk);
    mem_addr <= mkaddr(sel,k0,boff); mem_size <= sz; mem_we <= 1'b0; mem_req <= 1'b1;
    @(posedge clk); mem_req <= 1'b0;
    while (!mem_ack) @(posedge clk);
    got = mem_rdata; exp = ref_read(sel,k0,boff,sz);
    @(posedge clk);
    nchk++;
    if (got === exp) $display("PASS %-16s sel=%0d k=%0d boff=%0d sz=%0d = %08x", nm,sel,k0,boff,sz,got);
    else begin $display("FAIL %-16s sel=%0d k=%0d boff=%0d sz=%0d got=%08x exp=%08x", nm,sel,k0,boff,sz,got,exp); errs++; end
  endtask

  initial begin
    repeat (4) @(posedge clk); rst <= 1'b0; repeat (2) @(posedge clk);

    // RAM (sel 0): aligned word, then read back
    do_write(0, 10, 4'd0, 6'd16, 32'hBEEF); do_read_chk(0,10,4'd0,6'd16,"ram_aligned");
    // RAM: 32-bit straddle across 2 words
    do_write(0, 20, 4'd0, 6'd32, 32'hDEADBEEF); do_read_chk(0,20,4'd0,6'd32,"ram_word32");
    // RAM: field at bit offset, straddles into word+1
    do_write(0, 30, 4'd12, 6'd16, 32'h5A5A); do_read_chk(0,30,4'd12,6'd16,"ram_boff12");
    // RAM: 32-bit field at boff 8 -> straddles into word+2 (rare 3-word case)
    do_write(0, 40, 4'd8, 6'd32, 32'h12345678); do_read_chk(0,40,4'd8,6'd32,"ram_3word");
    // RAM: partial-field overwrite of an existing word (RMW byte-preserve)
    do_write(0, 10, 4'd0, 6'd8, 32'h00A5); do_read_chk(0,10,4'd0,6'd16,"ram_rmw_lo");
    do_read_chk(0,10,4'd8,6'd8,"ram_rmw_hi");   // high byte must survive

    // PAL (sel 1)
    do_write(1, 5, 4'd0, 6'd16, 32'hCAFE); do_read_chk(1,5,4'd0,6'd16,"pal_aligned");
    do_write(1, 7, 4'd4, 6'd16, 32'h0F0F); do_read_chk(1,7,4'd4,6'd16,"pal_boff4");

    // CMOS (sel 2) — small aligned accesses (page 0)
    do_write(2, 3, 4'd0, 6'd8, 32'h007E); do_read_chk(2,3,4'd0,6'd8,"cmos_byte");
    do_write(2, 3, 4'd8, 6'd8, 32'h0081); do_read_chk(2,3,4'd0,6'd16,"cmos_word");

    if (errs==0) $display("== tb_yunit_hwram PASS (clocked BRAM engine == field contract, %0d reads)", nchk);
    else         $display("== tb_yunit_hwram FAIL (%0d/%0d errors)", errs, nchk);
    $finish;
  end
  initial begin #500000; $display("TIMEOUT"); $finish; end
endmodule
`default_nettype wire
