//============================================================================
//  Arcade: Smash T.V. (Williams Y-unit) for MiSTer — emu wrapper
//
//  Open, anti-paywall TMS34010 Y-unit core. This emu wraps rtl/yunit/yunit_top.sv
//  (the whole synthesizable core: TMS34010 + memory map + DMA blitter + video +
//  palette + CVSD sound + SDRAM controller) in the standard Template_MiSTer chassis.
//  yunit_top OWNS the SDRAM controller, so this wrapper just passes the SDRAM pins
//  through (assign SDRAM_CLK = clk_sdram) and feeds it clocks, inputs, ioctl ROM
//  data, and takes RGB + audio back out.
//
//  GPL (jt51 + darfpga CVSD + 6809 are GPL). No ROM data distributed. See VENDOR.md.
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
assign {DDRAM_CLK, DDRAM_BURSTCNT, DDRAM_ADDR, DDRAM_RD, DDRAM_DIN, DDRAM_BE, DDRAM_WE} = 0;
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
	"A.SMASHTV;;",
	"O1,Aspect Ratio,4:3,16:9;",
	"O46,Scandoubler Fx,None,HQ2x,CRT 25%,CRT 50%,CRT 75%;",
	"-;",
	"DIP;",
	"-;",
	"R0,Reset;",
	"J1,Fire Up,Fire Down,Fire Left,Fire Right,Start,Coin,Pause;",
	"jn,A,B,X,Y,Start,Select,R;",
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

// pixel-clock enable: 96 MHz / 12 = 8 MHz (Smash T.V. pixel clock)
reg [3:0] cediv = 0;
wire ce_pix = (cediv == 4'd0);
always @(posedge clk_sys) cediv <= (cediv == 4'd11) ? 4'd0 : cediv + 4'd1;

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
	.ioctl_wait(yt_ioctl_wait),      // SDRAM download backpressure (from yunit_top)
	.ioctl_download(ioctl_download),
	.ioctl_index(ioctl_index),

	.joystick_0(joystick_0),
	.joystick_1(joystick_1)
);
wire yt_ioctl_wait;

////////////////////////////////////////////////////////////////////////////////
// VIDEO
////////////////////////////////////////////////////////////////////////////////
wire [7:0] r, g, b;
wire       hsync, vsync, hblank, vblank, de;

// boot-instrument taps + overlay video (driven later by the core + smashtv_diag2_overlay)
wire [31:0] dbg_pc; wire dbg_illegal, dbg_core_rst, dbg_sdram_ready, dbg_unp_done, dbg_cpu_req, dbg_mem_ack;
wire [7:0] ov_r, ov_g, ov_b; wire ov_hs, ov_vs, ov_hb, ov_vb, ov_de;

// arcade_video source: the boot overlay under +define+DIAG_BOOT, else the real core.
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
// ROM DOWNLOAD — one linear byte stream (hps_io) demultiplexed into 3 regions.
//   The MRA concatenates, in order:
//     [0x000000, 0x120000)  raw 6bpp gfx planes  -> SDRAM scratch @ SCRATCH_WBASE;
//                            yunit_gfx_unpack expands them to flat gfx @ word 0.
//     [0x120000, 0x160000)  program ROM (256KB)  -> SDRAM @ ROMW_BASE (0xC0000w)
//     [0x160000, 0x190000)  CVSD sound ROMs      -> the 3 board BRAMs (byte, chip-sel)
//   Planes/ROM pack 2 bytes -> one 16-bit SDRAM word (emit on the odd byte); sound
//   writes each byte to the board's dual-clock ROM BRAMs (addr[17:16]=chip 0/1/2).
////////////////////////////////////////////////////////////////////////////////
localparam [24:0] DL_ROM_BASE   = 25'h120000;  // program ROM: u105 (low) block
localparam [24:0] DL_ROMHI_BASE = 25'h140000;  // program ROM: u89  (high) block
localparam [24:0] DL_SND_BASE   = 25'h160000;  // sound  ROM start  (download byte)
localparam [24:0] DL_END        = 25'h190000;  // total download size
localparam [24:0] SCRATCH_WBASE = 25'h120000;  // SDRAM word base for the raw planes
localparam [24:0] ROMW_BASE_DL  = 25'h0C0000;  // SDRAM word base for program ROM

wire rom_download = ioctl_download & (ioctl_index == 0);
wire dl_is_plane  = (ioctl_addr <  DL_ROM_BASE);
wire dl_is_romlo  = (ioctl_addr >= DL_ROM_BASE)   && (ioctl_addr < DL_ROMHI_BASE); // u105 -> low
wire dl_is_romhi  = (ioctl_addr >= DL_ROMHI_BASE) && (ioctl_addr < DL_SND_BASE);   // u89  -> high
wire dl_is_snd    = (ioctl_addr >= DL_SND_BASE)   && (ioctl_addr < DL_END);

wire [24:0] dl_plane_word = SCRATCH_WBASE + {1'b0, ioctl_addr[24:1]};   // scratch + byte>>1
wire [24:0] dl_romlo_word = ROMW_BASE_DL  + (ioctl_addr - DL_ROM_BASE);   // 34010 word = ROMW + j
wire [24:0] dl_romhi_word = ROMW_BASE_DL  + (ioctl_addr - DL_ROMHI_BASE);
wire [24:0] dl_snd_local  = ioctl_addr - DL_SND_BASE;

// ---- planes (packed 2 bytes/word, be=11) + program ROM (byte-interleaved via be) ---
// The 34010 word @ROMW+j is {u89[j] high, u105[j] low} (verified against the golden
// maindata.hex), so u105 writes the LOW lane (be=01) and u89 the HIGH lane (be=10) of
// the same word — a deterministic on-chip interleave (no MRA interleave map needed).
reg        yt_ioctl_wr;
reg [24:0] yt_ioctl_addr;
reg [15:0] yt_ioctl_dout;
reg  [1:0] yt_ioctl_be;
reg  [7:0] dl_lo;
always @(posedge clk_sys) begin
	yt_ioctl_wr <= 1'b0;
	if (rom_download & ioctl_wr) begin
		if (dl_is_plane) begin
			if (~ioctl_addr[0]) dl_lo <= ioctl_dout;                   // even byte -> low
			else begin                                                 // odd byte -> emit word
				yt_ioctl_addr <= dl_plane_word;
				yt_ioctl_dout <= {ioctl_dout, dl_lo};
				yt_ioctl_be   <= 2'b11;
				yt_ioctl_wr   <= 1'b1;
			end
		end else if (dl_is_romlo) begin                               // u105 -> low byte
			yt_ioctl_addr <= dl_romlo_word;
			yt_ioctl_dout <= {8'h00, ioctl_dout};
			yt_ioctl_be   <= 2'b01;
			yt_ioctl_wr   <= 1'b1;
		end else if (dl_is_romhi) begin                               // u89 -> high byte
			yt_ioctl_addr <= dl_romhi_word;
			yt_ioctl_dout <= {ioctl_dout, 8'h00};
			yt_ioctl_be   <= 2'b10;
			yt_ioctl_wr   <= 1'b1;
		end
	end
end

// ---- CVSD sound ROMs: one byte per write to the board BRAMs (dual-clock, no ack) ---
reg        yt_snd_wr;
reg [17:0] yt_snd_addr;
reg  [7:0] yt_snd_data;
always @(posedge clk_sys) begin
	yt_snd_wr <= 1'b0;
	if (rom_download & ioctl_wr & dl_is_snd) begin
		yt_snd_addr <= dl_snd_local[17:0];
		yt_snd_data <= ioctl_dout;
		yt_snd_wr   <= 1'b1;
	end
end

////////////////////////////////////////////////////////////////////////////////
// CONTROLS -> Y-unit input word {DSW, IN2, IN1, IN0} (active-low), per MAME
// midyunit.cpp INPUT_PORTS_START(smashtv). Twin-stick: MiSTer joystick dirs
// [0]=R [1]=L [2]=D [3]=U (move stick); CONF_STR J1 buttons [4..7] = the fire
// stick U/D/L/R; [8]=Start, [9]=Coin.
////////////////////////////////////////////////////////////////////////////////
wire p1_up=joystick_0[3], p1_dn=joystick_0[2], p1_lf=joystick_0[1], p1_rt=joystick_0[0];
wire p1_fu=joystick_0[4], p1_fd=joystick_0[5], p1_fl=joystick_0[6], p1_fr=joystick_0[7];
wire p2_up=joystick_1[3], p2_dn=joystick_1[2], p2_lf=joystick_1[1], p2_rt=joystick_1[0];
wire p2_fu=joystick_1[4], p2_fd=joystick_1[5], p2_fl=joystick_1[6], p2_fr=joystick_1[7];
wire start1=joystick_0[8], start2=joystick_1[8], coin1=joystick_0[9], coin2=joystick_1[9];

// IN0: b0-3 P1 move U/D/L/R, b4-7 P1 fire U/D/L/R, b8-15 = P2 move/fire (active-low)
wire [15:0] in0 = ~{ p2_fr,p2_fl,p2_fd,p2_fu, p2_rt,p2_lf,p2_dn,p2_up,
                     p1_fr,p1_fl,p1_fd,p1_fu, p1_rt,p1_lf,p1_dn,p1_up };
// IN1: b0 Coin1, b1 Coin2, b2 Start1, b3 Tilt, b4 Service, b5 Start2, b6 Service1,
//      b7 Bill, b9 Coin3 (all active-low; unused = released)
wire [15:0] in1 = ~{ 6'b0, 1'b0/*coin3*/, 1'b0, 1'b0/*bill*/, 1'b0/*svc1*/, start2,
                     1'b0/*svc*/, 1'b0/*tilt*/, start1, coin2, coin1 };
wire [15:0] in2 = 16'hFFFF;
wire [15:0] dsw = {sw[1], sw[0]};    // DIP switches from the MRA (ioctl_index 254)

wire [63:0] inputs = {dsw, in2, in1, in0};

////////////////////////////////////////////////////////////////////////////////
// GAME
////////////////////////////////////////////////////////////////////////////////
wire reset = RESET | status[0] | buttons[1] | ~locked;
reg  rst_pon = 1'b1;
always @(posedge clk_sys) rst_pon <= RESET | ~locked;   // power-on only (sound board full reset)

reg [7:0] sw[2];
always @(posedge clk_sys)
	if (ioctl_wr && (ioctl_index == 254) && !ioctl_addr[24:1]) sw[ioctl_addr[0]] <= ioctl_dout;

// Core-top selection: the real Y-unit core, or (with +define+DIAG_SDRAM) the self-contained
// SDRAM loopback diagnostic (rtl/diag/smashtv_diag_top.sv) — same ports, so no rewiring. The
// diagnostic discards the CPU and paints the SDRAM read/write self-test result to the screen.
`ifdef DIAG_SDRAM
 `define CORE_TOP smashtv_diag_top
`else
 `define CORE_TOP yunit_top
`endif
`CORE_TOP #(.ROM_HEX("")) yunit_top
(
	.clk(clk_sys),
	.clk_cpu(clk_cpu),
	.ce_pix(ce_pix),
	.clk_snd(clk_snd),
	.rst(reset),
	.rst_pon(rst_pon),

	.inputs(inputs),

	.ioctl_download(rom_download),
	.ioctl_wr(yt_ioctl_wr),
	.ioctl_addr(yt_ioctl_addr),
	.ioctl_dout(yt_ioctl_dout),
	.ioctl_be(yt_ioctl_be),
	.ioctl_wait(yt_ioctl_wait),

	.snd_dl_wr(yt_snd_wr),
	.snd_dl_addr(yt_snd_addr),
	.snd_dl_data(yt_snd_data),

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

	.vid_r(r), .vid_g(g), .vid_b(b),
	.hsync(hsync), .vsync(vsync), .hblank(hblank), .vblank(vblank), .de(de),

	.audio_l(AUDIO_L), .audio_r(AUDIO_R),

	.pc_dbg(dbg_pc), .illegal_dbg(dbg_illegal),
	.dbg_core_rst(dbg_core_rst), .dbg_sdram_ready(dbg_sdram_ready), .dbg_unp_done(dbg_unp_done),
	.dbg_cpu_req(dbg_cpu_req), .dbg_mem_ack(dbg_mem_ack)
);

// ---- boot-instrument overlay (+define+DIAG_BOOT): paints the real core's boot state ----
`ifdef DIAG_BOOT
smashtv_diag2_overlay u_diag2 (
	.clk(clk_sys), .ce_pix(ce_pix), .rst(reset),
	.core_rst(dbg_core_rst), .sdram_ready(dbg_sdram_ready), .unp_done(dbg_unp_done),
	.ioctl_download(rom_download), .cpu_req(dbg_cpu_req), .mem_ack(dbg_mem_ack),
	.pc(dbg_pc), .illegal(dbg_illegal),
	.vid_r(ov_r), .vid_g(ov_g), .vid_b(ov_b),
	.hsync(ov_hs), .vsync(ov_vs), .hblank(ov_hb), .vblank(ov_vb), .de(ov_de));
`else
assign {ov_r,ov_g,ov_b,ov_hs,ov_vs,ov_hb,ov_vb,ov_de} = '0;
`endif

endmodule
