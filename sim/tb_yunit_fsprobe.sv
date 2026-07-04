// tb_yunit_fsprobe.sv — pin the field-size divergence on descriptor 0's fill.
// MAME uses FS1=16 for the palette fill (MOVE A6,*A8+,1; A11=0x10 -> FS1=16);
// our sim strides 32. Probe the core's ST.FS1, mv_fs, force_pixel, io_psize.

`timescale 1ns/1ps
module tb_yunit_fsprobe;
  import tms34010_pkg::*;
  int MAX_CYCLES = 260000;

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

  tms34010_core u_core (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .state_o(state_w), .pc_o(pc_w), .instr_word_o(instr_w), .illegal_opcode_o(illegal_w)
  );
  yunit_mem #(.ROM_HEX("build/smashtv_maindata.hex")) u_mem (
    .clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .fb_we(1'b0), .fb_addr('0), .fb_wdata(16'h0), .inputs(64'hFFFF_FFFF_FFFF_FFFF), .dma_palette(16'h0)
  );

  int cyc = 0;
  logic ack_d = 0;
  logic [31:0] st_d = 0;
  logic [31:0] pc_d = 0;
  int  npwr = 0;

  wire [4:0] fs0 = u_core.st_value[ST_FS0_HI:ST_FS0_LO];
  wire [4:0] fs1 = u_core.st_value[ST_FS1_HI:ST_FS1_LO];

  int nexgf = 0;
  always @(posedge clk) if (!rst) begin
    cyc   <= cyc + 1;
    ack_d <= mem_ack;
    st_d  <= u_core.st_value;

    // Cycle-accurate dump around the first EXGF writeback tear.
    if (cyc >= 2098 && cyc <= 2116) begin
      $display("cyc=%0d st=%0d icls=%0d A9=%08x rf_rs2=%08x rf_wr_en=%b rf_wr_data=%08x st_we=%b st_wd.FS1=%0d exgf_st.FS1=%0d FS1=%0d",
               cyc, u_core.state_q, u_core.decoded.iclass, u_core.u_regfile.a_regs[9], u_core.rf_rs2_data,
               u_core.rf_wr_en, u_core.rf_wr_data, u_core.st_write_en,
               u_core.st_write_data[ST_FS1_HI:ST_FS1_LO], u_core.exgf_new_st[ST_FS1_HI:ST_FS1_LO], fs1);
    end
    pc_d <= pc_w;

    // Trace ST changes while in the RAM-test descriptor-setup band (fff4ecxx..edxx)
    if (u_core.st_value !== st_d && pc_w >= 32'hfff4ec00 && pc_w <= 32'hfff4ef00)
      $display("cyc=%0d pc=%08x ST %08x -> %08x  FS0=%0d FS1=%0d",
               cyc, pc_w, st_d, u_core.st_value, fs0, fs1);

    // First few palette-region writes: dump the field-size machinery
    if (mem_ack && !ack_d && mem_we && mem_addr >= 32'h01800000 && mem_addr < 32'h01820000) begin
      if (npwr < 6) begin
        $display("PAL WR #%0d @ %08x  mem_size=%0d | mv_fs=%0d mv_fs_raw=%0d FS1=%0d force_pix=%b force_byte=%b io_psize=%0d",
                 npwr, mem_addr, mem_size,
                 u_core.mv_fs, u_core.mv_fs_raw, fs1,
                 u_core.decoded.force_pixel, u_core.decoded.force_byte, u_core.io_psize);
      end
      npwr <= npwr + 1;
    end
  end

  initial begin
    repeat (6) @(posedge clk); rst <= 1'b0;
    while (cyc < MAX_CYCLES && npwr < 6) @(posedge clk);
    repeat (200) @(posedge clk);
    $display("---- DONE cyc=%0d final_pc=%08x pal_writes=%0d ----", cyc, pc_w, npwr);
    $finish;
  end
  initial begin #200000000; $display("TIMEOUT"); $finish; end
endmodule
