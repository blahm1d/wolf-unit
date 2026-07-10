// tb_wolf_mem_cgfx_isrom.sv — discriminating gate for the cgfx_is_rom demux key.
//
// THE BUG THIS GATES (found on the cab, p0020diag flash 2026-07-10): under USE_DDR3_GFX,
// wolf_mem's ONE external-read port (gfx_rd/gfx_raddr) carries BOTH gfx-image reads (belong
// in DDR3) AND program-ROM reads (belong in SDRAM @ SDRAM_ROMB — the download writes maincpu
// u54/u63 to SDRAM; only gfx index-1 goes to DDR3). wolf_top must demux the two so ROM reads
// hit SDRAM (u_arb) and gfx reads hit DDR3 (u_gfxddr). It CANNOT demux on address — gfx bank-0
// [0,0x800000) overlaps program ROM [SDRAM_ROMB,...). So wolf_mem exports cgfx_is_rom
// (= region==R_ROM, latched at fetch launch, held for the whole 6-byte fetch) as the demux key.
// The cab symptom of getting this wrong: every ROM read (incl. the reset vector @0xFFFFFFE0)
// was served from never-loaded DDR3 -> read 0 -> CPU ran from ~0 into VRAM (row1=0, live PC in
// R_VRAM, status GREEN because it never entered ROM to arm the derail detector).
//
// GATE: drive real R_ROM and R_GFX reads and assert cgfx_is_rom is 1 for ROM, 0 for gfx, on
// EVERY one of the 6 window fetches, and that it UPDATES per read (interleaved, not stuck).
//
// Would this gate FAIL if the demux key were wrong? YES — see run_wolf_mem_cgfx_isrom.sh
// (MUTATE=1) which forces cgfx_is_rom<=1'b0 (the exact "everything looks like gfx -> all reads
// to DDR3" bug) and this TB's ROM cases MUST fail. No tolerance, no skipped case.
//
// Compile: -DUSE_EXT_GFX -DUSE_EXT_ROM -DUSE_DDR3_GFX  (both regions route through ext-fetch;
// USE_DDR3_GFX is the config where the demux is load-bearing).

`default_nettype none
`timescale 1ns/1ps

module tb_wolf_mem_cgfx_isrom;
  import wolf_pkg::*;

  logic clk = 0, rst = 1;
  always #5 clk = ~clk;

  logic        mem_req = 0, mem_we = 0;
  logic [31:0] mem_addr = 0, mem_wdata = 0;
  logic  [5:0] mem_size = 0;
  logic [31:0] mem_rdata;
  logic        mem_ack;

  logic        gfx_rd;
  logic [25:0] gfx_raddr;
  logic  [7:0] gfx_rdata;
  logic        gfx_rack;
  logic        cgfx_is_rom;          // <-- signal under test

  logic        snd_data_wr, snd_reset, pic_wr, pic_reset, watchdog_kick;
  logic  [7:0] snd_data_o, pic_wdata;
  logic  [1:0] gfxbank_o;

  // ROM_PROG_OFF(0) -> any small in-range ROM word triggers ext_fetch (rom_rel in [0,ROMW)).
  wolf_mem #(.ROM_WORDS(256), .ROM_PROG_OFF(28'h0), .RAM_WORDS(256), .VRAM_WORDS(256),
             .PAL_WORDS(256), .CMOS_WORDS(256), .GFX_PIXELS(256),
             .ROM_HEX("nonexistent.hex"), .GFX_HEX("nonexistent.hex")) dut (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .fb_we(1'b0), .fb_addr(19'h0), .fb_wdata(16'h0), .dma_palette(16'h0),
    .inputs(64'hFFFF_FFFF_FFFF_FFFF),
    .snd_data_wr(snd_data_wr), .snd_data_o(snd_data_o), .snd_reset(snd_reset),
    .snd_rdata(8'h00), .snd_stat(16'h0000),
    .pic_wr(pic_wr), .pic_wdata(pic_wdata), .pic_reset(pic_reset),
    .pic_rdata(8'h00), .pic_status(4'h0),
    .watchdog_kick(watchdog_kick), .gfxbank_o(gfxbank_o),
    .erase_start(1'b0), .erase_row0(9'h0), .erase_lines(10'h0), .erase_busy(),
    .gfx_rd(gfx_rd), .gfx_raddr(gfx_raddr), .gfx_rdata(gfx_rdata), .gfx_rack(gfx_rack),
    .cgfx_is_rom(cgfx_is_rom)
  );

  // behavioral ext server: one ack per gfx_rd rising edge; capture the demux key per fetch.
  function automatic logic [7:0] gfxbyte(input logic [25:0] a);
    gfxbyte = a[7:0] ^ a[15:8] ^ a[23:16] ^ {6'd0, a[25:24]};
  endfunction

  logic        isrom_log [0:7];
  logic [25:0] addr_log  [0:7];
  int          n_fetch = 0;
  logic        gfx_rd_d = 0;
  always @(posedge clk) begin
    gfx_rd_d <= gfx_rd;
    gfx_rack <= 1'b0;
    if (gfx_rd & ~gfx_rd_d) begin
      gfx_rdata <= gfxbyte(gfx_raddr);
      gfx_rack  <= 1'b1;
      if (n_fetch < 8) begin isrom_log[n_fetch] = cgfx_is_rom; addr_log[n_fetch] = gfx_raddr; end
      n_fetch <= n_fetch + 1;
    end
  end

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

  int errors = 0;

  // drive one CPU read, then assert cgfx_is_rom == expect on all 6 window fetches
  task automatic read_check(input logic exp_rom, input [31:0] addr, input string nm);
    logic [31:0] got;
    begin
      n_fetch = 0;
      xfer(1'b0, addr, 6'd16, 32'h0, got);
      if (n_fetch !== 6) begin
        $display("FAIL %-10s addr=%08x: n_fetch=%0d expected 6 (ext_fetch didn't fire?)", nm, addr, n_fetch);
        errors++;
      end else begin
        for (int i = 0; i < 6; i++) begin
          if (isrom_log[i] !== exp_rom) begin
            $display("FAIL %-10s addr=%08x: fetch[%0d] cgfx_is_rom=%0b expected %0b (raddr=%07x)",
                     nm, addr, i, isrom_log[i], exp_rom, addr_log[i]);
            errors++;
          end
        end
      end
      if (errors == 0)
        $display("ok:  %-10s addr=%08x cgfx_is_rom=%0b (6 fetches, raddr0=%07x)", nm, addr, exp_rom, addr_log[0]);
    end
  endtask

  localparam logic [31:0] ROM0 = WMAP_MAINDATA_BASE;   // 0xFF800000, region R_ROM, rom_rel=0
  localparam logic [31:0] GFX0 = WMAP_GFX_BASE;        // 0x02000000, region R_GFX

  initial begin
    repeat (4) @(posedge clk);
    rst <= 0;
    @(posedge clk);

    // interleave gfx/rom/gfx/rom to prove the latch UPDATES per read (not stuck at reset 0)
    read_check(1'b0, GFX0 + 32'(28'h20 << 4), "gfx_a");   // gfx  -> is_rom must be 0
    read_check(1'b1, ROM0 + 32'(28'h20 << 4), "rom_a");   // rom  -> is_rom must be 1
    read_check(1'b0, GFX0 + 32'(28'h05 << 4), "gfx_b");   // gfx  -> 0 again (updated back)
    read_check(1'b1, ROM0 + 32'(28'h7f << 4), "rom_b");   // rom  -> 1 again
    read_check(1'b1, ROM0,                    "rom_rst"); // rom at word 0 (reset vector class)

    if (errors == 0) $display("PASS: tb_wolf_mem_cgfx_isrom (all checks)");
    else             $display("RESULT: %0d error(s)", errors);
    $finish;
  end

  initial begin #500000; $display("FAIL: global timeout"); $finish; end

endmodule

`default_nettype wire
