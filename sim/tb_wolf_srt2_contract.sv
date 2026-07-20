// tb_wolf_srt2_contract.sv — TIER-2 SRT integration gate (RTL side of the entry-space
// dual-transcription cross-diff).
//
// Full production Wolf memory stack, compiled +define+USE_SDRAM_VRAM+USE_DDR3_VRAM
// (the shipping NBA-Hangtime VRAM path):
//
//   real tms34010_core  ->  wolf_memsys (wolf_mem + REAL wolf_dma + wolf_pic)
//                            -> stv_vram_ddr_top (A/B/C lanes + NEW D SRT lane)
//                            -> stv_vram_ddr_agent -> sim/ddr3_avalon_model.sv
//
// The CPU executes the exact Tier-2 interchange sequence (the DIRQ transcription from
// tb_srt_page_erase, MAIN.ASM:632-735) twice — frame 1 DADDR=0x00100000, frame 2
// DADDR=0 — and after each frame's FILL programs ONE synthetic 8002-style DMA sprite
// through the REAL wolf_dma (342x36 @ X=87, abs rows 303../47.., palette 0x0900,
// zero=skip/nonzero=copy; midtunit_v.cpp dma_w:695-836), polling DMA_COMMAND bit15.
//
// Sprite source bytes are served as gfx-ROM backing data at byte address 0x00200000
// (OFFSET bit address 0x01000000) through wolf_dma's real src_* port (combinational
// stub per the wolf_dma header convention).
//
// THIS TB SELF-CHECKS LIVENESS ONLY (program retires, nothing traps illegal). The
// behavioral verdict is the EXTERNAL cross-diff of the dumped files vs the blind
// independent golden (sim/build/srt2_golden*): vram_entries.hex (512x512 entries,
// dumped from the FINAL DDR backing store) + scan_p0/scan_p1.hex (254x400 scanout
// palette indices, entry & 0x7fff at pixcol (56+x)&0x1ff — midtunit_v.cpp:846-855).
`timescale 1ns/1ps

module tb_wolf_srt2_contract;
  import tms34010_pkg::*;
  import wolf_pkg::*;

  logic clk = 1'b0;
  always #5 clk = ~clk;
  logic rst = 1'b1;
  logic sdram_por = 1'b1;

  // ---- CPU <-> memsys (direct hookup, tb_wolf_boot_memsys pattern) --------
  logic        mem_req, mem_we, mem_ack, mem_srt;
  logic [31:0] mem_addr, mem_wdata, mem_rdata;
  logic  [5:0] mem_size;
  core_state_t state_w;
  logic [31:0] pc_w;
  instr_word_t instr_w;
  logic        illegal_w;
  logic        int1, blit_busy, vram_wr_busy;
  logic  [2:0] dbg_vram_cst;
  logic        dbg_q_ovf; logic [8:0] dbg_q_hw;

  tms34010_core u_core (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .mem_srt(mem_srt),
    .state_o(state_w), .pc_o(pc_w), .instr_word_o(instr_w), .illegal_opcode_o(illegal_w),
    .lint1_in(int1)
  );

  // ---- gfx source: synthetic sprite bytes @ byte 0x00200000 ---------------
  localparam int unsigned SPR_W = 342, SPR_H = 36;
  localparam logic [31:0] SRC_BYTE = 32'h0020_0000;           // documented backing base
  localparam logic [31:0] SRC_BIT  = SRC_BYTE << 3;           // OFFSETLO/HI value
  logic        src_req, src_active, src_stream;
  logic [31:0] src_addr;
  logic  [7:0] src_data;
  logic        src_ack;
  logic [7:0] sprite_src [0:SPR_W*SPR_H-1];
  initial begin
    for (int j = 0; j < SPR_H; j++)
      for (int i = 0; i < SPR_W; i++)
        sprite_src[j*SPR_W + i] =
          (((i*7 + j*13) % 5) == 0) ? 8'h00 : (8'h40 | 8'((i + j) & 'h3F));
  end
  assign src_ack = src_req;                                    // wolf_dma header TB stub form
  always_comb begin
    src_data = 8'h00;
    if (src_req && (src_addr >= SRC_BYTE) && (src_addr < SRC_BYTE + SPR_W*SPR_H))
      src_data = sprite_src[src_addr - SRC_BYTE];
  end

  // ---- DDR3 Avalon between memsys and the faithful model ------------------
  logic [28:0] ddram_addr;  logic [7:0] ddram_burstcnt;
  logic        ddram_rd, ddram_we;
  logic [63:0] ddram_din;   logic [7:0] ddram_be;
  logic        ddram_busy;
  logic [63:0] ddram_dout;  logic ddram_dout_ready;
  logic [31:0] ddr_err;

  // scanout port unused in this gate (scan projections are computed from the final
  // backing store per the contract) — tie the request off.
  logic [15:0] scan_data;  logic scan_ack;

  wolf_memsys #(
    // Program window: top 0x1000 words of the 0xFF800000 region -> program bit base
    // 0xFFFF0000; the reset vector words (rel 0x7FFFE/0x7FFFF) live inside it.
    .ROM_WORDS(32'h1000), .ROM_PROG_OFF(28'h7F000),
    .ROM_HEX("build/srt2_empty_rom.hex")
  ) u_sys (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .mem_srt(mem_srt),
    .src_req(src_req), .src_addr(src_addr), .src_active(src_active),
    .src_stream(src_stream),
    .src_data(src_data), .src_ack(src_ack),
    .inputs(64'hFFFF_FFFF_FFFF_FFFF), .int1(int1),
    .snd_data_wr(), .snd_data_o(), .snd_data_rd(), .snd_reset(),
    .snd_rdata(8'hFF), .snd_stat(16'h0C00),
    .pic_wr(), .pic_wdata(), .pic_reset(),
    .pic_rdata(8'h00), .pic_status(4'h0),
    .watchdog_kick(), .gfxbank_o(),
    .erase_start(1'b0), .erase_row0(9'd0), .erase_lines(10'd0), .erase_busy(),
    .vram_wr_busy(vram_wr_busy), .dbg_vram_cst(dbg_vram_cst),
    .blit_busy(blit_busy),
    .dbg_dma_q_overflow(dbg_q_ovf), .dbg_dma_q_highwater(dbg_q_hw),
    .scan_req(1'b0), .scan_addr(19'd0), .scan_data(scan_data), .scan_ack(scan_ack),
    .sdram_por(sdram_por),
    .ddram_addr(ddram_addr), .ddram_burstcnt(ddram_burstcnt),
    .ddram_rd(ddram_rd), .ddram_we(ddram_we),
    .ddram_din(ddram_din), .ddram_be(ddram_be),
    .ddram_busy(ddram_busy), .ddram_dout(ddram_dout), .ddram_dout_ready(ddram_dout_ready)
  );

  ddr3_avalon_model #(.BASE(29'h6400000), .SW(18), .INIT_MEM(1)) u_ddr (
    .clk(clk), .rst(sdram_por),
    .addr(ddram_addr), .burstcnt(ddram_burstcnt), .rd(ddram_rd), .we(ddram_we),
    .din(ddram_din), .be(ddram_be),
    .busy(ddram_busy), .dout(ddram_dout), .dout_ready(ddram_dout_ready),
    .cfg_busy(8'd2), .cfg_rlat(8'd3), .cfg_maxburst(8'd32), .cfg_gapevery(8'd0),
    .cfg_ignore_be(1'b0), .cfg_write_lat(8'd0),
    .err_count(ddr_err));

  // ---- DDR backing-store backdoor (entry index E -> beat E>>2, lane E&3) ---
  task automatic bd_set_entry(input int unsigned e, input logic [15:0] v);
    u_ddr.mem[e >> 2][16*(e & 3) +: 16] = v;
  endtask
  function automatic logic [15:0] bd_get_entry(input int unsigned e);
    bd_get_entry = u_ddr.mem[e >> 2][16*(e & 3) +: 16];
  endfunction

  // Preseed (T2CONTRACT, identical on the golden side): rows 0..509 entry =
  // 0x8000|((r*13+c*5)&0x7FFF) (always nonzero); row 510 = 0x1500^c; row 511 = 0x2600^c.
  task automatic preseed_vram();
    int r, c;
    for (r = 0; r < 510; r++)
      for (c = 0; c < 512; c++)
        bd_set_entry(r*512 + c, 16'h8000 | 16'((r*13 + c*5) & 'h7FFF));
    for (c = 0; c < 512; c++) begin
      bd_set_entry(510*512 + c, 16'h1500 ^ 16'(c));
      bd_set_entry(511*512 + c, 16'h2600 ^ 16'(c));
    end
  endtask

  // ---- instruction encoders (tb_srt_page_erase conventions) ----------------
  function automatic instr_word_t movi_il_enc(input reg_idx_t i);
    movi_il_enc = 16'h09E0 | instr_word_t'(i);
  endfunction
  function automatic instr_word_t movi_il_b_enc(input reg_idx_t i);
    movi_il_b_enc = 16'h09F0 | instr_word_t'(i);
  endfunction
  function automatic instr_word_t setf_enc(input logic [4:0] fs,
                                           input logic fe, input logic f_sel);
    setf_enc = 16'b0000_0100_0000_0000
             | (instr_word_t'(f_sel) << 9) | 16'b0000_0001_0000_0000
             | 16'b0000_0000_0100_0000 | (instr_word_t'(fe) << 5)
             | instr_word_t'(fs);
  endfunction
  function automatic instr_word_t pixt_load_enc(input reg_idx_t rs, input reg_idx_t rd);
    pixt_load_enc = 16'hFA00 | (instr_word_t'(rs) << 5) | instr_word_t'(rd);
  endfunction
  // BTST K,Rd (K one's-complemented in the field; tb_btst): 0x1C00|(~K<<5)|(rf<<4)|rd
  function automatic instr_word_t btst_k_enc(input logic [4:0] k, input reg_idx_t rd);
    logic [4:0] kc;
    kc = ~k;
    btst_k_enc = 16'h1C00 | (instr_word_t'(kc) << 5) | instr_word_t'(rd);
  endfunction
  function automatic instr_word_t jrcc_short_enc(input logic [3:0] cc, input logic [7:0] disp);
    jrcc_short_enc = 16'hC000 | (instr_word_t'(cc) << 8) | {8'h00, disp};
  endfunction

  // program pokes go into wolf_mem's internal ROM array (rel index = word - PROG_OFF)
  localparam int unsigned PROG_REL = 32'h7F000;                // ROM_PROG_OFF
  function automatic void rom_w(input int unsigned rel_word, input logic [15:0] v);
    u_sys.u_mem.rom[rel_word - PROG_REL] = v;
  endfunction

  function automatic int unsigned place_word(input int unsigned p, input instr_word_t w);
    rom_w(p, w);  place_word = p + 1;
  endfunction
  function automatic int unsigned place_movi_il(input int unsigned p, input reg_idx_t i,
                                                input logic [31:0] imm);
    rom_w(p, movi_il_enc(i)); rom_w(p+1, imm[15:0]); rom_w(p+2, imm[31:16]);
    place_movi_il = p + 3;
  endfunction
  function automatic int unsigned place_movi_il_b(input int unsigned p, input reg_idx_t i,
                                                  input logic [31:0] imm);
    rom_w(p, movi_il_b_enc(i)); rom_w(p+1, imm[15:0]); rom_w(p+2, imm[31:16]);
    place_movi_il_b = p + 3;
  endfunction
  function automatic int unsigned place_store_abs(input int unsigned p, input reg_idx_t rs,
                                                  input logic [31:0] addr);
    rom_w(p, 16'h0580 | instr_word_t'(rs)); rom_w(p+1, addr[15:0]); rom_w(p+2, addr[31:16]);
    place_store_abs = p + 3;
  endfunction
  function automatic int unsigned place_load_abs(input int unsigned p, input reg_idx_t rd,
                                                 input logic [31:0] addr);
    rom_w(p, 16'h05A0 | instr_word_t'(rd)); rom_w(p+1, addr[15:0]); rom_w(p+2, addr[31:16]);
    place_load_abs = p + 3;
  endfunction

  // I/O register bit addresses (GSP.EQU / tms34010_pkg)
  localparam logic [31:0] A_DPYCTL  = IO_BASE_ADDR + (IO_IDX_DPYCTL  << 4);
  localparam logic [31:0] A_CONTROL = IO_BASE_ADDR + (IO_IDX_CONTROL << 4);
  localparam logic [31:0] A_PSIZE   = IO_BASE_ADDR + (IO_IDX_PSIZE   << 4);

  // one DIRQ frame, exactly per the interchange contract (tb_srt_page_erase)
  function automatic int unsigned place_frame(input int unsigned p, input logic [31:0] daddr);
    p = place_movi_il  (p, 4'd0, 32'h0000_6810);  // MAIN.ASM:635 NIL|DXV|SRT|>10
    p = place_store_abs(p, 4'd0, A_DPYCTL);       // MAIN.ASM:636
    p = place_movi_il  (p, 4'd2, 32'h001F_E000);  // MAIN.ASM:637 row-510 bit addr
    p = place_word     (p, pixt_load_enc(4'd2, 4'd2)); // MAIN.ASM:638 pixt *a2,a2 (latch)
    p = place_movi_il  (p, 4'd3, 32'h0000_000C);  // MAIN.ASM:719
    p = place_store_abs(p, 4'd3, A_CONTROL);      // MAIN.ASM:721
    p = place_movi_il  (p, 4'd4, 32'h0000_0010);  // MAIN.ASM:722 PSIZE=16 (UG p252)
    p = place_store_abs(p, 4'd4, A_PSIZE);        // MAIN.ASM:723
    p = place_movi_il_b(p, 4'd2, daddr);          // B2 DADDR (page-flip code)
    p = place_movi_il_b(p, 4'd3, 32'h0000_2000);  // MAIN.ASM:724 DPTCH
    p = place_movi_il_b(p, 4'd7, 32'h007F_0001);  // MAIN.ASM:726 DYDX [127,1]
    p = place_movi_il_b(p, 4'd9, 32'hDEAD_DEAD);  // B9 COLOR1 contract stand-in
    p = place_word     (p, 16'h0FC0);             // MAIN.ASM:727 fill l (127 transfers)
    p = place_movi_il  (p, 4'd5, 32'h0000_F010);  // saved-DPYCTL stand-in
    p = place_store_abs(p, 4'd5, A_DPYCTL);       // MAIN.ASM:735
    p = place_movi_il  (p, 4'd6, 32'h0000_0008);  // MAIN.ASM:731 PSIZE=8
    p = place_store_abs(p, 4'd6, A_PSIZE);
    p = place_movi_il  (p, 4'd7, 32'h0000_002C);  // saved-CONTROL stand-in
    p = place_store_abs(p, 4'd7, A_CONTROL);      // MAIN.ASM:730
    place_frame = p;
  endfunction

  // one DMA register write: value -> A0 -> word store at the register's bit address
  function automatic int unsigned place_dma_write(input int unsigned p,
                                                  input int unsigned off,
                                                  input logic [15:0] val);
    p = place_movi_il  (p, 4'd0, {16'h0000, val});
    p = place_store_abs(p, 4'd0, WMAP_DMA_BASE + 32'(off << 4));
    place_dma_write = p;
  endfunction

  // the synthetic 8002-style sprite through the REAL wolf_dma + a busy poll
  function automatic int unsigned place_sprite(input int unsigned p,
                                               input logic [15:0] ystart);
    int unsigned poll;
    p = place_dma_write(p, 15, 16'h0000);      // CONFIG bank0 -> offsets 12/13 = L/R clip
    p = place_dma_write(p, 12, 16'h0000);      // LEFTCLIP  = 0
    p = place_dma_write(p, 13, 16'h03FF);      // RIGHTCLIP = 0x3FF
    p = place_dma_write(p, 15, 16'h0020);      // CONFIG bank1 -> offsets 12/13 = T/B clip
    p = place_dma_write(p, 12, 16'h0000);      // TOPCLIP = 0
    p = place_dma_write(p, 13, 16'h01FF);      // BOTCLIP = 0x1FF
    p = place_dma_write(p, 0,  16'h0000);      // LRSKIP = 0 (packed rows)
    p = place_dma_write(p, 2,  SRC_BIT[15:0]); // OFFSETLO (bit address)
    p = place_dma_write(p, 3,  SRC_BIT[31:16]);// OFFSETHI
    p = place_dma_write(p, 4,  16'd87);        // XSTART
    p = place_dma_write(p, 5,  ystart);        // YSTART (absolute VRAM row)
    p = place_dma_write(p, 6,  16'(SPR_W));    // WIDTH
    p = place_dma_write(p, 7,  16'(SPR_H));    // HEIGHT
    p = place_dma_write(p, 8,  16'h0900);      // PALETTE
    p = place_dma_write(p, 9,  16'h0000);      // COLOR
    p = place_dma_write(p, 10, 16'h0100);      // SCALE_X = 1.0
    p = place_dma_write(p, 11, 16'h0100);      // SCALE_Y = 1.0
    p = place_dma_write(p, 1,  16'h8002);      // COMMAND: GO | 8bpp | copy-nonzero (LAST)
    // poll COMMAND bit15 (stored DGO; cleared at dma_done)
    poll = p;
    p = place_load_abs(p, 4'd10, WMAP_DMA_BASE + 32'h10);   // MOVE @CMD,A10
    p = place_word    (p, btst_k_enc(5'd15, 4'd10));        // BTST 15,A10 -> Z=~bit15
    p = place_word    (p, jrcc_short_enc(CC_NE, 8'((poll - (p + 1)) & 'hFF))); // JRNE poll
    place_sprite = p;
  endfunction

  // ---- dumps (contract formats; sim/build/srt2_tb) ------------------------
  string out_dir = "sim/build/srt2_tb";
  function automatic int open_or_die(input string path);
    int fd;
    fd = $fopen(path, "wb");
    if (fd == 0) begin
      $display("TEST_RESULT: FAIL: cannot open '%s' for write (mkdir -p %s first)", path, out_dir);
      $fatal(1);
    end
    open_or_die = fd;
  endfunction

  task automatic dump_outputs();
    int fd;
    int unsigned r, c, pg, s, x, pixcol;
    // vram_entries.hex: 512 lines x 512 entries, %04h, single-space-separated.
    fd = open_or_die({out_dir, "/vram_entries.hex"});
    for (r = 0; r < 512; r++) begin
      for (c = 0; c < 512; c++) begin
        if (c != 0) $fwrite(fd, " ");
        $fwrite(fd, "%04h", bd_get_entry(r*512 + c));
      end
      $fwrite(fd, "\n");
    end
    $fclose(fd);
    // scan_p0/scan_p1.hex: 254 lines x 400 values, %04h = entry & 0x7fff at
    // pixcol (56+x)&0x1ff (midtunit scanline_update; DPYTAP = 28<<1).
    for (pg = 0; pg < 2; pg++) begin
      fd = open_or_die(pg ? {out_dir, "/scan_p1.hex"} : {out_dir, "/scan_p0.hex"});
      for (s = 0; s < 254; s++) begin
        for (x = 0; x < 400; x++) begin
          pixcol = (56 + x) & 'h1FF;
          if (x != 0) $fwrite(fd, " ");
          $fwrite(fd, "%04h", bd_get_entry((pg*256 + s)*512 + pixcol) & 16'h7FFF);
        end
        $fwrite(fd, "\n");
      end
      $fclose(fd);
    end
  endtask

  // ---- liveness ------------------------------------------------------------
  bit illegal_seen = 1'b0;
  always @(posedge clk) begin
    if (!rst && (illegal_w === 1'b1) && !illegal_seen) begin
      illegal_seen = 1'b1;
      $display("TEST_RESULT: FAIL: LIVENESS: illegal-opcode trap at PC=%08h instr=%04h", pc_w, instr_w);
    end
  end

  localparam int unsigned PROG_W = 32'h7F000;          // rel word (== bit 0xFFFF0000 >> 4 - WB_ROM)
  localparam logic [31:0] PROG_BIT = 32'hFFFF_0000;
  int unsigned f2_w, halt_w;
  logic [31:0] f2_bit, halt_bit;
  int phase = 0;

  initial begin : main
    int unsigned p;
    int drain;
    void'($value$plusargs("SRT2_OUT_DIR=%s", out_dir));

    @(posedge clk);
    // sequenced reset: POR releases first (persistent DDR agent), core rst after
    repeat (6) @(posedge clk);
    sdram_por = 1'b0;
    repeat (4) @(posedge clk);

    preseed_vram();

    // program (rel word indices; global bit addr = (PROG_REL + rel + WB_ROM)<<4)
    p = PROG_W;
    p = place_word(p, setf_enc(5'd16, 1'b1, 1'b0));    // setf 16,1,0
    p = place_movi_il  (p, 4'd0, 32'h0000_0008);       // boot-state preamble: PSIZE=8
    p = place_store_abs(p, 4'd0, A_PSIZE);
    // FRAME 1: erase page 1 (DADDR=0x00100000), then sprite at abs rows 303..338
    p = place_frame (p, 32'h0010_0000);
    p = place_sprite(p, 16'd303);
    f2_w   = p;
    f2_bit = 32'hFF80_0000 + (32'(f2_w) << 4);
    // FRAME 2: the whole thing again, DADDR=0, sprite at abs rows 47..82
    p = place_frame (p, 32'h0000_0000);
    p = place_sprite(p, 16'd47);
    halt_w   = p;
    halt_bit = 32'hFF80_0000 + (32'(halt_w) << 4);
    p = place_word(p, 16'hC0FF);                       // JRUC . (halt)

    // reset vector -> program base (rel words 0xFFE/0xFFF of the ROM window)
    u_sys.u_mem.rom[12'hFFE] = PROG_BIT[15:0];
    u_sys.u_mem.rom[12'hFFF] = PROG_BIT[31:16];

    phase = 1;
    repeat (2) @(posedge clk);
    rst = 1'b0;

    while (pc_w !== f2_bit) @(posedge clk);
    $display("[%0t] LIVENESS: frame 1 (FILL + sprite DMA) retired (PC=%08h)", $time, f2_bit);
    phase = 2;

    while (pc_w !== halt_bit) @(posedge clk);
    $display("[%0t] LIVENESS: frame 2 retired (PC reached halt %08h)", $time, halt_bit);
    phase = 3;

    // drain: render + write path fully committed before dumping the backing store
    drain = 0;
    while ((blit_busy === 1'b1) || (vram_wr_busy === 1'b1)) begin
      @(posedge clk); drain++;
      if (drain > 2_000_000) begin
        $display("TEST_RESULT: FAIL: write path never drained after halt");
        $fatal(1);
      end
    end
    repeat (512) @(posedge clk);   // posted-write settle margin

    if (ddr_err !== 0)
      $display("TEST_RESULT: FAIL: ddr3_avalon_model err_count=%0d", ddr_err);

    dump_outputs();

    if (!illegal_seen && (ddr_err === 0)) begin
      $display("TEST_RESULT: PASS (liveness: both frames + both sprite DMAs retired, DDR protocol clean; dumps written — behavioral verdict is the EXTERNAL cross-diff vs sim/build/srt2_golden/)");
    end else begin
      $display("TEST_RESULT: FAIL: liveness/protocol violated (see above); dumps still written for diagnosis");
    end
    $finish;
  end

  initial begin : watchdog
    #200_000_000;   // 20M clk cycles
    $display("TEST_RESULT: FAIL: hard timeout in phase %0d; PC=%08h state=%0d blit_busy=%b wr_busy=%b cst=%0d",
             phase, pc_w, state_w, blit_busy, vram_wr_busy, dbg_vram_cst);
    dump_outputs();
    $fatal(1);
  end
endmodule
