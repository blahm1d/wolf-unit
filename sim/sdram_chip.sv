// sdram_chip.sv — compact behavioral MT48LC16M16 (enough to round-trip-verify sdram_phy's
// access protocol: ACTIVE latches the row/bank, READ returns data CAS cycles later on DQ,
// WRITE stores with the DQM byte mask). Small memory (low rows) for the sanity test; not a
// full timing-accurate Micron model (that's what real HW is for, Phase 7).
`timescale 1ns/1ps
`default_nettype none
module sdram_chip #(parameter int CAS = 2)(
  inout  wire  [15:0] DQ,
  input  logic [12:0] A,
  input  logic [1:0]  BA,
  input  logic        DQML, DQMH,
  input  logic        nCS, nRAS, nCAS, nWE, CKE,
  input  logic        clk
);
  logic [15:0] mem [0:(1<<22)-1];      // covers the stock controller's word-address reconstruction
  logic [12:0] openrow [0:3];
  integer i;
  logic [15:0] rlatch; logic [3:0] rcnt;   // read data + drive window (generous; HW does exact CAS)
  assign DQ = (rcnt != 0) ? rlatch : 16'hZZZZ;

  wire [3:0] cmd = {nCS, nRAS, nCAS, nWE};
  // Stock Sorgelig mapping: row = byte_addr[13:1], col = byte_addr[22:14]; a WORD access
  // (byte[0]=0) reconstructs to word = {col[8:0], row[12:0]} — a contiguous word address,
  // so the tb's chip.mem[word] preload lands where the controller reads it back.
  function automatic logic [21:0] lin(input logic [1:0] ba, input logic [8:0] col);
    lin = {col, openrow[ba][12:0]};
  endfunction

  initial begin for (i=0;i<(1<<22);i++) mem[i]=16'h0000; rcnt=4'd0; end

  always @(posedge clk) begin
    if (rcnt != 0) rcnt <= rcnt - 1'b1;
    case (cmd)
      4'b0011: openrow[BA] <= A;                          // ACTIVE
      4'b0101: begin rlatch <= mem[lin(BA, A[8:0])]; rcnt <= 4'd5; end  // READ -> drive DQ window
      4'b0100: begin                                      // WRITE (col=A[8:0]); DQM byte mask
        if (!DQML) mem[lin(BA, A[8:0])][7:0]  <= DQ[7:0];
        if (!DQMH) mem[lin(BA, A[8:0])][15:8] <= DQ[15:8];
      end
      default: ;                                          // NOP/PRECHARGE/REFRESH/LOADMODE
    endcase
  end
endmodule
`default_nettype wire
