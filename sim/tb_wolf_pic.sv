// tb_wolf_pic.sv -- standalone unit test for rtl/wolf/wolf_pic.sv.
//
// Oracles (all from WOLF_PIC_SPEC.md, transcribed from midwayic.cpp and
// MAME-diffed against mame-gospel/trace/picpoll.txt):
//
//   T1  §3 byte oracle: the 17-entry pre-blit serial read-back
//       00 F6 9A 01 DB 09 25 08 B4 60 6C 17 02 0E 4A 1E 2B
//       reproduced as: read (buff=0 -> 00), then 16x { write 0x10 ; write 0x00 ; read }.
//       Each read must equal the gospel byte exactly (picpoll.txt SEC_R #1..#17).
//   T2  §2d status cadence: status mirrors the clock bit (data>>4)&1:
//       write 0x10 -> status=1 ; write 0x00 -> status=0 ; read -> status=1.
//   T3  §2d self-test echo: writes 0x1F then 0x0F each make the next read return 0x0F.
//   T4  §2a reset_w(state=1): idx, status, buff all zeroed (a fresh read-back
//       restarts at F6, status=0, buff=0).
//   T5  RWT (rmpgwt) case: a second DUT parameterized with the captured 465
//       picemu table (gospel/rmpgwt_pic_response_table.txt) replays the FULL
//       captured MAME 0.280 host->PIC exchange (37 writes / 17 reads, from
//       gospel/rmpgwt_pic_exchange_run1.txt via make_rwt_pic_events.py);
//       every security_r response must be byte-exact.
//
// Run: /c/iverilog/bin/iverilog -g2012 -o tb_wolf_pic.vvp \
//        rtl/wolf/wolf_pic.sv sim/tb_wolf_pic.sv ; vvp tb_wolf_pic.vvp

`timescale 1ns/1ps
`default_nettype none

module tb_wolf_pic;

  logic       clk = 1'b0;
  logic       rst = 1'b1;
  always #5 clk = ~clk;

  logic       cmd_we    = 1'b0;
  logic [7:0] cmd_data  = 8'd0;
  logic       resp_re   = 1'b0;
  logic       reset_w   = 1'b0;
  logic       reset_val = 1'b0;
  logic [7:0] resp_data;
  logic       status;

  wolf_pic dut (
    .clk(clk), .rst(rst),
    .cmd_we(cmd_we), .cmd_data(cmd_data), .resp_re(resp_re),
    .reset_w(reset_w), .reset_val(reset_val),
    .resp_data(resp_data), .status(status)
  );

  // ---- RWT (rmpgwt, wunit_picemu serial 465) second DUT ---------------------
  // Same shift protocol, game-selected RESPONSE_BYTES override — the exact
  // parameterization Arcade-SmashTV.sv's RAMPAGE_WT arm passes down through
  // wolf_top/wolf_memsys. Table captured live from MAME 0.280 (two fresh-NVRAM
  // runs byte-identical): gospel/rmpgwt_pic_response_table.txt, byte0 in [7:0].
  logic       r_cmd_we   = 1'b0;
  logic [7:0] r_cmd_data = 8'd0;
  logic       r_resp_re  = 1'b0;
  logic [7:0] r_resp_data;
  logic       r_status;

  wolf_pic #(
    .RESPONSE_BYTES(128'h8C09_69CD_2519_7F61_D70D_4110_1003_085B)
  ) dut_rwt (
    .clk(clk), .rst(rst),
    .cmd_we(r_cmd_we), .cmd_data(r_cmd_data), .resp_re(r_resp_re),
    .reset_w(1'b0), .reset_val(1'b0),
    .resp_data(r_resp_data), .status(r_status)
  );

  int errors = 0;

  // §3 gospel 17-byte read-back oracle (picpoll.txt SEC_R #1..#17).
  logic [7:0] gold [0:16];
  initial begin
    gold[ 0]=8'h00; gold[ 1]=8'hF6; gold[ 2]=8'h9A; gold[ 3]=8'h01; gold[ 4]=8'hDB;
    gold[ 5]=8'h09; gold[ 6]=8'h25; gold[ 7]=8'h08; gold[ 8]=8'hB4; gold[ 9]=8'h60;
    gold[10]=8'h6C; gold[11]=8'h17; gold[12]=8'h02; gold[13]=8'h0E; gold[14]=8'h4A;
    gold[15]=8'h1E; gold[16]=8'h2B;
  end

  // --- host-op tasks (one bus op per clock, we/re pulse for a single edge) --
  task automatic do_write(input logic [7:0] d);
    begin
      @(negedge clk); cmd_data = d; cmd_we = 1'b1;
      @(negedge clk); cmd_we = 1'b0; cmd_data = 8'd0;
    end
  endtask

  // do_read: pulse resp_re; sample resp_data (the buff BEFORE the read's
  // status side-effect matters for value; value is combinational off buff).
  task automatic do_read(output logic [7:0] v);
    begin
      @(negedge clk); v = resp_data; resp_re = 1'b1;   // sample current buff, assert read
      @(negedge clk); resp_re = 1'b0;                   // side-effect status=1 now latched
    end
  endtask

  task automatic do_reset;
    begin
      @(negedge clk); reset_w = 1'b1; reset_val = 1'b1;
      @(negedge clk); reset_w = 1'b0; reset_val = 1'b0;
    end
  endtask

  task automatic chk(input string tag, input logic [7:0] got, input logic [7:0] exp);
    begin
      if (got !== exp) begin
        errors++;
        $display("FAIL %s: got %02X expected %02X", tag, got, exp);
      end else begin
        $display("ok   %s: %02X", tag, got);
      end
    end
  endtask

  logic [7:0] rv;
  int i;

  initial begin
    // power-on reset
    repeat (3) @(negedge clk);
    rst = 1'b0;
    @(negedge clk);

    // ================= T1: §3 17-byte serial read-back ==================
    // SEC_R #1: read with no prior falling edge -> buff still 0 -> 00.
    do_read(rv); chk("T1 rb[0]", rv, gold[0]);
    // 16 response-advance cycles: write 0x10 (clk hi), write 0x00 (falling
    // edge -> advance), read the byte.
    for (i = 1; i <= 16; i++) begin
      do_write(8'h10);
      do_write(8'h00);
      do_read(rv); chk($sformatf("T1 rb[%0d]", i), rv, gold[i]);
    end

    // ================= T2: §2d status = clock-bit mirror ================
    do_write(8'h10);
    if (status !== 1'b1) begin errors++; $display("FAIL T2 status after 0x10: %b (exp 1)", status); end
    else $display("ok   T2 status after write 0x10 = 1");
    do_write(8'h00);
    if (status !== 1'b0) begin errors++; $display("FAIL T2 status after 0x00: %b (exp 0)", status); end
    else $display("ok   T2 status after write 0x00 = 0");
    do_read(rv);   // read side-effect -> status=1  (midwayic.cpp:200)
    if (status !== 1'b1) begin errors++; $display("FAIL T2 status after read: %b (exp 1)", status); end
    else $display("ok   T2 status after read = 1 (side-effect)");

    // ================= T3: §2d self-test echo (0x1F, 0x0F -> 0x0F) ======
    // Self-test only latches on the falling edge (bit4=0); 0x1F has bit4=1 so
    // it sets status but does NOT echo. 0x0F has bit4=0 & low nibble F -> echo.
    do_write(8'h1F);
    do_write(8'h0F);
    do_read(rv); chk("T3 echo 0x0F", rv, 8'h0F);

    // ================= T4: §2a reset zeroes idx/status/buff =============
    do_reset;
    if (status !== 1'b0) begin errors++; $display("FAIL T4 status after reset: %b (exp 0)", status); end
    else $display("ok   T4 status after reset = 0");
    do_read(rv); chk("T4 buff after reset (00)", rv, 8'h00);   // buff cleared
    // idx cleared -> first advance restarts at gold[1]=F6
    do_write(8'h10); do_write(8'h00);
    do_read(rv); chk("T4 idx restart -> F6", rv, gold[1]);

    // ================= T5: RWT captured-exchange replay =================
    // Replay the FULL host->PIC exchange MAME 0.280 rmpgwt performed on the
    // 465 picemu (fresh NVRAM), event-for-event in captured order, against
    // the RWT-parameterized DUT; every security_r must be byte-exact.
    // Events file = sim/build/rwt_pic_events.txt, generated by
    // make_rwt_pic_events.py from gospel/rmpgwt_pic_exchange_run1.txt
    // (37 writes / 17 reads; SEC_R#1=00 pre-advance, then the 16-byte table).
    begin
      int fd, code, op, nw, nr;
      logic [7:0] ev_val;
      logic ev_done;
      nw = 0; nr = 0; ev_done = 1'b0;
      fd = $fopen("sim/build/rwt_pic_events.txt", "r");
      if (fd == 0) begin
        errors++;
        $display("FAIL T5: cannot open sim/build/rwt_pic_events.txt (run make_rwt_pic_events.py)");
      end else begin
        while (!ev_done && !$feof(fd)) begin
          code = $fscanf(fd, "%d %h\n", op, ev_val);
          if (code != 2) ev_done = 1'b1;
          else if (op == 0) begin
            @(negedge clk); r_cmd_data = ev_val; r_cmd_we = 1'b1;
            @(negedge clk); r_cmd_we = 1'b0; r_cmd_data = 8'd0;
            nw++;
          end else begin
            @(negedge clk); rv = r_resp_data; r_resp_re = 1'b1;
            @(negedge clk); r_resp_re = 1'b0;
            nr++;
            chk($sformatf("T5 RWT SEC_R#%0d", nr), rv, ev_val);
          end
        end
        $fclose(fd);
        if (nw != 37 || nr != 17) begin
          errors++;
          $display("FAIL T5: replayed %0d writes / %0d reads (gospel exchange is 37/17)", nw, nr);
        end else begin
          $display("ok   T5 RWT exchange replay: 37 writes / 17 reads, all reads byte-exact");
        end
      end
    end

    // ================= verdict ==========================================
    if (errors == 0)
      $display("PASS wolf_pic: 17 read-back bytes byte-exact; status clock-mirror; self-test echo 0x0F; reset zeroes idx/status/buff; RWT 465 exchange replay byte-exact.");
    else
      $display("FAIL wolf_pic: %0d error(s).", errors);
    $finish;
  end

  // watchdog
  initial begin
    #200000;
    $display("FAIL wolf_pic: TB TIMEOUT");
    $finish;
  end

endmodule

`default_nettype wire
