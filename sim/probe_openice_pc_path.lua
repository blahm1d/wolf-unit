-- MAME's exact instruction path from the seed point to the first descriptor
-- queue read, for diffing against the RTL replay's PCTR trace.
--
-- The replay vectors through 0xFFFFFFC0 at FF80AAA0 straight into the builder
-- at FF808200 and reads a stale queue. MAME instead runs on to FF80AC00,
-- fills the queue, and only then reaches the builder. This logs every program
-- fetch across that window so the divergence instruction is identifiable.

local mach = manager.machine
local cpu = assert(mach.devices[":maincpu"])
local sp = assert(cpu.spaces["program"])
local scr = assert(mach.screens[":screen"])

local out = assert(io.open(assert(os.getenv("OPENICE_PCPATH_OUT"),
                                  "OPENICE_PCPATH_OUT is required"), "w"))

local TARGET_FRAME = 1783
local MASK_PC = 0xFF80AA80

local seeded = false
local done = false
local dummy_count = 0
local fetches = 0
local last_pc = -1

local function state(name)
  local item = cpu.state[name]
  return item and item.value or 0
end

-- Program fetches live in the ROM window. Collapse runs of the same PC so the
-- log is one line per executed instruction rather than one per fetched word.
_G.openice_pcpath_tap = sp:install_read_tap(
  0xFF800000, 0xFFFFFFFF, "openice_pcpath",
  function(off, data, mask)
    if seeded and not done then
      local pc = state("PC")
      if pc ~= last_pc then
        last_pc = pc
        fetches = fetches + 1
        if fetches <= 600 then
          out:write(string.format("PC %08X rd=%08X\n", pc, off))
        else
          done = true
        end
      end
      -- Vector-table reads are the interesting control transfers.
      if off >= 0xFFFFFF00 then
        out:write(string.format("VECTOR read addr=%08X pc=%08X\n", off, pc))
      end
    end
    return data
  end)

_G.openice_pcpath_q = sp:install_read_tap(
  0x01101100, 0x011011FF, "openice_pcpath_q",
  function(off, data, mask)
    if seeded and not done then
      out:write(string.format("QREAD addr=%08X data=%04X pc=%08X\n",
                              off, data & 0xFFFF, state("PC")))
      if off <= 0x0110114F then
        done = true
        out:flush()
      end
    end
    return data
  end)

_G.openice_pcpath_seed = sp:install_read_tap(
  MASK_PC, MASK_PC + 0x0F, "openice_pcpath_seed",
  function(off, data, mask)
    if scr:frame_number() >= TARGET_FRAME then
      dummy_count = dummy_count + 1
      if dummy_count == 1 then
        seeded = true
        out:write(string.format("SEEDPOINT frame=%d pc=%08X\n",
                                scr:frame_number(), state("PC")))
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
out:write(string.format("DONE seeded=%s done=%s fetches=%d ok=%s err=%s\n",
                        tostring(seeded), tostring(done), fetches,
                        tostring(ok), tostring(err)))

-- VACUITY GUARD (NARC 2026-07-27): a silently GC'd tap, or a run that never
-- reaches the code under test, produces a LOW COUNT, and a low count reads as
-- a NEGATIVE RESULT. Declare TEST-INVALID rather than answering.
if (not seeded) or ((fetches or 0) < 1) then
  out:write('TEST-INVALID: probe never reached the code under test (seeded=' .. tostring(seeded) .. ' fetches=' .. tostring(fetches) .. ') -- NOT a negative result')
end

out:close()
mach:exit()
