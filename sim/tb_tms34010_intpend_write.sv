// SHARED-CORE GATE: INTPEND write semantics (X1P/X2P/HIP read-only; WV/DI clear-on-zero)
//
// GOSPEL — MAME tms34010.cpp:1348-1356, verbatim:
//     case REG_INTPEND:
//         /* X1P, X2P and HIP are read-only */
//         /* WVP and DIP can only have 0's written to them */
//         IOREG(REG_INTPEND) = oldreg;
//         if (!(data & TMS34010_WV)) IOREG(REG_INTPEND) &= ~TMS34010_WV;
//         if (!(data & TMS34010_DI)) IOREG(REG_INTPEND) &= ~TMS34010_DI;
//
// The RTL's OWN comment (tms34010_io_regs.sv:80-83) already states the contract:
//   "the INTPEND.X1P bit REFLECTS the pin level (it is not a latch and cannot be
//    cleared by writing INTPEND)"
// ...but the write path (:236-238) applies only the FIELD mask (bit address +
// size), not a per-register read-only mask, so an FS=16 write to INTPEND stores
// all 16 bits including X1P.
//
// WHY THIS IS NOT ACADEMIC — measured on Open Ice (MAME 0.280) attract:
//     WRITER_INTPEND  FF803AE0  count=1728      (inside the display-interrupt ISR)
//     WRITER_DPYSTRT  FF803A40  count=1703      (the page flip, ~10 words away)
//     intpend_writes=2012  writes_setting_X1P=2007
// The ordinary handler idiom is a read-modify-write: the READ correctly ORs in
// the live LINT1 pin, so X1P comes back SET; the WRITE-BACK then STORES it. From
// then on `intpend_o = stored | live pin` asserts INT1 forever regardless of the
// pin. MAME would have discarded that write entirely.
//
// THIS GATE MUST FAIL ON THE UNFIXED CORE. That is its purpose. A version of it
// that passes today would be decorative (DESIGN-RULES.md section 5: a gate that passes
// but does not exercise the change is not verification).
//
// Discovered jointly with the NARC (Z-unit) session; shared with Y-unit.
// Run: sim/run_intpend_gate.sh   (takes /tmp/umk3_questa.lock; ONE vsim only)

`timescale 1ns/1ps
`default_nettype none

module tb_tms34010_intpend_write;
  import tms34010_pkg::*;

  localparam logic [31:0] INTPEND_ADDR = 32'hC000_0120;  // idx 0x12
  localparam logic [31:0] INTENB_ADDR  = 32'hC000_0110;  // idx 0x11

  logic clk = 1'b0;
  logic rst = 1'b1;
  always #5 clk = ~clk;

  logic                          req  = 1'b0;
  logic                          we   = 1'b0;
  logic [ADDR_WIDTH-1:0]         addr = '0;
  logic [FIELD_SIZE_WIDTH-1:0]   size = FIELD_SIZE_WIDTH'(16);
  logic [DATA_WIDTH-1:0]         wdata = '0;
  logic                          lint1_in = 1'b0;
  logic [15:0]                   rdata;
  logic [15:0]                   intpend_o;

  integer errors = 0;

  tms34010_io_regs dut (
    .clk(clk), .rst(rst),
    .req(req), .we(we), .addr(addr), .size(size), .wdata(wdata),
    .ce_pix(1'b0),
    .rdata(rdata), .is_io(),
    .psize_o(), .convdp_o(), .convsp_o(), .control_o(), .pmask_o(),
    .dpyctl_o(), .intenb_o(), .intpend_o(intpend_o),
    .dpystrt_o(), .dpyadr_o(), .vblank_start_o(), .hstctlh_o(),
    .nmi_clear(1'b0), .wvp_set(1'b0), .lint1_in(lint1_in),
    .heblnk_o(), .hsblnk_o(), .veblnk_o(), .vsblnk_o()
  );

  task automatic io_write(input logic [31:0] a, input logic [15:0] d);
    begin
      @(negedge clk);
      req = 1'b1; we = 1'b1; addr = a; wdata = {16'h0, d};
      @(negedge clk);
      req = 1'b0; we = 1'b0; wdata = '0;
      @(negedge clk);
    end
  endtask

  task automatic io_read(input logic [31:0] a, output logic [15:0] d);
    begin
      @(negedge clk);
      req = 1'b1; we = 1'b0; addr = a;
      #1 d = rdata;
      @(negedge clk);
      req = 1'b0;
    end
  endtask

  task automatic check(input string name, input logic cond, input string detail);
    begin
      if (cond) $display("  ok   %-42s %s", name, detail);
      else begin
        $display("  FAIL %-42s %s", name, detail);
        errors = errors + 1;
      end
    end
  endtask

  logic [15:0] r;

  initial begin
    $display("tb_tms34010_intpend_write: INTPEND write semantics vs MAME tms34010.cpp:1348-1356");
    repeat (4) @(negedge clk);
    rst = 1'b0;
    repeat (2) @(negedge clk);

    // ---- CASE 1: the reachable read-modify-write (Open Ice FF803AE0) --------
    // LINT1 high -> a read returns X1P set (correct, pin mirror). Writing that
    // word back must NOT store X1P. Dropping the pin must then clear the view.
    $display("\n[case 1] read-modify-write with LINT1 HIGH, then drop the pin");
    lint1_in = 1'b1;
    repeat (2) @(negedge clk);
    io_read(INTPEND_ADDR, r);
    check("read mirrors the live pin (X1P set)", r[INT_X1_BIT] === 1'b1,
          $sformatf("rdata=%04h", r));

    io_write(INTPEND_ADDR, r);          // the handler writes the word straight back
    lint1_in = 1'b0;
    repeat (2) @(negedge clk);

    io_read(INTPEND_ADDR, r);
    check("X1P follows the pin after write-back", r[INT_X1_BIT] === 1'b0,
          $sformatf("rdata=%04h (stuck 1 => write stored a read-only bit)", r));
    check("intpend_o view also clear", intpend_o[INT_X1_BIT] === 1'b0,
          $sformatf("intpend_o=%04h (stuck 1 => INT1 asserts forever)", intpend_o));

    // ---- CASE 2: X1P must not be settable directly -------------------------
    $display("\n[case 2] direct write of X1P with the pin LOW");
    io_write(INTPEND_ADDR, 16'h0000);
    lint1_in = 1'b0;
    repeat (2) @(negedge clk);
    io_write(INTPEND_ADDR, 16'(1 << INT_X1_BIT));
    repeat (2) @(negedge clk);
    io_read(INTPEND_ADDR, r);
    check("writing 1 to X1P does not set it", r[INT_X1_BIT] === 1'b0,
          $sformatf("rdata=%04h", r));

    // ---- CASE 3: WV/DI are CLEAR-ON-ZERO, not store ------------------------
    // MAME: DI/WV clear only where the WRITTEN bit is 0; a written 1 leaves the
    // old value. Our store-everything path inverts the effect of an ack idiom.
    $display("\n[case 3] WV/DI clear-on-zero polarity");
    io_write(INTPEND_ADDR, 16'h0000);
    repeat (2) @(negedge clk);
    io_write(INTPEND_ADDR, 16'(1 << INT_DI_BIT));  // writing a 1 must NOT set DI
    repeat (2) @(negedge clk);
    io_read(INTPEND_ADDR, r);
    check("writing 1 to DI does not set it", r[INT_DI_BIT] === 1'b0,
          $sformatf("rdata=%04h", r));

    // ---- CASE 4: other indices keep plain store semantics -------------------
    // Guard against an over-broad fix that masks writes everywhere.
    $display("\n[case 4] INTENB (a normal register) still stores verbatim");
    io_write(INTENB_ADDR, 16'h0006);
    repeat (2) @(negedge clk);
    io_read(INTENB_ADDR, r);
    check("INTENB stores 0006 verbatim", r === 16'h0006,
          $sformatf("rdata=%04h", r));

    // ---- CASE 5: the SPAN path must honour the same mask --------------------
    // Found by the Y-unit session while diffing their independent FS>16
    // transcription against this one: the direct write was masked but the
    // CROSS-REGISTER SPAN wrote io_reg[idx+1] unmasked. A 32-bit field write at
    // INTENB (idx 0x11) puts its HIGH half into INTPEND (idx 0x12), so the
    // read-only X1P/X2P/HIP bits were settable through the other door.
    // NOTE: this case exists because a fix that is correct-by-reading and
    // UNCOVERED is not verified -- the original gate could not see this hole.
    $display("\n[case 5] a SPANNING write must not set read-only INTPEND bits");
    lint1_in = 1'b0;
    io_write(INTPEND_ADDR, 16'h0000);          // own baseline, asserted below
    repeat (2) @(negedge clk);
    io_read(INTPEND_ADDR, r);
    check("case-5 baseline INTPEND is clear", r === 16'h0000,
          $sformatf("rdata=%04h (baseline not established: a later FAIL here would die for the WRONG reason)", r));
    // 32-bit field write at INTENB: low half -> INTENB, high half -> INTPEND.
    @(negedge clk);
    req = 1'b1; we = 1'b1; addr = INTENB_ADDR;
    size = FIELD_SIZE_WIDTH'(32);
    wdata = {16'(1 << INT_X1_BIT), 16'h0006};  // try to set X1P via the span
    @(negedge clk);
    req = 1'b0; we = 1'b0; wdata = '0; size = FIELD_SIZE_WIDTH'(16);
    repeat (2) @(negedge clk);
    io_read(INTPEND_ADDR, r);
    check("span cannot set X1P in INTPEND", r[INT_X1_BIT] === 1'b0,
          $sformatf("rdata=%04h (span wrote a read-only bit)", r));
    io_read(INTENB_ADDR, r);
    check("span still delivers the LOW half to INTENB", r === 16'h0006,
          $sformatf("rdata=%04h (span fix broke the normal path)", r));

    $display("\n----------------------------------------------------------------");
    if (errors == 0)
      $display("RESULT PASS: INTPEND write semantics match tms34010.cpp:1348-1356");
    else
      $display("RESULT FAIL: %0d violation(s) -- INTPEND write stores read-only bits", errors);
    $display("----------------------------------------------------------------");
    $finish;
  end

  initial begin
    #200000;
    $display("RESULT FAIL: timeout");
    $finish;
  end

endmodule

`default_nettype wire
