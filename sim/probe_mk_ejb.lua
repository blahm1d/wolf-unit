-- Exercise the MK3/UMK3 Ultimate EJB input sequence against MAME.
--
-- The hardware OSD injector is frame-synchronous, so this probe deliberately
-- uses the same one-frame-down / one-frame-up cadence.  MK_EJB_LAST_P2 is kept
-- configurable because several secondary references incorrectly transcribe
-- the final P2 count as three; the ROM/MAME result is the release oracle.

local mach = manager.machine
local iop = mach.ioport
local scr = assert(mach.screens[":screen"])
local out = assert(io.open(os.getenv("MK_EJB_OUT") or "mk_ejb_probe.txt", "w"))

local function log(fmt, ...)
  out:write(string.format(fmt, ...), "\n")
  out:flush()
end

local function field(tag, mask)
  local port = assert(iop.ports[tag], "missing port " .. tag)
  for _, candidate in pairs(port.fields) do
    if candidate.mask == mask then return candidate end
  end
  error(string.format("missing input %s/%08X", tag, mask))
end

local p1_block = field(":IN0", 0x0020)
local p2_block = field(":IN0", 0x2000)
local hz = tonumber(os.getenv("MK_EJB_HZ") or "54.7") or 54.7
local start_wait = tonumber(os.getenv("MK_EJB_START_WAIT") or "1.0") or 1.0
local last_p2 = tonumber(os.getenv("MK_EJB_LAST_P2") or "4") or 4
local down_frames = tonumber(os.getenv("MK_EJB_DOWN_FRAMES") or "1") or 1
local up_frames = tonumber(os.getenv("MK_EJB_UP_FRAMES") or "1") or 1

local function frames(count)
  for _ = 1, count do emu.wait(1 / hz) end
end

local function presses(input, count)
  for _ = 1, count do
    input:set_value(1)
    frames(down_frames)
    input:set_value(0)
    frames(up_frames)
  end
end

local sequence = {
  {p1_block, 5,  "P1"},
  {p2_block, 10, "P2"},
  {p1_block, 3,  "P1"},
  {p2_block, 1,  "P2"},
  {p1_block, 2,  "P1"},
  {p2_block, 2,  "P2"},
  {p1_block, 3,  "P1"},
  {p2_block, last_p2, "P2"},
}

emu.wait(start_wait)
log("START frame=%d pc=%08X final_p2=%d cadence=%d/%d", scr:frame_number(),
    mach.devices[":maincpu"].state["PC"].value, last_p2, down_frames, up_frames)
for index, step in ipairs(sequence) do
  presses(step[1], step[2])
  log("STEP index=%d player=%s count=%d frame=%d pc=%08X",
      index, step[3], step[2], scr:frame_number(),
      mach.devices[":maincpu"].state["PC"].value)
end

for delay = 0, 5 do
  pcall(function() mach.video:snapshot() end)
  log("SNAP delay=%d frame=%d pc=%08X", delay, scr:frame_number(),
      mach.devices[":maincpu"].state["PC"].value)
  emu.wait(1)
end

log("DONE")
out:close()
manager.machine:exit()
