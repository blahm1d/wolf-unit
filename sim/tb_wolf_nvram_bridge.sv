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
  logic manual_save = 1'b0, clear_nvram = 1'b0;
  logic cpu_write_pulse = 1'b0;
  logic cmos_cpu_busy = 1'b0, cmos_quiesce;
  logic nvram_ext_en, nvram_ext_wr;
  logic [15:0] nvram_ext_addr;
  logic [7:0] nvram_ext_wdata, nvram_ext_rdata = 8'd0;
  logic nvram_busy, nvram_dirty;
  logic [7:0] mem [0:7];
  logic [7:0] saved [0:7];
  logic old_upload_req = 1'b0;
  integer upload_req_rises = 0;

  wolf_nvram_bridge #(
    .NVRAM_BYTES(8)
  ) dut (
    .clk, .rst_pon, .ioctl_download, .ioctl_upload, .ioctl_wr,
    .ioctl_index, .ioctl_addr, .ioctl_dout, .ioctl_din,
    .ioctl_upload_req, .manual_save, .clear_nvram, .cpu_write_pulse,
    .cmos_cpu_busy, .cmos_quiesce,
    .nvram_ext_en, .nvram_ext_wr, .nvram_ext_addr, .nvram_ext_wdata,
    .nvram_ext_rdata, .nvram_busy, .nvram_dirty
  );

  always_ff @(posedge clk) begin
    old_upload_req <= ioctl_upload_req;
    if (!old_upload_req && ioctl_upload_req)
      upload_req_rises <= upload_req_rises + 1;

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

  task automatic press_save;
    manual_save = 1'b1;
    tick(1);
    manual_save = 1'b0;
    tick(1);
  endtask

  task automatic accept_upload;
    ioctl_upload = 1'b1;
    tick(2);
    ioctl_upload = 1'b0;
    tick(1);
  endtask

  initial begin
    for (integer i = 0; i < 8; i++) mem[i] = 8'hA0 + i[7:0];
    tick(2);
    rst_pon = 1'b0;
    tick(1);

    // Restore an existing index-4 save image.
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
    if (nvram_dirty || ioctl_upload_req || upload_req_rises != 0)
      $fatal(1, "restored NVRAM must start clean and idle");

    // Game records are not special-cased: volume, unlocked characters, audits,
    // and high scores all live in the same image. They may mark the image
    // dirty, but no amount of gameplay or OSD dwell time may save it.
    game_write(1, 8'h5A); // unlocked-character record stand-in
    game_write(6, 8'hC7); // high-score record stand-in
    tick(32);
    if (!nvram_dirty)
      $fatal(1, "game records did not dirty NVRAM");
    if (ioctl_upload_req || upload_req_rises != 0)
      $fatal(1, "gameplay CMOS changes caused an automatic save");

    // Save NVRAM is the one and only upload trigger.
    press_save();
    if (!ioctl_upload_req || upload_req_rises != 1)
      $fatal(1, "manual save did not issue exactly one request");
    tick(16);
    if (upload_req_rises != 1)
      $fatal(1, "unaccepted manual save request retriggered");

    ioctl_upload = 1'b1;
    for (integer i = 0; i < 8; i++) begin
      ioctl_addr = i;
      tick(2);
      saved[i] = ioctl_din;
    end
    ioctl_upload = 1'b0;
    tick(1);
    if (ioctl_upload_req || nvram_dirty || upload_req_rises != 1)
      $fatal(1, "accepted manual save did not clear cleanly");
    if (saved[1] !== 8'h5A || saved[6] !== 8'hC7)
      $fatal(1, "unlock/high-score records missing from manual upload");

    // Destroy local state and restore the saved image to prove whole-image
    // persistence still contains unlocks and high scores.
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

    // A changed cabinet volume likewise waits indefinitely for Save NVRAM.
    game_write(2, 8'hFF);
    tick(32);
    if (!nvram_dirty || ioctl_upload_req || upload_req_rises != 1)
      $fatal(1, "volume change did not remain dirty and manual-only");
    press_save();
    if (!ioctl_upload_req || upload_req_rises != 2)
      $fatal(1, "manual volume save did not issue exactly one request");
    accept_upload();
    if (ioctl_upload_req || nvram_dirty || upload_req_rises != 2)
      $fatal(1, "manual volume save did not complete cleanly");

    // Holding the OSD action high is still one-shot, even with no dirty data.
    manual_save = 1'b1;
    tick(4);
    if (!ioctl_upload_req || upload_req_rises != 3)
      $fatal(1, "held manual save was not one-shot");
    accept_upload();
    tick(4);
    if (ioctl_upload_req || upload_req_rises != 3)
      $fatal(1, "held manual save retriggered");
    manual_save = 1'b0;
    tick(1);

    // Clear NVRAM changes memory but does not save behind the user's back.
    clear_nvram = 1'b1;
    tick(1);
    clear_nvram = 1'b0;
    while (nvram_busy) tick(1);
    tick(32);
    for (integer i = 0; i < 8; i++)
      if (mem[i] !== 8'h00) $fatal(1, "clear mismatch at byte %0d", i);
    if (!nvram_dirty || ioctl_upload_req || upload_req_rises != 3)
      $fatal(1, "Clear NVRAM triggered a background save");
    press_save();
    if (!ioctl_upload_req || upload_req_rises != 4)
      $fatal(1, "cleared NVRAM did not wait for manual Save NVRAM");
    accept_upload();

    // A CPU CMOS write coincident with upload start is newer than the saved
    // snapshot and must remain dirty, but still must not autosave.
    press_save();
    if (upload_req_rises != 5)
      $fatal(1, "concurrent-write setup save missing");
    ioctl_upload = 1'b1;
    cpu_write_pulse = 1'b1;
    tick(1);
    ioctl_upload = 1'b0;
    cpu_write_pulse = 1'b0;
    tick(32);
    if (ioctl_upload_req || !nvram_dirty || upload_req_rises != 5)
      $fatal(1, "post-snapshot CMOS write was lost or autosaved");

    // REGRESSION (cab: "saves don't stick"): the upload request MUST be a
    // STABLE level once a save is pending -- it must NOT flicker with the CPU's
    // per-access cmos_cpu_busy. hps_io samples the request on a slow poll; a
    // request that drops whenever the game touches CMOS gets missed/aborted, so
    // the save never lands and every boot re-hits the CMOS-invalid screen.
    // Coherency is handled by cmos_quiesce freezing CMOS WRITES for the whole
    // save, not by gating the request. So: assert the request while cmos_cpu_busy
    // is HIGH, hold cmos_cpu_busy high, and require the request to stay HIGH
    // (stable) with cmos_quiesce asserted throughout.
    cmos_cpu_busy = 1'b1;
    press_save();
    if (!ioctl_upload_req || !cmos_quiesce)
      $fatal(1, "manual save must advertise a stable request + quiesce even while CMOS is busy");
    // Toggle cmos_cpu_busy the way the real CPU does; the request must not blink.
    repeat (6) begin
      cmos_cpu_busy = ~cmos_cpu_busy;
      tick(1);
      if (!ioctl_upload_req)
        $fatal(1, "upload request FLICKERED with cmos_cpu_busy (hps_io would miss the save)");
    end
    cmos_cpu_busy = 1'b0;
    tick(1);
    if (!ioctl_upload_req)
      $fatal(1, "upload request must remain asserted until hps_io accepts it");
    accept_upload();

    $display("PASS tb_wolf_nvram_bridge");
    $finish;
  end
endmodule

`default_nettype wire
