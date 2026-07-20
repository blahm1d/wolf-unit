-- Save an exact MAME machine state at the unique first f603 startup-screen
-- dma_irq.  This avoids replaying hundreds of boot frames under the much
-- slower interactive debugger for every instruction-level comparison.

local mach = manager.machine
local cpu = assert(mach.devices[":maincpu"])
local sp = assert(cpu.spaces["program"])
local screen = assert(mach.screens[":screen"])
local saved = false

local function state(name)
  local item = cpu.state[name]
  return item and item.value or 0
end

_G.nbahangt_f603_state_tap = sp:install_read_tap(
  0xFF800000, 0xFF8000FF, "nbahangt_f603_state",
  function(off, data, mask)
    if not saved and (off & 0xFFFFFFF0) == 0xFF800000 and
       state("B13") == 0 and state("A0") == 0x01002660 and
       state("A11") == 0x015DAB7D and state("A12") == 0xE0020000 then
      saved = true
      print(string.format(
        "F603_STATE frame=%d PC=%08X SP=%08X A0=%08X A11=%08X A12=%08X",
        screen:frame_number(), state("PC"), state("SP"), state("A0"),
        state("A11"), state("A12")))
      mach:save("f603_irq")
    end
    return data
  end)

for _ = 1, 600000 do
  if saved then
    emu.wait(0.250)
    break
  end
  emu.wait(0.001)
end

print("F603_STATE_DONE saved=" .. tostring(saved))
mach:exit()
