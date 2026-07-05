// tb_sdram_phy.sv — round-trip sanity for sdram_phy + behavioral sdram_chip: init, then
// write a few words and read them back (req/ack word contract). Proves the access-path
// command sequence (ACTIVE/READ/WRITE), CAS latency, and DQM byte-mask are coherent.
`timescale 1ns/1ps
`default_nettype none
module tb_sdram_phy;
  logic clk=0; always #5 clk=~clk;
  logic init=0;
  logic [24:0] addr=0; logic [15:0] din=0; logic [1:0] be=0; logic rd=0, wr=0;
  logic [15:0] dout; logic ack;
  wire [15:0] DQ; logic [12:0] A; logic [1:0] BA; logic DQML, DQMH, nCS, nRAS, nCAS, nWE, CKE;

  sdram_phy #(.CAS(2), .RASCAS(3), .TRP(3), .TRFC(9), .REFRESH_IV(780)) dut (
    .clk(clk), .init(init), .addr(addr), .din(din), .be(be), .rd(rd), .wr(wr), .dout(dout), .ack(ack),
    .SDRAM_DQ(DQ), .SDRAM_A(A), .SDRAM_BA(BA), .SDRAM_DQML(DQML), .SDRAM_DQMH(DQMH),
    .SDRAM_nCS(nCS), .SDRAM_nRAS(nRAS), .SDRAM_nCAS(nCAS), .SDRAM_nWE(nWE), .SDRAM_CKE(CKE));
  sdram_chip #(.CAS(2)) chip (
    .DQ(DQ), .A(A), .BA(BA), .DQML(DQML), .DQMH(DQMH),
    .nCS(nCS), .nRAS(nRAS), .nCAS(nCAS), .nWE(nWE), .CKE(CKE), .clk(clk));

  int errs=0;
  task automatic wword(input [24:0] a, input [15:0] d, input [1:0] ben);
    @(posedge clk); addr<=a; din<=d; be<=ben; wr<=1'b1;
    @(posedge clk); wr<=1'b0; while(!ack) @(posedge clk); @(posedge clk);
  endtask
  task automatic rword(input [24:0] a, output [15:0] q);
    @(posedge clk); addr<=a; rd<=1'b1;
    @(posedge clk); rd<=1'b0; while(!ack) @(posedge clk); q=dout; @(posedge clk);
  endtask
  task automatic chk(input [15:0] got, input [15:0] exp, input string nm);
    if (got===exp) $display("PASS %-12s = %04x", nm, got);
    else begin $display("FAIL %-12s got=%04x exp=%04x", nm, got, exp); errs++; end
  endtask

  logic [15:0] q;
  initial begin
    // power-up init (pulse init high, use a short power-up wait via the small pwr_cnt path)
    repeat(2) @(posedge clk); init<=1'b1; @(posedge clk); init<=1'b0;
    // wait for init to finish (INIT sequence ~ a few hundred cycles incl the 20000 pwr wait)
    repeat(21000) @(posedge clk);

    // low addresses: bank 0, rows 0-1 (col=addr[8:0], row=addr[21:9])
    wword(25'd5,     16'hBEEF, 2'b11); rword(25'd5,   q); chk(q, 16'hBEEF, "word_lo");
    wword(25'd6,     16'h1234, 2'b11); rword(25'd6,   q); chk(q, 16'h1234, "word_2");
    wword(25'd512,   16'hCAFE, 2'b11); rword(25'd512, q); chk(q, 16'hCAFE, "row1");     // row 1
    // byte-enable write: low byte only over BEEF -> BEAA
    wword(25'd5,     16'h00AA, 2'b01); rword(25'd5,   q); chk(q, 16'hBEAA, "be_lo");
    wword(25'd5,     16'h7700, 2'b10); rword(25'd5,   q); chk(q, 16'h77AA, "be_hi");

    if (errs==0) $display("== tb_sdram_phy PASS (access-path round-trips through the MT48LC16M16 protocol)");
    else         $display("== tb_sdram_phy FAIL (%0d)", errs);
    $finish;
  end
  initial begin #3000000; $display("TIMEOUT"); $finish; end
endmodule
`default_nettype wire
