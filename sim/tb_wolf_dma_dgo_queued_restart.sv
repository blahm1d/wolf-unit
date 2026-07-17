// A Wolf display-list restart can arrive while a two-zero DGO kill is still
// draining an acknowledged source/write boundary. The restart command is the
// last register written by the DMA IRQ move-multiple, so it must not be lost,
// and its register set must not be replaced by later queue preparation.
`timescale 1ns/1ps
`default_nettype none

module tb_wolf_dma_dgo_queued_restart;
  import wolf_pkg::*;

  localparam logic [15:0] CMD_GO_A = 16'h8002; // 8-bpp, copy nonzero
  localparam logic [15:0] CMD_GO_B = 16'h8003; // 8-bpp, copy zero and nonzero
  localparam logic [15:0] CMD_GO_C = 16'h8002;
  localparam logic [15:0] CMD_GO_NONE = 16'h8000;
  localparam logic [15:0] CMD_STOP = 16'h0002;
  localparam logic [4:0]  STATE_DONE = 5'd26;

  logic clk = 1'b0;
  always #5 clk = ~clk;

  logic rst = 1'b1;
  logic reg_we = 1'b0;
  logic [3:0] reg_addr = 4'd0;
  logic [15:0] reg_wdata = 16'd0;
  logic [15:0] reg_rdata;

  logic src_req;
  logic [31:0] src_addr;
  logic [7:0] src_data;
  logic src_ack;
  logic hold_source = 1'b0;

  logic fb_we;
  logic [FB_ADDR_W-1:0] fb_addr;
  logic [15:0] fb_wdata;
  logic busy;
  logic blit_irq;
  logic [15:0] dma_palette;

  // B's first byte is zero so its mode-3 COMMAND is observable: accidentally
  // snapshotting the preceding mode-2 STOP would skip that pixel. Remaining
  // values depend on the address so the frozen source register is observable.
  assign src_data = (src_addr == 32'h0000_0040)
                  ? 8'h00
                  : (src_addr[7:0] ^ src_addr[15:8] ^ 8'h59);
  assign src_ack = src_req && !hold_source;

  wolf_dma dut (
    .clk(clk), .rst(rst),
    .reg_we(reg_we), .reg_addr(reg_addr), .reg_wdata(reg_wdata),
    .reg_rdata(reg_rdata),
    .src_req(src_req), .src_addr(src_addr), .src_data(src_data), .src_ack(src_ack),
    .fb_we(fb_we), .fb_addr(fb_addr), .fb_wdata(fb_wdata), .fb_ack(1'b1),
    .wr_busy(1'b0), .busy(busy), .blit_irq(blit_irq), .dma_palette(dma_palette)
  );

  integer errors = 0;
  integer writes = 0;
  logic [FB_ADDR_W-1:0] write_addr [0:15];
  logic [15:0] write_data [0:15];

  always @(posedge clk) begin
    if (rst) begin
      writes = 0;
    end else if (fb_we) begin
      if (writes < 16) begin
        write_addr[writes] = fb_addr;
        write_data[writes] = fb_wdata;
      end
      writes = writes + 1;
    end
  end

  task automatic fail(input string detail);
    begin
      $display("FAIL[dgo-queued-restart]: %0s", detail);
      errors = errors + 1;
    end
  endtask

  task automatic write_reg(input logic [3:0] addr,
                           input logic [15:0] data);
    begin
      @(negedge clk);
      reg_addr = addr;
      reg_wdata = data;
      reg_we = 1'b1;
      @(negedge clk);
      reg_we = 1'b0;
    end
  endtask

  task automatic program_window;
    begin
      write_reg(4'hf, 16'h0020); // alternate bank: top/bottom
      write_reg(4'hc, 16'h0000);
      write_reg(4'hd, 16'h00fd);
      write_reg(4'hf, 16'h0000); // normal bank: left/right
      write_reg(4'hc, 16'h0000);
      write_reg(4'hd, 16'h01ff);
      write_reg(4'he, 16'h0000);
      write_reg(4'hf, 16'h0030);
    end
  endtask

  task automatic program_shape(input logic [31:0] source,
                               input logic [9:0] xpos,
                               input logic [8:0] ypos,
                               input logic [9:0] width,
                               input logic [9:0] height,
                               input logic [15:0] palette);
    begin
      write_reg(4'h0, 16'h0000);
      write_reg(4'h2, source[15:0]);
      write_reg(4'h3, source[31:16]);
      write_reg(4'h4, {6'd0, xpos});
      write_reg(4'h5, {7'd0, ypos});
      write_reg(4'h6, {6'd0, width});
      write_reg(4'h7, {6'd0, height});
      write_reg(4'h8, palette);
      write_reg(4'h9, 16'h0000);
      write_reg(4'ha, 16'h0100);
      write_reg(4'hb, 16'h0100);
    end
  endtask

  integer k;
  integer expected_addr;
  logic completed;
  initial begin
    repeat (6) @(posedge clk);
    @(negedge clk);
    rst = 1'b0;

    program_window();

    // Transfer A is stopped while its very first source request is held.
    program_shape(32'h0000_0100, 10'd10, 9'd10, 10'd8, 10'd2, 16'h1100);
    hold_source = 1'b1;
    write_reg(4'h1, CMD_GO_A);
    begin : wait_a_source
      for (k = 0; k < 200; k = k + 1) begin
        @(negedge clk);
        if (src_req) disable wait_a_source;
      end
      fail("transfer A never asserted a source request");
    end

    write_reg(4'h1, CMD_STOP);
    write_reg(4'h1, CMD_STOP);
    #1;
    if (!dut.kill_pending_r)
      fail("second DGO=0 did not leave a safe-boundary kill pending");
    if (reg_rdata[15] !== 1'b0)
      fail("COMMAND readback remained busy after DGO=0 while the private drain was pending");

    // Program and trigger transfer B while A cannot yet reach its kill
    // boundary. This is the display-list queue-head command.
    program_shape(32'h0000_0200, 10'd100, 9'd20, 10'd4, 10'd1, 16'h1200);
    write_reg(4'h1, CMD_GO_B);

    // Mimic the CPU preparing a later queue entry immediately after GO. A
    // queued restart that merely rereads the live register file will draw C.
    program_shape(32'h0000_0300, 10'd200, 9'd30, 10'd2, 10'd1, 16'h1300);
    write_reg(4'h1, CMD_GO_C); // busy GO: must not replace accepted B

    @(negedge clk);
    hold_source = 1'b0;

    completed = 1'b0;
    begin : wait_b_done
      for (k = 0; k < 5000; k = k + 1) begin
        @(posedge clk);
        #1;
        if (blit_irq) begin
          completed = 1'b1;
          disable wait_b_done;
        end
      end
    end

    if (!completed)
      fail("GO written during the pending kill was dropped");
    if (writes != 4)
      fail($sformatf("queued transfer wrote %0d pixels, expected 4", writes));

    for (k = 0; k < 4 && k < writes; k = k + 1) begin
      expected_addr = 20 * 512 + 100 + k;
      if (write_addr[k] !== expected_addr[FB_ADDR_W-1:0])
        fail($sformatf("write %0d address %05x, expected %05x (restart registers not preserved)",
                       k, write_addr[k], expected_addr));
      case (k)
        0: if (write_data[k] !== 16'h1200)
             fail($sformatf("write 0 data %04x, expected 1200 (queued COMMAND not preserved)",
                            write_data[k]));
        1: if (write_data[k] !== 16'h1218)
             fail($sformatf("write 1 data %04x, expected 1218", write_data[k]));
        2: if (write_data[k] !== 16'h121b)
             fail($sformatf("write 2 data %04x, expected 121b", write_data[k]));
        3: if (write_data[k] !== 16'h121a)
             fail($sformatf("write 3 data %04x, expected 121a", write_data[k]));
      endcase
    end

    // A completion and a CPU write to a different DMA register are two
    // independent architectural updates. The COMMAND/DGO clear must not be
    // lost merely because the CPU updates PALETTE on the same edge.
    write_reg(4'h1, CMD_GO_NONE);
    begin : wait_done_collision
      for (k = 0; k < 20; k = k + 1) begin
        @(negedge clk);
        if ((dut.state == STATE_DONE) && dut.dma_done_ready_w) begin
          reg_addr = 4'h8;
          reg_wdata = 16'h5a00;
          reg_we = 1'b1;
          @(negedge clk);
          reg_we = 1'b0;
          disable wait_done_collision;
        end
      end
      fail("mode-0 transfer never reached the completion collision edge");
    end

    reg_addr = 4'h1;
    #1;
    if (reg_rdata[15] !== 1'b0)
      fail("completion lost the stored DGO clear beside a non-COMMAND CPU write");
    reg_addr = 4'h8;
    #1;
    if (reg_rdata !== 16'h5a00)
      fail("completion collision lost the independent CPU register write");
    if (busy)
      fail("mode-0 completion collision left physical busy asserted");
    if (!blit_irq)
      fail("mode-0 completion collision failed to assert the DMA IRQ");

    if (errors == 0) begin
      $display("PASS: tb_wolf_dma_dgo_queued_restart writes=%0d", writes);
      $finish;
    end
    $fatal(1, "tb_wolf_dma_dgo_queued_restart failed with %0d error(s)", errors);
  end
endmodule

`default_nettype wire
