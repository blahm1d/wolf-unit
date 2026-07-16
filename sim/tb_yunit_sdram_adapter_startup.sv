`timescale 1ns/1ps
`default_nettype none
module tb_yunit_sdram_adapter_startup;
  logic clk=0, rst=1;
  always #5 clk=~clk;
  logic [24:0] sd_addr=25'h12345;
  logic [15:0] sd_din=16'hbeef, sd_dout;
  logic [1:0] sd_be=2'b11;
  logic sd_rd=0, sd_wr=0, sd_ack, sdram_ready;
  logic [24:0] ctl_addr;
  logic [15:0] ctl_din, ctl_dout=16'hcafe;
  logic [1:0] ctl_wtbt;
  logic ctl_rd, ctl_we, ctl_ready=0;

  yunit_sdram_adapter dut (.*);

  int cycles=0, launches=0;
  always @(posedge clk) begin
    cycles++;
    if (ctl_rd || ctl_we) launches++;
  end

  initial begin
    repeat (4) @(posedge clk); rst<=0;
    @(posedge clk); sd_rd<=1'b1;             // held before controller init completes
    repeat (7) begin
      @(posedge clk);
      if (ctl_rd || sd_ack || sdram_ready) $fatal(1, "request escaped before startup ready");
    end
    ctl_ready<=1'b1;
    @(posedge clk);                           // first ready only arms startup_done
    @(posedge clk);
    @(negedge clk);                           // sample settled nonblocking outputs
    if (!sdram_ready || !ctl_rd) $fatal(1, "held request was not launched after startup");
    if (ctl_addr !== 25'h2468a || ctl_din !== 16'hbeef || ctl_wtbt !== 2'b11)
      $fatal(1, "controller payload/address mismatch");
    ctl_ready<=1'b0;
    repeat (4) @(posedge clk);
    ctl_dout<=16'h5aa5; ctl_ready<=1'b1;
    @(posedge clk);
    @(negedge clk);
    if (!sd_ack || sd_dout !== 16'h5aa5) $fatal(1, "read completion/data mismatch");
    sd_rd<=1'b0;
    repeat (3) @(posedge clk);
    if (launches != 1 || !sdram_ready) $fatal(1, "launch count/sticky ready mismatch");
    $display("PASS: tb_yunit_sdram_adapter_startup (held pre-init request completed once)");
    $finish;
  end
  initial begin #200000; $fatal(1, "global timeout"); end
endmodule
`default_nettype wire
