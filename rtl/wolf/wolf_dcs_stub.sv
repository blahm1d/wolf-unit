// wolf_dcs_stub.sv -- minimal DYNAMIC model of the DCS INPUT/OUTPUT-LATCH STATUS half of
// io_r case 4 (host address 0x0187FFC0), replacing the frozen 16'h0C00 constant that used to
// feed wolf_memsys's snd_stat port directly in wolf_top.sv.
//
// SCOPE: status-latch BITS only (LCTRL_OUTPUT_EMPTY/LCTRL_INPUT_EMPTY). No sound DATA byte, no
// DAC, no ADSP-2105 execution -- that is the separate, larger effort at D:/deck/fpga/umk3/dcs-core
// (out of scope here). wolf_pic.sv (the OTHER half of this same io_r case-4 word, bits[15:12])
// is untouched -- already a faithful transcription.
//
// ---- Gospel (mame-gospel/dcs/dcs.cpp) ----
// dcs_audio_device::control_r() (dcs.cpp:1442-1453) returns m_latch_control directly for our
// board: UMK3/midwunit.cpp:654 instantiates DCS_AUDIO_8K -> dcs_audio_device(..., REV_DCS1)
// (dcs.cpp:2509); the REV_DCS1P5 special case at dcs.cpp:1450 ("== 1 check breaks mk3") does
// NOT apply to REV_DCS1, so the full m_latch_control passes through unmodified (this matches
// the comment already in wolf_top.sv that this stub replaces).
//   LCTRL_OUTPUT_EMPTY = 0x400  (bit10)     LCTRL_INPUT_EMPTY = 0x800  (bit11)   (dcs.cpp:174-175)
//
// Host WRITE path (a sound-command byte): midwunit_m.cpp:379 sound_w() -> dcs.data_w() (only
// ACCESSING_BITS_0_7) -> dcs_delayed_data_w() (dcs.cpp:1503-1520) which:
//   - asserts the ADSP's IRQ2 (NOT modeled here -- no ADSP core in this project)
//   - SET_INPUT_FULL()  (dcs.cpp:1516)                 -> clears bit11 (INPUT_EMPTY -> 0)
// wolf_mem.sv already taps this host write 1:1 as the `snd_data_wr` 1-clk strobe
// (wolf_mem.sv:1213-1216, R_SOUND region == 0x01680000, midwunit_m.cpp:379).
//
// "DCS side" consume (the ADSP reading the byte back out): dcs_audio_device::device_start()
// (dcs.cpp:789) sets `m_auto_ack = true` for the "non-RAM based" board class -- DCS_AUDIO_8K/
// REV_DCS1 (our board) is exactly this class (contrast dcs2_audio_device::device_start(),
// dcs.cpp:852, which defaults m_auto_ack=false for the RAM-based DCS2/DSIO/DENVER boards used
// by OTHER Midway titles, not UMK3). With auto_ack, input_latch_r() (dcs.cpp:1555-1564) itself
// calls input_latch_ack_w() (dcs.cpp:1544-1552) -> SET_INPUT_EMPTY() the INSTANT the (real,
// UNMODELED) ADSP-2105 executes that read -- i.e. driven by real ADSP interrupt-latency +
// firmware timing this project does NOT emulate (that's dcs-core's job, not this one).
//
// We deliberately do NOT fabricate an ADSP-2105 cycle count for that latency (no gospel citation
// exists for "how many core clocks until the ADSP gets to it" without actually running the ADSP).
// Instead: ACK_DELAY is a small, explicit, NAMED constant -- long enough that a back-to-back host
// poll CAN occasionally still observe INPUT-FULL (this is what the real board does: measured in
// mame-gospel/trace/measure_inputs.txt, the io_r case-4 poll at 34010 PC FFB5A310 (true
// instruction start FFB5A2E0, see the MOVE @187FFC4h,A1 3-word decode) saw val=1400 (bit11=0,
// INPUT FULL) ONCE and val=1C00 (bit11=1, idle) TWICE across 3 reads during the char-select
// portrait build) -- but it is explicitly NOT claimed to be ADSP-cycle-exact.
//
// Reset: dcs_reset() (dcs.cpp:572-593) unconditionally does SET_INPUT_EMPTY()+SET_OUTPUT_EMPTY()
// (dcs.cpp:585-586) -> idle (0xC00). wolf_mem's `snd_reset` is a LEVEL, active-HIGH "DCS held in
// reset" signal (io_w case1: `snd_reset <= ~wd_q[4]`, wolf_mem.sv:1230) that corresponds to the
// gospel's `reset_w(0)` branch (dcs.cpp:1456-1471), which is exactly the branch that schedules
// dcs_reset(). So: while snd_reset is asserted, force idle; it only starts reacting to writes
// once released (matching the gospel: reset_w(1) only CLEAR_LINEs the ADSP, no fresh dcs_reset()).
//
// OUTPUT_EMPTY (bit10): no DCS->host output traffic (output_latch_w()) is reachable in the window
// this session measured (the portrait build only WRITES sound commands, never reads one back) ->
// kept permanently 1 (empty), matching the prior frozen stub for that bit. Per DESIGN-RULES.md #2/#7:
// don't chase fidelity in an unreached path; fold only what's measured.
`default_nettype none

module wolf_dcs_stub #(
  parameter int ACK_DELAY = 4   // core clocks the input latch stays FULL after a write before the
                                 // modeled auto-ack fires. A deliberately-small, NAMED approximation
                                 // of dcs.cpp's m_auto_ack path -- NOT an ADSP-2105 cycle count.
)(
  input  logic        clk,
  input  logic         rst,         // core power-on reset
  input  logic         snd_reset,   // wolf_mem's DCS reset line (active-HIGH = held in reset)
  input  logic         snd_data_wr, // 1-clk strobe: host wrote a sound-command byte (wolf_mem.sv:1216)
  output logic [15:0]  snd_stat     // -> io_r case4 low 12 bits (dcs.control_r(), dcs.cpp:1452)
);

  localparam int CW = (ACK_DELAY <= 1) ? 1 : $clog2(ACK_DELAY + 1);

  logic               input_full;   // 1 = INPUT_EMPTY bit currently CLEAR (latch full/unconsumed)
  logic [CW-1:0]      ack_cnt;

  always_ff @(posedge clk) begin
    if (rst || snd_reset) begin
      // dcs_reset() (dcs.cpp:585-586): SET_INPUT_EMPTY() -> idle.
      input_full <= 1'b0;
      ack_cnt    <= '0;
    end else if (snd_data_wr) begin
      // dcs_delayed_data_w() (dcs.cpp:1516): SET_INPUT_FULL(). A fresh write always re-arms the
      // ack countdown, even if a previous one was still pending (matches the real latch: a new
      // write always clobbers/re-fulls it regardless of prior state).
      input_full <= 1'b1;
      ack_cnt    <= ACK_DELAY[CW-1:0];
    end else if (input_full) begin
      if (ack_cnt == '0) input_full <= 1'b0;        // modeled auto_ack (dcs.cpp:1559-1560/1548)
      else               ack_cnt    <= ack_cnt - 1'b1;
    end
  end

  // bit11=INPUT_EMPTY (~input_full), bit10=OUTPUT_EMPTY (fixed 1, see header), bits[9:0]/[15:12]=0
  // (bits[15:12] are wolf_top's pic_status OR-in, not ours to drive).
  assign snd_stat = {4'h0, ~input_full, 1'b1, 10'h000};

endmodule
