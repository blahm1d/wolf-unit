// The 34010 loads DPYADR from DPYSTRT on VSBLNK, while software can override
// DPYADR later in the same blanking interval for an immediate page flip.
`timescale 1ns/1ps
`default_nettype none
module tb_tms_dpyadr_load;
  import tms34010_pkg::*;

  logic clk=0, rst=1;
  always #5 clk=~clk;
  logic req=0, we=0;
  logic [ADDR_WIDTH-1:0] addr='0;
  logic [FIELD_SIZE_WIDTH-1:0] size=FIELD_SIZE_WIDTH'(16);
  logic [15:0] wdata=0, rdata;
  logic is_io;
  logic [15:0] dpystrt, dpyadr;
  logic vblank_start;

  tms34010_io_regs dut (
    .clk(clk), .rst(rst), .req(req), .we(we), .addr(addr), .size(size), .wdata(wdata),
    .ce_pix(1'b1), .rdata(rdata), .is_io(is_io),
    .psize_o(), .convdp_o(), .convsp_o(), .control_o(), .pmask_o(),
    .intenb_o(), .intpend_o(), .dpystrt_o(dpystrt), .dpyadr_o(dpyadr),
    .vblank_start_o(vblank_start), .hstctlh_o(),
    .nmi_clear(1'b0), .wvp_set(1'b0), .lint1_in(1'b0)
  );

  function automatic [ADDR_WIDTH-1:0] io_addr(input int idx);
    io_addr = IO_BASE_ADDR + ADDR_WIDTH'(idx << 4);
  endfunction

  task automatic write_reg(input int idx, input [15:0] value);
    begin
      @(negedge clk);
      req=1'b1; we=1'b1; addr=io_addr(idx); wdata=value;
      @(negedge clk);
      req=1'b0; we=1'b0;
    end
  endtask

  int errors=0;
  initial begin
    repeat (3) @(posedge clk);
    rst=1'b0;

    write_reg(IO_IDX_DPYSTRT, 16'hEFFC);
    write_reg(IO_IDX_DPYADR,  16'h1234);
    write_reg(IO_IDX_HESYNC,  16'd1);
    write_reg(IO_IDX_HEBLNK,  16'd2);
    write_reg(IO_IDX_HSBLNK,  16'd6);
    write_reg(IO_IDX_HTOTAL,  16'd7);
    write_reg(IO_IDX_VESYNC,  16'd1);
    write_reg(IO_IDX_VEBLNK,  16'd1);
    write_reg(IO_IDX_VSBLNK,  16'd3);
    write_reg(IO_IDX_VTOTAL,  16'd5);

    do @(posedge clk); while (!vblank_start);
    #1;
    if (dpyadr != 16'hEFFC) begin
      errors=errors+1;
      $display("FAIL: VSBLNK loaded DPYADR=%04x expected EFFC", dpyadr);
    end

    write_reg(IO_IDX_DPYADR, 16'hFFFC);
    if (dpyadr != 16'hFFFC) begin
      errors=errors+1;
      $display("FAIL: software DPYADR override=%04x expected FFFC", dpyadr);
    end

    if (errors != 0) begin
      $display("RESULT: FAIL -- %0d DPYADR load/override error(s)", errors);
      $finish_and_return(1);
    end else begin
      $display("RESULT: PASS -- TMS DPYADR load and software override matched");
      $finish;
    end
  end

  initial begin
    #200000;
    $display("RESULT: FAIL -- timeout");
    $finish_and_return(1);
  end
endmodule
`default_nettype wire
