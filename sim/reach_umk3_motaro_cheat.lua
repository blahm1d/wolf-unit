-- reach_umk3_motaro_cheat.lua -- reach the UMK3 Motaro fight via memory cheats.
--
-- The scripted-ladder approach could not survive to Motaro (CPU wins ~opponent
-- 3) and the 2P "winner-fights-Motaro" join never triggered.  This uses the
-- MAME cheat-DB addresses (cheat0279 umk3.xml) directly:
--   P1 energy @ 0x1060A60  -- held FULL every frame => P1 is invincible, so the
--                             1P ladder NEVER ends and WILL reach Motaro.
--   P2 energy @ 0x1061610  -- zeroed at each healthy round start => P1 auto-wins
--                             every round and advances up the ladder fast.
--
-- At each round start (P2 healthy, both fighters drawn) we snapshot AND save a
-- MAME state BEFORE zeroing P2, so every opponent -- Motaro included -- is
-- captured with both fighters alive.  Scene identity is snapshot-proven offline
-- (lessons_scene_identity_goldens); the Motaro state is then loaded to capture
-- his real GO/render load.  Core is UMK3 (matches umk3_gfx.hex); Motaro is a
-- sub-boss in both MK3 and UMK3, but the regression needs UMK3's gfx set.

local mach = manager.machine
local iop  = mach.ioport
local cpu  = assert(mach.devices[":maincpu"])
local sp   = assert(cpu.spaces["program"])
local scr  = assert(mach.screens[":screen"])

local out = assert(io.open(os.getenv("MOTARO_REACH_OUT") or "motaro_cheat.txt", "w"))
local function log(f, ...) out:write(string.format(f, ...), "\n") out:flush() end

local P1E = 0x1060A60
local P2E = 0x1061610
local FULL = 0xA6

local function field(tag, mask)
  local p = iop.ports[tag]; if not p then return nil end
  for _, c in pairs(p.fields) do if c.mask == mask then return c end end
  return nil
end
local coin1  = field(":IN2", 0x0001)
local start1 = field(":IN2", 0x0004)
local p1hp   = field(":IN0", 0x0010)
local p1lp   = field(":IN1", 0x0001)

local HZ = 54.5
local function frames(n) for _ = 1, n do emu.wait(1 / HZ) end end
local function press(inp, on, off) inp:set_value(1) frames(on or 2) inp:set_value(0) frames(off or 2) end

local function snap() pcall(function() mach.video:snapshot() end) end
local saves = 0
local function savestate(name)
  saves = saves + 1
  pcall(function() mach:save(name) end)
  log("SAVESTATE %s frame=%d", name, scr:frame_number())
end

local cheat_on = false
local wins = 0
local cooldown = 0       -- frames to wait after a KO before counting the next
local last_p2 = 0

-- Cheats + round detection run every frame.
emu.register_frame_done(function()
  if not cheat_on then return end
  -- P1 invincible.
  pcall(function() sp:write_u8(P1E, FULL) end)
  local p2 = 0
  pcall(function() p2 = sp:read_u8(P2E) end)
  if cooldown > 0 then cooldown = cooldown - 1 end
  -- A healthy P2 (round is live, both fighters drawn) that we have not just
  -- KO'd: this is a round start.  Snapshot + save BOTH-ALIVE, then KO P2.
  if p2 >= 0x60 and cooldown == 0 then
    wins = wins + 1
    snap()
    savestate(string.format("op%02d_f%06d", wins, scr:frame_number()))
    log("ROUNDSTART win=%d frame=%d p2=%02X", wins, scr:frame_number(), p2)
    pcall(function() sp:write_u8(P2E, 0x00) end)   -- auto-win this round
    cooldown = 40                                  -- let the KO/transition settle
  end
  last_p2 = p2
end)

local ok, err = pcall(function()
  -- seeded CMOS -> clean attract; credit + 1P start
  frames(560)
  snap(); log("PHASE attract frame=%d", scr:frame_number())
  for _ = 1, 10 do press(coin1, 6, 8) end
  frames(20)
  press(start1, 8, 6)              -- 1-player game
  frames(120)
  snap(); log("PHASE mode frame=%d", scr:frame_number())
  -- pick P1 fighter (punch selects); also confirm/advance any destiny prompt
  press(p1lp, 5, 3); press(p1hp, 5, 3)
  frames(20)
  press(p1hp, 3, 3)               -- CHOOSE YOUR DESTINY: pick a tower
  frames(120)
  snap(); log("PHASE fight1 frame=%d", scr:frame_number())
  -- Enable cheats now; P1 invincible + auto-win drives the ladder to Motaro.
  cheat_on = true
  log("PHASE cheat_on frame=%d", scr:frame_number())
  -- run the ladder; occasionally tap start/HP to clear FINISH-HIM / continue /
  -- destiny prompts between matches so the ladder keeps advancing.
  local deadline = scr:frame_number() + 12000
  while scr:frame_number() < deadline do
    press(p1hp, 2, 2)             -- clear finish/continue prompts, harmless in-fight
    frames(20)
  end
end)

if not ok then log("ERROR %s", tostring(err)) end
log("DONE wins=%d saves=%d ok=%s", wins, saves, tostring(ok))
out:close()
mach:exit()
