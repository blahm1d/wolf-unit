-- Log MAME's DMA register writes + PC across the SAME window the RTL replay
-- covers: from the frame-1783 DISPLAY seed point through the third GO.
--
-- Purpose: the RTL replay resumes at FF80AA70 while the register/memory
-- snapshot is taken with MAME at PC=FF80AA90. If that boundary is wrong the
-- DUT re-executes retired instructions, which would show up here as a write
-- sequence the DUT repeats or skips. Diff against the TB's DMAW/PCTR lines.

local mach = manager.machine
local cpu = assert(mach.devices[":maincpu"])
local sp = assert(cpu.spaces["program"])
local scr = assert(mach.screens[":screen"])

local out = assert(io.open(assert(os.getenv("OPENICE_PROBE_OUT"),
                                  "OPENICE_PROBE_OUT is required"), "w"))

local DMA_BASE = 0x01A00000
local TARGET_FRAME = 1783
local MASK_PC = 0xFF80AA80

local regs = {}
for i = 0, 17 do regs[i] = 0 end
local regmap = {
  [0] = {[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,
         [8]=8,[9]=9,[10]=10,[11]=11,[12]=16,[13]=17,[14]=14,[15]=15},
  [1] = {[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,
         [8]=8,[9]=9,[10]=10,[11]=11,[12]=12,[13]=13,[14]=14,[15]=15},
}

local active = false
local done = false
local dummy_count = 0
local go_count = 0

local function state(name)
  local item = cpu.state[name]
  return item and item.value or 0
end

_G.openice_probe_dma = sp:install_write_tap(
  0x01A00000, 0x01A800FF, "openice_probe_dma",
  function(off, data, mask)
    local bank = (regs[15] >> 5) & 1
    local regnum = regmap[bank][(off >> 4) & 0xF]
    regs[regnum] = ((regs[regnum] & (~mask & 0xFFFF)) |
                    (data & mask)) & 0xFFFF
    if active and not done then
      out:write(string.format("DMAW go=%d pc=%08X idx=%d data=%04X mask=%04X\n",
                              go_count, state("PC"), regnum,
                              data & 0xFFFF, mask & 0xFFFF))
      if regnum == 1 and (regs[1] & 0x8000) ~= 0 then
        go_count = go_count + 1
        out:write(string.format("GO #%d pc=%08X sagl=%04X sagh=%04X x=%04X y=%04X w=%04X h=%04X\n",
                                go_count, state("PC"), regs[2], regs[3],
                                regs[4], regs[5], regs[6], regs[7]))
        out:flush()
        if go_count >= 3 then done = true end
      end
    end
    return data
  end)

-- Seed boundary: identical tap to the capture script, so "active" starts at
-- exactly the instant the RTL snapshot was taken.
_G.openice_probe_seed = sp:install_read_tap(
  MASK_PC, MASK_PC + 0x0F, "openice_probe_seed",
  function(off, data, mask)
    if scr:frame_number() >= TARGET_FRAME then
      dummy_count = dummy_count + 1
      if dummy_count == 1 then
        active = true
        out:write(string.format(
          "SEEDPOINT frame=%d pc=%08X st=%08X sp=%08X\n",
          scr:frame_number(), state("PC"), state("ST"), state("SP")))
        for i = 0, 14 do
          out:write(string.format("A%d %08X\n", i, state("A" .. i)))
        end
        for i = 0, 14 do
          out:write(string.format("B%d %08X\n", i, state("B" .. i)))
        end
        out:flush()
      end
    end
    return data
  end)

local ok, err = pcall(function()
  for _ = 1, 240000 do
    if done then break end
    emu.wait(0.001)
  end
end)
out:write(string.format("DONE active=%s done=%s gos=%d ok=%s err=%s\n",
                        tostring(active), tostring(done), go_count,
                        tostring(ok), tostring(err)))

-- VACUITY GUARD (NARC 2026-07-27): a silently GC'd tap, or a run that never
-- reaches the code under test, produces a LOW COUNT, and a low count reads as
-- a NEGATIVE RESULT. Declare TEST-INVALID rather than answering.
if (not seeded) or ((go_count or 0) < 1) then
  out:write('TEST-INVALID: probe never reached the code under test (seeded=' .. tostring(seeded) .. ' go_count=' .. tostring(go_count) .. ') -- NOT a negative result')
end

out:close()
mach:exit()
