// tb_wolf_boot_derail.sv — EXTENDED BOOT: run the real TMS34010 + wolf_memsys
// PAST the io-poll (which the 8000-PC boot smoke stops at) and hunt the CAB DERAIL.
//
// Reference: mame-gospel/trace/umk3_main_pc_derail.ref  (first 200k PCs of a FRESH-
// CMOS MAME 0.280 normal boot, DSW=0xFD7D, idle inputs). That trace NEVER leaves
// high ROM (all PCs >= 0xFF800000) and settles into the FFB9F390 attract delay loop.
//
// Two INDEPENDENT instruments:
//  (1) DERAIL DETECTOR (wait-loop-IMMUNE, ground truth): the FIRST retired fetch with
//      pc < 0xFF800000 after boot = the CPU left the legit ROM path. Dump full CPU
//      state (A0-A14,B0-B14,SP,ST), the source instruction (prev retired pc+opcode),
//      and the last 32 CPU data reads (to expose a corrupt pointer load).
//  (2) RESYNC PC-DIFF (progress metric, tolerant of wait-loop iteration-count skew
//      between MAME's real PIC and wolf_pic's turnaround): try exact gold[gi] match;
//      else recognise a DUT loop-spin (recent-PC ring) and hold; else windowed
//      forward/backward search to resync; else declare a TRUE off-path divergence.
//
// Boot state is IDENTICAL to the passing boot smoke + the cab wolf_top: internal
// wolf_pic, snd_stat=0x0C00, snd_rdata=0xFF, inputs=FD7D_FFFF_FFFF_FFFF, fresh CMOS.
// Requires Questa. Run: sim/run_questa_wolf_derail.sh
`timescale 1ns/1ps
module tb_wolf_boot_di_probe;
  import tms34010_pkg::*;

  localparam logic [31:0] RESET_PC_EXPECTED = 32'hFF81_78E0;
  localparam logic [31:0] ROM_LO            = 32'hFF80_0000; // pc < this = DERAIL
  localparam int          NGOLD             = 500000;
  localparam int          FWD_WIN           = 90000;         // covers a full io-poll skip
  localparam int          BWD_WIN           = 128;
  localparam int          RINGN             = 16;

  // overridable via +NPC_CAP=..., +MAXCYC=...
  int NPC_CAP = 480000;      // retired-instruction cap (clean-follow stop)
  int MAXCYC  = 24000000;    // clk cap

  logic clk = 1'b0, rst = 1'b1;
  always #5 clk = ~clk;

  logic                        mem_req, mem_we;
  logic [ADDR_WIDTH-1:0]       mem_addr;
  logic [FIELD_SIZE_WIDTH-1:0] mem_size;
  logic [DATA_WIDTH-1:0]       mem_wdata, mem_rdata;
  logic                        mem_ack;
  core_state_t                 state_w;
  logic [ADDR_WIDTH-1:0]       pc_w;
  instr_word_t                 instr_w;
  logic                        illegal_w;

  logic        src_req;
  logic [31:0] src_addr;
  logic  [7:0] src_data;
  logic        src_ack;
  logic        blit_busy, int1;
  always_ff @(posedge clk) begin src_ack <= src_req; src_data <= src_addr[7:0]; end

  logic        snd_data_wr, snd_reset, pic_wr, pic_reset, watchdog_kick;
  logic  [7:0] snd_data_o, pic_wdata;
  logic  [1:0] gfxbank_o;
  logic        erase_busy;

`ifdef USE_SDRAM_RAM
  // main RAM served via ram_sdram against a faithful behavioral SDRAM (LATENCY=6):
  // exercises the CAB's actual RAM path (field math + latency tolerance), CLEAN (no
  // arbiter/scanout contention/CDC -- the parts the real HW adds).
  logic [24:0] rsd_addr; logic [15:0] rsd_din, rsd_dout; logic [1:0] rsd_be; logic rsd_rd, rsd_wr, rsd_ack;
`endif

  tms34010_core u_core (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .state_o(state_w), .pc_o(pc_w), .instr_word_o(instr_w), .illegal_opcode_o(illegal_w),
    .lint1_in(int1)
  );

  // PIC_COLD/WARM_TURN overridden SMALL: accelerate the io-poll's PIC-turnaround
  // wait so the poll releases via the SAME bit12-set (JRNE) path MAME takes, letting
  // the DUT reach the POST-poll code. The exit path + return address + register state
  // are identical to MAME's PIC-success exit; only the wait DURATION differs (a benign
  // wait-loop acceleration). The derail detector + resync diff are timing-immune.
  wolf_memsys #(
    .ROM_WORDS(32'h80000), .ROM_PROG_OFF(28'h0),
    .PIC_COLD_TURN(64), .PIC_WARM_TURN(64),
    .ROM_HEX("build/umk3_maindata.hex"), .GFX_HEX("build/umk3_gfx.hex")
  ) u_sys (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .src_req(src_req), .src_addr(src_addr), .src_data(src_data), .src_ack(src_ack),
    .inputs(64'hFD7D_FFFF_FFFF_FFFF),
    .int1(int1),
    .snd_data_wr(snd_data_wr), .snd_data_o(snd_data_o), .snd_reset(snd_reset),
    .snd_rdata(8'hFF), .snd_stat(16'h0C00),
    .pic_wr(pic_wr), .pic_wdata(pic_wdata), .pic_reset(pic_reset),
    .pic_rdata(8'h00), .pic_status(4'h0),
    .watchdog_kick(watchdog_kick), .gfxbank_o(gfxbank_o),
    .erase_start(1'b0), .erase_row0(9'h0), .erase_lines(10'h0), .erase_busy(erase_busy),
    .blit_busy(blit_busy)
`ifdef USE_SDRAM_RAM
    , .rsd_addr(rsd_addr), .rsd_din(rsd_din), .rsd_be(rsd_be), .rsd_rd(rsd_rd), .rsd_wr(rsd_wr)
    , .rsd_dout(rsd_dout), .rsd_ack(rsd_ack)
`endif
  );

`ifdef USE_SDRAM_RAM
  sdram_model #(.AW(19), .LATENCY(6)) u_ram_sdram (
    .clk(clk), .rst(rst), .addr(rsd_addr[18:0]), .din(rsd_din), .be(rsd_be),
    .rd(rsd_rd), .wr(rsd_wr), .dout(rsd_dout), .ack(rsd_ack));
`endif

  // ---- golden ref ----
  logic [31:0] gold [0:NGOLD-1];
  int ngold = 0;
  initial begin
    for (int i=0;i<NGOLD;i++) gold[i] = 32'hFFFF_FFFF;
    $readmemh("../../mame-gospel/trace/umk3_main_pc_derail.ref", gold);
    ngold = 0;
    for (int i=0;i<NGOLD;i++) if (gold[i] !== 32'hFFFF_FFFF) ngold = i+1;
    $display("golden PC ref: %0d entries, gold[0]=%08x gold[54535]=%08x", ngold, gold[0], gold[54535]);
  end

  // ---- retired-instruction capture / diff / derail ----
  int  cyc = 0, npc = 0, gi = 0, progress = 0;
  int  nfwd_resync = 0, nbwd_hold = 0;
  logic diverged = 0, derailed = 0, first_fetch_ok = 0, saw_illegal = 0, done = 0;
  logic [31:0] last_pc = '1, last_instr = '0;
  logic [31:0] div_got, div_exp, div_src;   int div_gi = -1;
  logic [31:0] der_tgt, der_src, der_srci;   int der_npc = -1;
  logic [31:0] ringpc [0:RINGN-1];
  int          ringw = 0;

  // data-read ring
  localparam int NRD = 32;
  logic [31:0] rd_addr [0:NRD-1];
  logic [31:0] rd_data [0:NRD-1];
  logic  [5:0] rd_sz   [0:NRD-1];
  logic [31:0] rd_pc   [0:NRD-1];
  int          rd_head = 0, rd_n = 0;
  logic dmev_q = 1'b0;

  function automatic string rgn_name(input logic [31:0] ba);
    logic [11:0] hi = ba[31:20];
    casez (hi)
      12'h000,12'h001,12'h002,12'h003: rgn_name = "VRAM";
      12'h010,12'h011,12'h012,12'h013: rgn_name = "RAM";
      12'h014: rgn_name = ba[19] ? "CMOSEN" : "CMOS";
      12'h016: rgn_name = ba[19] ? "SOUND"  : "SECURITY";
      12'h018: rgn_name = ba[19] ? "PAL"    : "IO";
      12'h01a: rgn_name = "DMA";
      12'h01b: rgn_name = "CTRL";
      12'h02?,12'h03?,12'h04?,12'h05?,12'h06?: rgn_name = "GFX";
      12'hff8,12'hff9,12'hffa,12'hffb,12'hffc,12'hffd,12'hffe,12'hfff: rgn_name = "ROM";
      default: rgn_name = "NONE";
    endcase
  endfunction

  // ring membership (DUT is spinning a small loop)
  function automatic logic in_ring(input logic [31:0] p);
    in_ring = 1'b0;
    for (int i=0;i<RINGN;i++) if (ringpc[i] === p) in_ring = 1'b1;
  endfunction

  logic fev_q = 1'b0;

  // ---- PIC release probe (why doesn't the io-poll release?) ----
  int   pc_raw1=-1, pc_gate1=-1, pc_int1=-1;
  int   pic_wr_cnt=0, pic_rst_cnt=0;
  logic [19:0] min_turn = 20'hFFFFF;
  always @(posedge clk) if (!rst) begin
    if (u_sys.pic_wr)    pic_wr_cnt  <= pic_wr_cnt + 1;
    if (u_sys.pic_reset_w && u_sys.pic_reset) pic_rst_cnt <= pic_rst_cnt + 1;
    if (u_sys.pic_turn_cnt < min_turn) min_turn <= u_sys.pic_turn_cnt;
    if (u_sys.pic_status_raw && pc_raw1  < 0) pc_raw1  <= cyc;
    if (u_sys.pic_gate       && pc_gate1 < 0) pc_gate1 <= cyc;
    if (u_sys.pic_status_int && pc_int1  < 0) pc_int1  <= cyc;
  end

  // ==== DI ENGAGEMENT PROBE (verifier) ====
  // Is the display interrupt actually EXERCISED during the boot window the sim
  // covers? If VTOTAL is never programmed / INTENB.DI never enabled / ST.IE never
  // set with it / int_take never fires for the DI vector, then the boot-smoke
  // canNOT discriminate the ce_pix fix (the DI machinery is dormant here).
  logic [15:0] max_vtotal = 16'h0, max_dpyint = 16'h0;
  logic        ever_intenb_di = 1'b0, ever_intpend_di = 1'b0, ever_ie = 1'b0;
  logic        ever_ie_and_di = 1'b0;
  int          di_take_cnt = 0;         // # times a DI interrupt was actually taken
  int          first_di_pc = -1;        // cyc of first DI take
  logic [31:0] first_di_vec = 32'h0;
  int          intpend_di_first_cyc = -1;
  always @(posedge clk) if (!rst) begin
    if (u_core.u_io_regs.io_reg[IO_IDX_VTOTAL] > max_vtotal) max_vtotal <= u_core.u_io_regs.io_reg[IO_IDX_VTOTAL];
    if (u_core.u_io_regs.io_reg[IO_IDX_DPYINT] > max_dpyint) max_dpyint <= u_core.u_io_regs.io_reg[IO_IDX_DPYINT];
    if (u_core.io_intenb[INT_DI_BIT]) ever_intenb_di <= 1'b1;
    if (u_core.io_intpend[INT_DI_BIT]) begin
      ever_intpend_di <= 1'b1;
      if (intpend_di_first_cyc < 0) intpend_di_first_cyc <= cyc;
    end
    if (u_core.st_value[ST_IE_BIT]) ever_ie <= 1'b1;
    if (u_core.st_value[ST_IE_BIT] && u_core.io_intenb[INT_DI_BIT]) ever_ie_and_di <= 1'b1;
    // int_take is the core's "take an interrupt now" strobe; count DI-vector takes.
    if (u_core.int_take && u_core.int_vector == INT_VEC_DI) begin
      di_take_cnt <= di_take_cnt + 1;
      if (first_di_pc < 0) begin first_di_pc <= cyc; first_di_vec <= u_core.int_vector; end
    end
  end

  always @(posedge clk) if (!rst && !done) begin
    cyc <= cyc + 1;
    if (illegal_w) saw_illegal <= 1'b1;

    // data-read ring
    dmev_q <= (state_w == CORE_MEMORY && mem_req && mem_ack && !mem_we);
    if ((state_w == CORE_MEMORY && mem_req && mem_ack && !mem_we) && !dmev_q) begin
      rd_addr[rd_head] <= mem_addr; rd_data[rd_head] <= mem_rdata;
      rd_sz[rd_head] <= mem_size;   rd_pc[rd_head] <= pc_w;
      rd_head <= (rd_head + 1) % NRD;
      if (rd_n < NRD) rd_n <= rd_n + 1;
    end

    fev_q <= (state_w == CORE_FETCH && mem_req && mem_ack);
    if ((state_w == CORE_FETCH && mem_req && mem_ack) && !fev_q) begin  // one retired instr
      logic [31:0] P; P = mem_addr;
      if (npc == 0 && P == RESET_PC_EXPECTED) first_fetch_ok <= 1'b1;

      // (1) DERAIL DETECTOR — wait-loop immune, ground truth.
      if (!derailed && npc > 20 && P < ROM_LO) begin
        derailed <= 1'b1;
        der_tgt  <= P;
        der_src  <= last_pc;
        der_srci <= last_instr;
        der_npc  <= npc;
      end

      // (2) RESYNC PC-DIFF (progress metric)
      if (!diverged && gi < ngold) begin
        if (P === gold[gi]) begin
          gi <= gi + 1;
          if (gi + 1 > progress) progress <= gi + 1;
        end else if (in_ring(P)) begin
          nbwd_hold <= nbwd_hold + 1;               // DUT spinning a loop golden left; hold gi
        end else begin
          // forward search: DUT skipped ahead (fewer wait-loop iters)
          int fk; fk = -1;
          for (int k=1;k<=FWD_WIN;k++) begin
            if ((gi+k) < ngold && gold[gi+k] === P) begin fk = k; break; end
          end
          if (fk >= 0) begin
            gi <= gi + fk + 1;
            if (gi + fk + 1 > progress) progress <= gi + fk + 1;
            nfwd_resync <= nfwd_resync + 1;
          end else begin
            // backward search: DUT re-executing a body golden just passed
            int bk; bk = -1;
            for (int k=1;k<=BWD_WIN;k++) begin
              if ((gi-k) >= 0 && gold[gi-k] === P) begin bk = k; break; end
            end
            if (bk >= 0) begin
              nbwd_hold <= nbwd_hold + 1;            // hold gi
            end else begin
              // TRUE off-path divergence
              diverged <= 1'b1;
              div_got  <= P;
              div_exp  <= gold[gi];
              div_src  <= last_pc;
              div_gi   <= gi;
            end
          end
        end
      end

      // update recent-ring + prev
      ringpc[ringw] <= P; ringw <= (ringw + 1) % RINGN;
      last_pc <= P; last_instr <= instr_w;
      npc <= npc + 1;
    end
  end

  // stop control
  always @(posedge clk) if (!rst) begin
    if (!done && (derailed || diverged || npc >= NPC_CAP || cyc >= MAXCYC)) done <= 1'b1;
  end

  task automatic dump_reads();
    int base;
    $display("NOTE:   ---- last %0d CPU data reads (oldest->newest) ----", rd_n);
    base = (rd_head - rd_n + 2*NRD) % NRD;
    for (int k = 0; k < rd_n; k++) begin
      int idx; idx = (base + k) % NRD;
      $display("NOTE:   rd[%0d] pc=%08x addr=%08x sz=%0d data=%08x region=%s",
               k, rd_pc[idx], rd_addr[idx], rd_sz[idx], rd_data[idx], rgn_name(rd_addr[idx]));
    end
  endtask

  task automatic dump_regs();
    $display("NOTE:   SP=%08x  ST=%08x", u_core.u_regfile.sp_q, u_core.u_status_reg.st_q);
    for (int i=0;i<15;i++)
      $display("NOTE:   A%0d=%08x  B%0d=%08x", i, u_core.u_regfile.a_regs[i], i, u_core.u_regfile.b_regs[i]);
  endtask

  initial begin
    void'($value$plusargs("NPC_CAP=%d", NPC_CAP));
    void'($value$plusargs("MAXCYC=%d",  MAXCYC));
    // EXPERIMENT: simulate UNINITIALIZED SDRAM main-RAM (cab) by pattern-filling the
    // BRAM ram[] with a sentinel BEFORE the CPU runs. A read-before-write of RAM used
    // as a pointer/branch will then DIVERGE from MAME (which reads 0) at the source PC.
    repeat (6) @(posedge clk);
`ifndef USE_SDRAM_RAM
    if ($test$plusargs("RAMFILL")) begin
      for (int i=0;i<32'h40000;i++) u_sys.u_mem.ram[i] = 16'hEEEE;
      $display("NOTE: RAMFILL: main RAM pre-seeded to 0xEEEE (uninitialized-SDRAM proxy)");
    end
`endif
    repeat (2) @(posedge clk); rst <= 1'b0;
    wait (done);
    repeat (5) @(posedge clk);
    $display("---- cyc=%0d retired_pcs=%0d progress=%0d/%0d max_gi_pc=%08x fwd_resync=%0d holds=%0d final_pc=%08x",
             cyc, npc, progress, ngold, (progress>0)?gold[progress-1]:32'h0, nfwd_resync, nbwd_hold, pc_w);
    $display("NOTE: PIC: wr_cnt=%0d rst_cnt=%0d min_turn=%0d raw@cyc=%0d gate@cyc=%0d bit12@cyc=%0d  (raw=%b gate=%b bit12=%b now)",
             pic_wr_cnt, pic_rst_cnt, min_turn, pc_raw1, pc_gate1, pc_int1,
             u_sys.pic_status_raw, u_sys.pic_gate, u_sys.pic_status_int);
    if (derailed) begin
      $display("DERAIL: retired#%0d  source_pc=%08x (opcode=%04x) --> TARGET=%08x (below ROM_LO=%08x)",
               der_npc, der_src, der_srci, der_tgt, ROM_LO);
      $display("NOTE: === DUT CPU STATE AT DERAIL ===");
      dump_regs();
      dump_reads();
    end else if (diverged) begin
      $display("DIVERGE: TRUE off-path at golden idx %0d: expected %08x, got %08x (source_pc=%08x)",
               div_gi, div_exp, div_got, div_src);
      $display("NOTE: === DUT CPU STATE AT DIVERGENCE ===");
      dump_regs();
      dump_reads();
    end else if (npc >= NPC_CAP) begin
      $display("PASS: DUT FOLLOWED the MAME normal boot for %0d retired instrs (progress %0d/%0d) WITHOUT derailing or off-path divergence -- reached the attract/idle region cleanly. NO derail reproduced in sim.",
               npc, progress, ngold);
    end else begin
      $display("FRONTIER: ran out of cycles (cyc=%0d) after %0d retired instrs, progress %0d/%0d (no derail/divergence yet)",
               cyc, npc, progress, ngold);
    end
    if (saw_illegal) $display("NOTE: an illegal opcode was flagged during the run");
    $display("DIPROBE: max_vtotal=%0d max_dpyint=%0d ever_intenb_di=%0b ever_intpend_di=%0b ever_ie=%0b ever_ie_and_di=%0b di_take_cnt=%0d first_di@cyc=%0d intpend_di_first@cyc=%0d",
             max_vtotal, max_dpyint, ever_intenb_di, ever_intpend_di, ever_ie, ever_ie_and_di, di_take_cnt, first_di_pc, intpend_di_first_cyc);
    if (di_take_cnt == 0)
      $display("DIPROBE: VERDICT = DI NEVER TAKEN in this boot window -> the boot-smoke does NOT exercise the ce_pix fix (DI machinery dormant; derail-via-DI not reproducible here).");
    else
      $display("DIPROBE: VERDICT = DI TAKEN %0d time(s) -> the boot-smoke DOES exercise the DI path.", di_take_cnt);
    $finish;
  end

  initial begin #900000000; $display("FRONTIER: global timeout"); $finish; end
endmodule
