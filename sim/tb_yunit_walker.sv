// tb_yunit_walker.sv — CHECKs 1-3 from the title-draw-stall synthesis:
//  C1: dump TCB active-list head @0x1000000 + free head @0x1000020 at spin entry
//  C2: walk the TCB pool (@0x1086790, stride 0x5A0 bits): next/ID/sleep/A12/A7
//  C3: walker watchpoints per frame: ffe0a500 (87AD head-follow), ffe0a520
//      (JREQ fall-through = node found), ffe0a5e0 (JREQ taken = empty), ffe0a5d0
//      (JUMP A7 dispatch), task entries fff596f0/ffeaf490.
//  Micro-probe: for the first 6 ffe0a500 executions, log the 87AD load
//  (address + data returned) and A13 before/after.
`timescale 1ns/1ps
module tb_yunit_walker;
  import tms34010_pkg::*;
  int MAX_CYCLES = 6000000;
  logic clk=0, rst=1; always #5 clk=~clk;
  logic mem_req, mem_we; logic [ADDR_WIDTH-1:0] mem_addr;
  logic [FIELD_SIZE_WIDTH-1:0] mem_size; logic [DATA_WIDTH-1:0] mem_wdata, mem_rdata; logic mem_ack;
  core_state_t state_w; logic [ADDR_WIDTH-1:0] pc_w; instr_word_t instr_w; logic illegal_w;
  logic src_req; logic [23:0] src_addr; logic [7:0] src_data; logic src_ack; logic blit_busy, blit_int1;
  localparam int GFXN = 32'h180000;
  logic [7:0] gfxsrc [0:GFXN-1];
  initial begin for (int i=0;i<GFXN;i++) gfxsrc[i]=8'h00; $readmemh("build/smashtv_gfx.hex", gfxsrc); end
  always_ff @(posedge clk) begin src_ack <= src_req; src_data <= (src_addr < GFXN) ? gfxsrc[src_addr] : 8'h00; end
  logic [15:0] in0=16'hFFFF, in1=16'hFFFF, in2=16'hFFFF, dsw=16'hFFFF;
  tms34010_core u_core (.clk(clk), .rst(rst), .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
    .mem_size(mem_size), .mem_wdata(mem_wdata), .mem_rdata(mem_rdata), .mem_ack(mem_ack),
    .state_o(state_w), .pc_o(pc_w), .instr_word_o(instr_w), .illegal_opcode_o(illegal_w), .lint1_in(blit_int1));
  yunit_memsys #(.ROM_HEX("build/smashtv_maindata_ffwd.hex")) u_sys (.clk(clk), .rst(rst),
    .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr), .mem_size(mem_size), .mem_wdata(mem_wdata),
    .mem_rdata(mem_rdata), .mem_ack(mem_ack), .src_req(src_req), .src_addr(src_addr),
    .src_data(src_data), .src_ack(src_ack), .inputs({dsw,in2,in1,in0}), .blit_busy(blit_busy), .int1(blit_int1));

  // mainram word at bit-addr A = ram[(A>>4)-'h100000]
  function automatic logic [31:0] rdram32(input logic [31:0] ba);
    int rel; rel=(ba>>4)-32'h100000;
    if (rel>=0 && rel<32'h100000-1) rdram32={u_sys.u_mem.ram[rel+1],u_sys.u_mem.ram[rel]};
    else rdram32=32'hDEADDEAD;
  endfunction
  function automatic logic [15:0] rdram16(input logic [31:0] ba);
    int rel; rel=(ba>>4)-32'h100000;
    if (rel>=0 && rel<32'h100000) rdram16=u_sys.u_mem.ram[rel];
    else rdram16=16'hDEAD;
  endfunction
  task automatic dump_tcbs(input string tag);
    logic [31:0] head, node; int n;
    head=rdram32(32'h01000000);
    $display("[%s] active-head @1000000 = %08x  free-head @1000020 = %08x", tag, head, rdram32(32'h01000020));
    node=head; n=0;
    while (node!==32'h0 && node!==32'hDEADDEAD && n<6) begin
      $display("   TCB@%08x: next=%08x ID=%04x sleep=%04x savedA12=%08x savedA7=%08x",
        node, rdram32(node), rdram16(node+32'h20), rdram16(node+32'h30),
        rdram32(node+32'h40), rdram32(node+32'hE0));
      node=rdram32(node); n=n+1;
    end
  endtask

  int cyc=0; core_state_t sf;
  int n_a500=0, n_found=0, n_empty=0, n_jump=0, n_task0=0, n_tasksvc=0;
  int probe_n=0; logic want_ld=0; logic [31:0] a13_pre;
  logic dumped1=0, dumped2=0;
  always @(posedge clk) if(!rst) cyc<=cyc+1;
  always @(posedge clk) if(!rst) begin
    sf<=state_w;
    if (state_w==CORE_FETCH && sf!=CORE_FETCH) begin
      case (pc_w)
        32'hFFE0A500: begin n_a500<=n_a500+1;
          if (probe_n<6) begin want_ld<=1; a13_pre<=u_core.u_regfile.a_regs[13]; end end
        32'hFFE0A520: n_found<=n_found+1;
        32'hFFE0A5E0: n_empty<=n_empty+1;
        32'hFFE0A5D0: begin n_jump<=n_jump+1;
          if (n_jump<4) $display("[JUMP-A7 cyc=%0d] dispatching (A7=%08x)", cyc, u_core.u_regfile.a_regs[7]); end
        32'hFFF596F0: begin n_task0<=n_task0+1;
          if (n_task0==1) $display("[TASK-TITLE ENTERED cyc=%0d]", cyc); end
        32'hFFEAF490: begin n_tasksvc<=n_tasksvc+1;
          if (n_tasksvc==1) $display("[TASK-SVC ENTERED cyc=%0d]", cyc); end
        default: ;
      endcase
    end
    // micro-probe: first memory READ after an ffe0a500 fetch = the 87AD load
    if (want_ld && mem_req && mem_ack && !mem_we && state_w==CORE_MEMORY) begin
      want_ld<=0; probe_n<=probe_n+1;
      $display("[87AD probe %0d cyc=%0d] A13pre=%08x  load @%08x size=%0d -> %08x",
        probe_n, cyc, a13_pre, mem_addr, mem_size, mem_rdata);
    end
    // C1/C2 dumps: at first spin entry (~2.28M) and later (~5M)
    if (!dumped1 && cyc>2400000) begin dumped1<=1; dump_tcbs("EARLY cyc~2.4M"); end
    if (!dumped2 && cyc>5500000) begin dumped2<=1; dump_tcbs("LATE  cyc~5.5M"); end
    if (cyc%2000000==1999999)
      $display("[SAMPLE cyc=%0d] a500=%0d found(a520)=%0d empty(a5e0)=%0d jumpA7=%0d task0=%0d svc=%0d",
        cyc, n_a500, n_found, n_empty, n_jump, n_task0, n_tasksvc);
  end
  initial begin
    repeat (6) @(posedge clk); rst<=1'b0;
    while (cyc<MAX_CYCLES) @(posedge clk);
    $display("== SUMMARY: a500=%0d found=%0d empty=%0d jumpA7=%0d task_title=%0d task_svc=%0d",
      n_a500, n_found, n_empty, n_jump, n_task0, n_tasksvc);
    $finish;
  end
  initial begin #(64'd3000000000); $display("HARD TIMEOUT"); $finish; end
endmodule
