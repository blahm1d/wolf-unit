// tb_yunit_dma.sv — self-checking smoke test for the Y-unit sprite blitter.
//
// Blit: 3x2 sprite, mode 0x03 (draw all), no flip, dest (5,7),
//       PALETTE=0x12, COLOR=0x34, ROWBYTES=0, source offset 0.
// Source model returns src_data = src_addr[7:0].
//
// Expected 6 writes (hand-derived, see yunit_dma trace in HANDOFF.md):
//   row0 ty=7 : (3589,0x1200) (3590,0x1201) (3591,0x1202)   px=0,1,2
//   row1 ty=8 : (4101,0x1204) (4102,0x1205) (4103,0x1206)   px=4,5,6
//   (rowbytes_adj = (0+3+3)&~3 = 4, so row1 source starts at byte 4)
//
// Run:  scripts or  vlog rtl/pkg/yunit_pkg.sv rtl/yunit/yunit_dma.sv sim/tb_yunit_dma.sv && vsim -c -do "run -all; quit" tb_yunit_dma

`default_nettype none
`timescale 1ns/1ps

module tb_yunit_dma;
  import yunit_pkg::*;

  logic clk = 0, rst = 1;
  always #5 clk = ~clk;

  logic        reg_we;
  logic  [3:0] reg_addr;
  logic [15:0] reg_wdata;
  logic [15:0] reg_rdata;
  logic        src_req;
  logic [23:0] src_addr;
  logic  [7:0] src_data;
  logic        src_ack;
  logic        fb_we;
  logic [FB_ADDR_W-1:0] fb_addr;
  logic [15:0] fb_wdata;
  wire         fb_ack = 1'b1;   // 1-cycle write model -> blitter never waits (as before)
  logic        busy, blit_irq;
  logic [15:0] dma_palette;   // yunit_dma output (unused here); .* needs a match

  yunit_dma dut(.*);

  // Source model: 1-cycle ack, data = low byte of the requested address.
  always_ff @(posedge clk) begin
    if (rst) begin src_ack <= 0; src_data <= 0; end
    else begin
      src_ack  <= src_req;
      src_data <= src_addr[7:0];
    end
  end

  // Scoreboard: capture frame-buffer writes.
  localparam int NEXP = 6;
  logic [FB_ADDR_W-1:0] got_addr [0:63];
  logic [15:0]          got_data [0:63];
  int nwr = 0;
  always_ff @(posedge clk) if (!rst && fb_we) begin
    got_addr[nwr] = fb_addr;
    got_data[nwr] = fb_wdata;
    nwr = nwr + 1;
  end

  // Expected
  logic [FB_ADDR_W-1:0] exp_addr [0:NEXP-1];
  logic [15:0]          exp_data [0:NEXP-1];

  task automatic wr(input [3:0] a, input [15:0] d);
    begin
      @(posedge clk); reg_we <= 1; reg_addr <= a; reg_wdata <= d;
      @(posedge clk); reg_we <= 0; reg_addr <= 0; reg_wdata <= 0;
    end
  endtask

  int errors = 0;
  int guard;
  initial begin
    reg_we = 0; reg_addr = 0; reg_wdata = 0;
    exp_addr[0]=3589; exp_data[0]=16'h1200;
    exp_addr[1]=3590; exp_data[1]=16'h1201;
    exp_addr[2]=3591; exp_data[2]=16'h1202;
    exp_addr[3]=4101; exp_data[3]=16'h1204;
    exp_addr[4]=4102; exp_data[4]=16'h1205;
    exp_addr[5]=4103; exp_data[5]=16'h1206;

    repeat (4) @(posedge clk);
    rst <= 0;
    @(posedge clk);

    // Program the blit
    wr(DMA_ROWBYTES[3:0], 16'h0000);
    wr(DMA_XSTART[3:0],   16'd5);
    wr(DMA_YSTART[3:0],   16'd7);
    wr(DMA_WIDTH[3:0],    16'd3);
    wr(DMA_HEIGHT[3:0],   16'd2);
    wr(DMA_OFFSETLO[3:0], 16'h0000);
    wr(DMA_OFFSETHI[3:0], 16'h0000);
    wr(DMA_PALETTE[3:0],  16'h0012);
    wr(DMA_COLOR[3:0],    16'h0034);
    wr(DMA_COMMAND[3:0],  16'h8003); // trigger + mode 3

    // Wait for busy to assert then clear
    guard = 0;
    while (!busy && guard < 100)  begin @(posedge clk); guard = guard + 1; end
    guard = 0;
    while (busy && guard < 5000)  begin @(posedge clk); guard = guard + 1; end
    if (guard >= 5000) begin $display("FAIL: blit never completed (busy stuck)"); errors = errors + 1; end
    repeat (4) @(posedge clk);

    // Check write count
    if (nwr != NEXP) begin
      $display("FAIL: write count = %0d, expected %0d", nwr, NEXP);
      errors++;
    end else begin
      for (int i = 0; i < NEXP; i++) begin
        if (got_addr[i] !== exp_addr[i] || got_data[i] !== exp_data[i]) begin
          $display("FAIL: write %0d = (addr %0d, data %04x), expected (addr %0d, data %04x)",
                   i, got_addr[i], got_data[i], exp_addr[i], exp_data[i]);
          errors++;
        end
      end
    end

    if (!blit_irq) begin $display("FAIL: blit_irq not asserted at completion"); errors++; end
    if (busy)      begin $display("FAIL: busy still set after completion"); errors++; end

    if (errors == 0) $display("PASS: tb_yunit_dma (%0d writes verified)", nwr);
    else             $display("RESULT: %0d error(s)", errors);
    $finish;
  end

  // global timeout
  initial begin #200000; $display("FAIL: global timeout"); $finish; end

endmodule

`default_nettype wire
