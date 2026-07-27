// -----------------------------------------------------------------------------
// tb_tms34010_reset_ce_low.sv
//
// P0028 GATE: reset must land even when ce_cpu is LOW for the whole reset window.
//
// The shared tms34010 gates its state registers with
//     always_ff @(posedge clk) if (ce_cpu !== 1'b0)
// which swallows the reset as well as the clock. Wolf is immune only because
// wolf_top.sv pins ce_div to 0 under rst, holding cpu_ce HIGH across reset --
// so no Wolf-level gate can see the defect. THIS gate drives the core modules
// directly, with ce_cpu held LOW across reset, which is exactly the stimulus
// wolf_top's divider makes unreachable.
//
// MUST FAIL on the unpatched core (state survives reset).
// MUST PASS with the `if (rst || (ce_cpu !== 1'b0))` header fix.
//
// iverilog only (no Questa licence): only leaf modules that iverilog parses.
//   iverilog -g2012 rtl/tms34010/rtl/tms34010_pkg.sv \
//                   rtl/tms34010/rtl/core/tms34010_pc.sv \
//                   rtl/tms34010/rtl/core/tms34010_status_reg.sv \
//                   rtl/tms34010/rtl/core/tms34010_regfile.sv \
//                   sim/tb_tms34010_reset_ce_low.sv
// -----------------------------------------------------------------------------
`default_nettype none
`timescale 1ns/1ps

module tb_tms34010_reset_ce_low;
  import tms34010_pkg::*;

  logic clk = 1'b0;
  always #5 clk = ~clk;

  logic ce_cpu, rst;
  int   fails = 0;

  // ---------------- PC ----------------
  logic                  pc_load_en, pc_adv_en;
  logic [ADDR_WIDTH-1:0] pc_load_value, pc_o;
  logic [PC_ADVANCE_WIDTH-1:0] pc_adv_amt;

  tms34010_pc u_pc (
    .clk(clk), .ce_cpu(ce_cpu), .rst(rst),
    .load_en(pc_load_en), .load_value(pc_load_value),
    .advance_en(pc_adv_en), .advance_amount(pc_adv_amt),
    .pc_o(pc_o)
  );

  // ---------------- ST ----------------
  logic                  st_we, flag_we;
  logic [DATA_WIDTH-1:0] st_wdata, st_o;
  alu_flags_t            flags_in, flag_mask;
  logic                  n_o, c_o, z_o, v_o;

  tms34010_status_reg u_st (
    .clk(clk), .ce_cpu(ce_cpu), .rst(rst),
    .flag_update_en(flag_we), .flags_in(flags_in), .flag_update_mask(flag_mask),
    .st_write_en(st_we), .st_write_data(st_wdata),
    .st_o(st_o), .n_o(n_o), .c_o(c_o), .z_o(z_o), .v_o(v_o)
  );

  task automatic tick(input int n = 1);
    for (int i = 0; i < n; i++) @(posedge clk);
  endtask

  task automatic chk(input string what, input logic ok);
    if (ok) $display("  ok   %s", what);
    else  begin $display("  FAIL %s", what); fails++; end
  endtask

  initial begin
    // ---- phase A: bring the modules out of reset with ce HIGH (normal path) ----
    rst = 1'b1; ce_cpu = 1'b1;
    pc_load_en = 0; pc_adv_en = 0; pc_load_value = '0; pc_adv_amt = '0;
    st_we = 0; flag_we = 0; st_wdata = '0; flags_in = '0; flag_mask = '0;
    tick(4);
    rst = 1'b0;
    tick(2);

    // ---- phase B: dirty the state ----
    pc_load_en = 1'b1; pc_load_value = 32'hDEAD_BEE0;
    st_we      = 1'b1; st_wdata      = 32'hA5A5_A5A5;
    tick(1);
    pc_load_en = 1'b0; st_we = 1'b0;
    tick(1);

    $display("tb_tms34010_reset_ce_low: dirtied pc=%08h st=%08h", pc_o, st_o);
    chk("precondition: PC really was dirtied", pc_o !== ADDR_WIDTH'(RESET_PC));
    chk("precondition: ST really was dirtied", st_o !== ST_RESET_VALUE);

    // ---- phase C: THE DISCRIMINATOR ----
    // Assert reset for a long window with ce_cpu held LOW the entire time.
    // This is a legal cabinet condition for any CE generator that does not
    // pin its divider under reset; wolf_top's divider happens to make it
    // unreachable, which is why no Wolf-level gate can see the defect.
    ce_cpu = 1'b0;
    rst    = 1'b1;
    tick(20);
    // Sample WHILE still in reset with ce still low: a correct synchronous
    // reset has already landed.
    $display("tb_tms34010_reset_ce_low: after 20 rst clks @ ce_cpu=0 -> pc=%08h st=%08h",
             pc_o, st_o);
    chk("PC reset landed with ce_cpu low", pc_o === ADDR_WIDTH'(RESET_PC));
    chk("ST reset landed with ce_cpu low", st_o === ST_RESET_VALUE);

    rst = 1'b0;
    tick(2);

    if (fails == 0) $display("RESULT PASS: reset survives a low ce_cpu (P0028 immune)");
    else            $display("RESULT FAIL: %0d check(s) failed -- P0028 present", fails);
    $finish;
  end
endmodule
`default_nettype wire
