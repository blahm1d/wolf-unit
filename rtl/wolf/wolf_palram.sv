// wolf_palram.sv — palette mirror for Wolf-unit (UMK3) video scanout.
// FORK of yunit/yunit_palram.sv, widened to the 32768-entry Wolf palette.
//
// Gospel: midwunit.cpp:643 PALETTE(..., 32768) xRGB_555; :625/map palette_device
// ::write16 over 0x01880000-0x018fffff. wolf_pkg::PAL_ENTRIES = 32768 => a
// 15-bit palette address (vs Y-unit's 12/13-bit). The scanout indexes the palette
// DIRECTLY with the 15-bit VRAM word (no pen fold), so this mirror is 32768 deep.
//
// Same structure as yunit_palram: the palette BRAM in wolf_mem is true-dual-port
// with both ports consumed by the CPU field engine, so the video scanout keeps
// its own MIRROR with a dedicated always-available read port. Up to two CPU
// palette writes per cycle (port A word0, port B word1) are serialized into the
// mirror's single write port through a tiny FIFO (peaks at depth 1 for the
// worst-case field). Writes are sparse (MOVE-driven), so the mirror always tracks
// the CPU palette far faster than the pixel rate.
//
// Inference: two always blocks (one write from the serializer, one video read)
// => simple-dual-port M10K.
`default_nettype none
module wolf_palram #(
  parameter int AW = 15,           // Wolf palette address width (32768 = PAL_ENTRIES)
  parameter int DEPTH = 1 << AW
)(
  input  logic          clk,
  input  logic          rst,
  // CPU palette write taps from wolf_mem (port A = word0, port B = word1; both
  // may fire the same cycle for a field spanning two palette words).
  input  logic          we_a,
  input  logic [AW-1:0] aa,
  input  logic [15:0]   awd,
  input  logic          we_b,
  input  logic [AW-1:0] ba,
  input  logic [15:0]   bwd,
  // video read (registered, 1-clk; dedicated port — never preempted)
  input  logic [AW-1:0] raddr,
  output logic [15:0]   rdata
);
  // ramstyle: M10K WITHOUT no_rw_check (2026-07-27).
  //
  // `no_rw_check` is a PROMISE to the fitter that no address is read and written
  // in the same cycle. That promise is FALSE here and always was: the CPU write
  // path (w_we/w_aa below) and the DEDICATED VIDEO READ PORT (raddr/rdata) index
  // this same array, video reads an entry EVERY PIXEL, and the CPU writes palette
  // entries during ACTIVE DISPLAY (fades, colour cycling). When they collide,
  // Quartus selects READ_DURING_WRITE_MODE_MIXED_PORTS = DONT_CARE, whose output
  // it documents as UNDEFINED -- while Verilog models it as deterministic
  // old-data, so EVERY SIMULATION IS CLEAN while silicon may return garbage for
  // the entry being written.
  //
  // NO VERILOG BENCH CAN EXHIBIT THIS, because the language defines what the
  // hardware leaves undefined; it is only visible by reading what the FITTER
  // chose. Silicon-only class, alongside P0019 (CDC the STA never timed) and
  // P0022 (reset held across ioctl_download). Found by the Gladiator session,
  // which hit the same attribute on live-read tile RAMs.
  //
  // Dropping the hint keeps M10K inference (the reason the hint was added was to
  // stop Quartus 17.0 register-exploding this array) while letting the fitter use
  // a DEFINED read-during-write mode.
  //
  // VERIFICATION PENDING: that the fitter now reports OLD_DATA rather than
  // DONT_CARE is only observable in the MAP report, i.e. it needs a build. Check
  // READ_DURING_WRITE_MODE_MIXED_PORTS for this RAM on the next synthesis.
  (* ramstyle = "M10K" *) logic [15:0] mem [0:DEPTH-1];

  // ---- write serializer: up to 2 in/cycle, 1 out/cycle, depth-4 FIFO ---------
  localparam int QAW = 2;                 // depth 4 (>= worst-case peak of 1)
  logic [AW+16-1:0] q [0:(1<<QAW)-1];     // {addr, data}
  logic [QAW:0] wptr, rptr;               // extra bit for full/empty distinction
  wire  qempty = (wptr == rptr);

  logic          w_we;                    // this-cycle mirror write
  logic [AW-1:0] w_aa;
  logic [15:0]   w_awd;

  // Hoist the FIFO-head read + its constant part-selects to wires (Icarus does
  // not support constant selects inside always_* processes — wolf_dma lesson).
  wire [AW+16-1:0] q_head    = q[rptr[QAW-1:0]];
  wire [AW-1:0]    q_head_a  = q_head[AW+16-1:16];
  wire [15:0]      q_head_d  = q_head[15:0];
  always_comb begin
    // dequeue one if available
    w_we  = !qempty;
    w_aa  = q_head_a;
    w_awd = q_head_d;
  end

  // port A: FIFO -> mirror write (read side of FIFO uses q, not mem)
  always_ff @(posedge clk) begin
    if (rst) begin
      wptr <= '0; rptr <= '0;
    end else begin
      if (!qempty) rptr <= rptr + 1'b1;                 // dequeue -> applied below
      // enqueue A then B (distinct slots; wptr advances by count)
      if (we_a && we_b) begin
        q[wptr[QAW-1:0]]         <= {aa, awd};
        q[wptr[QAW-1:0] + 1'b1]  <= {ba, bwd};          // next slot (wraps in QAW bits)
        wptr <= wptr + 2'd2;
      end else if (we_a) begin
        q[wptr[QAW-1:0]] <= {aa, awd};  wptr <= wptr + 1'b1;
      end else if (we_b) begin
        q[wptr[QAW-1:0]] <= {ba, bwd};  wptr <= wptr + 1'b1;
      end
    end
  end
  // the actual mirror write (port A)
  always_ff @(posedge clk) if (w_we) mem[w_aa] <= w_awd;

  // port B: dedicated video read (1-clk registered)
  always_ff @(posedge clk) rdata <= mem[raddr];
endmodule
`default_nettype wire
