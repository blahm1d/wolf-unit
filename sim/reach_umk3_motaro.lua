-- reach_umk3_motaro.lua -- drive UMK3 to the Motaro fight and SAVE STATE there.
--
-- Kombat Kode 969-141 "Winner Fights Motaro" is a SIX-digit code entered at the
-- versus screen: P1 enters 9,6,9 on P1 LP/BLK/LK and P2 enters 1,4,1 on P2
-- LP/BLK/LK.  (The first cut entered only the P1 half -> 969-000 -> no Motaro.)
-- After the code, P1 must WIN the match; P2 is held FULLY IDLE (never blocks)
-- so P1's damage loop always connects.
--
-- Detection is DELIBERATELY not a clever live signal (blit AREA is confounded by
-- stage backgrounds and by the attract demo).  Instead we snapshot AND save a
-- MAME state every SAVE_EVERY frames across the whole post-code period, each
-- named by frame number.  Scene identity is then snapshot-proven offline
-- (lessons_scene_identity_goldens): find the snapshot that shows the Motaro
-- centaur, and the state with the matching frame number is the one to load.

local mach = manager.machine
local iop  = mach.ioport
local cpu  = assert(mach.devices[":maincpu"])
local scr  = assert(mach.screens[":screen"])

local out = assert(io.open(os.getenv("MOTARO_REACH_OUT") or "motaro_reach.txt", "w"))
local function log(fmt, ...) out:write(string.format(fmt, ...), "\n") out:flush() end

local function field(tag, mask)
  local port = assert(iop.ports[tag], "missing port " .. tag)
  for _, c in pairs(port.fields) do if c.mask == mask then return c end end
  error(string.format("missing input %s/%08X", tag, mask))
end
local coin1  = field(":IN2", 0x0001)
local coin2  = field(":IN2", 0x0002)
local start1 = field(":IN2", 0x0004)
local start2 = field(":IN2", 0x0020)
local p1u    = field(":IN0", 0x0001)
local p1d    = field(":IN0", 0x0002)
local p1r    = field(":IN0", 0x0008)
local p1hp   = field(":IN0", 0x0010)
local p1blk  = field(":IN0", 0x0020)
local p1hk   = field(":IN0", 0x0040)
local p1lp   = field(":IN1", 0x0001)
local p1lk   = field(":IN1", 0x0002)
local p2u    = field(":IN0", 0x0100)
local p2lp   = field(":IN1", 0x0010)
local p2blk  = field(":IN0", 0x2000)
local p2lk   = field(":IN1", 0x0020)

local HZ = 54.5
local function frames(n) for _ = 1, n do emu.wait(1 / HZ) end end
local function press(inp, on, off) inp:set_value(1) frames(on or 2) inp:set_value(0) frames(off or 2) end
local function presses(inp, n) for _ = 1, n do press(inp, 2, 2) end end

local SAVE_EVERY = tonumber(os.getenv("MOTARO_SAVE_EVERY") or "45")
local sweeping = false
local saves, snaps = 0, 0
local last_save_frame = -10000

local function snap() snaps = snaps + 1 pcall(function() mach.video:snapshot() end) end
local function savestate(name)
  saves = saves + 1
  pcall(function() mach:save(name) end)
  log("SAVESTATE %s frame=%d", name, scr:frame_number())
end

emu.register_frame_done(function()
  if sweeping then
    local f = scr:frame_number()
    if f - last_save_frame >= SAVE_EVERY then
      last_save_frame = f
      snap()
      savestate(string.format("f%06d", f))
    end
  end
end)

-- ---- code entry: 6 digits, both players --------------------------------------
local function digit(button, up, value)
  if value <= 5 then presses(button, value)
  else up:set_value(1) presses(button, 10 - value) up:set_value(0) end
end
local function enter_code(p1a, p1b, p1c, p2a, p2b, p2c)
  digit(p1lp,  p1u, p1a) digit(p1blk, p1u, p1b) digit(p1lk,  p1u, p1c)
  digit(p2lp,  p2u, p2a) digit(p2blk, p2u, p2b) digit(p2lk,  p2u, p2c)
end

-- P1 damage loop with P2 idle.  One pass ~= a few connected hits.
local function p1_attack_pass()
  p1r:set_value(1) frames(6) p1r:set_value(0)   -- close distance
  press(p1hp, 2, 1) press(p1hk, 2, 1) press(p1lk, 2, 1)
  p1d:set_value(1) press(p1hk, 2, 1) p1d:set_value(0)   -- sweep
  press(p1lp, 1, 1)
end

local ok, err = pcall(function()
  -- ---- credit + start a real 2P match (seeded CMOS -> clean attract) --------
  -- Wait past the AAMA advisory / attract intro before coining.  With a valid
  -- seeded CMOS there is no factory-restore detour, so credits register.
  frames(560)
  snap(); log("PHASE attract frame=%d", scr:frame_number())
  for _ = 1, 14 do press(coin1, 6, 8) end   -- plenty of credits for a 2P VS
  frames(20)
  snap(); log("PHASE post_coin frame=%d", scr:frame_number())
  -- Start a HEAD-TO-HEAD 2P match: P1 starts the game, P2 JOINS as the VS
  -- challenger (both start buttons). The prior run fell to a 1P ladder because
  -- only one start fired -> the winner-fights-Motaro code needs a 2P match.
  press(start1, 6, 4)
  press(start2, 6, 4)
  frames(30)
  press(start1, 6, 4)
  press(start2, 6, 4)
  frames(90)
  snap(); log("PHASE post_start frame=%d", scr:frame_number())
  -- Both players pick a fighter (punch selects). P2 must select so the match
  -- is genuinely 2P.
  press(p1lp, 5, 3) press(p1hp, 5, 3)
  press(p2lp, 5, 3) press(p2lp, 5, 3)
  press(start1, 3, 3) press(start2, 3, 3)
  frames(60)
  snap(); log("PHASE versus frame=%d", scr:frame_number())

  -- ---- FULL 6-digit kode 969-141 -------------------------------------------
  enter_code(9, 6, 9, 1, 4, 1)
  log("PHASE code_entered frame=%d", scr:frame_number())
  frames(120)

  -- ---- WIN the match (P2 idle), sweeping snapshots+states throughout --------
  sweeping = true
  log("PHASE sweep_start frame=%d", scr:frame_number())
  local deadline = scr:frame_number() + 8000
  while scr:frame_number() < deadline do
    p1_attack_pass()
    frames(2)
  end
  log("PHASE sweep_end frame=%d", scr:frame_number())
end)

if not ok then log("ERROR %s", tostring(err)) end
log("DONE saves=%d snaps=%d ok=%s", saves, snaps, tostring(ok))
out:close()
mach:exit()
