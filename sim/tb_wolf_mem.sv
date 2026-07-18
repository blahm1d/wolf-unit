// tb_wolf_mem.sv — self-checking smoke test for the Wolf-unit memory controller.
//
// Drives the TMS34010 request-valid memory protocol directly (a "fake core") and
// checks the WOLF-SPECIFIC behaviors that differ from the Y-unit donor (this is a
// mechanical smoke test — the behavioral acceptance gate is the wolf boot TB vs the
// MAME boot characterization; see WOLF_MEM_PLAN.md §Validation):
//   1. RAM roundtrip across the 4 MB region (low + high address)
//   2. Region a_q[19] sub-decode: CMOS/CMOSEN, SECURITY/SOUND, IO/PAL share a MB
//   3. CMOS one-shot write-enable: ungated write DROPPED; CMOSEN arms; 2nd write dropped
//   4. CMOS is FLAT (two offsets independent — no Y-unit paging)
//   5. io_r case 4 status word = (pic_status<<12) | snd_stat ; case 0 = port0
//   6. io_w case 1 = active-HIGH DCS reset (bit4) + PIC reset (bit5); case 3 = watchdog strobe
//   7. sound_w -> snd_data_wr strobe + byte ; sound_r -> snd_rdata
//   8. security_r -> pic_rdata ; security_w -> pic_wr strobe + byte
//   9. control_w -> videobank(bit11)/gfxbank(bits9:8) ; control_r -> control_word
//  10. palette roundtrip (direct 15-bit entry)

`default_nettype none
`timescale 1ns/1ps

module tb_wolf_mem;
  import wolf_pkg::*;

  logic clk = 0, rst = 1;
  always #5 clk = ~clk;

  logic        mem_req = 0, mem_we = 0;
  logic [31:0] mem_addr = 0, mem_wdata = 0;
  logic  [5:0] mem_size = 0;
  logic [31:0] mem_rdata;
  logic        mem_ack;

  // DUT taps
  logic        snd_data_wr, snd_data_rd, snd_reset, pic_wr, pic_reset, watchdog_kick;
  logic  [7:0] snd_data_o, pic_wdata;
  logic  [1:0] gfxbank_o;

  // DUT driven inputs (stubbed sound/PIC)
  logic  [7:0] snd_rdata  = 8'h99;
  logic [15:0] snd_stat   = 16'h0ABC;
  logic  [7:0] pic_rdata  = 8'h42;
  logic  [3:0] pic_status = 4'h5;

  // Stores kept modest for iverilog init loops; RAM sized to reach the deep-region
  // test address (0x01300000 -> rel 0x30000) so it proves the 4 MB span decodes to RAM.
  wolf_mem #(.ROM_WORDS(256), .RAM_WORDS(32'h31000), .VRAM_WORDS(256),
             .PAL_WORDS(4096), .CMOS_WORDS(256), .GFX_PIXELS(256),
             .ROM_HEX("nonexistent.hex"), .GFX_HEX("nonexistent.hex")) dut (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .fb_we(1'b0), .fb_addr(19'h0), .fb_wdata(16'h0), .dma_palette(16'h0),
    .inputs(64'hDDDD_CCCC_BBBB_AAAA),
    .snd_data_wr(snd_data_wr), .snd_data_o(snd_data_o), .snd_data_rd(snd_data_rd),
    .snd_reset(snd_reset),
    .snd_rdata(snd_rdata), .snd_stat(snd_stat),
    .pic_wr(pic_wr), .pic_wdata(pic_wdata), .pic_reset(pic_reset),
    .pic_rdata(pic_rdata), .pic_status(pic_status),
    .watchdog_kick(watchdog_kick), .gfxbank_o(gfxbank_o),
    .erase_start(1'b0), .erase_row0(9'h0), .erase_lines(10'h0), .erase_busy()
  );

  int errors = 0;

  // latching monitors for 1-clk strobes (cleared before each relevant test)
  logic saw_snd_wr, saw_snd_rd, saw_pic_wr, saw_wd;
  logic [7:0] cap_snd_byte, cap_pic_byte;
  always @(posedge clk) begin
    if (snd_data_wr)   begin saw_snd_wr <= 1'b1; cap_snd_byte <= snd_data_o; end
    if (snd_data_rd)   saw_snd_rd <= 1'b1;
    if (pic_wr)        begin saw_pic_wr <= 1'b1; cap_pic_byte <= pic_wdata;  end
    if (watchdog_kick) saw_wd <= 1'b1;
  end
  task automatic clr_mon; begin saw_snd_wr=0; saw_snd_rd=0; saw_pic_wr=0; saw_wd=0; end endtask

  task automatic xfer(input logic we, input [31:0] addr, input [5:0] size,
                      input [31:0] wdata, output [31:0] rdata);
    begin
      @(posedge clk);
      mem_req <= 1'b1; mem_we <= we; mem_addr <= addr; mem_size <= size; mem_wdata <= wdata;
      @(posedge clk);
      while (!mem_ack) @(posedge clk);
      rdata = mem_rdata;
      mem_req <= 1'b0; mem_we <= 1'b0;
      @(posedge clk);
    end
  endtask
  task automatic rd(input [31:0] addr, input [5:0] size, output [31:0] d);
    begin xfer(1'b0, addr, size, 32'h0, d); end
  endtask
  task automatic wr(input [31:0] addr, input [5:0] size, input [31:0] d);
    logic [31:0] dump; begin xfer(1'b1, addr, size, d, dump); end
  endtask

  task automatic check(input [255:0] name, input [31:0] got, input [31:0] exp);
    begin
      if (got !== exp) begin
        $display("FAIL: %0s = %08x, expected %08x", name, got, exp);
        errors = errors + 1;
      end else
        $display("ok:   %0s = %08x", name, got);
    end
  endtask
  task automatic check1(input [255:0] name, input got, input exp);
    begin
      if (got !== exp) begin $display("FAIL: %0s = %0b, expected %0b", name, got, exp); errors=errors+1; end
      else $display("ok:   %0s = %0b", name, got);
    end
  endtask

  logic [31:0] d;
  initial begin
    clr_mon();
    repeat (4) @(posedge clk);
    rst <= 0;
    @(posedge clk);

    // MAME's machine reset ends with the DCS released; the board must not sit
    // held in reset until the game happens to issue another control write.
    check1("snd_reset_power_on_released", snd_reset, 1'b0);

    // ---- 1. RAM roundtrip: low + high of the 4 MB region --------------------
    wr(32'h01000000, 6'd32, 32'hDEADBEEF);
    rd(32'h01000000, 6'd32, d); check("ram_lo_rt32", d, 32'hDEADBEEF);
    wr(32'h01300000, 6'd32, 32'hCAFEF00D);          // deep in the 4MB region
    rd(32'h01300000, 6'd32, d); check("ram_hi_rt32", d, 32'hCAFEF00D);
    rd(32'h01000000, 6'd32, d); check("ram_lo_still",d, 32'hDEADBEEF);

    // ---- 2/3/4. CMOS one-shot gate + flat addressing -----------------------
    // ungated write must be DROPPED (reads back 0)
    wr(32'h01400000, 6'd16, 32'h00001234);
    rd(32'h01400000, 6'd16, d); check("cmos_ungated_drop", d, 32'h00000000);
    // arm via CMOSEN (0x01480000), then one write persists
    wr(32'h01480000, 6'd16, 32'h00000000);          // cmos_enable_w (data irrelevant)
    wr(32'h01400000, 6'd16, 32'h00001234);          // now armed -> writes
    rd(32'h01400000, 6'd16, d); check("cmos_armed_write", d, 32'h00001234);
    // enable was one-shot: a second write (no re-arm) is DROPPED
    wr(32'h01400000, 6'd16, 32'h00005678);
    rd(32'h01400000, 6'd16, d); check("cmos_oneshot_consumed", d, 32'h00001234);
    // FLAT: a different offset is independent (arm, write, check both)
    wr(32'h01480000, 6'd16, 32'h0);
    wr(32'h01400010, 6'd16, 32'h00009ABC);          // offset 1
    rd(32'h01400010, 6'd16, d); check("cmos_flat_off1", d, 32'h00009ABC);
    rd(32'h01400000, 6'd16, d); check("cmos_flat_off0", d, 32'h00001234);

    // ---- 5. io_r status (case 4) + port (case 0) ---------------------------
    // offset s = (widx-WB_IO)&7. 0x01800040 -> off 4 -> status; 0x01800000 -> off0 -> port0
    rd(32'h01800040, 6'd16, d); check("io_status_case4", d, {16'h0, (4'h5<<12)|16'h0ABC});
    rd(32'h01800000, 6'd16, d); check("io_port0", d, 32'h0000AAAA); // inputs[15:0] = IN0
    // Wolf port order: m_ports = {IN0, IN1, DSW, IN2} (midwunit.h:35) ->
    // off2 = DSW = inputs[63:48], off3 = IN2 = inputs[47:32] (NOT the donor
    // Y/T-unit off2=IN2/off3=DSW order — the inherited-enum fork bug).
    rd(32'h01800020, 6'd16, d); check("io_port2_dsw", d, 32'h0000DDDD); // off2 -> inputs[63:48]
    rd(32'h01800030, 6'd16, d); check("io_port3_in2", d, 32'h0000CCCC); // off3 -> inputs[47:32]

    // ---- 6. io_w case 1 (resets) + case 3 (watchdog) -----------------------
    // MAME trace: 0x0030 asserts DCS reset, then 0x0020 releases it. Use the
    // observed shuffled address as well as the actual control words.
    clr_mon();
    wr(32'h0187FF90, 6'd16, 32'h00000030);          // bit4=1 -> DCS held reset; bit5=1
    check1("snd_reset_assert", snd_reset, 1'b1);
    check1("pic_reset_hi", pic_reset, 1'b1);
    wr(32'h0187FF90, 6'd16, 32'h00000020);          // bit4=0 -> DCS released; bit5 remains 1
    check1("snd_reset_release", snd_reset, 1'b0);
    clr_mon();
    wr(32'h01800030, 6'd16, 32'h00000001);          // off3 -> watchdog strobe
    check1("watchdog_kick", saw_wd, 1'b1);

    // ---- 7. sound latch (DCS) ----------------------------------------------
    clr_mon();
    wr(32'h01680000, 6'd16, 32'h000000A5);          // sound_w -> data_w(0xA5)
    check1("snd_data_wr", saw_snd_wr, 1'b1);
    check("snd_data_byte", {24'h0, cap_snd_byte}, 32'h000000A5);
    clr_mon();
    rd(32'h01680000, 6'd16, d); check("sound_r", d, 32'h00000099); // snd_rdata
    check1("snd_data_rd", saw_snd_rd, 1'b1);

    // ---- 8. security PIC ----------------------------------------------------
    clr_mon();
    rd(32'h01600000, 6'd16, d); check("security_r", d, 32'h00000042); // pic_rdata
    wr(32'h01600000, 6'd16, 32'h0000005A);          // security_w -> pic.write(0x5A)
    check1("pic_wr", saw_pic_wr, 1'b1);
    check("pic_wr_byte", {24'h0, cap_pic_byte}, 32'h0000005A);

    // ---- 9. control register ------------------------------------------------
    wr(32'h01B00000, 6'd16, 32'h00000B00);          // bit11=1 (videobank), bits9:8=3 (gfxbank)
    check("gfxbank_o", {30'h0, gfxbank_o}, 32'h00000003);
    rd(32'h01B00000, 6'd16, d); check("control_r", d, 32'h00000B00);

    // ---- 10. palette roundtrip (direct 15-bit entry) -----------------------
    wr(32'h01880000, 6'd16, 32'h00007FFF);          // palette entry 0 = white (0x7FFF)
    rd(32'h01880000, 6'd16, d); check("pal_entry0", d, 32'h00007FFF);
    wr(32'h01880010, 6'd16, 32'h00001234);          // entry 1
    rd(32'h01880010, 6'd16, d); check("pal_entry1", d, 32'h00001234);

    if (errors == 0) $display("PASS: tb_wolf_mem (all checks)");
    else             $display("RESULT: %0d error(s)", errors);
    $finish;
  end

  initial begin #500000; $display("FAIL: global timeout"); $finish; end

endmodule

`default_nettype wire
