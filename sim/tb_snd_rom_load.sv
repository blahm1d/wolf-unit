// tb_snd_rom_load.sv — verifies the CVSD sound-ROM dual-clock ioctl write port
// (smashtv_snd_rom under SYNTHESIS): write a pattern on wrclk (the ioctl/clk_sys
// domain), read it back on clk (the 6809/clk_snd domain), and check it matches.
// Proves the MRA sound-ROM load reaches the 6809 read side correctly.
`timescale 1ns/1ps
`default_nettype none
module tb_snd_rom_load;
  logic clk=0;   always #10   clk=~clk;      // ~50 MHz read (stands in for clk_snd)
  logic wrclk=0; always #5.21 wrclk=~wrclk;  // ~96 MHz write (clk_sys), async

  logic [15:0] addr;  logic [7:0] data;
  logic        we;    logic [15:0] waddr; logic [7:0] wdata;

  smashtv_snd_rom #(.HEX("")) dut (
    .clk(clk), .addr(addr), .data(data),
    .wrclk(wrclk), .we(we), .waddr(waddr), .wdata(wdata));

  // pattern: mem[a] should become (a*7+3) & 0xff for a in 0..N
  localparam int N = 300;
  int errs=0;
  initial begin
    we=0; waddr=0; wdata=0; addr=0;
    repeat(4) @(posedge wrclk);
    for (int a=0;a<N;a++) begin
      @(negedge wrclk); waddr<=a[15:0]; wdata<=(a*7+3); we<=1'b1;
      @(posedge wrclk); @(negedge wrclk); we<=1'b0;
    end
    repeat(8) @(posedge clk);
    for (int a=0;a<N;a++) begin
      @(negedge clk); addr<=a[15:0];
      @(posedge clk); @(posedge clk);       // registered read latency
      if (data !== ((a*7+3) & 8'hff)) begin
        if (errs<10) $display("  MISMATCH addr %0d: got %02x exp %02x", a, data, (a*7+3)&8'hff);
        errs++;
      end
    end
    $display("== tb_snd_rom_load: checked=%0d, errs=%0d", N, errs);
    if (errs==0) $display("== SND ROM LOAD PASS (dual-clock write reaches the read port)");
    else         $display("== SND ROM LOAD FAIL (%0d mismatches)", errs);
    $finish;
  end
  initial begin #200000; $display("TIMEOUT"); $finish; end
endmodule
`default_nettype wire
