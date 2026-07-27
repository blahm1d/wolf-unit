-- Lens A/D follow-up: raster PHASE of the Wolf-unit VRAM-write burst.
-- Derived verbatim from sim/capture_wolf_write_pressure.lua (Lens C); the register
-- decode below is unchanged from that file (which is itself transcribed from
-- sim/capture_umk3_peak_fight_regs.lua:80-104).  The ONLY additions are:
--   * screen geometry header (so the post-processor can map MAME raster -> DUT vc)
--   * per-blit-trigger raster position.
-- NOTE: this MAME build's screen device exposes NO vpos()/hpos() method (measured:
-- "attempt to call a nil value (method 'vpos')").  Raster position is therefore taken
-- from the device's own timing API: time_until_vblank_start() + scan_period, which is
-- exact rather than derived from the frame phase.
-- One line per blit trigger; no aggregation in Lua (the projection lives in python).

local sp = manager.machine.devices[":maincpu"].spaces["program"]
local scr = manager.machine.screens[":screen"]
local out_path = os.getenv("WOLF_PHASE_OUT") or "wolf_phase.txt"
local warm = tonumber(os.getenv("WOLF_PHASE_WARM") or "6")
local span = tonumber(os.getenv("WOLF_PHASE_SPAN") or "60")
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
local nblits = 0

-- geometry header (MEASURED from MAME's own screen device)
out:write(string.format(
  "GEOM width=%d height=%d refresh=%.9f period=%.12f scan_period=%.14f pixel_period=%.14f\n",
  scr.width, scr.height, scr.refresh, scr.frame_period, scr.scan_period, scr.pixel_period))

_G.wolf_phase_tap = sp:install_write_tap(
  0x01a00000, 0x01a800ff, "wolf_phase",
  function(offset, data, mask)
    local regbank = (regs[15] >> 5) & 1
    local regnum = regmap[regbank][(offset >> 4) & 0xf]
    regs[regnum] = data & 0xffff
    if enabled and regnum == 1 and (data & 0x8000) ~= 0 then
      local cmd = data & 0xffff
      local width = regs[6] & 0x3ff
      local height = regs[7] & 0x3ff
      local src = width * height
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
      nblits = nblits + 1
      out:write(string.format("B %d %.14f %d %d %.12f\n",
        scr:frame_number(), scr:time_until_vblank_start():as_double(),
        dst, cmd, manager.machine.time:as_double()))
    end
    return data
  end)

local ok, err = pcall(function()
  emu.wait(warm)
  enabled = true
  emu.wait(span)
end)

if not ok then out:write("ERROR " .. tostring(err) .. "\n") end
out:write(string.format("NBLITS %d\n", nblits))
out:write("DONE\n")
out:close()
