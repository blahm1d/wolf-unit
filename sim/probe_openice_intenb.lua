-- When does MAME set INTENB bit 1 (INT1 enable)? The RTL replay has it set ~20
-- instructions early, which inverts the queue producer/consumer order.
local mach = manager.machine
local cpu = assert(mach.devices[":maincpu"])
local sp = assert(cpu.spaces["program"])
local scr = assert(mach.screens[":screen"])
local out = assert(io.open(assert(os.getenv("OPENICE_INTENB_OUT")), "w"))
local TARGET_FRAME, MASK_PC = 1783, 0xFF80AA80
local seeded, done, dummy = false, false, 0
local function st(n) local i=cpu.state[n] return i and i.value or 0 end
_G.oi_intenb_w = sp:install_write_tap(0xC0000110, 0xC000011F, "oi_intenb_w",
  function(off, data, mask)
    if seeded and not done then
      out:write(string.format("INTENB_W addr=%08X data=%04X mask=%04X pc=%08X\n",
                              off, data & 0xFFFF, mask & 0xFFFF, st("PC")))
      out:flush()
    end
    return data
  end)
_G.oi_intenb_v = sp:install_read_tap(0xFFFFFFC0, 0xFFFFFFCF, "oi_intenb_v",
  function(off, data, mask)
    if seeded and not done then
      out:write(string.format("VECTOR_TAKEN pc=%08X intenb=%04X intpend=%04X\n",
        st("PC"), sp:read_u16(0xC0000110) & 0xFFFF, sp:read_u16(0xC0000120) & 0xFFFF))
      done = true; out:flush()
    end
    return data
  end)
_G.oi_intenb_s = sp:install_read_tap(MASK_PC, MASK_PC+0x0F, "oi_intenb_s",
  function(off, data, mask)
    if scr:frame_number() >= TARGET_FRAME then
      dummy = dummy + 1
      if dummy == 1 then
        seeded = true
        out:write(string.format("SEEDPOINT pc=%08X intenb=%04X intpend=%04X\n",
          st("PC"), sp:read_u16(0xC0000110) & 0xFFFF, sp:read_u16(0xC0000120) & 0xFFFF))
        out:flush()
      end
    end
    return data
  end)
local ok,err = pcall(function() for _=1,240000 do if done then break end emu.wait(0.001) end end)
out:write(string.format("DONE seeded=%s done=%s\n", tostring(seeded), tostring(done)))

-- VACUITY GUARD (NARC 2026-07-27): a silently GC'd tap, or a run that never
-- reaches the code under test, produces a LOW COUNT, and a low count reads as
-- a NEGATIVE RESULT. Declare TEST-INVALID rather than answering.
if (not seeded) or ((dummy or 0) < 1) then
  out:write('TEST-INVALID: probe never reached the code under test (seeded=' .. tostring(seeded) .. ' dummy=' .. tostring(dummy) .. ') -- NOT a negative result')
end

out:close(); mach:exit()
