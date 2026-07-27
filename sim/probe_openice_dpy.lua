-- THE PAGE FLIP probe.
-- Does Open Ice ever write DPYSTRT (0xC0000090) / DPYADR (0xC00001E0) after the
-- frame-1783 DISPLAY seed point?  Modelled on probe_openice_intenb.lua.
-- Logs every write with PC + emulated time + frame, plus a per-frame sample of
-- the two registers so an automatic VSBLNK reload is distinguishable from a
-- software page flip.
local mach = manager.machine
local cpu = assert(mach.devices[":maincpu"])
local sp = assert(cpu.spaces["program"])
local scr = assert(mach.screens[":screen"])
local out = assert(io.open(assert(os.getenv("OPENICE_DPY_OUT")), "w"))
local TARGET_FRAME, MASK_PC = 1783, 0xFF80AA80
local STOP_FRAMES = 6
local seeded, done, dummy, seed_frame = false, false, 0, 0
local function st(n) local i=cpu.state[n] return i and i.value or 0 end
local function rd(a) return sp:read_u16(a) & 0xFFFF end

local function wtap(base, name)
  return sp:install_write_tap(base, base+0x0F, name,
    function(off, data, mask)
      if seeded and not done then
        out:write(string.format("%s_W addr=%08X data=%04X mask=%04X pc=%08X frame=%d t=%.6f\n",
          name, off, data & 0xFFFF, mask & 0xFFFF, st("PC"), scr:frame_number(),
          mach.time:as_double()))
        out:flush()
      end
      return data
    end)
end

_G.oi_dpystrt_w = wtap(0xC0000090, "DPYSTRT")
_G.oi_dpyadr_w  = wtap(0xC00001E0, "DPYADR")
_G.oi_dpyctl_w  = wtap(0xC0000080, "DPYCTL")

_G.oi_dpy_seed = sp:install_read_tap(MASK_PC, MASK_PC+0x0F, "oi_dpy_seed",
  function(off, data, mask)
    if scr:frame_number() >= TARGET_FRAME then
      dummy = dummy + 1
      if dummy == 1 then
        seeded = true
        seed_frame = scr:frame_number()
        out:write(string.format("SEEDPOINT pc=%08X frame=%d dpystrt=%04X dpyadr=%04X dpyctl=%04X t=%.6f\n",
          st("PC"), seed_frame, rd(0xC0000090), rd(0xC00001E0), rd(0xC0000080),
          mach.time:as_double()))
        out:flush()
      end
    end
    return data
  end)

local last_frame = -1
local ok,err = pcall(function()
  for _=1,600000 do
    if done then break end
    local f = scr:frame_number()
    if seeded and f ~= last_frame then
      last_frame = f
      out:write(string.format("FRAME %d dpystrt=%04X dpyadr=%04X dpyctl=%04X\n",
        f, rd(0xC0000090), rd(0xC00001E0), rd(0xC0000080)))
      out:flush()
      if f >= seed_frame + STOP_FRAMES then done = true end
    end
    emu.wait(0.0005)
  end
end)
out:write(string.format("DONE seeded=%s done=%s err=%s\n", tostring(seeded), tostring(done), tostring(err)))
out:close(); mach:exit()
