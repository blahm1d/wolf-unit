-- capture_openice_flip_phase.lua -- THE PHASE ANCHOR.
--
-- Extends sim/capture_openice_contiguous_display.lua (blit triggers + per-frame
-- DPYADR sample) and sim/probe_openice_dpy.lua (DPYADR/DPYSTRT/DPYCTL write
-- taps) with the ONE thing neither of them had: an EXACT VSBLNK edge time on
-- the SAME timebase as the blit triggers.
--
-- Why this exists: every previous commit-verdict run had to SWEEP the raster
-- origin because the only "phase" available was
--     first_time - frame_number * frame_period          (capture_openice_peak_regs.lua)
-- i.e. a phase against an ASSUMED uniform frame grid whose origin was arbitrary,
-- and `emu.register_frame_done` fires at MAME's video-update point, which is NOT
-- the TMS34010 VSBLNK edge that wolf_video.sv:126 keys `raster_vblank_start` to.
--
-- The anchor here is taken from the screen device's OWN timing API:
--     vsblnk_abs = machine.time + screen:time_until_vblank_start()
-- which is exact (it is the same timer the device schedules its vblank callback
-- from), not derived from the frame phase.  This MAME build's screen device
-- exposes no vpos()/hpos() (measured: "attempt to call a nil value (method
-- 'vpos')"), so this is the exact-edge route.
--
-- Everything is emitted in 80 MHz cycles relative to T0 = the FIRST VSBLNK edge
-- inside the capture window, so the consumer bench needs no unit conversion.
--
-- Register decode below is transcribed UNCHANGED from
-- sim/capture_openice_contiguous_display.lua:15-24.

local mach = manager.machine
local cpu  = assert(mach.devices[":maincpu"])
local sp   = assert(cpu.spaces["program"])
local scr  = assert(mach.screens[":screen"])

local out_path   = assert(os.getenv("OPENICE_FLIPPHASE_OUT"),
                          "OPENICE_FLIPPHASE_OUT is required")
local first_frame = tonumber(os.getenv("OPENICE_FLIPPHASE_FIRST") or "1783")
local nframes     = tonumber(os.getenv("OPENICE_FLIPPHASE_FRAMES") or "10")
local last_frame  = first_frame + nframes - 1
local out = assert(io.open(out_path, "w"))

local CLK = 80000000.0   -- the DUT / bench clock (wolf_top.sv:517-527)

local t0 = nil           -- absolute seconds of the first VSBLNK in the window
local pending = {}       -- events buffered until t0 is known

local function st(n) local i = cpu.state[n] return i and i.value or 0 end

local function emit(t_abs, fmt, ...)
  local rec = { t = t_abs, s = string.format(fmt, ...) }
  pending[#pending + 1] = rec
end

-- ---------------------------------------------------------------- VSBLNK ----
-- One exact edge per frame.  time_until_vblank_start() is measured from NOW, so
-- the sum is an absolute edge time on the machine timebase.  If the callback
-- happens to fire while already inside vblank the API returns the NEXT frame's
-- edge; duplicates are removed by the sort+dedupe in the epilogue.
local vs_times = {}
emu.register_frame_done(function()
  local f = scr:frame_number()
  if f >= first_frame - 1 and f <= last_frame + 1 then
    local now = mach.time:as_double()
    local tv  = scr:time_until_vblank_start():as_double()
    vs_times[#vs_times + 1] = { t = now + tv, f = f }
  end
end, "openice_flipphase_vs")

-- ------------------------------------------------------------ DPY writes ----
local function wtap(base, name)
  return sp:install_write_tap(base, base + 0x0F, "flipphase_" .. name,
    function(off, data, mask)
      local f = scr:frame_number()
      if f >= first_frame and f <= last_frame then
        emit(mach.time:as_double(), "%s %d %%d %04X %04X %08X",
             name, f, data & 0xFFFF, mask & 0xFFFF, st("PC"))
      end
      return data
    end)
end
_G.oi_fp_dpyadr  = wtap(0xC00001E0, "DPYADR")
_G.oi_fp_dpystrt = wtap(0xC0000090, "DPYSTRT")
_G.oi_fp_dpyctl  = wtap(0xC0000080, "DPYCTL")

-- ----------------------------------------------------------- blit trigger ---
local regs = {}
for i = 0, 17 do regs[i] = 0 end
local regmap = {
  [0] = {[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,[8]=8,[9]=9,
         [10]=10,[11]=11,[12]=16,[13]=17,[14]=14,[15]=15},
  [1] = {[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,[8]=8,[9]=9,
         [10]=10,[11]=11,[12]=12,[13]=13,[14]=14,[15]=15},
}
local nblits = 0
_G.oi_fp_dma = sp:install_write_tap(
  0x01a00000, 0x01a800ff, "flipphase_dma",
  function(offset, data, mask)
    local regbank = (regs[15] >> 5) & 1
    local regnum = regmap[regbank][(offset >> 4) & 0xf]
    regs[regnum] = data & 0xffff
    local f = scr:frame_number()
    if f >= first_frame and f <= last_frame and
       regnum == 1 and (data & 0x8000) ~= 0 then
      local width  = regs[6] & 0x3ff
      local height = regs[7] & 0x3ff
      local xstep  = regs[10] & 0xffff
      local ystep  = regs[11] & 0xffff
      if xstep == 0 then xstep = 0x100 end
      if ystep == 0 then ystep = 0x100 end
      local dst
      if xstep == 0x100 and ystep == 0x100 then dst = width * height
      else dst = ((width << 8) // xstep) * ((height << 8) // ystep) end
      nblits = nblits + 1
      emit(mach.time:as_double(), "BLIT %d %%d %04X %d %d %d",
           f, data & 0xffff, dst, width, height)
    end
    return data
  end)

-- ------------------------------------------------------------------- run ----
local ok, err = pcall(function()
  while scr:frame_number() <= last_frame + 1 do emu.wait(0.002) end
end)

-- --------------------------------------------------------------- epilogue ---
table.sort(vs_times, function(a, b) return a.t < b.t end)
local vs = {}
for _, e in ipairs(vs_times) do
  if #vs == 0 or (e.t - vs[#vs].t) > 1e-9 then vs[#vs + 1] = e end
end
t0 = vs[1] and vs[1].t or nil

out:write(string.format(
  "GEOM width=%d height=%d refresh=%.9f period=%.12f scan_period=%.14f pixel_period=%.14f clk=%.1f\n",
  scr.width, scr.height, scr.refresh, scr.frame_period, scr.scan_period,
  scr.pixel_period, CLK))

if t0 == nil then
  out:write("ERROR no VSBLNK edge captured\n")
  out:close()
  mach:exit()
  return
end

out:write(string.format("T0 abs=%.12f frame=%d nvs=%d\n", t0, vs[1].f, #vs))

local lines = {}
for _, e in ipairs(vs) do
  lines[#lines + 1] = { t = e.t,
    s = string.format("VS %d %d", e.f, math.floor((e.t - t0) * CLK + 0.5)) }
end
for _, e in ipairs(pending) do
  lines[#lines + 1] = { t = e.t,
    s = string.format(e.s, math.floor((e.t - t0) * CLK + 0.5)) }
end
table.sort(lines, function(a, b) return a.t < b.t end)
for _, l in ipairs(lines) do out:write(l.s .. "\n") end

out:write(string.format("NBLITS %d NVS %d ok=%s err=%s\n",
                        nblits, #vs, tostring(ok), tostring(err)))
out:write("DONE\n")
out:close()
mach:exit()
