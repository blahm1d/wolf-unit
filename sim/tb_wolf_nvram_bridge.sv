`timescale 1ns/1ps
`default_nettype none

module tb_wolf_nvram_bridge;
  logic clk = 1'b0;
  always #5 clk = ~clk;

  logic rst_pon = 1'b1;
  logic ioctl_download = 1'b0, ioctl_upload = 1'b0, ioctl_wr = 1'b0;
  logic [7:0] ioctl_index = 8'd0;
  logic [24:0] ioctl_addr = 25'd0;
  logic [7:0] ioctl_dout = 8'd0, ioctl_din;
  logic ioctl_upload_req;
  logic autosave = 1'b0, manual_save = 1'b0, clear_nvram = 1'b0;
  logic osd_status = 1'b0, cpu_write_pulse = 1'b0;
  logic nvram_ext_en, nvram_ext_wr;
  logic [15:0] nvram_ext_addr;
  logic [7:0] nvram_ext_wdata, nvram_ext_rdata = 8'd0;
  logic nvram_busy, nvram_dirty;
  logic [7:0] mem [0:7];
  logic [7:0] saved [0:7];

  wolf_nvram_bridge #(
    .NVRAM_BYTES(8),
    .AUTOSAVE_DELAY_CYCLES(8)
  ) dut (
    .clk, .rst_pon, .ioctl_download, .ioctl_upload, .ioctl_wr,
    .ioctl_index, .ioctl_addr, .ioctl_dout, .ioctl_din,
    .ioctl_upload_req, .autosave, .manual_save, .clear_nvram,
    .osd_status, .cpu_write_pulse, .nvram_ext_en, .nvram_ext_wr,
    .nvram_ext_addr, .nvram_ext_wdata, .nvram_ext_rdata,
    .nvram_busy, .nvram_dirty
  );

  always_ff @(posedge clk) begin
    if (nvram_ext_en) begin
      if (nvram_ext_wr && nvram_ext_addr < 8)
        mem[nvram_ext_addr] <= nvram_ext_wdata;
      if (nvram_ext_addr < 8)
        nvram_ext_rdata <= mem[nvram_ext_addr];
      else
        nvram_ext_rdata <= 8'h00;
    end
  end

  task automatic tick(input integer count);
    repeat (count) @(posedge clk);
    #1;
  endtask

  task automatic game_write(input integer addr, input logic [7:0] data);
    mem[addr] = data;
    cpu_write_pulse = 1'b1;
    tick(1);
    cpu_write_pulse = 1'b0;
    tick(1);
  endtask

  initial begin
    for (integer i = 0; i < 8; i++) mem[i] = 8'hA0 + i[7:0];
    tick(2);
    rst_pon = 1'b0;
    tick(1);

    ioctl_index = 8'd4;
    ioctl_download = 1'b1;
    ioctl_wr = 1'b1;
    for (integer i = 0; i < 8; i++) begin
      ioctl_addr = i;
      ioctl_dout = 8'h10 + i[7:0];
      tick(1);
      if (!nvram_busy || !nvram_ext_en || !nvram_ext_wr)
        $fatal(1, "download side-port control missing at byte %0d", i);
    end
    ioctl_download = 1'b0;
    ioctl_wr = 1'b0;
    tick(1);
    for (integer i = 0; i < 8; i++)
      if (mem[i] !== 8'h10 + i[7:0])
        $fatal(1, "download mismatch at byte %0d", i);
    if (nvram_dirty) $fatal(1, "restored NVRAM must start clean");

    cpu_write_pulse = 1'b1;
    tick(1);
    cpu_write_pulse = 1'b0;
    autosave = 1'b1;
    osd_status = 1'b1;
    tick(1);
    if (!nvram_dirty || !ioctl_upload_req)
      $fatal(1, "dirty autosave did not request an upload");

    ioctl_upload = 1'b1;
    ioctl_addr = 25'd3;
    tick(2);
    if (nvram_busy || !nvram_ext_en || ioctl_din !== 8'h13)
      $fatal(1, "upload byte mismatch: got %02h", ioctl_din);
    if (ioctl_upload_req || nvram_dirty)
      $fatal(1, "accepted upload did not clear pending/dirty state");
    ioctl_upload = 1'b0;
    osd_status = 1'b0;
    tick(1);

    // Game records are not special-cased: volume, unlocked characters, audits,
    // and high scores all live in the same image.  Dirty two independent
    // records, upload the complete image, destroy local state, then restore it.
    game_write(1, 8'h5A); // unlocked-character record stand-in
    game_write(6, 8'hC7); // high-score record stand-in
    if (!nvram_dirty || ioctl_upload_req)
      $fatal(1, "game records did not dirty NVRAM");
    tick(7);
    if (!ioctl_upload_req)
      $fatal(1, "quiet-period autosave did not request game-record save");

    ioctl_upload = 1'b1;
    for (integer i = 0; i < 8; i++) begin
      ioctl_addr = i;
      tick(2);
      saved[i] = ioctl_din;
    end
    ioctl_upload = 1'b0;
    tick(1);
    if (saved[1] !== 8'h5A || saved[6] !== 8'hC7)
      $fatal(1, "unlock/high-score records missing from upload");

    for (integer i = 0; i < 8; i++) mem[i] = 8'h00;
    ioctl_download = 1'b1;
    ioctl_wr = 1'b1;
    for (integer i = 0; i < 8; i++) begin
      ioctl_addr = i;
      ioctl_dout = saved[i];
      tick(1);
    end
    ioctl_download = 1'b0;
    ioctl_wr = 1'b0;
    tick(1);
    if (mem[1] !== 8'h5A || mem[6] !== 8'hC7)
      $fatal(1, "unlock/high-score records did not survive reload");

    // Volume Up/Down is selected while the OSD is already open.  Model the
    // resulting game-side CMOS write after the opening-edge upload, then close
    // the OSD.  The close must request a second upload or the chosen volume is
    // lost at power-off.
    osd_status = 1'b1;
    tick(1);
    cpu_write_pulse = 1'b1;
    tick(1);
    cpu_write_pulse = 1'b0;
    tick(1);
    if (!nvram_dirty || ioctl_upload_req)
      $fatal(1, "in-OSD volume CMOS write did not become dirty");
    osd_status = 1'b0;
    tick(1);
    if (!ioctl_upload_req)
      $fatal(1, "OSD close did not request save of chosen volume");

    ioctl_upload = 1'b1;
    tick(1);
    if (ioctl_upload_req || nvram_dirty)
      $fatal(1, "volume-setting upload did not clear pending/dirty state");
    ioctl_upload = 1'b0;
    tick(1);

    clear_nvram = 1'b1;
    tick(1);
    clear_nvram = 1'b0;
    while (nvram_busy) tick(1);
    tick(1);
    for (integer i = 0; i < 8; i++)
      if (mem[i] !== 8'h00) $fatal(1, "clear mismatch at byte %0d", i);
    if (!nvram_dirty || !ioctl_upload_req)
      $fatal(1, "clear did not dirty and request save");

    $display("PASS tb_wolf_nvram_bridge");
    $finish;
  end
endmodule

`default_nettype wire
