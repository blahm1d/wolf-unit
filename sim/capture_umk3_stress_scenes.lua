-- Capture the two cabinet-reported UMK3 renderer stress scenes:
--   motaro   : 969-141 "Winner Fights Motaro"
--   scorpion : Scorpion's close clone fatality after a 000-707 quarter-energy
--              two-player match
--
-- Every Wolf DMA GO is logged with its complete register image and submit PC.
-- Per-frame totals make queue/deadline pressure visible, while periodic MAME
-- snapshots prove which scripted phase was actually reached.

local mach = manager.machine
local iop = mach.ioport
local sp = assert(mach.devices[":maincpu"].spaces["program"])
local cpu = assert(mach.devices[":maincpu"])
local scr = assert(mach.screens[":screen"])

local mode = os.getenv("UMK3_STRESS_MODE") or "motaro"
local out = assert(io.open(os.getenv("UMK3_STRESS_OUT") or
                           "umk3_stress_scene.txt", "w"))
local snap_every = tonumber(os.getenv("UMK3_STRESS_SNAP_EVERY") or "30") or 30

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
local p1u    = field(":IN0", 0x0001)
local p1d    = field(":IN0", 0x0002)
local p1l    = field(":IN0", 0x0004)
local p1r    = field(":IN0", 0x0008)
local p1hp   = field(":IN0", 0x0010)
local p1blk  = field(":IN0", 0x0020)
local p1hk   = field(":IN0", 0x0040)
local p1lp   = field(":IN1", 0x0001)
local p1lk   = field(":IN1", 0x0002)
local p1run  = field(":IN1", 0x0004)
local p2u    = field(":IN0", 0x0100)
local p2hp   = field(":IN0", 0x1000)
local p2l    = field(":IN0", 0x0400)
local p2blk  = field(":IN0", 0x2000)
local p2lp   = field(":IN1", 0x0010)
local p2lk   = field(":IN1", 0x0020)

local HZ = 54.5
local function frames(n)
  for _ = 1, n do emu.wait(1 / HZ) end
end
local function press(input, on_frames, off_frames)
  input:set_value(1)
  frames(on_frames or 2)
  input:set_value(0)
  frames(off_frames or 2)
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

local phase = "boot"
local capture = false
local frame_blits = 0
local frame_pixels = 0
local frame_source_bits = 0
local total_blits = 0

local function phase_mark(name)
  phase = name
  log("PHASE name=%s frame=%d pc=%08X total_blits=%d", name,
      scr:frame_number(), cpu.state["PC"].value, total_blits)
  pcall(function() mach.video:snapshot() end)
end

_G.umk3_stress_dma_tap = sp:install_write_tap(
  0x01A00000, 0x01A800FF, "umk3_stress_dma",
  function(offset, data, mask)
    local bank = (regs[15] >> 5) & 1
    local regnum = regmap[bank][(offset >> 4) & 0xF]
    regs[regnum] = ((regs[regnum] & (~mask & 0xFFFF)) |
                    (data & mask)) & 0xFFFF
    if capture and regnum == 1 and (regs[1] & 0x8000) ~= 0 then
      local cmd = regs[1]
      local width = regs[6] & 0x3FF
      local height = regs[7] & 0x3FF
      local xstep = regs[10] & 0xFFFF
      local ystep = regs[11] & 0xFFFF
      local bpp = (cmd >> 12) & 7
      if xstep == 0 then xstep = 0x100 end
      if ystep == 0 then ystep = 0x100 end
      if bpp == 0 then bpp = 8 end

      local drawn = ((width << 8) // xstep) * ((height << 8) // ystep)
      local source_bits = 0
      if (cmd & 0x0F) ~= 0x0C then source_bits = width * height * bpp end
      frame_blits = frame_blits + 1
      frame_pixels = frame_pixels + drawn
      frame_source_bits = frame_source_bits + source_bits
      total_blits = total_blits + 1

      local words = {}
      for i = 0, 17 do words[#words + 1] = string.format("%04X", regs[i]) end
      log("BLIT phase=%s frame=%d n=%d pc=%08X regs=%s", phase,
          scr:frame_number(), total_blits, cpu.state["PC"].value,
          table.concat(words, " "))
    end
    return data
  end)

emu.register_frame_done(function()
  if capture then
    log("FRAME phase=%s frame=%d blits=%d pixels=%d source_bits=%d",
        phase, scr:frame_number(), frame_blits, frame_pixels, frame_source_bits)
    if snap_every > 0 and (scr:frame_number() % snap_every) == 0 then
      pcall(function() mach.video:snapshot() end)
    end
  end
  frame_blits = 0
  frame_pixels = 0
  frame_source_bits = 0
end)

local function set_code_digit(button, up, value)
  if value <= 5 then
    presses(button, value)
  else
    -- Holding Up cycles a versus symbol backward. This enters 6..9 in at
    -- most four pulses and keeps long codes inside the versus-screen window.
    up:set_value(1)
    presses(button, 10 - value)
    up:set_value(0)
  end
end

local function enter_code(p1a, p1b, p1c, p2a, p2b, p2c)
  set_code_digit(p1lp,  p1u, p1a)
  set_code_digit(p1blk, p1u, p1b)
  set_code_digit(p1lk,  p1u, p1c)
  set_code_digit(p2lp,  p2u, p2a)
  set_code_digit(p2blk, p2u, p2b)
  set_code_digit(p2lk,  p2u, p2c)
end

local function attack_cycles(count)
  for _ = 1, count do
    p1r:set_value(1)
    p2l:set_value(1)
    frames(8)
    p1r:set_value(0)
    p2l:set_value(0)
    press(p1hp, 2, 1)
    press(p1hk, 2, 1)
    p1d:set_value(1)
    p1hp:set_value(1)
    frames(3)
    p1hp:set_value(0)
    p1d:set_value(0)
    frames(1)
  end
  p1r:set_value(0)
end

local function select_two_players(p1_scorpion)
  emu.wait(8)
  for _ = 1, 8 do press(coin1, 6, 8) end
  press(coin2, 6, 8)
  frames(55)
  press(start1, 27, 8)
  frames(100)
  press(start2, 8, 8)
  frames(30)
  if p1_scorpion then
    -- Top row is Kitana, Jade, Sindel, Jax, Nightwolf, Reptile, Scorpion.
    for _ = 1, 6 do press(p1r, 1, 2) end
  end
  -- Either punch or kick selects on the cabinet. Pulse both button banks
  -- independently so a late P2 join cannot make one simultaneous edge vanish.
  press(p1hp, 5, 3)
  press(p1lp, 5, 3)
  press(p2hp, 5, 3)
  press(p2lp, 5, 3)
  press(start1, 3, 3)
  press(start2, 3, 3)
  -- The selected full-body portraits hold before the versus screen. Start the
  -- Kombat Kode pulses during that transition; a 300-frame delay reaches the
  -- fight and is too late for the six versus symbols.
  frames(100)
end

local function clone_fatality()
  -- Arcade UMK3 Scorpion fatality #2, close:
  -- hold Block, Forward, Forward, Down, Up, release Block, Run.
  p1blk:set_value(1)
  press(p1r, 2, 2)
  press(p1r, 2, 2)
  press(p1d, 2, 2)
  press(p1u, 2, 2)
  p1blk:set_value(0)
  press(p1run, 3, 3)
end

local ok, err = pcall(function()
  if mode == "motaro" then
    select_two_players(false)
    capture = true
    phase_mark("kode_969_141")
    enter_code(9, 6, 9, 1, 4, 1)
    phase_mark("versus_to_round1")
    frames(360)
    phase_mark("round1_attack")
    attack_cycles(150)
    frames(360)
    phase_mark("motaro_window")
    attack_cycles(80)
    frames(480)
  elseif mode == "scorpion" then
    select_two_players(true)
    capture = true
    phase_mark("kode_000_707")
    enter_code(0, 0, 0, 7, 0, 7)
    phase_mark("round1")
    frames(360)
    attack_cycles(40)
    frames(300)
    phase_mark("round2")
    attack_cycles(40)
    frames(180)
    phase_mark("finish_window")
    p1r:set_value(1)
    frames(30)
    p1r:set_value(0)
    for _ = 1, 4 do
      clone_fatality()
      frames(20)
    end
    phase_mark("clone_fatality_window")
    frames(720)
  else
    error("unknown UMK3_STRESS_MODE " .. tostring(mode))
  end
end)

if not ok then log("ERROR %s", tostring(err)) end
log("DONE mode=%s frame=%d pc=%08X total_blits=%d", mode,
    scr:frame_number(), cpu.state["PC"].value, total_blits)
out:close()
mach:exit()
