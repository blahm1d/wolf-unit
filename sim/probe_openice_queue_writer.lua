-- Who writes the Open Ice DMA descriptor queue slot that the RTL replay reads
-- stale?
--
-- The replay's builder reads 0x01101160 (SAGH:SAGL) and 0x01101180 (Y:X) and
-- gets the seeded values 01E6:0338 / 01FA:0038. MAME's builder reads
-- 01E6:0358 / 00FC:0038 from the same slots. So MAME writes those words
-- somewhere the replay does not reproduce. Log every write to the queue page
-- with PC and time, plus the seed instant, so the writer and its ordering
-- relative to the seed point are unambiguous.

local mach = manager.machine
local cpu = assert(mach.devices[":maincpu"])
local sp = assert(cpu.spaces["program"])
local scr = assert(mach.screens[":screen"])

local out = assert(io.open(assert(os.getenv("OPENICE_QUEUE_OUT"),
                                  "OPENICE_QUEUE_OUT is required"), "w"))

local TARGET_FRAME = 1783
local MASK_PC = 0xFF80AA80
-- Queue page covering the slots the builder walks (0x01101140..0x011011E0).
local Q_LO = 0x01101100
local Q_HI = 0x011011FF

local armed = false     -- within the frame of interest
local seeded = false    -- past the seed instant
local done = false
local dummy_count = 0
local writes = 0

local function state(name)
  local item = cpu.state[name]
  return item and item.value or 0
end

_G.openice_queue_wtap = sp:install_write_tap(
  Q_LO, Q_HI, "openice_queue_w",
  function(off, data, mask)
    if armed and not done then
      writes = writes + 1
      if writes <= 400 then
        out:write(string.format(
          "QW seeded=%s addr=%08X data=%04X mask=%04X pc=%08X t=%.9f\n",
          tostring(seeded), off, data & 0xFFFF, mask & 0xFFFF,
          state("PC"), mach.time:as_double()))
      end
    end
    return data
  end)

_G.openice_queue_rtap = sp:install_read_tap(
  Q_LO, Q_HI, "openice_queue_r",
  function(off, data, mask)
    if seeded and not done then
      out:write(string.format(
        "QR addr=%08X data=%04X pc=%08X t=%.9f\n",
        off, data & 0xFFFF, state("PC"), mach.time:as_double()))
      -- The builder's last slot read is 0x01101140; stop just after it.
      if off <= 0x0110114F then
        done = true
        out:flush()
      end
    end
    return data
  end)

_G.openice_queue_seed = sp:install_read_tap(
  MASK_PC, MASK_PC + 0x0F, "openice_queue_seed",
  function(off, data, mask)
    if scr:frame_number() >= TARGET_FRAME then
      dummy_count = dummy_count + 1
      if dummy_count == 1 then
        seeded = true
        out:write(string.format("SEEDPOINT frame=%d pc=%08X t=%.9f writes_before=%d\n",
                                scr:frame_number(), state("PC"),
                                mach.time:as_double(), writes))
        out:write(string.format("SLOT_AT_SEED 01101160=%04X 01101170=%04X 01101180=%04X 01101190=%04X\n",
                                sp:read_u16(0x01101160) & 0xFFFF,
                                sp:read_u16(0x01101170) & 0xFFFF,
                                sp:read_u16(0x01101180) & 0xFFFF,
                                sp:read_u16(0x01101190) & 0xFFFF))
        out:flush()
      end
    end
    return data
  end)

-- Arm one frame early so writes preceding the seed instant are visible too.
_G.openice_queue_arm = emu.add_machine_frame_notifier(function()
  if scr:frame_number() >= (TARGET_FRAME - 1) then armed = true end
end)

local ok, err = pcall(function()
  for _ = 1, 240000 do
    if done then break end
    emu.wait(0.001)
  end
end)
out:write(string.format("DONE seeded=%s done=%s writes=%d ok=%s err=%s\n",
                        tostring(seeded), tostring(done), writes,
                        tostring(ok), tostring(err)))

-- VACUITY GUARD (NARC 2026-07-27): a silently GC'd tap, or a run that never
-- reaches the code under test, produces a LOW COUNT, and a low count reads as
-- a NEGATIVE RESULT. Declare TEST-INVALID rather than answering.
if (not seeded) or ((writes or 0) < 1) then
  out:write('TEST-INVALID: probe never reached the code under test (seeded=' .. tostring(seeded) .. ' writes=' .. tostring(writes) .. ') -- NOT a negative result')
end

out:close()
mach:exit()
