// Silicon-shaped reset/throughput gate: real TMS34010 at clk/4, pixel timing at
// clk/10, same-clock memory adapter, external program ROM, SDRAM RAM/VRAM, and
// the production arbiter map. The first 8000 retired PCs must match MAME exactly.
`timescale 1ns/1ps
`default_nettype none
module tb_wolf_boot_extrom_rate;
  import tms34010_pkg::*;

  localparam int NGOLD=8000;
  localparam int MAX_CYCLES=6_000_000;
  localparam int MIN_IPS=1_000_000;
  localparam int SD_AW=21;
  localparam [SD_AW-1:0] GFXW=21'h000000;
  localparam [SD_AW-1:0] ROMW=21'h0C0000;
  localparam [SD_AW-1:0] VRAMW=21'h140000;
  localparam [SD_AW-1:0] RAMW=21'h180000;
  localparam [23:0] GFXB=24'h180000;

  logic clk=0, rst=1;
  always #5 clk=~clk;

  logic [1:0] cpu_div=0;
  logic [3:0] pix_div=0;
  always_ff @(posedge clk) begin
    if (rst) begin cpu_div<=0; pix_div<=0; end
    else begin
      cpu_div <= cpu_div + 1'd1;
      pix_div <= (pix_div==9) ? 0 : pix_div+1'd1;
    end
  end
  wire ce_cpu=(cpu_div==0);
  wire ce_pix=(pix_div==0);

  logic cpu_req, cpu_we, cpu_ack;
  logic [31:0] cpu_addr, cpu_wdata, cpu_rdata;
  logic [5:0] cpu_size;
  core_state_t state_w;
  logic [31:0] pc_w;
  instr_word_t instr_w;
  logic illegal_w, int1;

  tms34010_core u_core (
    .clk(clk), .ce_cpu(ce_cpu), .ce_pix(ce_pix), .rst(rst),
    .mem_req(cpu_req), .mem_we(cpu_we), .mem_addr(cpu_addr), .mem_size(cpu_size),
    .mem_wdata(cpu_wdata), .mem_rdata(cpu_rdata), .mem_ack(cpu_ack),
    .state_o(state_w), .pc_o(pc_w), .instr_word_o(instr_w),
    .illegal_opcode_o(illegal_w), .dpystrt_o(), .lint1_in(int1));

  logic mem_req, mem_we, mem_ack;
  logic [31:0] mem_addr, mem_wdata, mem_rdata;
  logic [5:0] mem_size;
  yunit_mem_sameclock #(.AW(32),.DW(32),.SW(6)) u_memcdc (
    .clk_cpu(clk), .ce_cpu(ce_cpu), .rst_cpu(rst),
    .c_req(cpu_req), .c_we(cpu_we), .c_addr(cpu_addr), .c_size(cpu_size),
    .c_wdata(cpu_wdata), .c_ack(cpu_ack), .c_rdata(cpu_rdata),
    .clk_sys(clk), .rst_sys(rst),
    .m_req(mem_req), .m_we(mem_we), .m_addr(mem_addr), .m_size(mem_size),
    .m_wdata(mem_wdata), .m_rdata(mem_rdata), .m_ack(mem_ack));

  logic src_req, src_ack;
  logic [31:0] src_addr;
  logic [7:0] src_data;
  always_ff @(posedge clk) begin
    src_ack <= src_req;
    src_data <= 8'h00;
  end

  logic snd_data_wr, snd_data_rd, snd_reset;
  logic [7:0] snd_data_o, snd_rdata;
  logic [15:0] snd_stat;
  wolf_dcs_stub u_dcs (
    .clk(clk), .rst(rst), .snd_reset(snd_reset),
    .snd_data_wr(snd_data_wr), .snd_data_i(snd_data_o), .snd_data_rd(snd_data_rd),
    .snd_stat(snd_stat), .snd_rdata(snd_rdata));

  logic pic_wr, pic_reset, watchdog_kick, erase_busy, blit_busy, vram_wr_busy;
  logic [7:0] pic_wdata;
  logic [1:0] gfxbank;
  logic [2:0] dbg_vram_cst;
  logic cgfx_rd, cgfx_ack, cgfx_is_rom;
  logic [25:0] cgfx_addr;
  logic [7:0] cgfx_data;
  logic [24:0] vsd_addr, rsd_addr;
  logic [15:0] vsd_din, vsd_dout, rsd_din, rsd_dout;
  logic [1:0] vsd_be, rsd_be;
  logic vsd_rd, vsd_wr, vsd_ack, rsd_rd, rsd_wr, rsd_ack;

  wolf_memsys #(.ROM_WORDS(32'h80000), .ROM_PROG_OFF(28'h0)) u_sys (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr), .mem_size(mem_size),
    .mem_wdata(mem_wdata), .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .src_req(src_req), .src_addr(src_addr), .src_data(src_data), .src_ack(src_ack),
    .inputs(64'hFD7D_FFFF_FFFF_FFFF), .int1(int1),
    .snd_data_wr(snd_data_wr), .snd_data_o(snd_data_o), .snd_data_rd(snd_data_rd),
    .snd_reset(snd_reset), .snd_rdata(snd_rdata), .snd_stat(snd_stat),
    .pic_wr(pic_wr), .pic_wdata(pic_wdata), .pic_reset(pic_reset),
    .pic_rdata(8'h00), .pic_status(4'h0),
    .watchdog_kick(watchdog_kick), .gfxbank_o(gfxbank),
    .erase_start(1'b0), .erase_row0(9'h0), .erase_lines(10'h0), .erase_busy(erase_busy),
    .vram_wr_busy(vram_wr_busy), .dbg_vram_cst(dbg_vram_cst), .blit_busy(blit_busy),
    .cpu_gfx_rd(cgfx_rd), .cpu_gfx_raddr(cgfx_addr), .cpu_gfx_rdata(cgfx_data),
    .cpu_gfx_rack(cgfx_ack), .cpu_gfx_is_rom(cgfx_is_rom),
    .scan_req(1'b0), .scan_addr(19'h0), .scan_data(), .scan_ack(),
    .vsd_addr(vsd_addr), .vsd_din(vsd_din), .vsd_be(vsd_be),
    .vsd_rd(vsd_rd), .vsd_wr(vsd_wr), .vsd_dout(vsd_dout), .vsd_ack(vsd_ack),
    .rsd_addr(rsd_addr), .rsd_din(rsd_din), .rsd_be(rsd_be),
    .rsd_rd(rsd_rd), .rsd_wr(rsd_wr), .rsd_dout(rsd_dout), .rsd_ack(rsd_ack),
    .palv_we_a(), .palv_aa(), .palv_awd(), .palv_we_b(), .palv_ba(), .palv_bwd());

  logic [7:0] arb_cgfx_data;
  logic arb_cgfx_ack;
  assign cgfx_data = cgfx_is_rom ? arb_cgfx_data : 8'h00;
  assign cgfx_ack  = cgfx_is_rom ? arb_cgfx_ack  : cgfx_rd;

  logic [SD_AW-1:0] sd_addr;
  logic [15:0] sd_din, sd_dout;
  logic [1:0] sd_be;
  logic sd_rd, sd_wr, sd_ack;
  yunit_sdram_arb #(.SD_AW(SD_AW), .GFXW_BASE(GFXW), .ROMW_BASE(ROMW),
    .VRAMW_BASE(VRAMW), .RAMW_BASE(RAMW), .GFX_BYTES(GFXB)) u_arb (
    .clk(clk), .rst(rst),
    .vsd_addr(vsd_addr[SD_AW-1:0]), .vsd_din(vsd_din), .vsd_be(vsd_be),
    .vsd_rd(vsd_rd), .vsd_wr(vsd_wr), .vsd_dout(vsd_dout), .vsd_ack(vsd_ack),
    .rsd_addr(rsd_addr[SD_AW-1:0]), .rsd_din(rsd_din), .rsd_be(rsd_be),
    .rsd_rd(rsd_rd), .rsd_wr(rsd_wr), .rsd_dout(rsd_dout), .rsd_ack(rsd_ack),
    .cgfx_rd(cgfx_rd && cgfx_is_rom), .cgfx_addr(cgfx_addr[23:0]),
    .cgfx_data(arb_cgfx_data), .cgfx_ack(arb_cgfx_ack),
    .src_rd(1'b0), .src_addr(24'h0), .src_data(), .src_ack(),
    .iol_rd(1'b0), .iol_wr(1'b0), .iol_addr({SD_AW{1'b0}}),
    .iol_din(16'h0), .iol_be(2'b00), .iol_dout(), .iol_ack(),
    .sd_addr(sd_addr), .sd_din(sd_din), .sd_be(sd_be), .sd_rd(sd_rd), .sd_wr(sd_wr),
    .sd_dout(sd_dout), .sd_ack(sd_ack));

  sdram_model #(.AW(SD_AW), .LATENCY(6)) u_sdram (
    .clk(clk), .rst(rst), .addr(sd_addr), .din(sd_din), .be(sd_be),
    .rd(sd_rd), .wr(sd_wr), .dout(sd_dout), .ack(sd_ack));

  logic [31:0] gold [0:NGOLD-1];
  initial begin
    $readmemh("../../mame-gospel/trace/umk3_main_pc.ref", gold);
    $readmemh("build/umk3_maindata.hex", u_sdram.mem, ROMW, ROMW+21'h07ffff);
  end

  int cycles=0, run_cycles=0, npc=0;
  longint ips;
  logic fetch_q=0, started=0, failed=0;
  always @(posedge clk) begin
    if (!rst) begin
      cycles++;
      if (started) run_cycles++;
      if (illegal_w) begin
        $display("FAIL: illegal opcode pc=%08x cycle=%0d", pc_w, cycles);
        failed <= 1'b1;
      end
      fetch_q <= (state_w==CORE_FETCH && cpu_req && cpu_ack);
      if ((state_w==CORE_FETCH && cpu_req && cpu_ack) && !fetch_q) begin
        if (!started) begin started<=1'b1; run_cycles<=0; end
        if (npc < NGOLD && cpu_addr !== gold[npc]) begin
          $display("FAIL: PC divergence #%0d got=%08x expected=%08x", npc, cpu_addr, gold[npc]);
          failed <= 1'b1;
        end
        npc++;
      end
    end
  end

  initial begin
    repeat (20) @(posedge clk); rst<=0;
    while (cycles < MAX_CYCLES && npc < NGOLD && !failed) @(posedge clk);
    repeat (4) @(posedge clk);
    if (failed) $fatal(1, "external-ROM boot path diverged");
    if (npc < NGOLD) $fatal(1, "timeout after %0d/%0d retired PCs", npc, NGOLD);
    ips = (64'(npc) * 64'd80000000) / 64'(run_cycles);
    $display("RATE: retired=%0d sys_cycles=%0d ips_at_80MHz=%0d", npc, run_cycles, ips);
    if (ips < MIN_IPS) $fatal(1, "throughput %0d ips below floor %0d", ips, MIN_IPS);
    $display("PASS: tb_wolf_boot_extrom_rate (8000 MAME PCs exact, %0d ips)", ips);
    $finish;
  end

  initial begin #1000000000; $fatal(1, "global timeout"); end
endmodule
`default_nettype wire
