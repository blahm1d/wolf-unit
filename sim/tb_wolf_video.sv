// tb_wolf_video.sv — drive wolf_video one scanline per test case and emit, in
// raster order, the shared pixel-path contract stream:
//   per DE-active pixel:  '%04X %02X%02X%02X'  = (idx15, R8, G8, B8)   (LF)
//
// Contract (PINNED): per pixel i in [0,npix):
//   base  = (rowaddr << 9) & 0x3fe00
//   ca    = coladdr << 1
//   idx15 = vram[base + ((ca + i) & 0x1ff)] & 0x7fff
//   c     = palette[idx15]
//   R8 = rep5to8(c[14:10]); G8 = rep5to8(c[9:5]); B8 = rep5to8(c[4:0])
// (gospel: midway/midtunit_v.cpp:846-854 + midway/midwunit.cpp:643 xRGB_555
// palette_device.)
//
// How the DUT is exercised: wolf_video has no coladdr port (it drives the raster
// itself: col = s0_x & 0x1ff, s0_x = 0..H_ACT-1 on active line 0; row base =
// disp_row0). So this TB fabricates the contract read by PRE-ROTATING the source:
// it presents at DUT vram[base + i] the contract word vram[base + ((ca+i)&0x1ff)].
// Then the DUT's line-0 readout (col=i, base_row=disp_row0=rowaddr) reproduces the
// contract stream exactly, with the DUT UNMODIFIED. disp_row0 is latched by the
// DUT at each vblank entry (mirrors the 34010 DPYADR<-DPYSTRT load), so the TB
// waits for the latch (>=1 full frame) before capturing line 0.
//
// Plusargs: +STIM=<file> (token stream) +OUT=<file>.
//
// Icarus notes: hex written via explicit uppercase nibble formatting (Icarus %X
// is lowercase); memory indices are plain integer vars (no constant part-selects
// inside always blocks).

`timescale 1ns/1ps
`default_nettype none
module tb_wolf_video;
  import wolf_pkg::*;

  // Generous line-0 active window (up to 512 px per case); tiny frame height.
  localparam int H_ACT=512, H_FP=2, H_SYNC=2, H_BP=2;
  localparam int V_ACT=4,   V_FP=1, V_SYNC=1, V_BP=1;
  localparam int FRAME_CLKS = (H_ACT+H_FP+H_SYNC+H_BP) * (V_ACT+V_FP+V_SYNC+V_BP);

  logic clk=0, rst=1; always #5 clk=~clk;
  logic ce = 1'b1;

  logic [FB_ADDR_W-1:0] disp_row0;
  logic [FB_ADDR_W-1:0] vram_raddr;
  logic [15:0]          vram_rdata;
  logic [14:0]          pal_raddr;
  logic [15:0]          pal_rdata;
  logic [7:0] vr, vg, vb;
  logic de, hs, vs, hb, vbl, virq;

  // TB-side BRAM models (1-clk registered, like the real palram/vram).
  logic [15:0] vram [0:FB_WORDS-1];
  logic [15:0] pal  [0:PAL_ENTRIES-1];
  always_ff @(posedge clk) if (ce) begin
    vram_rdata <= vram[vram_raddr];
    pal_rdata  <= pal[pal_raddr];
  end

  wolf_video #(.H_ACT(H_ACT), .H_FP(H_FP), .H_SYNC(H_SYNC), .H_BP(H_BP),
               .V_ACT(V_ACT), .V_FP(V_FP), .V_SYNC(V_SYNC), .V_BP(V_BP),
               .FLIP_PREFETCH_LINES(1)) dut (
    .clk(clk), .rst(rst), .ce_pix(ce), .raster_vblank_start(1'b0),
    .disp_row0(disp_row0),
    .wr_busy(1'b0), .active_row0(),
    .vram_raddr(vram_raddr), .vram_rdata(vram_rdata),
    .pal_raddr(pal_raddr), .pal_rdata(pal_rdata),
    .vid_r(vr), .vid_g(vg), .vid_b(vb),
    .hsync(hs), .vsync(vs), .hblank(hb), .vblank(vbl), .de(de), .vblank_irq(virq)
  );

  // idx15 (= pal_raddr) is valid 2 clks before de/vid; delay it 2 to align.
  logic [14:0] idx_d1, idx_d2;
  always_ff @(posedge clk) if (ce) begin idx_d1 <= pal_raddr; idx_d2 <= idx_d1; end

  // ---- output + capture ------------------------------------------------------
  integer outf;
  integer cap_n, want_n, capturing;
  reg [8*256-1:0] outfname, stimfname;

  function [7:0] hx; input [3:0] n; begin hx = (n<4'd10) ? (8'h30+n) : (8'h41+(n-4'd10)); end endfunction
  task put4; input [15:0] v; begin
    $fwrite(outf, "%c%c%c%c", hx(v[15:12]), hx(v[11:8]), hx(v[7:4]), hx(v[3:0]));
  end endtask
  task put2; input [7:0] v; begin
    $fwrite(outf, "%c%c", hx(v[7:4]), hx(v[3:0]));
  end endtask

  // Write one contract line per active pixel (only while armed).
  always_ff @(posedge clk) if (!rst && ce && capturing && de && cap_n < want_n) begin
    put4({1'b0, idx_d2}); $fwrite(outf, " ");
    put2(vr); put2(vg); put2(vb); $fwrite(outf, "\n");
    cap_n <= cap_n + 1;
  end

  // ---- STIM parse state ------------------------------------------------------
  integer stimf, rc;
  reg [8*32-1:0] tok;
  integer rowaddr, coladdr, npix;
  integer vaddr, vval;
  integer base, ca, k;
  logic [15:0] rowbuf [0:511];   // contract row snapshot (col 0..511) at 'base'
  integer done;

  // wait for `n` vblank_irq pulses (each marks a base_row latch = new frame top)
  task wait_vblanks; input integer n; integer got; begin
    got = 0;
    while (got < n) begin @(posedge clk); if (ce && virq) got = got + 1; end
  end endtask

  initial begin
    if (!$value$plusargs("OUT=%s",  outfname))  outfname  = "out_wolf_video.txt";
    if (!$value$plusargs("STIM=%s", stimfname)) stimfname = "stim_wolf_video.txt";
    outf  = $fopen(outfname, "wb");
    stimf = $fopen(stimfname, "r");
    if (stimf == 0) begin $display("FAIL: cannot open STIM %0s", stimfname); $finish; end
    disp_row0 = '0; capturing = 0; cap_n = 0; want_n = 0;

    rst = 1; repeat (4) @(posedge clk); rst = 0; @(posedge clk);

    done = 0;
    while (!done) begin
      rc = $fscanf(stimf, "%s", tok);
      if (rc != 1) done = 1;
      else if (tok == "CASE") begin
        // fresh case: clear both mems
        for (k=0;k<FB_WORDS;k=k+1)    vram[k] = 16'h0000;
        for (k=0;k<PAL_ENTRIES;k=k+1) pal[k]  = 16'h0000;
        rowaddr=0; coladdr=0; npix=0;

        // read fields until ENDCASE
        begin : fields
          forever begin
            rc = $fscanf(stimf, "%s", tok);
            if (rc != 1) begin done = 1; disable fields; end
            else if (tok == "ROWADDR") rc = $fscanf(stimf, "%h", rowaddr);
            else if (tok == "COLADDR") rc = $fscanf(stimf, "%h", coladdr);
            else if (tok == "NPIX")    rc = $fscanf(stimf, "%d", npix);
            else if (tok == "V") begin rc = $fscanf(stimf, "%h %h", vaddr, vval); vram[vaddr] = vval[15:0]; end
            else if (tok == "P") begin rc = $fscanf(stimf, "%h %h", vaddr, vval); pal[vaddr]  = vval[15:0]; end
            else if (tok == "ENDCASE") disable fields;
          end
        end

        // Pre-rotate the contract row by ca so DUT col-i reads contract (ca+i).
        // base = (rowaddr<<9)&0x3fe00 (matches DUT (base_row<<9) for row<0x200).
        // The DUT now bakes in a fixed +COL_TAP column offset internally (gospel
        // DPYTAP=28<<1=56, tms34010.cpp:1153 / NBA MAIN.ASM:1150 -- the real hardware's
        // display-tap register, previously missing here entirely). So pre-rotate by
        // (ca - COL_TAP), not ca: the DUT's own (s0_x+COL_TAP) addressing still needs
        // to land on true contract column (ca+i). Verilog's 2's-complement `&` on a
        // negative `ca` still yields the correct mod-512 wrap (512 is a power of 2).
        base = (rowaddr << 9) & 32'h3fe00;
        ca   = (coladdr << 1) - dut.COL_TAP;
        for (k=0;k<512;k=k+1) rowbuf[k]      = vram[base + k];
        for (k=0;k<512;k=k+1) vram[base + k] = rowbuf[(ca + k) & 32'h1ff];

        // Arm + run: set base, wait for the DUT to latch it (>=1 vblank), then
        // capture line 0 of the following frame.
        disp_row0 = rowaddr[FB_ADDR_W-1:0];
        want_n    = npix;
        cap_n     = 0;
        capturing = 0;
        wait_vblanks(2);        // frame N latches disp_row0 at its vblank; frame N+1 top uses it
        capturing = 1;          // arm for the upcoming line 0
        // run just over one frame so line-0 active pixels stream + pipeline drains
        repeat (FRAME_CLKS + 64) @(posedge clk);
        capturing = 0;
        if (cap_n != want_n)
          $display("WARN: case captured %0d of %0d pixels (rowaddr=%0h coladdr=%0h)",
                   cap_n, want_n, rowaddr, coladdr);
      end
    end

    $fclose(outf);
    $display("DONE: tb_wolf_video");
    $finish;
  end

  initial begin #200_000_000; $display("FAIL: timeout"); $finish; end
endmodule
`default_nettype wire
