// tb_wolf_mem_cgfx_isrom.sv — discriminating gate for the cgfx_is_rom demux key.
//
// THE BUG THIS GATES (found on the cab, p0020diag flash 2026-07-10): under USE_DDR3_GFX,
// wolf_mem's ONE external-read port (gfx_rd/gfx_raddr) carries BOTH gfx-image reads (belong
// in DDR3) AND program-ROM reads (belong in SDRAM @ SDRAM_ROMB — the download writes maincpu
// u54/u63 to SDRAM; only gfx index-1 goes to DDR3). wolf_top must demux the two so ROM reads
// hit SDRAM (u_arb) and gfx reads hit DDR3 (u_gfxddr). It CANNOT demux on address — gfx bank-0
// [0,0x800000) overlaps program ROM [SDRAM_ROMB,...). So wolf_mem exports cgfx_is_rom
// (= region==R_ROM, latched at fetch launch, held for the whole field fetch) as the demux key.
// The cab symptom of getting this wrong: every ROM read (incl. the reset vector @0xFFFFFFE0)
// was served from never-loaded DDR3 -> read 0 -> CPU ran from ~0 into VRAM (row1=0, live PC in
// R_VRAM, status GREEN because it never entered ROM to arm the derail detector).
//
// GATE: drive real R_ROM and R_GFX reads and assert cgfx_is_rom is 1 for ROM, 0 for gfx, on
// EVERY required byte fetch, and that it UPDATES per read (interleaved, not stuck).
// Aligned 16-bit reads must issue exactly 2 transfers; a 32-bit field at bit offset
// 15 must issue all 6. Both cases also verify the returned field data.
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
             .PAL_WORDS(256), .CMOS_WORDS(256), .GFX_PIXELS(32'h180000),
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

  function automatic logic [31:0] expected_field(input [31:0] addr, input [5:0] size,
                                                  input int nbyte, input [25:0] exp_base);
    logic [47:0] win;
    logic [47:0] mask;
    begin
      win = 48'd0;
      for (int i = 0; i < nbyte; i++) win[i*8 +: 8] = gfxbyte(exp_base + i);
      mask = (48'd1 << size) - 48'd1;
      expected_field = 32'((win >> addr[3:0]) & mask);
    end
  endfunction

  task automatic read_check(input logic exp_rom, input [31:0] addr, input [5:0] size,
                            input int exp_fetches, input [25:0] exp_base, input string nm);
    logic [31:0] got, exp_data;
    int err0;
    begin
      err0 = errors;
      n_fetch = 0;
      xfer(1'b0, addr, size, 32'h0, got);
      if (n_fetch !== exp_fetches) begin
        $display("FAIL %-10s addr=%08x size=%0d: n_fetch=%0d expected %0d",
                 nm, addr, size, n_fetch, exp_fetches);
        errors++;
      end else begin
        for (int i = 0; i < exp_fetches; i++) begin
          if (addr_log[i] !== exp_base + i) begin
            $display("FAIL %-10s fetch[%0d] raddr=%07x expected=%07x",
                     nm, i, addr_log[i], exp_base+i);
            errors++;
          end
          if (isrom_log[i] !== exp_rom) begin
            $display("FAIL %-10s addr=%08x: fetch[%0d] cgfx_is_rom=%0b expected %0b (raddr=%07x)",
                     nm, addr, i, isrom_log[i], exp_rom, addr_log[i]);
            errors++;
          end
        end
        exp_data = expected_field(addr, size, exp_fetches, exp_base);
        if (got !== exp_data) begin
          $display("FAIL %-10s addr=%08x size=%0d: data=%08x expected=%08x",
                   nm, addr, size, got, exp_data);
          errors++;
        end
      end
      if (errors == err0)
        $display("ok:  %-10s addr=%08x size=%0d cgfx_is_rom=%0b (%0d fetches, data=%08x)",
                 nm, addr, size, exp_rom, exp_fetches, got);
    end
  endtask

  localparam logic [31:0] ROM0 = WMAP_MAINDATA_BASE;   // 0xFF800000, region R_ROM, rom_rel=0
  localparam logic [31:0] GFX0 = WMAP_GFX_BASE;        // 0x02000000, region R_GFX

  initial begin
    repeat (4) @(posedge clk);
    rst <= 0;
    @(posedge clk);

    // interleave gfx/rom/gfx/rom to prove the latch UPDATES per read (not stuck at reset 0)
    read_check(1'b0, GFX0 + 32'(28'h20 << 4),       6'd16, 2, 26'h000040, "gfx_a");
    read_check(1'b1, ROM0 + 32'(28'h20 << 4),       6'd16, 2, 26'h180040, "rom_a");
    read_check(1'b0, GFX0 + 32'(28'h05 << 4) + 15,  6'd32, 6, 26'h00000a, "gfx_worst");
    read_check(1'b1, ROM0 + 32'(28'h7f << 4),       6'd16, 2, 26'h1800fe, "rom_b");
    read_check(1'b1, ROM0,                          6'd16, 2, 26'h180000, "rom_rst");

    if (errors == 0) begin
      $display("PASS: tb_wolf_mem_cgfx_isrom (all checks)");
      $finish;
    end else $fatal(1, "tb_wolf_mem_cgfx_isrom: %0d error(s)", errors);
  end

  initial begin #500000; $fatal(1, "tb_wolf_mem_cgfx_isrom: global timeout"); end

endmodule

`default_nettype wire
