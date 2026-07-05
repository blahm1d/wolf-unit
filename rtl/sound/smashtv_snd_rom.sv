// smashtv_snd_rom.sv — one 64KB CVSD sound ROM chip (sl2 u4/u19/u20), loaded
// from a hex file for sim (Phase 6 replaces the init with MRA download).
// Registered read to match the vendored joust2 bank-ROM timing (1-clk latency).
// Instantiated from the VHDL board (Questa mixed-language, bound by name).
`default_nettype none
module smashtv_snd_rom #(
  parameter HEX = "build/snd_u4.hex"
)(
  input  wire        clk,
  input  wire [15:0] addr,
  output reg   [7:0] data
);
  reg [7:0] mem [0:65535];
  initial begin
    for (int i = 0; i < 65536; i++) mem[i] = 8'h00;
    $readmemh(HEX, mem);
  end
  always @(posedge clk) data <= mem[addr];
endmodule
`default_nettype wire
