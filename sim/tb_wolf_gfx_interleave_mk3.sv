`timescale 1ns/1ps
`default_nettype none

module tb_wolf_gfx_interleave_mk3;
  logic [24:0] lin_addr;
  logic [24:0] normal_dest;
  logic [24:0] mk3_dest;
  int errors = 0;

  wolf_gfx_interleave normal (
    .lin_addr(lin_addr), .dest_addr(normal_dest));
  wolf_gfx_interleave #(.MK3_LAYOUT(1'b1)) mk3 (
    .lin_addr(lin_addr), .dest_addr(mk3_dest));

  function automatic logic [24:0] mk3_oracle(input logic [24:0] a);
    logic [4:0] chip;
    logic [19:0] off;
    logic [2:0] group_id;
    logic [1:0] lane_id;
    logic [24:0] base;
    logic [20:0] tail;
    begin
      if (a >= 25'h1000000) begin
        tail = a - 25'h1000000;
        mk3_oracle = 25'h1000000 + {tail[18:0], tail[20:19]};
      end else begin
        chip = a[24:20];
        off = a[19:0];
        group_id = chip[4:2];
        lane_id = chip[1:0];
        base = {group_id, 22'h0};
        mk3_oracle = base + {off, lane_id};
      end
    end
  endfunction

  task automatic check(input logic [24:0] a, input logic [24:0] exp,
                       input string name);
    begin
      lin_addr = a; #1;
      if (mk3_dest !== exp) begin
        $display("FAIL %-22s lin=%07x got=%07x expected=%07x",
                 name, a, mk3_dest, exp);
        errors++;
      end else $display("ok   %-22s lin=%07x dest=%07x", name, a, mk3_dest);
    end
  endtask

  initial begin
    check(25'h0000000, 25'h0000000, "U133 first");
    check(25'h00FFFFF, 25'h03FFFFC, "U133 last");
    check(25'h0100000, 25'h0000001, "U132 first");
    check(25'h0FFFFFF, 25'h0FFFFFF, "U118 last");
    check(25'h1000000, 25'h1000000, "U117 first");
    check(25'h107FFFF, 25'h11FFFFC, "U117 last");
    check(25'h1080000, 25'h1000001, "U116 first");
    check(25'h1100000, 25'h1000002, "U115 first");
    check(25'h1180000, 25'h1000003, "U114 first");
    check(25'h11FFFFF, 25'h11FFFFF, "U114 last");

    lin_addr = 25'h1000000; #1;
    if (normal_dest !== 25'h1400000) begin
      $display("FAIL UMK3 baseline changed: got=%07x expected=1400000", normal_dest);
      errors++;
    end

    for (int i = 0; i < 4096; i++) begin
      lin_addr = 25'(($urandom % 25'h1200000)); #1;
      if (mk3_dest !== mk3_oracle(lin_addr)) begin
        $display("FAIL random lin=%07x got=%07x expected=%07x",
                 lin_addr, mk3_dest, mk3_oracle(lin_addr));
        errors++;
      end
    end

    if (errors == 0) $display("PASS: tb_wolf_gfx_interleave_mk3");
    else             $fatal(1, "tb_wolf_gfx_interleave_mk3: %0d error(s)", errors);
    $finish;
  end
endmodule

`default_nettype wire
