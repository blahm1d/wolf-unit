// Same-clock Wolf configuration: one 80 MHz-style clock, CPU advanced by a
// 1-in-4 enable, memsys active every clock. Proves response integrity, held-req
// bursts, and that no legacy synchronizer delay remains in this mode.
`timescale 1ns/1ps
`default_nettype none
module tb_yunit_mem_cdc_sameclk;
  logic clk=0, rst=1;
  always #5 clk=~clk;

  logic [1:0] ce_div=0;
  always_ff @(posedge clk) begin
    if (rst) ce_div <= 0;
    else ce_div <= ce_div + 1'd1;
  end
  wire ce_cpu = (ce_div == 0);

  logic c_req=0, c_we=0;
  logic [31:0] c_addr=0, c_wdata=0, c_rdata;
  logic [5:0] c_size=0;
  logic c_ack;
  logic m_req, m_we, m_ack;
  logic [31:0] m_addr, m_wdata, m_rdata;
  logic [5:0] m_size;

  yunit_mem_sameclock #(.AW(32), .DW(32), .SW(6)) dut (
    .clk_cpu(clk), .ce_cpu(ce_cpu), .rst_cpu(rst),
    .c_req(c_req), .c_we(c_we), .c_addr(c_addr), .c_size(c_size), .c_wdata(c_wdata),
    .c_ack(c_ack), .c_rdata(c_rdata),
    .clk_sys(clk), .rst_sys(rst),
    .m_req(m_req), .m_we(m_we), .m_addr(m_addr), .m_size(m_size), .m_wdata(m_wdata),
    .m_rdata(m_rdata), .m_ack(m_ack));

  function automatic [31:0] frd(input [31:0] a);
    frd = a ^ 32'h5A3C_C3A5;
  endfunction

  localparam int LAT=3;
  logic armed=1;
  int wait_count=0;
  always_ff @(posedge clk) begin
    m_ack <= 1'b0;
    if (!m_req) begin
      armed <= 1'b1;
      wait_count <= 0;
    end else if (armed) begin
      if (wait_count == LAT) begin
        m_rdata <= frd(m_addr);
        m_ack <= 1'b1;
        armed <= 1'b0;
      end else wait_count <= wait_count + 1;
    end
  end

  int cycles=0, errors=0, checks=0, worst_latency=0;
  always @(posedge clk) if (!rst) cycles++;

  task automatic wait_ce;
    begin
      @(posedge clk);
      while (!ce_cpu) @(posedge clk);
    end
  endtask

  task automatic txn(input [31:0] addr);
    int start_cycle, latency;
    logic done;
    begin
      wait_ce();
      c_req <= 1'b1; c_addr <= addr; c_size <= 6'd32;
      wait_ce();                         // bridge accepts this stable request
      start_cycle = cycles;
      done = 1'b0;
      while (!done) begin
        @(posedge clk);
        if (ce_cpu && c_ack) begin
          latency = cycles - start_cycle;
          if (latency > worst_latency) worst_latency = latency;
          checks++;
          if (c_rdata !== frd(addr)) begin
            $display("FAIL data addr=%08x got=%08x expected=%08x", addr, c_rdata, frd(addr));
            errors++;
          end
          if (latency > 12) begin
            $display("FAIL latency addr=%08x cycles=%0d expected <=12", addr, latency);
            errors++;
          end
          done = 1'b1;
        end
      end
      c_req <= 1'b0;
      repeat (2) wait_ce();              // response pulse + COOL have drained
    end
  endtask

  task automatic burst(input [31:0] base, input int n);
    int got;
    begin
      wait_ce(); c_req<=1'b1; c_addr<=base; c_size<=6'd32;
      got=0;
      while (got<n) begin
        @(posedge clk);
        if (ce_cpu && c_ack) begin
          checks++;
          if (c_rdata !== frd(base + got*4)) begin
            $display("FAIL burst[%0d] got=%08x expected=%08x", got, c_rdata, frd(base+got*4));
            errors++;
          end
          got++;
          c_addr <= base + got*4;
        end
      end
      c_req<=1'b0;
      repeat (2) wait_ce();
    end
  endtask

  initial begin
    repeat (8) @(posedge clk); rst<=0;
    for (int i=0; i<12; i++) txn(32'h1000_0000 + i*4);
    burst(32'h2000_0000, 16);
    if (errors==0) begin
      $display("PASS: tb_yunit_mem_cdc_sameclk (%0d transactions, worst response %0d sys cycles)",
               checks, worst_latency);
      $finish;
    end else $fatal(1, "tb_yunit_mem_cdc_sameclk (%0d errors)", errors);
  end

  initial begin #1000000; $fatal(1, "tb_yunit_mem_cdc_sameclk: global timeout"); end
endmodule
`default_nettype wire
