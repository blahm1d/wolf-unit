-- Capture the two deterministic Open Ice attract windows that supplied the
-- rink-heavy DMA traces.  These images are the visual MAME oracle; they keep
-- the command oracle tied to the scene the cabinet is actually displaying.

local mach = manager.machine
local scr = assert(mach.screens[":screen"])
local out_path = assert(os.getenv("OPENICE_REF_LOG"),
                        "OPENICE_REF_LOG is required")
local out = assert(io.open(out_path, "w"))

local targets = {}
for frame = 1778, 1790 do targets[frame] = true end
for frame = 2728, 2740 do targets[frame] = true end

local captured = 0
emu.register_frame_done(function()
  local frame = scr:frame_number()
  if targets[frame] then
    local ok, err = pcall(function() mach.video:snapshot() end)
    captured = captured + 1
    out:write(string.format(
      "SNAP index=%d frame=%d ok=%s pc=%08X dpyadr=%04X error=%s\n",
      captured, frame, tostring(ok),
      mach.devices[":maincpu"].state["PC"].value,
      mach.devices[":maincpu"].state["DPYADR"]
        and mach.devices[":maincpu"].state["DPYADR"].value or 0,
      tostring(err)))
    out:flush()
  end
end, "openice_reference_frames")

local ok, err = pcall(function()
  while scr:frame_number() <= 2742 do emu.wait(0.010) end
end)
out:write(string.format("DONE captures=%d ok=%s error=%s\n",
                        captured, tostring(ok), tostring(err)))
out:close()
mach:exit()
