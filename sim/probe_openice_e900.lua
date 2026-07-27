-- Is the DUT's post-drain loop (FF80E8C0..FF80EB00) MAME-reachable in the same
-- window, and what does MAME run between the 126th DMA command and the page
-- flip at FF803A40?
local mach = manager.machine
local cpu = assert(mach.devices[":maincpu"])
local sp = assert(cpu.spaces["program"])
local scr = assert(mach.screens[":screen"])
local out = assert(io.open(assert(os.getenv("OPENICE_E900_OUT")), "w"))
local TARGET_FRAME, MASK_PC = 1783, 0xFF80AA80
local seeded, done, dummy = false, false, 0
local e900_hits, cmd_count = 0, 0
local function st(n) local i=cpu.state[n] return i and i.value or 0 end

_G.oi_e900 = sp:install_read_tap(0xFF80E8C0, 0xFF80EB0F, "oi_e900",
  function(off, data, mask)
    if seeded and not done then
      e900_hits = e900_hits + 1
      if e900_hits <= 20 then
        out:write(string.format("E900 n=%d addr=%08X pc=%08X cmds=%d t=%.6f\n",
          e900_hits, off, st("PC"), cmd_count, mach.time:as_double()))
        out:flush()
      end
    end
    return data
  end)

-- DMA command writes (0x01A00000 command register) to count the 126 blits.
_G.oi_cmd = sp:install_write_tap(0x01A00000, 0x01A0000F, "oi_cmd",
  function(off, data, mask)
    if seeded and not done then cmd_count = cmd_count + 1 end
    return data
  end)

_G.oi_flip = sp:install_write_tap(0xC0000090, 0xC000009F, "oi_flip",
  function(off, data, mask)
    if seeded and not done then
      out:write(string.format("FLIP data=%04X pc=%08X cmds=%d e900=%d t=%.6f\n",
        data & 0xFFFF, st("PC"), cmd_count, e900_hits, mach.time:as_double()))
      out:flush()
      done = true
    end
    return data
  end)

_G.oi_seed = sp:install_read_tap(MASK_PC, MASK_PC+0x0F, "oi_seed",
  function(off, data, mask)
    if scr:frame_number() >= TARGET_FRAME then
      dummy = dummy + 1
      if dummy == 1 then
        seeded = true
        out:write(string.format("SEEDPOINT pc=%08X t=%.6f\n", st("PC"), mach.time:as_double()))
        out:flush()
      end
    end
    return data
  end)

local ok,err = pcall(function() for _=1,600000 do if done then break end emu.wait(0.0005) end end)
out:write(string.format("DONE seeded=%s done=%s e900_hits=%d cmds=%d err=%s\n",
  tostring(seeded), tostring(done), e900_hits, cmd_count, tostring(err)))
out:close(); mach:exit()
