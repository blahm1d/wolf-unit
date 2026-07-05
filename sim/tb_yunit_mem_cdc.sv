// tb_yunit_mem_cdc.sv — verify the CPU<->memsys clock-domain adapter. A fake CPU on
// clk_cpu (slow) issues read/write transactions; a fake memsys on clk_sys (fast)
// responds like the real one (assert m_ack after a latency, don't re-trigger until
// m_req drops). Checks that read data crosses back correctly, including back-to-back
// transactions (stresses the one-at-a-time / no-stale-ack guarantee).
`timescale 1ns/1ps
`default_nettype none
module tb_yunit_mem_cdc;
  logic clk_cpu=0; always #20 clk_cpu=~clk_cpu;   // 25 MHz
  logic clk_sys=0; always #5  clk_sys=~clk_sys;   // 100 MHz
  logic rst=1;

  logic        c_req=0, c_we=0; logic [31:0] c_addr=0, c_wdata=0; logic [5:0] c_size=0;
  logic        c_ack; logic [31:0] c_rdata;
  logic        m_req, m_we; logic [31:0] m_addr, m_wdata; logic [5:0] m_size;
  logic [31:0] m_rdata; logic m_ack;

  yunit_mem_cdc #(.AW(32),.DW(32),.SW(6)) dut (
    .clk_cpu(clk_cpu), .rst_cpu(rst),
    .c_req(c_req), .c_we(c_we), .c_addr(c_addr), .c_size(c_size), .c_wdata(c_wdata),
    .c_ack(c_ack), .c_rdata(c_rdata),
    .clk_sys(clk_sys), .rst_sys(rst),
    .m_req(m_req), .m_we(m_we), .m_addr(m_addr), .m_size(m_size), .m_wdata(m_wdata),
    .m_rdata(m_rdata), .m_ack(m_ack));

  // fake memsys (clk_sys): read returns f(addr); writes stored in a small mem. Latency LAT.
  function automatic [31:0] frd(input [31:0] a); frd = a ^ 32'hDEAD_BEEF; endfunction
  localparam int LAT = 3;
  logic [3:0] cnt=0; logic armed=1;
  logic [31:0] wmem [0:15]; logic wseen[0:15];
  always_ff @(posedge clk_sys) begin
    m_ack <= 1'b0;
    if (!m_req) begin armed <= 1'b1; cnt <= 0; end
    else if (armed) begin
      if (cnt >= LAT) begin
        m_ack <= 1'b1; armed <= 1'b0;
        if (m_we) begin wmem[m_addr[3:0]] <= m_wdata; wseen[m_addr[3:0]] <= 1'b1; m_rdata <= 32'h0; end
        else       m_rdata <= (m_addr[3:0] < 16 && wseen[m_addr[3:0]]) ? wmem[m_addr[3:0]] : frd(m_addr);
      end else cnt <= cnt + 1;
    end
  end

  int errs=0, nchk=0;
  // one CPU transaction (samples c_ack on clk_cpu edges, like the real core)
  task automatic txn(input logic we, input [31:0] addr, input [31:0] wd, output [31:0] rd);
    logic done;
    @(posedge clk_cpu); c_req<=1; c_we<=we; c_addr<=addr; c_wdata<=wd; c_size<=6'd32;
    done=0; while(!done) begin @(posedge clk_cpu); if (c_ack) begin rd=c_rdata; done=1; end end
    c_req<=0; c_we<=0;
    done=0; while(!done) begin @(posedge clk_cpu); if (!c_ack) done=1; end   // ack low before next
  endtask

  // back-to-back burst: c_req HELD high, addr advances on each c_ack (like the CPU's
  // FETCH_LO->FETCH_HI). This is the case the first CDC design got wrong.
  task automatic burst(input int n, input [31:0] base);
    int got; got=0;
    c_we<=0; c_size<=6'd32; c_addr<=base; @(posedge clk_cpu); c_req<=1;
    while (got<n) begin
      @(posedge clk_cpu);
      if (c_ack) begin
        nchk++;
        if (c_rdata !== frd(base+got*4)) begin errs++; if(errs<8) $display("FAIL burst i=%0d got %08x exp %08x",got,c_rdata,frd(base+got*4)); end
        got++; c_addr<=base+got*4;
      end
    end
    c_req<=0; begin logic d; d=0; while(!d) begin @(posedge clk_cpu); if(!c_ack) d=1; end end
  endtask

  logic [31:0] rd; int seed=7;
  initial begin
    for (int i=0;i<16;i++) wseen[i]=0;
    repeat(4) @(posedge clk_cpu); rst<=0; repeat(2) @(posedge clk_cpu);

    // 1) simple reads
    for (int a=0; a<8; a++) begin
      txn(1'b0, 32'h1000_0000 + a*4, 32'h0, rd); nchk++;
      if (rd !== frd(32'h1000_0000 + a*4)) begin errs++; if (errs<8) $display("FAIL rd a=%0d got %08x exp %08x", a, rd, frd(32'h1000_0000+a*4)); end
    end
    // 2) write then read-back (data integrity across the crossing)
    for (int a=0; a<8; a++) txn(1'b1, a, 32'hA000_0000 + a, rd);
    for (int a=0; a<8; a++) begin
      txn(1'b0, a, 32'h0, rd); nchk++;
      if (rd !== (32'hA000_0000 + a)) begin errs++; if (errs<8) $display("FAIL rdbk a=%0d got %08x exp %08x", a, rd, 32'hA000_0000+a); end
    end
    // 3) randomized back-to-back (stress ordering / no stale ack)
    for (int i=0;i<16;i++) wseen[i]=0;   // clear write-shadow so reads return frd()
    for (int k=0; k<40; k++) begin
      logic [31:0] aa; aa = ($random(seed) & 32'h00FF_FFFC);
      txn(1'b0, aa, 32'h0, rd); nchk++;
      if (rd !== frd(aa)) begin errs++; if (errs<8) $display("FAIL rnd got %08x exp %08x", rd, frd(aa)); end
    end

    // 4) held-req back-to-back bursts (the FETCH_LO->FETCH_HI case)
    burst(12, 32'h2000_0000);
    burst(9,  32'h3001_0000);

    if (errs==0) $display("== tb_yunit_mem_cdc PASS (%0d transactions crossed correctly)", nchk);
    else         $display("== tb_yunit_mem_cdc FAIL (%0d/%0d)", errs, nchk);
    $finish;
  end
  initial begin #500000; $display("TIMEOUT (deadlock?)"); $finish; end
endmodule
`default_nettype wire
