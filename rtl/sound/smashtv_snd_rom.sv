// smashtv_snd_rom.sv — one 64KB CVSD sound ROM chip (sl2 u4/u19/u20).
// SIM: loaded from a hex file, combinational read (the validated tb_yunit_sound path).
// SYNTH: an inferable BRAM (registered read) with NO sim init — on HW the contents
// come from the MRA sound-ROM download (Phase-6 W5 ioctl wiring; a zero BRAM until
// then, so the 6809 is idle = silent, harmless to the CPU/video path).
// Instantiated from the VHDL board (mixed-language, bound by name).
`default_nettype none
module smashtv_snd_rom #(
  parameter HEX = "build/snd_u4.hex"
)(
  input  wire        clk,
  input  wire [15:0] addr,
  output reg   [7:0] data
);
  (* ramstyle = "no_rw_check" *) reg [7:0] mem [0:65535];
`ifdef SYNTHESIS
  always @(posedge clk) data <= mem[addr];       // registered -> infers M10K
`else
  initial begin
    for (int i = 0; i < 65536; i++) mem[i] = 8'h00;
    $readmemh(HEX, mem);
  end
  always @(*) data = mem[addr];                  // sim: combinational (validated)
`endif
endmodule
`default_nettype wire
