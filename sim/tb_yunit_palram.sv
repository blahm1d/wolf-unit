// tb_yunit_palram.sv — verify the palette mirror tracks CPU palette writes under
// the field engine's worst-case patterns: single-word (port A), 2-word same cycle
// (A=w0 + B=w1), 3-word spanning (A/B same cycle, then A next cycle), and dense
// back-to-back bursts. A reference array is updated with the identical writes; the
// mirror is then read back through the dedicated video port and must match.
`timescale 1ns/1ps
`default_nettype none
module tb_yunit_palram;
  localparam int AW=13;
  logic clk=0, rst=1; always #5 clk=~clk;
  logic we_a, we_b; logic [AW-1:0] aa, ba; logic [15:0] awd, bwd;
  logic [AW-1:0] raddr; logic [15:0] rdata;

  yunit_palram #(.AW(AW)) dut (
    .clk(clk), .rst(rst), .we_a(we_a), .aa(aa), .awd(awd),
    .we_b(we_b), .ba(ba), .bwd(bwd), .raddr(raddr), .rdata(rdata));

  logic [15:0] ref_pal [0:(1<<AW)-1];
  int errs=0, nchk=0;

  // one clock of writes: up to A and B, mirrored into the reference too
  task automatic wr(input logic ea, input [AW-1:0] a, input [15:0] da,
                    input logic eb, input [AW-1:0] b, input [15:0] db);
    @(negedge clk);
    we_a<=ea; aa<=a; awd<=da; we_b<=eb; ba<=b; bwd<=db;
    if (ea) ref_pal[a]=da;
    if (eb) ref_pal[b]=db;
    @(negedge clk); we_a<=0; we_b<=0;
  endtask

  task automatic idle(input int n); repeat(n) @(negedge clk); endtask

  task automatic chk(input [AW-1:0] a);
    @(negedge clk); raddr<=a; @(posedge clk); @(negedge clk);  // 1-clk registered read (+settle)
    nchk++;
    if (rdata !== ref_pal[a]) begin
      if (errs<10) $display("FAIL pal[%0d] = %04x exp %04x", a, rdata, ref_pal[a]);
      errs++;
    end
  endtask

  int seed=1; logic [AW-1:0] al;
  initial begin
    we_a=0; we_b=0; aa=0; ba=0; awd=0; bwd=0; raddr=0;
    for (int i=0;i<(1<<AW);i++) begin ref_pal[i]=16'h0000; dut.mem[i]=16'h0000; end
    repeat(3) @(negedge clk); rst<=0; @(negedge clk);

    // 1) single-word writes (port A only)
    wr(1,13'd0,16'h1111, 0,0,0);
    wr(1,13'd1,16'h2222, 0,0,0);
    wr(1,13'd5,16'hDEAD, 0,0,0);
    // 2) 2-word field: A=w0 + B=w1 same cycle
    wr(1,13'd10,16'hAAAA, 1,13'd11,16'hBBBB);
    wr(1,13'd20,16'hC0DE, 1,13'd21,16'hF00D);
    // 3) 3-word field: (A=w0,B=w1) then (A=w2) next cycle — like M_HFIN -> M_HW2
    wr(1,13'd30,16'h0301, 1,13'd31,16'h0302);
    wr(1,13'd32,16'h0303, 0,0,0);
    // 4) dense back-to-back 2-word fields (stress the serializer FIFO)
    for (int k=0;k<8;k++)
      wr(1, 13'(100+2*k), 16'(16'h5000+k), 1, 13'(101+2*k), 16'(16'h6000+k));
    // 5) randomized writes across a wider range
    for (int k=0;k<64;k++) begin
      al = 13'($random(seed)) & 13'h1FF;         // addresses 0..511
      wr(1, al, 16'($random(seed)),
         ($random(seed)&1), (al+1'b1)&13'h1FF, 16'($random(seed)));
    end

    idle(8);   // let the FIFO fully drain

    // read back every touched address
    for (int a=0;a<512;a++) chk(13'(a));

    if (errs==0) $display("== tb_yunit_palram PASS (%0d reads: mirror == CPU palette)", nchk);
    else         $display("== tb_yunit_palram FAIL (%0d/%0d)", errs, nchk);
    $finish;
  end
  initial begin #500000; $display("TIMEOUT"); $finish; end
endmodule
`default_nettype wire
