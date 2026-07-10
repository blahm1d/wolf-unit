// tb_ram_sdram_full.sv — reproduce "RAM CHIPS BAD": exercise ram_sdram (the main-RAM SDRAM
// field accessor) through the FULL CAB STACK (yunit_sdram_arb + yunit_sdram_adapter +
// sdram_stock + sdram_chip) — the path the boot-smoke never ran (it wired ram_sdram to a
// direct 1-cycle-ack sdram_model). The 34010's ,W field writes land at arbitrary BIT offsets,
// so this drives the MULTI-WORD (ntouch 2/3) RMW under the real arbiter/controller ack cadence.
// A BIT-LEVEL shadow (independent of ram_sdram's word-window merge) is the oracle: any readback
// mismatch = the rsd data bug that fails the game's RAM self-test.
`timescale 1ns/1ps
`default_nettype none
module tb_ram_sdram_full;
  localparam int AW=25;
  localparam [AW-1:0] GFXW=25'h000000, ROMW=25'h0C0000, VRAMW=25'h0E0000, RAMW=25'h180000;
  localparam [23:0]   GFXB=24'h180000;
  localparam int      NW = 300;               // region-relative RAM words tested

  logic clk=0; always #5 clk=~clk;
  logic init=0;

  // arbiter channels (only rsd + optionally vsd exercised; rest tied off)
  logic [AW-1:0] vsd_addr=0; logic [15:0] vsd_din=0; logic [1:0] vsd_be=0; logic vsd_rd=0, vsd_wr=0; logic [15:0] vsd_dout; logic vsd_ack;
  logic cgfx_rd=0; logic [23:0] cgfx_addr=0; logic [7:0] cgfx_data; logic cgfx_ack;
  logic src_rd=0;  logic [23:0] src_addr=0;  logic [7:0] src_data;  logic src_ack;
  logic iol_wr=0;  logic [AW-1:0] iol_addr=0; logic [15:0] iol_din=0; logic iol_ack;
  // rsd channel <-> ram_sdram
  logic [AW-1:0] rsd_addr; logic [15:0] rsd_din, rsd_dout; logic [1:0] rsd_be; logic rsd_rd, rsd_wr, rsd_ack;
  // arbiter <-> adapter word port
  logic [AW-1:0] sd_addr; logic [15:0] sd_din, sd_dout; logic [1:0] sd_be; logic sd_rd, sd_wr, sd_ack;
  logic sdram_ready;
  // adapter <-> stock
  logic [24:0] ctl_addr; logic [15:0] ctl_din, ctl_dout; logic [1:0] ctl_wtbt; logic ctl_rd, ctl_we, ctl_ready;
  // stock <-> chip pins
  wire [15:0] DQ; logic [12:0] A; logic [1:0] BA; logic DQML, DQMH, nCS, nRAS, nCAS, nWE, CKE;

  // ram_sdram request
  logic ram_req=0, ram_we=0; logic [27:0] ram_widx=0; logic [3:0] ram_boff=0; logic [5:0] ram_sz=0; logic [31:0] ram_wd=0;
  logic [31:0] ram_rdata; logic ram_done, ram_active;

  yunit_sdram_arb #(.SD_AW(AW), .GFXW_BASE(GFXW), .ROMW_BASE(ROMW), .VRAMW_BASE(VRAMW), .RAMW_BASE(RAMW), .GFX_BYTES(GFXB)) arb (
    .clk(clk), .rst(init),
    .vsd_addr(vsd_addr), .vsd_din(vsd_din), .vsd_be(vsd_be), .vsd_rd(vsd_rd), .vsd_wr(vsd_wr), .vsd_dout(vsd_dout), .vsd_ack(vsd_ack),
    .rsd_addr(rsd_addr), .rsd_din(rsd_din), .rsd_be(rsd_be), .rsd_rd(rsd_rd), .rsd_wr(rsd_wr), .rsd_dout(rsd_dout), .rsd_ack(rsd_ack),
    .cgfx_rd(cgfx_rd), .cgfx_addr(cgfx_addr), .cgfx_data(cgfx_data), .cgfx_ack(cgfx_ack),
    .src_rd(src_rd), .src_addr(src_addr), .src_data(src_data), .src_ack(src_ack),
    .iol_wr(iol_wr), .iol_addr(iol_addr), .iol_din(iol_din), .iol_ack(iol_ack),
    .sd_addr(sd_addr), .sd_din(sd_din), .sd_be(sd_be), .sd_rd(sd_rd), .sd_wr(sd_wr), .sd_dout(sd_dout), .sd_ack(sd_ack));

  ram_sdram #(.RAMW(32'h40000), .SD_AW(AW), .RAM_BASE('0)) dut (
    .clk(clk), .rst(init), .req(ram_req), .we(ram_we), .widx(ram_widx), .boff(ram_boff), .sz(ram_sz), .wd(ram_wd),
    .rdata(ram_rdata), .done(ram_done), .active(ram_active),
    .sd_addr(rsd_addr), .sd_din(rsd_din), .sd_be(rsd_be), .sd_rd(rsd_rd), .sd_wr(rsd_wr), .sd_dout(rsd_dout), .sd_ack(rsd_ack));

  yunit_sdram_adapter u_adapt (
    .clk(clk), .rst(init),
    .sd_addr(sd_addr), .sd_din(sd_din), .sd_be(sd_be), .sd_rd(sd_rd), .sd_wr(sd_wr), .sd_dout(sd_dout), .sd_ack(sd_ack), .sdram_ready(sdram_ready),
    .ctl_addr(ctl_addr), .ctl_din(ctl_din), .ctl_wtbt(ctl_wtbt), .ctl_rd(ctl_rd), .ctl_we(ctl_we), .ctl_dout(ctl_dout), .ctl_ready(ctl_ready));

  sdram_stock u_stock (
    .init(init), .clk(clk),
    .SDRAM_DQ(DQ), .SDRAM_A(A), .SDRAM_DQML(DQML), .SDRAM_DQMH(DQMH), .SDRAM_BA(BA),
    .SDRAM_nCS(nCS), .SDRAM_nWE(nWE), .SDRAM_nRAS(nRAS), .SDRAM_nCAS(nCAS), .SDRAM_CKE(CKE),
    .wtbt(ctl_wtbt), .addr(ctl_addr), .dout(ctl_dout), .din(ctl_din), .we(ctl_we), .rd(ctl_rd), .ready(ctl_ready));
  sdram_chip #(.CAS(2)) chip (
    .DQ(DQ), .A(A), .BA(BA), .DQML(DQML), .DQMH(DQMH), .nCS(nCS), .nRAS(nRAS), .nCAS(nCAS), .nWE(nWE), .CKE(CKE), .clk(clk));

  // ---- bit-level shadow oracle (independent of ram_sdram's word-window math) ----
  logic [15:0] shadow [0:NW+2];
  function automatic void sh_write(input int widx, input int boff, input int sz, input logic [31:0] wd);
    int A_; int w; int b;
    for (int i=0;i<sz;i++) begin A_ = widx*16 + boff + i; w = A_/16; b = A_%16; shadow[w][b] = wd[i]; end
  endfunction
  function automatic logic [31:0] sh_read(input int widx, input int boff, input int sz);
    int A_; int w; int b; logic [31:0] r; r='0;
    for (int i=0;i<sz;i++) begin A_ = widx*16 + boff + i; w = A_/16; b = A_%16; r[i] = shadow[w][b]; end
    return r;
  endfunction

  task automatic ram_write(input int widx, input int boff, input int sz, input logic [31:0] wd);
    @(posedge clk); ram_widx<=widx; ram_boff<=boff[3:0]; ram_sz<=sz[5:0]; ram_wd<=wd; ram_we<=1'b1; ram_req<=1'b1;
    @(posedge clk); ram_req<=1'b0; while(!ram_done) @(posedge clk);
    sh_write(widx, boff, sz, wd);
  endtask
  task automatic ram_read(input int widx, input int boff, input int sz, output logic [31:0] q);
    @(posedge clk); ram_widx<=widx; ram_boff<=boff[3:0]; ram_sz<=sz[5:0]; ram_we<=1'b0; ram_req<=1'b1;
    @(posedge clk); ram_req<=1'b0; while(!ram_done) @(posedge clk); q=ram_rdata;
  endtask

  int errs=0, tests=0;
  task automatic chkfield(input int widx, input int boff, input int sz);
    logic [31:0] got, exp; ram_read(widx, boff, sz, got); exp = sh_read(widx, boff, sz); tests++;
    if (got!==exp) begin
      if (errs<12) $display("FAIL widx=%0d boff=%0d sz=%0d ntouch(implied) got=%08x exp=%08x", widx, boff, sz, got, exp);
      errs++;
    end
  endtask

  int seed; logic [31:0] rnd; int wi, bo, sz;
  initial begin
    for (int i=0;i<=NW+2;i++) shadow[i]='0;
    repeat(2) @(posedge clk); init<=1'b1; @(posedge clk); init<=1'b0;
    repeat(21000) @(posedge clk);                 // controller power-up init

    // PASS 0: MARCH — write a field then IMMEDIATELY read it back (stresses write->read
    //         ordering through sdram_stock's pipeline; the game's RAM test reads right after
    //         writing). This is the case the fill test below does NOT cover.
    seed = 32'hA5A5A5A5;
    for (int k=0;k<260;k++) begin
      seed = seed*1103515245 + 12345;  rnd = seed ^ (seed>>13);
      wi = (rnd % NW); bo = (rnd>>8) & 4'hF; sz = ((rnd>>12)&1)? 16 : (((rnd>>13)&1)? 8 : 32);
      if (wi < 1) wi = 1;
      ram_write(wi, bo, sz, rnd);
      chkfield(wi, bo, sz);            // IMMEDIATE read-back + shadow check
    end
    $display("[tb] MARCH (immediate write->read) done: %0d checks, %0d errs so far", tests, errs);

    // PASS 1: pseudo-random field writes across the region at varied bit offsets + sizes
    //         (address-in-address + 0x5A5A5A5A-seeded values, like DIAG.ASM's RAM test).
    seed = 32'h5A5A5A5A;
    for (int k=0;k<220;k++) begin
      seed = seed*1103515245 + 12345;  rnd = seed ^ (seed>>13);
      wi = (rnd % NW); bo = (rnd>>8) & 4'hF; sz = ((rnd>>12)&1)? 16 : (((rnd>>13)&1)? 8 : 32);
      if (wi < 1) wi = 1;
      ram_write(wi, bo, sz, rnd);
    end
    // PASS 2: read every field back and check vs the bit-level shadow
    seed = 32'h5A5A5A5A;
    for (int k=0;k<220;k++) begin
      seed = seed*1103515245 + 12345;  rnd = seed ^ (seed>>13);
      wi = (rnd % NW); bo = (rnd>>8) & 4'hF; sz = ((rnd>>12)&1)? 16 : (((rnd>>13)&1)? 8 : 32);
      if (wi < 1) wi = 1;
      chkfield(wi, bo, sz);
    end

    if (errs==0) $display("RESULT: PASS -- ram_sdram field r/w bit-exact through the full cab stack (%0d checks)", tests);
    else         $display("RESULT: FAIL -- %0d/%0d mismatches (RAM-CHIPS-BAD reproduced)", errs, tests);
    $finish;
  end
  initial begin #40000000; $display("TIMEOUT"); $finish; end
endmodule
`default_nettype wire
