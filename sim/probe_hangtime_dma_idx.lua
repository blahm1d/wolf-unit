-- Why does nbahangt write the DMA register window 8.8M times and NEVER trigger?
--
-- Facts to explain (measured, 2026-07-27):
--   with the wolf-nvram-80 seed : writes=8,858,222  triggers=0
--   with NO nvram seed          : writes=5          triggers=0
-- Peers in the same window: openice 384,432 triggers, wwfmania 433,547.
--
-- "writes but no triggers" has three candidate causes and they are
-- distinguishable by WHICH INDEX is being written and from WHAT PC:
--   (a) a self-test hammering one register       -> one idx dominates, tight PC set
--   (b) my COMMAND index assumption is wrong     -> idx 1 never written at all
--   (c) blits issued through the +0x80000 mirror -> idx spread normal, but the
--       real triggers land outside my tapped window
-- Tap the mirror too, so (c) cannot masquerade as (a).

local mach = manager.machine
local cpu  = assert(mach.devices[":maincpu"])
local sp   = assert(cpu.spaces["program"])
local out  = assert(io.open(assert(os.getenv("HT_IDX_OUT")), "w"))

local BASE, TOP   = 0x01A00000, 0x01A000FF
local MBASE, MTOP = 0x01A80000, 0x01A800FF   -- documented mirror (+0x80000)

local idx_hist, pc_hist, mirror_hist = {}, {}, {}
local w, wm, trig, trig_m = 0, 0, 0, 0

local function state(n) local i = cpu.state[n] return i and i.value or 0 end

_G.ht_tap = sp:install_write_tap(BASE, TOP, "ht_idx", function(off, data, mask)
  local idx = (off - BASE) // 0x10
  idx_hist[idx] = (idx_hist[idx] or 0) + 1
  w = w + 1
  if idx == 1 and ((data & 0x8000) ~= 0) then trig = trig + 1 end
  if w <= 4000 then
    local pc = state("PC")
    pc_hist[pc] = (pc_hist[pc] or 0) + 1
  end
  return data
end)

_G.ht_tap_mirror = sp:install_write_tap(MBASE, MTOP, "ht_mirror", function(off, data, mask)
  local idx = (off - MBASE) // 0x10
  mirror_hist[idx] = (mirror_hist[idx] or 0) + 1
  wm = wm + 1
  if idx == 1 and ((data & 0x8000) ~= 0) then trig_m = trig_m + 1 end
  return data
end)

local budget = tonumber(os.getenv("HT_WAIT_MS") or "100000")
pcall(function() for _ = 1, budget do emu.wait(0.001) end end)

out:write(string.format("BASE   writes=%d triggers=%d\n", w, trig))
out:write(string.format("MIRROR writes=%d triggers=%d\n", wm, trig_m))
for i = 0, 17 do
  if idx_hist[i] or mirror_hist[i] then
    out:write(string.format("IDX %2d base=%-10d mirror=%d\n",
                            i, idx_hist[i] or 0, mirror_hist[i] or 0))
  end
end
local n = 0
for pc, c in pairs(pc_hist) do
  if n < 25 then out:write(string.format("PC %08X count=%d\n", pc, c)); n = n + 1 end
end
out:close()
mach:exit()
