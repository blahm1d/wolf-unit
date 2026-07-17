//============================================================================
//  Arcade: Ultimate Mortal Kombat 3 (Midway Wolf-unit) for MiSTer — emu wrapper
//
//  Open, anti-paywall TMS34010 Wolf-unit core. This emu wraps rtl/wolf/wolf_top.sv
//  (the whole synthesizable core: TMS34010 + wolf memory map + wolf_dma blitter +
//  video + 15-bit palette + internal PIC + SDRAM controller) in the standard
//  Template_MiSTer chassis. wolf_top OWNS the SDRAM controller, so this wrapper just
//  passes the SDRAM pins through and feeds it clocks, inputs, ioctl ROM data, RGB out.
//
//  FIRST FLASH SCOPE: program ROM only (u54/u63). gfx + DCS (ADSP-2105) sound are
//  DEFERRED — the goal is a DIAG_BOOT plumbing validation (reset-vector + PC advance),
//  mirroring the Smash T.V. bring-up. Silicon fixes P0019 + P0022 are baked into
//  wolf_top from day one.
//
//  GPL. No ROM data distributed. See VENDOR.md.
//============================================================================
module emu
(
	input         CLK_50M,
	input         RESET,
	inout  [48:0] HPS_BUS,

	output        CLK_VIDEO,
	output        CE_PIXEL,
	output [12:0] VIDEO_ARX,
	output [12:0] VIDEO_ARY,

	output  [7:0] VGA_R,
	output  [7:0] VGA_G,
	output  [7:0] VGA_B,
	output        VGA_HS,
	output        VGA_VS,
	output        VGA_DE,
	output        VGA_F1,
	output [1:0]  VGA_SL,
	output        VGA_SCALER,
	output        VGA_DISABLE,

	input  [11:0] HDMI_WIDTH,
	input  [11:0] HDMI_HEIGHT,
	output        HDMI_FREEZE,
	output        HDMI_BLACKOUT,
	output        HDMI_BOB_DEINT,

	output        FB_EN,
	output  [4:0] FB_FORMAT,
	output [11:0] FB_WIDTH,
	output [11:0] FB_HEIGHT,
	output [31:0] FB_BASE,
	output [13:0] FB_STRIDE,
	input         FB_VBL,
	input         FB_LL,
	output        FB_FORCE_BLANK,

	output        FB_PAL_CLK,
	output  [7:0] FB_PAL_ADDR,
	output [23:0] FB_PAL_DOUT,
	input  [23:0] FB_PAL_DIN,
	output        FB_PAL_WR,

	output        LED_USER,
	output  [1:0] LED_POWER,
	output  [1:0] LED_DISK,

	output  [1:0] BUTTONS,

	input         CLK_AUDIO,
	output [15:0] AUDIO_L,
	output [15:0] AUDIO_R,
	output        AUDIO_S,
	output  [1:0] AUDIO_MIX,

	inout   [3:0] ADC_BUS,

	output        SD_SCK,
	output        SD_MOSI,
	input         SD_MISO,
	output        SD_CS,
	input         SD_CD,

	output        DDRAM_CLK,
	input         DDRAM_BUSY,
	output  [7:0] DDRAM_BURSTCNT,
	output [28:0] DDRAM_ADDR,
	input  [63:0] DDRAM_DOUT,
	input         DDRAM_DOUT_READY,
	output        DDRAM_RD,
	output [63:0] DDRAM_DIN,
	output  [7:0] DDRAM_BE,
	output        DDRAM_WE,

	output        SDRAM_CLK,
	output        SDRAM_CKE,
	output [12:0] SDRAM_A,
	output  [1:0] SDRAM_BA,
	inout  [15:0] SDRAM_DQ,
	output        SDRAM_DQML,
	output        SDRAM_DQMH,
	output        SDRAM_nCS,
	output        SDRAM_nCAS,
	output        SDRAM_nRAS,
	output        SDRAM_nWE,

	input         UART_CTS,
	output        UART_RTS,
	input         UART_RXD,
	output        UART_TXD,
	output        UART_DTR,
	input         UART_DSR,

	input   [6:0] USER_IN,
	output  [6:0] USER_OUT,

	input         OSD_STATUS
);

// ---- unused chassis features -------------------------------------------------
assign VGA_F1 = 0;
assign VGA_SCALER = 0;   // VGA_SL is driven by arcade_video
assign VGA_DISABLE = 0;
assign HDMI_FREEZE = 0;
assign HDMI_BLACKOUT = 0;
assign HDMI_BOB_DEINT = 0;
assign FB_FORCE_BLANK = 0;
assign {FB_EN, FB_FORMAT, FB_WIDTH, FB_HEIGHT, FB_BASE, FB_STRIDE} = 0;
assign {FB_PAL_CLK, FB_PAL_ADDR, FB_PAL_DOUT, FB_PAL_WR} = 0;
// HPS DDR3 (f2h_sdram1) hosts VRAM under USE_DDR3_VRAM (frees the SDRAM port so scanout no longer
// starves the CPU). DDRAM_CLK is driven from clk_sys — the whole ram1 f2sdram bridge + safe-
// terminator run off this core-supplied clock (sys_top.v:603,1811 + sysmem.sv:203,325,311,421-423),
// so the agent on clk_sys sees NO clock-domain crossing. The 6 master outputs are driven by
// yunit_top (tied to 0 there when USE_DDR3_VRAM is off).
assign DDRAM_CLK = clk_sys;
assign {SD_SCK, SD_MOSI, SD_CS} = 'Z;
assign {UART_RTS, UART_TXD, UART_DTR} = 0;
assign USER_OUT = '1;
assign LED_DISK  = 0;
assign LED_POWER = 0;
assign LED_USER  = ioctl_download;
assign BUTTONS   = 0;

// Smash T.V. is a horizontal 4:3 game.
assign VIDEO_ARX = status[1] ? 12'd16 : 12'd4;
assign VIDEO_ARY = status[1] ? 12'd9  : 12'd3;

assign AUDIO_S   = 1;              // yunit_top emits signed PCM
assign AUDIO_MIX = 0;

// SDRAM_CLK is forwarded from the phase-shifted PLL output (clk_sdram = outclk_1, -3515ps)
// straight to the pin, exactly like the proven tecmo/jtframe MiSTer cores on this DE10 —
// and rtl/sdram.sdc sources the SDRAM_CLK generated clock from that same general[1] output,
// so the fitter closes the read window against the REAL pin clock. (An earlier build drove
// SDRAM_CLK from a DDIO on clk_sys, which did NOT match the SDC -> reads captured against a
// phantom edge -> black screen on silicon. The stock controller keeps its proven CAS-latency
// capture; only the clock forward reverts to this proven scheme.)
assign SDRAM_CLK = clk_sdram;

`include "build_id.v"
localparam CONF_STR = {
	"A.UMK3;;",
	"O1,Aspect Ratio,4:3,16:9;",
	"O46,Scandoubler Fx,None,HQ2x,CRT 25%,CRT 50%,CRT 75%;",
	"-;",
	"DIP;",
	"-;",
	"R0,Reset;",
	"J1,High Punch,Low Punch,Block,High Kick,Low Kick,Run,Start,Coin;",
	"jn,X,Y,A,B,R,L,Start,Select;",
	"V,v",`BUILD_DATE
};

////////////////////////////////////////////////////////////////////////////////
// CLOCKS — clk_sys/clk_sdram = 96 MHz (SDRAM+CPU+video), clk_snd = 12 MHz (CVSD)
////////////////////////////////////////////////////////////////////////////////
wire clk_sys, clk_sdram, clk_snd, clk_cpu;
wire locked;

pll pll
(
	.rst(RESET),
	.refclk(CLK_50M),
	.outclk_0(clk_sys),      // 96 MHz
	.outclk_1(clk_sdram),    // 96 MHz, phase-shifted for the SDRAM chip
	.outclk_2(clk_snd),      // 12 MHz sound-board clock
	.outclk_3(clk_cpu),      // 24 MHz CPU clock (TMS34010 execute path maxes ~30 MHz)
	.locked(locked)
);

// pixel-clock enable: 80 MHz / 10 = 8 MHz (was 96/12; PLL dropped to 80 for timing margin, ce_pix unchanged)
reg [3:0] cediv = 0;
wire ce_pix = (cediv == 4'd0);
always @(posedge clk_sys) cediv <= (cediv == 4'd9) ? 4'd0 : cediv + 4'd1;

////////////////////////////////////////////////////////////////////////////////
// HPS IO
////////////////////////////////////////////////////////////////////////////////
wire  [1:0] buttons;
wire [31:0] status;
wire        forced_scandoubler;
wire [21:0] gamma_bus;
wire        direct_video;

wire [24:0] ioctl_addr;
wire  [7:0] ioctl_dout;
wire        ioctl_wr;
wire        ioctl_download;
wire  [7:0] ioctl_index;

wire [15:0] joystick_0, joystick_1;

hps_io #(.CONF_STR(CONF_STR)) hps_io
(
	.clk_sys(clk_sys),
	.HPS_BUS(HPS_BUS),

	.buttons(buttons),
	.status(status),
	.status_menumask(direct_video),
	.forced_scandoubler(forced_scandoubler),
	.gamma_bus(gamma_bus),
	.direct_video(direct_video),

	.ioctl_addr(ioctl_addr),
	.ioctl_dout(ioctl_dout),
	.ioctl_wr(ioctl_wr),
	.ioctl_wait(combined_ioctl_wait), // SDRAM (index0) OR gfx-DDR3 (index1) FIFO backpressure
	.ioctl_download(ioctl_download),
	.ioctl_index(ioctl_index),

	.joystick_0(joystick_0),
	.joystick_1(joystick_1)
);
wire yt_ioctl_wait;
wire gfxdl_wait;
wire dcsdl_wait;
wire combined_ioctl_wait = yt_ioctl_wait | gfxdl_wait | dcsdl_wait;

////////////////////////////////////////////////////////////////////////////////
// VIDEO
////////////////////////////////////////////////////////////////////////////////
wire [7:0] r, g, b;
wire       hsync, vsync, hblank, vblank, de;

// boot-instrument taps + overlay video (driven later by the core + smashtv_diag2_overlay)
wire [31:0] dbg_pc; wire dbg_illegal, dbg_core_rst, dbg_sdram_ready, dbg_unp_done, dbg_cpu_req, dbg_mem_ack;
wire dbg_int1, dbg_vblank_irq, dbg_cpu_ce;
wire dbg_derailed; wire [31:0] dbg_culprit_pc, dbg_derail_pc; wire [15:0] dbg_culprit_instr;
wire [31:0] dbg_iol_drop, dbg_iol_wrs;   // P0020 download audit (dropped / accepted FIFO pushes)
wire [25:0] dbg_gfx_wbeats;              // gfx-DDR3 audit (constants 0 unless USE_DDR3_GFX)
wire [15:0] dbg_gfx_srd, dbg_gfx_cgrd;
wire [7:0] ov_r, ov_g, ov_b; wire ov_hs, ov_vs, ov_hb, ov_vb, ov_de;

// arcade_video source: the boot overlay under +define+DIAG_BOOT, else the real core.
// DIAG_GFX (the gfx-download audit rows) rides the same overlay — auto-enable it.
`ifdef DIAG_GFX
  `ifndef DIAG_BOOT
    `define DIAG_BOOT
  `endif
`endif
// DIAG_FLIP (blit-busy vs DPYSTRT-flip race) rides the DIAG_BOOT overlay too — auto-enable it.
`ifdef DIAG_FLIP
  `ifndef DIAG_BOOT
    `define DIAG_BOOT
  `endif
`endif
`ifdef DIAG_BOOT
wire [7:0] av_r = ov_r, av_g = ov_g, av_b = ov_b;
wire       av_hs = ov_hs, av_vs = ov_vs, av_hb = ov_hb, av_vb = ov_vb;
`else
wire [7:0] av_r = r, av_g = g, av_b = b;
wire       av_hs = hsync, av_vs = vsync, av_hb = hblank, av_vb = vblank;
`endif

arcade_video #(.WIDTH(512), .DW(24)) arcade_video
(
	.clk_video(clk_sys),
	.ce_pix(ce_pix),
	.RGB_in({av_r, av_g, av_b}),
	.HBlank(av_hb),
	.VBlank(av_vb),
	.HSync(av_hs),
	.VSync(av_vs),

	.CLK_VIDEO(CLK_VIDEO),
	.CE_PIXEL(CE_PIXEL),
	.VGA_R(VGA_R),
	.VGA_G(VGA_G),
	.VGA_B(VGA_B),
	.VGA_HS(VGA_HS),
	.VGA_VS(VGA_VS),
	.VGA_DE(VGA_DE),
	.VGA_SL(VGA_SL),

	.fx(status[6:4]),
	.forced_scandoubler(forced_scandoubler),
	.gamma_bus(gamma_bus)
);

////////////////////////////////////////////////////////////////////////////////
// ROM DOWNLOAD — UMK3 PROGRAM ROM ONLY (gfx + DCS sound DEFERRED for the first flash).
//   The MRA presents the 34010 maincpu region as its two raw 0x80000-byte EPROMs:
//     [0x000000, 0x080000)  u54  -> program-ROM LOW  byte lane (34010 D0-7, EVEN)
//     [0x080000, 0x100000)  u63  -> program-ROM HIGH byte lane (34010 D8-15, ODD)
//   Each 34010 word j = {u63[j], u54[j]} -> SDRAM word ROMW_BASE + j. The emu writes
//   u54 to the LOW lane (be=01) and u63 to the HIGH lane (be=10) of word j — a
//   deterministic on-chip interleave reproducing sim/make_maindata_hex.py EXACTLY
//   (mame-gospel midwunit.cpp:877-879, ROM_LOAD16_BYTE even/odd). No MRA interleave map.
////////////////////////////////////////////////////////////////////////////////
localparam [24:0] DL_ROMHI_BASE = 25'h080000;  // u63 (high lane) block start (download byte)
localparam [24:0] DL_END        = 25'h100000;  // total download size (2 x 0x80000)
localparam [24:0] ROMW_BASE_DL  = 25'h0C0000;  // SDRAM word base for the program ROM

wire rom_download = ioctl_download & (ioctl_index == 0);
wire dl_is_romlo  = (ioctl_addr <  DL_ROMHI_BASE);                            // u54 -> low
wire dl_is_romhi  = (ioctl_addr >= DL_ROMHI_BASE) && (ioctl_addr < DL_END);   // u63 -> high

wire [24:0] dl_romlo_word = ROMW_BASE_DL + ioctl_addr;                        // 34010 word j = byte j
wire [24:0] dl_romhi_word = ROMW_BASE_DL + (ioctl_addr - DL_ROMHI_BASE);

reg        yt_ioctl_wr;
reg [24:0] yt_ioctl_addr;
reg [15:0] yt_ioctl_dout;
reg  [1:0] yt_ioctl_be;
always @(posedge clk_sys) begin
	yt_ioctl_wr <= 1'b0;
	if (rom_download & ioctl_wr) begin
		if (dl_is_romlo) begin                                       // u54 -> LOW byte (D0-7)
			yt_ioctl_addr <= dl_romlo_word;
			yt_ioctl_dout <= {8'h00, ioctl_dout};
			yt_ioctl_be   <= 2'b01;
			yt_ioctl_wr   <= 1'b1;
		end else if (dl_is_romhi) begin                             // u63 -> HIGH byte (D8-15)
			yt_ioctl_addr <= dl_romhi_word;
			yt_ioctl_dout <= {ioctl_dout, 8'h00};
			yt_ioctl_be   <= 2'b10;
			yt_ioctl_wr   <= 1'b1;
		end
	end
end

// ---- P0021 download-path disambiguation (emu-side, reset on ~locked so it SURVIVES the core
//      reset — unlike yunit_top's FIFO counters). ytwr_cnt = # writes the remap FSM emitted
//      (NOT gated by reset). rst_during_dl = did the core reset overlap the download.
//   overlay row3 = {rst_during_dl, 11'b0, ytwr_cnt[19:0]}:
//     8xxxxxxx = reset was HIGH during download -> (b) FIFO frozen (row2 accepted=0 confirms)
//     000xxxxx, xxxxx>0 = FSM DID emit -> if row2 accepted still 0 & no rst-bit, it's a yt_ioctl_wr
//                         WIRING break between emu and yunit_top
//     00000000 = FSM never emitted -> (a) rom_download & ioctl_wr never true (index/connection)
reg [31:0] dl_ytwr_cnt;
reg        dl_rst_during;
always @(posedge clk_sys) begin
	if (~locked) begin dl_ytwr_cnt <= 32'd0; dl_rst_during <= 1'b0; end
	else begin
		if (yt_ioctl_wr)          dl_ytwr_cnt   <= dl_ytwr_cnt + 1'b1;
		if (rom_download & reset) dl_rst_during <= 1'b1;
	end
end
wire [31:0] dl_diag = {dl_rst_during, 11'b0, dl_ytwr_cnt[19:0]};

////////////////////////////////////////////////////////////////////////////////
// USE_DDR3_GFX only: gfx ROM boot-copy (MRA <rom index="1">, 20 chips, byte stream).
// Byte-granular (no word-lane interleave needed like prog ROM -- wolf_gfx_ddr_top's write
// side does its own beat-accumulation). wolf_gfx_interleave transforms the linear MRA-part
// stream address into the real byte-interleaved gfx-region address (sim/make_wolf_gfx_hex.py
// / sim/tb_wolf_gfx_interleave.sv: 5040/5040 verified). Same 512-deep/HWM=256 FIFO depth as
// the proven prog-ROM iol_fifo above (ioctl_wait round-trip-latency headroom is a function of
// the HPS polling round-trip, not total transfer size, so the same depth that measured 0
// drops there applies here too). Unused/inert (gfxdl_wait tied 0, gfx_dl_active stays high
// forever so wolf_gfx_ddr_top's read side just never activates) when the sv2v'd wolf_top blob
// wasn't built with USE_DDR3_GFX -- gfx_dl_ack simply never pulses in that config.
////////////////////////////////////////////////////////////////////////////////
wire gfx_download = ioctl_download & (ioctl_index == 1);
wire [24:0] gfx_dest_addr;
wolf_gfx_interleave u_gfxinterleave (.lin_addr(ioctl_addr[24:0]), .dest_addr(gfx_dest_addr));

// FIFO extracted to rtl/wolf/wolf_gfxdl_fifo.sv (simulable seam). The first cut's
// gfx_dl_active phase latch is GONE — it dropped in the PLL-lock->download idle gap
// (before the HPS sent a single byte) and gated wolf_gfx_ddr_top's write side off; the
// gfx DDR3 block now arbitrates write-vs-read per transaction with no phase input at all.
wire        gfxdl_dl_wr;
wire [24:0] gfxdl_dl_addr;
wire [7:0]  gfxdl_dl_data;
wire        gfx_dl_ack;
wire        gfx_fifo_idle;
wire        gfx_writer_idle;
wire [25:0] gfx_push_cnt;
wolf_gfxdl_fifo u_gfxdlfifo (
	.clk(clk_sys), .sdram_por(sdram_por),
	.push(gfx_download & ioctl_wr), .push_addr(gfx_dest_addr), .push_data(ioctl_dout[7:0]),
	.wait_o(gfxdl_wait), .idle_o(gfx_fifo_idle),
	.dl_wr(gfxdl_dl_wr), .dl_addr(gfxdl_dl_addr), .dl_data(gfxdl_dl_data), .dl_ack(gfx_dl_ack),
	.dbg_pushes(gfx_push_cnt));

// Arm reset at index 0, carry it across any framework gap before index 1, then
// hold through the index-1 FIFO/DDR drain and a post-acceptance quiet period.
wire gfx_download_hold;
wolf_gfxdl_guard u_gfxdl_guard (
	.clk(clk_sys), .sdram_por(sdram_por), .rom_download(rom_download),
	.gfx_download(gfx_download),
	.fifo_idle(gfx_fifo_idle), .writer_idle(gfx_writer_idle),
	.core_hold(gfx_download_hold));
wire game_download = gfx_download_hold;

// latch the raw ioctl_index seen on any non-index-0 download write: confirms on the DIAG
// overlay whether the MRA <rom index="1"> stream really arrives as ioctl_index==1 (the
// convention this whole path assumes; the STV donor only ever used index 0 + 254).
reg [7:0] gfx_idx_seen;
always @(posedge clk_sys) begin
	if (sdram_por) gfx_idx_seen <= 8'h00;
	else if (ioctl_download & ioctl_wr & (ioctl_index != 0) & (ioctl_index != 254))
		gfx_idx_seen <= ioctl_index[7:0];
end

// ---- DCS (ADSP-2105) sound: DEFERRED for the first flash — no sound ROMs in the MRA.
//      wolf_top's snd_dl_* download port is tied off at the instance below.

// ---- DCS1 sound ROM (MRA index 2): dense raw U2|U3|U4|U5 byte stream ---------
// The DCS core addresses this packed 4 MB layout (chip select = address bits
// 21:20). Reuse the proven HPS backpressure FIFO; the address width carries the
// 22-bit DCS byte address.
wire dcs_download = ioctl_download & (ioctl_index == 2);
wire        dcsdl_dl_wr;
wire [24:0] dcsdl_dl_addr;
wire [7:0]  dcsdl_dl_data;
wire        dcs_dl_ack;
wolf_gfxdl_fifo u_dcsdlfifo (
	.clk(clk_sys), .sdram_por(sdram_por),
	.push(dcs_download & ioctl_wr), .push_addr({3'b000, ioctl_addr[21:0]}), .push_data(ioctl_dout[7:0]),
	.wait_o(dcsdl_wait), .idle_o(),
	.dl_wr(dcsdl_dl_wr), .dl_addr(dcsdl_dl_addr), .dl_data(dcsdl_dl_data), .dl_ack(dcs_dl_ack),
	.dbg_pushes());

////////////////////////////////////////////////////////////////////////////////
// CONTROLS -> Wolf-unit input word {DSW, IN2, IN1, IN0} (active-low). Gospel:
// mame-gospel/midway/midwunit.cpp INPUT_PORTS_START(mk3):136-215 (umk3 shares the "mk3"
// ioport tag per its GAME() macro). Bit map (ACTIVE-LOW; unlisted bits = IPT_UNUSED, tied
// inactive/1): IN0[3:0]=P1 U/D/L/R, [6:4]=P1 HP/Block/HK, [11:8]=P2 U/D/L/R, [14:12]=P2
// HP/Block/HK. IN1[2:0]=P1 LP/LK/Run, [6:4]=P2 LP/LK/Run. IN2[0]=Coin1 [1]=Coin2 [2]=Start1
// [5]=Start2 (Tilt/Service/Coin3-4/Volume/Interlock/Bill left inactive -- not needed for
// basic play). CONF_STR's "J1,High Punch,Low Punch,Block,High Kick,Low Kick,Run,Start,Coin"
// puts these at joystick_0/1[11:4] in that order (framework standard: buttons start at bit4
// in J1-list order, Start/Coin appended after) -- [3:0] directions follow the same
// bit0=Right/bit1=Left/bit2=Down/bit3=Up convention the proven STV core uses (Arcade-SmashTV
// .sv:377-381 in the Smash TV tree).
wire p1_up=joystick_0[3], p1_dn=joystick_0[2], p1_lf=joystick_0[1], p1_rt=joystick_0[0];
wire p1_hp=joystick_0[4], p1_lp=joystick_0[5], p1_blk=joystick_0[6], p1_hk=joystick_0[7];
wire p1_lk=joystick_0[8], p1_run=joystick_0[9], p1_start=joystick_0[10], p1_coin=joystick_0[11];
wire p2_up=joystick_1[3], p2_dn=joystick_1[2], p2_lf=joystick_1[1], p2_rt=joystick_1[0];
wire p2_hp=joystick_1[4], p2_lp=joystick_1[5], p2_blk=joystick_1[6], p2_hk=joystick_1[7];
wire p2_lk=joystick_1[8], p2_run=joystick_1[9], p2_start=joystick_1[10], p2_coin=joystick_1[11];

wire [15:0] in0 = ~{1'b0, p2_hk, p2_blk, p2_hp, p2_rt, p2_lf, p2_dn, p2_up,
                    1'b0, p1_hk, p1_blk, p1_hp, p1_rt, p1_lf, p1_dn, p1_up};
wire [15:0] in1 = ~{8'd0, 1'b0, p2_run, p2_lk, p2_lp, 1'b0, p1_run, p1_lk, p1_lp};
wire [15:0] in2 = ~{1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0,
                    1'b0, 1'b0, p2_start, 1'b0, 1'b0, p1_start, p2_coin, p1_coin};
// DSW: gospel-exact MAME defaults (mame-gospel/midway/midwunit.cpp INPUT_PORTS_START(mk3):
// 166-213), NOT a blanket 0xFFFF. That blanket value matched most fields by coincidence
// (Test Switch=Off, Coinage=USA-1 both happen to be "all associated bits=1") but got
// **Powerup Test (bit9, 0x0200) wrong: default is OFF (0), blanket-FFFF set it ON (1).**
// Powerup Test runs a boot-time ROM CHECKSUM self-test (confirmed via the sibling T-unit
// game NBA Hangtime's real source, SRC/DIAG.ASM ~1690-1725: PROMCHIPS/IROMCHIPS_8MEG via
// ROMCHECK, bank-switched through SYSCTRL — sits directly beside the SRAMCHIPS test this
// core already passes, i.e. part of NORMAL POST, not a hidden test-menu-only routine) —
// with Powerup Test wrongly forced ON, the CPU would checksum the gfx ROM, which has never
// been loaded by any build so far (GFX_BYTES deferred/undersized) and would report an
// error, plausibly explaining the "ERRORS DETECTED" screen. Per-field gospel defaults, OR'd:
// TestSwitch(0x0001) | Counters=Two(0x0000) | Coinage=USA-1(0x007c) | CoinageSrc=CMOS(0x0000)
// | PowerupTest=Off(0x0000) | BillValidator=Off(0x0400) | AttractSound=On(0x1000)
// | Blood=On(0x4000) | Violence=On(0x8000) = 0xD47D field defaults. The three
// IPT_UNUSED bits 8/11/13 are IP_ACTIVE_LOW (midwunit.cpp:196,203,207 = 0x2900) and
// an inactive active-low input READS 1, so the LIVE port value = 0xD47D | 0x2900 =
// 0xFD7D — exactly what MAME measures on every idle DSW read (mame-gospel/trace/
// exp2b_iobreak.txt:3 off=0187FFA0 lastval=FD7D; freshreg.tr:45657 A0=FFFFFD7D
// right after the FFBA2190 DSW read). Leaving them 0 was wrong-by-measurement.
wire [15:0] dsw = 16'hFD7D;

wire [63:0] inputs = {dsw, in2, in1, in0};

////////////////////////////////////////////////////////////////////////////////
// GAME
////////////////////////////////////////////////////////////////////////////////
wire reset = RESET | status[0] | buttons[1] | ~locked;
reg  rst_pon = 1'b1;
always @(posedge clk_sys) rst_pon <= RESET | ~locked;   // power-on only (sound board full reset)
// P0022: TRUE power-on for the PERSISTENT SDRAM/download subsystem. ~locked (PLL) synchronized
// into clk_sys (2-FF, clean removal). It is LOW during ANY ROM download (which always follows
// PLL lock), so the capture path keeps running even if the framework holds RESET high across
// the download — the black-screen root cause was that RESET froze the whole SDRAM path. This
// does NOT include RESET (rst_pon does), which is the whole point: rst_pon would freeze too.
reg  sdram_por_m = 1'b1, sdram_por = 1'b1;
always @(posedge clk_sys) begin sdram_por_m <= ~locked; sdram_por <= sdram_por_m; end

reg [7:0] sw[2];
always @(posedge clk_sys)
	if (ioctl_wr && (ioctl_index == 254) && !ioctl_addr[24:1]) sw[ioctl_addr[0]] <= ioctl_dout;

// Core-top selection: the real Y-unit core, or (with +define+DIAG_SDRAM) the self-contained
// SDRAM loopback diagnostic (rtl/diag/smashtv_diag_top.sv) — same ports, so no rewiring. The
// diagnostic discards the CPU and paints the SDRAM read/write self-test result to the screen.
wolf_top #(.ROM_HEX("")) wolf_top
(
	.clk(clk_sys),
	.clk_cpu(clk_cpu),
	.ce_pix(ce_pix),
	.clk_snd(clk_snd),
	.rst(reset),
	.rst_pon(rst_pon),
	.sdram_por(sdram_por),

	.inputs(inputs),

	.ioctl_download(game_download),
	.ioctl_wr(yt_ioctl_wr),
	.ioctl_addr(yt_ioctl_addr),
	.ioctl_dout(yt_ioctl_dout),
	.ioctl_be(yt_ioctl_be),
	.ioctl_wait(yt_ioctl_wait),

	.snd_dl_wr(1'b0),
	.snd_dl_addr(18'd0),
	.snd_dl_data(8'd0),
	.dcs_dl_active(dcs_download),
	.dcs_dl_wr(dcsdl_dl_wr),
	.dcs_dl_addr(dcsdl_dl_addr[21:0]),
	.dcs_dl_data(dcsdl_dl_data),
	.dcs_dl_ack(dcs_dl_ack),

	.gfx_dl_wr(gfxdl_dl_wr),
	.gfx_dl_addr(gfxdl_dl_addr),
	.gfx_dl_data(gfxdl_dl_data),
	.gfx_dl_ack(gfx_dl_ack),
	.gfx_dl_idle(gfx_writer_idle),
	.dbg_gfx_wbeats(dbg_gfx_wbeats),
	.dbg_gfx_srd(dbg_gfx_srd),
	.dbg_gfx_cgrd(dbg_gfx_cgrd),

	.SDRAM_DQ(SDRAM_DQ),
	.SDRAM_A(SDRAM_A),
	.SDRAM_BA(SDRAM_BA),
	.SDRAM_DQML(SDRAM_DQML),
	.SDRAM_DQMH(SDRAM_DQMH),
	.SDRAM_nCS(SDRAM_nCS),
	.SDRAM_nRAS(SDRAM_nRAS),
	.SDRAM_nCAS(SDRAM_nCAS),
	.SDRAM_nWE(SDRAM_nWE),
	.SDRAM_CKE(SDRAM_CKE),

	.DDRAM_ADDR(DDRAM_ADDR),
	.DDRAM_BURSTCNT(DDRAM_BURSTCNT),
	.DDRAM_RD(DDRAM_RD),
	.DDRAM_DIN(DDRAM_DIN),
	.DDRAM_BE(DDRAM_BE),
	.DDRAM_WE(DDRAM_WE),
	.DDRAM_BUSY(DDRAM_BUSY),
	.DDRAM_DOUT(DDRAM_DOUT),
	.DDRAM_DOUT_READY(DDRAM_DOUT_READY),

	.vid_r(r), .vid_g(g), .vid_b(b),
	.hsync(hsync), .vsync(vsync), .hblank(hblank), .vblank(vblank), .de(de),

	.audio_l(AUDIO_L), .audio_r(AUDIO_R),

	.pc_dbg(dbg_pc), .illegal_dbg(dbg_illegal),
	.dbg_core_rst(dbg_core_rst), .dbg_sdram_ready(dbg_sdram_ready), .dbg_unp_done(dbg_unp_done),
	.dbg_cpu_req(dbg_cpu_req), .dbg_mem_ack(dbg_mem_ack),
	.dbg_int1(dbg_int1), .dbg_vblank_irq(dbg_vblank_irq), .dbg_cpu_ce(dbg_cpu_ce),
	.dbg_derailed(dbg_derailed), .dbg_culprit_pc(dbg_culprit_pc),
	.dbg_culprit_instr(dbg_culprit_instr), .dbg_derail_pc(dbg_derail_pc),
	.dbg_iol_drop(dbg_iol_drop), .dbg_iol_wrs(dbg_iol_wrs)
);

// ---- boot-instrument overlay (+define+DIAG_BOOT): paints the real core's boot state ----
`ifdef DIAG_BOOT
smashtv_diag2_overlay u_diag2 (
	.clk(clk_sys), .ce_pix(ce_pix), .rst(reset),
	.core_rst(dbg_core_rst), .sdram_ready(dbg_sdram_ready), .unp_done(dbg_unp_done),
	.ioctl_download(game_download), .cpu_req(dbg_cpu_req), .mem_ack(dbg_mem_ack),
	.int1(dbg_int1), .vblank_irq(dbg_vblank_irq), .cpu_ce(dbg_cpu_ce),
	.pc(dbg_pc), .illegal(dbg_illegal),
	.derailed(dbg_derailed), .culprit_pc(dbg_culprit_pc),
	// P0021 download-path disambiguation on the (idle, no-derail) rows 2 & 3:
	//   row2 = words ACCEPTED into the yunit_top FIFO / 16  (0 on HW = FIFO got nothing)
	//   row3 = {rst_during_dl, 0, emu remap-FSM emit count} — 8xxxxxxx=(b) reset froze FIFO,
	//          000xxxxx>0=FSM fired (wiring break if row2 still 0), 00000000=(a) FSM never fired
`ifdef DIAG_GFX
	// gfx-DDR3 pipeline audit variant: row2 = gfx bytes pushed >>10 (full download shows
	// 0x5000); row3 = {ioctl index seen (expect 01), DDR3 byte-writes >>10 (full = 0x5000,
	// same as row2 when nothing dropped), blitter reads low nibble, cgfx reads low nibble
	// (both ticking = read paths live)}.
	.culprit_instr(gfx_push_cnt[25:10]),
	.derail_pc({gfx_idx_seen, dbg_gfx_wbeats[25:10], dbg_gfx_srd[3:0], dbg_gfx_cgrd[3:0]}),
`elsif DIAG_FLIP
	// FLIP-race: row2 = {13'd0, raced_sticky, busy_ever, blit_busy_now};
	//   row3 = busy_total (free-running blit_busy-high cycle count; 00000000 = blit_busy STUCK LOW).
	.culprit_instr(dbg_culprit_instr),
	.derail_pc(dbg_derail_pc),
`else
	.culprit_instr(dbg_iol_wrs[19:4]), .derail_pc(dl_diag),
`endif
	// game video in -> overlay COMPOSITES (diag in top-left quadrant, game shows elsewhere)
	.g_r(r), .g_g(g), .g_b(b),
	.g_hs(hsync), .g_vs(vsync), .g_hb(hblank), .g_vb(vblank), .g_de(de),
	.vid_r(ov_r), .vid_g(ov_g), .vid_b(ov_b),
	.hsync(ov_hs), .vsync(ov_vs), .hblank(ov_hb), .vblank(ov_vb), .de(ov_de));
`else
assign {ov_r,ov_g,ov_b,ov_hs,ov_vs,ov_hb,ov_vb,ov_de} = '0;
`endif

endmodule
