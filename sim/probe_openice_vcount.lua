local mach = manager.machine
local cpu = assert(mach.devices[":maincpu"])
local sp = assert(cpu.spaces["program"])
local scr = assert(mach.screens[":screen"])
local out = assert(io.open(assert(os.getenv("OPENICE_VCOUNT_OUT")), "w"))
local TARGET_FRAME, MASK_PC = 1783, 0xFF80AA80
local seeded, done, dummy, n = false, false, 0, 0
local function st(x) local i=cpu.state[x] return i and i.value or 0 end
_G.oi_vc = sp:install_read_tap(0xC00001D0, 0xC00001DF, "oi_vc",
  function(off, data, mask)
    if seeded and not done then
      n = n + 1
      if n <= 25 then
        out:write(string.format("VCOUNT_R n=%d data=%04X pc=%08X t=%.6f\n",
          n, data & 0xFFFF, st("PC"), mach.time:as_double()))
        out:flush()
      end
    end
    return data
  end)
_G.oi_flip = sp:install_write_tap(0xC0000090, 0xC000009F, "oi_flip",
  function(off, data, mask)
    if seeded and not done then done = true
      out:write(string.format("FLIP data=%04X pc=%08X vcount_reads=%d\n", data & 0xFFFF, st("PC"), n)) end
    return data
  end)
_G.oi_seed = sp:install_read_tap(MASK_PC, MASK_PC+0x0F, "oi_seed",
  function(off, data, mask)
    if scr:frame_number() >= TARGET_FRAME then
      dummy = dummy + 1
      if dummy == 1 then seeded = true
        out:write(string.format("SEEDPOINT pc=%08X\n", st("PC"))); out:flush() end
    end
    return data
  end)
pcall(function() for _=1,600000 do if done then break end emu.wait(0.0005) end end)
out:write(string.format("DONE seeded=%s done=%s vcount_reads=%d\n", tostring(seeded), tostring(done), n))
out:close(); mach:exit()
