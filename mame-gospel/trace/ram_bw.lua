-- ram_bw.lua — UMK3 CPU-space memory-bandwidth instrument (MAME 0.280).
--
-- PURPOSE: settle the "where does the 4 Mbit main RAM go?" partition decision (BRAM won't
-- fit it; SDRAM is nearly saturated by VRAM ~108 MB/s; DDR3 is bad for random RMW). We need
-- the MEASURED main-RAM read+write bandwidth (and the small CPU-space regions) during real
-- CPU load (the attract demo fight ~= a live fight's CPU work).
--
-- Taps the maincpu (TMS34010) PROGRAM space by region and counts bytes/access (mask 0xFFFF=2B,
-- else 1B). We DO NOT tap the prog-ROM fetch (0xFF800000+) — a Lua call per instruction would
-- crawl MAME, and the ROM already lives on SDRAM in the core; ROM demand is bounded by the
-- ~few-MIPS 34010 fetch rate (~10-20 MB/s), noted separately. Blitter VRAM/gfx writes bypass the
-- CPU map (measured via the DMA tap / peakfight_bw.lua), so cpu_vram here is only CPU-side access.
--
-- Region ranges: midwunit.cpp:113-127 (main_map). Tap API + safe-output: docs/tools/README.md.
-- Run with a WARM nvram (persisted CMOS) so MAME reaches attract instead of the io-poll idle.

local sp = manager.machine.devices[":maincpu"].spaces["program"]
local OUT = "D:/deck/fpga/umk3/mame-gospel/trace/ram_bw.txt"
local f = io.open(OUT, "w")

local c = { ram_r=0, ram_w=0, vram_r=0, vram_w=0, pal_r=0, pal_w=0,
           cmos_r=0, cmos_w=0, io_r=0, io_w=0 }
local function w2(m) return (m == 0xFFFF) and 2 or 1 end

sp:install_read_tap (0x01000000, 0x013FFFFF, "ram_r",  function(o,d,m) c.ram_r =c.ram_r +w2(m); return d end)
sp:install_write_tap(0x01000000, 0x013FFFFF, "ram_w",  function(o,d,m) c.ram_w =c.ram_w +w2(m); return d end)
sp:install_read_tap (0x00000000, 0x003FFFFF, "vram_r", function(o,d,m) c.vram_r=c.vram_r+w2(m); return d end)
sp:install_write_tap(0x00000000, 0x003FFFFF, "vram_w", function(o,d,m) c.vram_w=c.vram_w+w2(m); return d end)
sp:install_read_tap (0x01880000, 0x018FFFFF, "pal_r",  function(o,d,m) c.pal_r =c.pal_r +w2(m); return d end)
sp:install_write_tap(0x01880000, 0x018FFFFF, "pal_w",  function(o,d,m) c.pal_w =c.pal_w +w2(m); return d end)
sp:install_read_tap (0x01400000, 0x0145FFFF, "cmos_r", function(o,d,m) c.cmos_r=c.cmos_r+w2(m); return d end)
sp:install_write_tap(0x01400000, 0x0145FFFF, "cmos_w", function(o,d,m) c.cmos_w=c.cmos_w+w2(m); return d end)
sp:install_read_tap (0x01800000, 0x0187FFFF, "io_r",   function(o,d,m) c.io_r  =c.io_r  +w2(m); return d end)
sp:install_write_tap(0x01800000, 0x0187FFFF, "io_w",   function(o,d,m) c.io_w  =c.io_w  +w2(m); return d end)

local last = {}; for k in pairs(c) do last[k]=0 end
local peak_ram, peak_sec = 0, 0

f:write("# UMK3 CPU-space bandwidth (MB/s). main-RAM r+w = the SDRAM-vs-DDR3 partition driver.\n")
f:write("# sec  RAM_r  RAM_w  RAM_tot   VRAMcpu_rw  PAL_rw   CMOS_rw   IO_rw\n")
f:flush()

pcall(function()
  for sec = 1, 45 do
    emu.wait(1)                                   -- advance 1 s of emulation; taps accumulate
    local d = {}; for k,v in pairs(c) do d[k]=(v-last[k])/1e6; last[k]=v end
    local ram_tot = d.ram_r + d.ram_w
    if ram_tot > peak_ram then peak_ram = ram_tot; peak_sec = sec end
    f:write(string.format("%4d %6.2f %6.2f %8.2f   %8.2f  %7.3f  %8.4f  %7.3f\n",
      sec, d.ram_r, d.ram_w, ram_tot,
      d.vram_r+d.vram_w, d.pal_r+d.pal_w, d.cmos_r+d.cmos_w, d.io_r+d.io_w))
    f:flush()
  end
  f:write(string.format("# PEAK main-RAM r+w = %.2f MB/s @ sec %d\n", peak_ram, peak_sec))
  f:flush()
end)
