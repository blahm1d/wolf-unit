-- Force UMK3's Jade's Desert with the 330-033 versus-screen Kombat Kode,
-- snapshot the resulting fight, and record every Wolf DMA GO with its exact
-- TMS34010 submit PC/register image.  This is a visual-to-assembly oracle for
-- the upper cloud/background layers, not a cabinet diagnostic.

local mach = manager.machine
local iop = mach.ioport
local sp = assert(mach.devices[":maincpu"].spaces["program"])
local cpu = assert(mach.devices[":maincpu"])
local scr = assert(mach.screens[":screen"])
local out = assert(io.open(os.getenv("UMK3_DESERT_OUT") or
                           "umk3_jades_desert_events.txt", "w"))

local function log(fmt, ...)
  out:write(string.format(fmt, ...), "\n")
  out:flush()
end

local function field(tag, mask)
  local port = assert(iop.ports[tag], "missing port " .. tag)
  for _, candidate in pairs(port.fields) do
    if candidate.mask == mask then return candidate end
  end
  error(string.format("missing input %s/%08X", tag, mask))
end

local coin1  = field(":IN2", 0x0001)
local coin2  = field(":IN2", 0x0002)
local start1 = field(":IN2", 0x0004)
local start2 = field(":IN2", 0x0020)
local p1hp   = field(":IN0", 0x0010)
local p1blk  = field(":IN0", 0x0020)
local p2hp   = field(":IN0", 0x1000)
local p2blk  = field(":IN0", 0x2000)
local p1lp   = field(":IN1", 0x0001)
local p1lk   = field(":IN1", 0x0002)
local p2lp   = field(":IN1", 0x0010)
local p2lk   = field(":IN1", 0x0020)

local HZ = 54.5
local function frames(n)
  for _ = 1, n do emu.wait(1 / HZ) end
end
local function press(input, on_frames, off_frames)
  input:set_value(1); frames(on_frames or 2)
  input:set_value(0); frames(off_frames or 2)
end
local function presses(input, count)
  for _ = 1, count do press(input, 2, 2) end
end

local regs = {}
for i = 0, 17 do regs[i] = 0 end
local regmap = {
  [0] = {[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,
         [8]=8,[9]=9,[10]=10,[11]=11,[12]=16,[13]=17,[14]=14,[15]=15},
  [1] = {[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,
         [8]=8,[9]=9,[10]=10,[11]=11,[12]=12,[13]=13,[14]=14,[15]=15},
}

local capture = false
local phase = "boot"
local blits = 0
_G.umk3_desert_dma_tap = sp:install_write_tap(
  0x01A00000, 0x01A800FF, "umk3_desert_dma",
  function(offset, data, mask)
    local bank = (regs[15] >> 5) & 1
    local regnum = regmap[bank][(offset >> 4) & 0xF]
    regs[regnum] = ((regs[regnum] & (~mask & 0xFFFF)) |
                    (data & mask)) & 0xFFFF
    if capture and regnum == 1 and (regs[1] & 0x8000) ~= 0 then
      blits = blits + 1
      local words = {}
      for i = 0, 17 do words[#words + 1] = string.format("%04X", regs[i]) end
      log("BLIT phase=%s frame=%d n=%d pc=%08X regs=%s", phase,
          scr:frame_number(), blits, cpu.state["PC"].value,
          table.concat(words, " "))
    end
    return data
  end)

local snap_period = tonumber(os.getenv("UMK3_DESERT_SNAP_EVERY") or "10") or 10
emu.register_frame_done(function()
  if capture and snap_period > 0 and (scr:frame_number() % snap_period) == 0 then
    local ok = pcall(function() mach.video:snapshot() end)
    log("SNAP phase=%s frame=%d ok=%s", phase, scr:frame_number(), tostring(ok))
  end
end)

local function mark(name)
  phase = name
  log("PHASE %s frame=%d pc=%08X blits=%d", name, scr:frame_number(),
      cpu.state["PC"].value, blits)
end

local ok, err = pcall(function()
  -- Match the independently proven character-select automation exactly:
  -- eight seconds, eight Coin-1 pulses, then the normal one-player start.
  emu.wait(8)
  mark("credits")
  for _ = 1, 8 do
    press(coin1, 6, 8)
  end
  frames(55)
  press(start1, 27, 8)

  -- Mortal Kombat is the default mode.  The proven select capture reaches its
  -- first full character-select draw about 100 frames after Start.  Join P2
  -- from that confirmed screen, then lock the default fighter on both sides.
  frames(100)
  mark("character_select")
  press(start2, 8, 8)
  frames(8)
  press(p1hp, 3, 3)
  press(p2hp, 3, 3)
  -- The two-player select screen holds for about 120 more frames after both
  -- choices lock.  Enter the code only after the versus screen is visible.
  frames(300)

  -- P1 digits are LP/BL/LK; P2 digits are LP/BL/LK.  330-033 selects
  -- Jade's Desert.  Capture begins here so the versus and stage build are kept.
  capture = true
  mark("kode_330_033")
  presses(p1lp, 3)
  presses(p1blk, 3)
  presses(p1lk, 0)
  presses(p2lp, 0)
  presses(p2blk, 3)
  presses(p2lk, 3)

  mark("await_fight")
  frames(420)
  mark("done")
end)

if not ok then log("ERROR %s", tostring(err)) end
log("DONE frame=%d pc=%08X blits=%d", scr:frame_number(),
    cpu.state["PC"].value, blits)
out:close()
mach:exit()
