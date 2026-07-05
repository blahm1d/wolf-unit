// tb_yunit_autoerase.sv — self-checking test for the Y-unit VRAM autoerase
// engine in yunit_mem (MAME midyunit_v.cpp:534-560 semantics).
//
// Synthetic pattern only (no ROM data; ROM/GFX hex files absent is fine —
// they are shrunk to 16 entries and unused here).
//
// Pattern:  row r (0..509)  : vram[r][x] = {r[7:0], x[7:0]}
//           row 510 (erase pattern, even targets): 16'hA5A0 ^ x
//           row 511 (erase pattern, odd  targets): 16'h5A50 ^ x
//
// Cases (each preceded by a full re-preload through the blitter fb port):
//   A. enabled, window straddling the 512-row wrap: erase_row0=480,
//      erase_lines=256 -> erased set = rows 479..509 + 0..223 (510/511
//      skipped by the guard), rows 224..478 + 510/511 preserved.
//   B. disabled (CONTROL bit4 = 1): pulse is a NO-OP (busy never rises,
//      whole VRAM byte-identical).
//   C. enabled, window at row 0: erase_row0=0, erase_lines=256 -> the
//      one-behind first row is (0-1) mod 512 = 511, skipped (MAME's
//      "line < 0" guard, midyunit_v.cpp:538); erased set = rows 0..255.
//
// Every one of the 512x512 words is checked against its expected value in
// each case. Run:  cd sim && ./run.sh tb_yunit_autoerase

`default_nettype none
`timescale 1ns/1ps

module tb_yunit_autoerase;
  import yunit_pkg::*;

  logic clk = 0, rst = 1;
  always #5 clk = ~clk;

  // CPU-port signals
  logic        mem_req = 0, mem_we = 0;
  logic [31:0] mem_addr = '0;
  logic  [5:0] mem_size = '0;
  logic [31:0] mem_wdata = '0;
  logic [31:0] mem_rdata;
  logic        mem_ack;
  // blitter fb port (used to preload the synthetic pattern)
  logic                 fb_we = 0;
  logic [FB_ADDR_W-1:0] fb_addr = '0;
  logic [15:0]          fb_wdata = '0;
  // autoerase port
  logic       erase_start = 0;
  logic [8:0] erase_row0 = '0;
  logic [9:0] erase_lines = '0;
  logic       erase_busy;

  // Shrink every store except VRAM (full 512x512 needed); missing hex files
  // only produce harmless $readmemh warnings.
  yunit_mem #(.ROM_WORDS(16), .RAM_WORDS(16), .PAL_WORDS(16),
              .CMOS_WORDS(16), .GFX_PIXELS(16)) dut (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .fb_we(fb_we), .fb_addr(fb_addr), .fb_wdata(fb_wdata),
    .dma_palette(16'h0), .inputs(64'hFFFF_FFFF_FFFF_FFFF),
    .snd_select(), .snd_trig(), .snd_reset(),
    .erase_start(erase_start), .erase_row0(erase_row0),
    .erase_lines(erase_lines), .erase_busy(erase_busy)
  );

  // ---- expected-value model --------------------------------------------
  function automatic logic [15:0] orig_pat(input int r, input int x);
    if      (r == 510) orig_pat = 16'hA5A0 ^ 16'(x);
    else if (r == 511) orig_pat = 16'h5A50 ^ 16'(x);
    else               orig_pat = {r[7:0], x[7:0]};
  endfunction
  function automatic logic [15:0] erase_pat(input int r, input int x);
    // target-row parity picks the source: 510 even / 511 odd (mvu_v.cpp:539)
    erase_pat = (r[0]) ? (16'h5A50 ^ 16'(x)) : (16'hA5A0 ^ 16'(x));
  endfunction

  // ---- helpers ------------------------------------------------------------
  int errors = 0;

  task automatic preload;
    begin
      @(posedge clk);
      for (int r = 0; r < 512; r++)
        for (int x = 0; x < 512; x++) begin
          fb_we <= 1'b1; fb_addr <= FB_ADDR_W'((r << 9) | x);
          fb_wdata <= orig_pat(r, x);
          @(posedge clk);
        end
      fb_we <= 1'b0;
      @(posedge clk);
    end
  endtask

  // 16-bit CPU write (for the CONTROL register at 0x01F00000)
  task automatic cpu_wr16(input [31:0] addr, input [15:0] d);
    begin
      @(posedge clk);
      mem_req <= 1'b1; mem_we <= 1'b1; mem_addr <= addr;
      mem_size <= 6'd16; mem_wdata <= {16'h0, d};
      @(posedge clk);
      while (!mem_ack) @(posedge clk);
      mem_req <= 1'b0; mem_we <= 1'b0;
      @(posedge clk);
    end
  endtask

  task automatic pulse_erase(input [8:0] row0, input [9:0] lines);
    begin
      @(posedge clk);
      erase_start <= 1'b1; erase_row0 <= row0; erase_lines <= lines;
      @(posedge clk);
      erase_start <= 1'b0;
    end
  endtask

  // wait for a sweep to run and finish (rows+1 rows x 512 clk + slack)
  task automatic wait_sweep(input string tag);
    int guard;
    begin
      guard = 0;
      while (!erase_busy && guard < 20) begin @(posedge clk); guard++; end
      if (!erase_busy) begin
        $display("FAIL: [%s] erase_busy never asserted", tag); errors++;
      end
      guard = 0;
      while (erase_busy && guard < 200000) begin @(posedge clk); guard++; end
      if (erase_busy) begin
        $display("FAIL: [%s] erase_busy stuck", tag); errors++;
      end
      repeat (4) @(posedge clk);
    end
  endtask

  // full-VRAM check: is_erased(r) selects erase_pat vs orig_pat per row
  task automatic check_vram(input string tag, input logic [511:0] erased_rows);
    int bad; logic [15:0] exp, got;
    begin
      bad = 0;
      for (int r = 0; r < 512; r++)
        for (int x = 0; x < 512; x++) begin
          exp = erased_rows[r] ? erase_pat(r, x) : orig_pat(r, x);
          got = dut.vram[(r << 9) | x];
          if (got !== exp) begin
            if (bad < 5)
              $display("FAIL: [%s] vram[%0d][%0d] = %04x, expected %04x",
                       tag, r, x, got, exp);
            bad++;
          end
        end
      if (bad != 0) begin
        $display("FAIL: [%s] %0d mismatching words", tag, bad);
        errors++;
      end else
        $display("PASS: [%s] all 512x512 words match", tag);
    end
  endtask

  logic [511:0] erasedA, erasedB, erasedC;

  initial begin
    // expected erased-row sets
    erasedA = '0;                                  // case A: rows 479..509 + 0..223
    for (int r = 479; r <= 509; r++) erasedA[r] = 1'b1;
    for (int r = 0;   r <= 223; r++) erasedA[r] = 1'b1;
    erasedB = '0;                                  // case B: no-op
    erasedC = '0;                                  // case C: rows 0..255
    for (int r = 0; r <= 255; r++) erasedC[r] = 1'b1;

    repeat (4) @(posedge clk);
    rst <= 0;
    repeat (2) @(posedge clk);

    // ---------- Case A: enabled, wrap-straddling window ------------------
    preload();
    cpu_wr16(YMAP_CTRL_BASE, 16'h0000);            // bit4 = 0 -> autoerase ENABLED
    pulse_erase(9'd480, 10'd256);                  // window rows 480..(480+255) mod 512
    wait_sweep("A/enabled-wrap");
    check_vram("A/enabled-wrap", erasedA);

    // ---------- Case B: disabled -> no-op ---------------------------------
    preload();
    cpu_wr16(YMAP_CTRL_BASE, 16'h0010);            // bit4 = 1 -> autoerase DISABLED
    pulse_erase(9'd480, 10'd256);
    begin : caseB
      int guard; logic saw_busy;
      saw_busy = 0; guard = 0;
      while (guard < 3000) begin
        @(posedge clk);
        if (erase_busy) saw_busy = 1;
        guard++;
      end
      if (saw_busy) begin
        $display("FAIL: [B/disabled] erase_busy asserted while disabled"); errors++;
      end else
        $display("PASS: [B/disabled] engine never started");
    end
    check_vram("B/disabled", erasedB);

    // ---------- Case C: enabled, window at row 0 ---------------------------
    preload();
    cpu_wr16(YMAP_CTRL_BASE, 16'h0000);            // re-enable
    pulse_erase(9'd0, 10'd256);                    // one-behind row = 511 -> skipped
    wait_sweep("C/enabled-row0");
    check_vram("C/enabled-row0", erasedC);

    if (errors == 0) $display("PASS: tb_yunit_autoerase (3 cases, full-VRAM checked)");
    else             $display("RESULT: %0d error(s)", errors);
    $finish;
  end

  // global timeout (3 preloads @262k clk + 2 sweeps @132k clk << 2M clk)
  initial begin #20_000_000; $display("FAIL: global timeout"); $finish; end

endmodule

`default_nettype wire
