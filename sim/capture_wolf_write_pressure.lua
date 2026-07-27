-- Lens C: game-agnostic Wolf-unit VRAM write-pressure profiler.
-- Taps the shared Wolf DMA register file (0x01a00000..0x01a800ff) and emits ONE
-- line per screen frame with the destination-pixel / source-pixel / gfx-bit
-- totals the blitter is asked to produce in that frame.  No game-specific
-- filtering, no top-N selection: every frame in the window is reported so the
-- distribution (mean / median / peak) is comparable across titles.
-- Field decode is transcribed from sim/capture_umk3_peak_fight_regs.lua:80-104.

local sp = manager.machine.devices[":maincpu"].spaces["program"]
local scr = manager.machine.screens[":screen"]
local out_path = os.getenv("WOLF_PRESSURE_OUT") or "wolf_pressure.txt"
local warm = tonumber(os.getenv("WOLF_PRESSURE_WARM") or "6")
local span = tonumber(os.getenv("WOLF_PRESSURE_SPAN") or "60")
local out = assert(io.open(out_path, "w"))

local regs = {}
for i = 0, 17 do regs[i] = 0 end
local regmap = {
  [0] = {[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,[8]=8,[9]=9,
         [10]=10,[11]=11,[12]=16,[13]=17,[14]=14,[15]=15},
  [1] = {[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,[8]=8,[9]=9,
         [10]=10,[11]=11,[12]=12,[13]=13,[14]=14,[15]=15},
}

local enabled = false
local cur = -1
local f_dst, f_src, f_bits, f_blits, f_dummy = 0, 0, 0, 0, 0
local f_first, f_last = -1, -1
-- Work issued in the final tail of the frame period. wolf_video.sv arms the flip
-- at frame_start (== start of vertical blank) and samples wr_busy THERE, so the
-- blit work issued closest to that edge is the backlog the drain wait must clear.
local period = scr.frame_period
local f_tail10, f_tail05, f_tail02 = 0, 0, 0

local function flush()
  if cur < 0 or f_blits == 0 then return end
  out:write(string.format(
    "FRAME %d blits=%d dstpx=%d srcpx=%d gfxbits=%d dummy=%d span=%.9f " ..
    "tail10=%d tail05=%d tail02=%d\n",
    cur, f_blits, f_dst, f_src, f_bits, f_dummy,
    (f_last >= 0 and f_first >= 0) and (f_last - f_first) or 0,
    f_tail10, f_tail05, f_tail02))
end

local function begin(screen)
  flush()
  cur = screen
  f_dst, f_src, f_bits, f_blits, f_dummy = 0, 0, 0, 0, 0
  f_first, f_last = -1, -1
  f_tail10, f_tail05, f_tail02 = 0, 0, 0
end

_G.wolf_pressure_tap = sp:install_write_tap(
  0x01a00000, 0x01a800ff, "wolf_pressure",
  function(offset, data, mask)
    local screen = scr:frame_number()
    if screen ~= cur then begin(screen) end
    local regbank = (regs[15] >> 5) & 1
    local regnum = regmap[regbank][(offset >> 4) & 0xf]
    regs[regnum] = data & 0xffff
    if enabled and regnum == 1 and (data & 0x8000) ~= 0 then
      local now = manager.machine.time:as_double()
      if f_blits == 0 then f_first = now end
      f_last = now
      local cmd = data & 0xffff
      local width = regs[6] & 0x3ff
      local height = regs[7] & 0x3ff
      local src = width * height
      local bpp = (cmd >> 12) & 7
      if bpp == 0 then bpp = 8 end
      local xstep = regs[10] & 0xffff
      local ystep = regs[11] & 0xffff
      if xstep == 0 then xstep = 0x100 end
      if ystep == 0 then ystep = 0x100 end
      local dst
      if xstep == 0x100 and ystep == 0x100 then
        dst = src
      else
        dst = ((width << 8) // xstep) * ((height << 8) // ystep)
      end
      f_blits = f_blits + 1
      f_dst = f_dst + dst
      f_src = f_src + src
      if (cmd & 0x0f) ~= 0x0c then f_bits = f_bits + src * bpp end
      if cmd == 0x8000 then f_dummy = f_dummy + 1 end
      -- phase of this command inside its own frame period
      local phase = (now - screen * period) / period
      if phase > 0.90 then f_tail10 = f_tail10 + dst end
      if phase > 0.95 then f_tail05 = f_tail05 + dst end
      if phase > 0.98 then f_tail02 = f_tail02 + dst end
    end
    return data
  end)

local ok, err = pcall(function()
  emu.wait(warm)
  enabled = true
  emu.wait(span)
  flush()
  out:write("DONE\n")
end)

if not ok then out:write("ERROR " .. tostring(err) .. "\n") end
out:close()
