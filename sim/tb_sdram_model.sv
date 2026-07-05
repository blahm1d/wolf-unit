// tb_sdram_model.sv — unit test for the behavioral SDRAM (data + byte-enable + latency).
`timescale 1ns/1ps
`default_nettype none
module tb_sdram_model;
  localparam int AW = 12;
  localparam int LAT = 5;
  logic clk=0, rst=1; always #5 clk=~clk;
  logic [AW-1:0] addr=0; logic [15:0] din=0; logic [1:0] be=0; logic rd=0, wr=0;
  logic [15:0] dout; logic ack;

  sdram_model #(.AW(AW), .LATENCY(LAT)) u (
    .clk(clk), .rst(rst), .addr(addr), .din(din), .be(be), .rd(rd), .wr(wr),
    .dout(dout), .ack(ack));

  int errs=0;
  // issue a request, hold until ack, return cycle count + read data
  task automatic access(input logic is_wr, input logic [AW-1:0] a, input logic [15:0] d,
                        input logic [1:0] ben, output int cyc, output logic [15:0] rdata);
    cyc=0; rdata=16'h0;
    @(posedge clk); addr<=a; din<=d; be<=ben; wr<=is_wr; rd<=~is_wr;
    while (!ack) begin @(posedge clk); cyc++; end
    rdata=dout; wr<=1'b0; rd<=1'b0;
    @(posedge clk);
  endtask

  int c; logic [15:0] q;
  initial begin
    repeat(3) @(posedge clk); rst<=0; repeat(2) @(posedge clk);

    access(1'b1, 12'd5, 16'hBEEF, 2'b11, c, q);                     // full word write
    access(1'b0, 12'd5, 16'h0,    2'b00, c, q);
    if (q!==16'hBEEF) begin $display("FAIL word rw got %04x", q); errs++; end
    else $display("PASS word_rw = %04x (%0d cyc req->ack, LATENCY=%0d)", q, c, LAT);
    if (c < 1) begin $display("FAIL latency %0d", c); errs++; end

    access(1'b1, 12'd5, 16'h00AA, 2'b01, c, q);                     // low-byte-only write
    access(1'b0, 12'd5, 16'h0,    2'b00, c, q);
    if (q!==16'hBEAA) begin $display("FAIL be_lo got %04x exp BEAA", q); errs++; end
    else $display("PASS be_lo = %04x (high byte preserved)", q);

    access(1'b1, 12'd5, 16'h77AA, 2'b10, c, q);                     // high-byte-only write
    access(1'b0, 12'd5, 16'h0,    2'b00, c, q);
    if (q!==16'h77AA) begin $display("FAIL be_hi got %04x exp 77AA", q); errs++; end
    else $display("PASS be_hi = %04x (low byte preserved)", q);

    access(1'b0, 12'd100, 16'h0, 2'b00, c, q);                      // read unwritten -> 0
    if (q!==16'h0000) begin $display("FAIL zero got %04x", q); errs++; end
    else $display("PASS zero_init = %04x", q);

    if (errs==0) $display("== tb_sdram_model PASS");
    else         $display("== tb_sdram_model FAIL (%0d)", errs);
    $finish;
  end
  initial begin #100000; $display("TIMEOUT"); $finish; end
endmodule
`default_nettype wire
