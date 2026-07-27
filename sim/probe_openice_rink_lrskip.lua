-- What is DMA_LRSKIP for the Open Ice RINK blits (command 0x8023)?
--
-- WHY THIS IS THE DECIDING MEASUREMENT
-- Open Ice's rink command has bit6 CLEAR, so midtunit_v.cpp:794-795 takes the
-- non-split branch: startskip = 0, endskip = the FULL 16-bit LRSKIP word. The
-- width clamp at :492-493 is signed in both MAME and the RTL, so a LARGE
-- endskip drives width negative and the object draws ZERO pixels on every row
-- while the rest of the frame is untouched -- exactly the reported symptom
-- ("only the rink ice sprites are missing, everything else draws fine").
--
-- MAME DRAWS THE RINK. Therefore LRSKIP must be SMALL here in MAME. This probe
-- establishes the gospel value so it can be diffed against what the RTL's DMA
-- latches. Two-sided by construction:
--   LRSKIP small/zero  -> the register path is clean, the fault is downstream,
--                         and the endskip hypothesis is DEAD.
--   LRSKIP large       -> names the bug, and the queue-vs-direct path split
--                         (HHD.ASM:355 direct dummy vs :377 the 72 queued rink
--                         commands) is the mechanism to chase.
--
-- Register file is 16-bit words on TMS34010 BIT addresses, 0x10 apart, based at
-- 0x01A00000 (wolf_pkg.sv WMAP_DMA_BASE, midwunit.cpp main_map).
-- Index order is the T-unit/Wolf one: 0 = LRSKIP, 1 = COMMAND (NOT Y-unit's).

local mach = manager.machine
local cpu  = assert(mach.devices[":maincpu"])
local sp   = assert(cpu.spaces["program"])

local out = assert(io.open(assert(os.getenv("OPENICE_RINK_OUT"),
                                  "OPENICE_RINK_OUT is required"), "w"))

local DMA_BASE   = 0x01A00000
local DMA_TOP    = 0x01A000FF
local IDX_LRSKIP = 0
local IDX_COMMAND= 1
local RINK_CMD   = 0x8022
local MAX_LOG    = 4000

-- Shadow of the register file, maintained from observed writes. Reading the
-- registers back through sp:read_u16 inside the tap would be the coarse
-- instrument -- it reports the value AFTER whatever else this access did.
local shadow = {}
local writes, triggers, rink_hits = 0, 0, 0
local lrskip_seen = {}

local function state(name)
  local item = cpu.state[name]
  return item and item.value or 0
end

_G.openice_rink_tap = sp:install_write_tap(
  DMA_BASE, DMA_TOP, "openice_rink_dma",
  function(off, data, mask)
    local idx = (off - DMA_BASE) // 0x10
    local val = data & 0xFFFF
    shadow[idx] = val
    writes = writes + 1

    if idx == IDX_COMMAND and (val & 0x8000) ~= 0 then
      triggers = triggers + 1
      local wnow = shadow[6] and (shadow[6] & 0x3ff) or -1
      if wnow == 400 then
        rink_hits = rink_hits + 1
        local lr = shadow[IDX_LRSKIP]
        local k=string.format("pc=%08X cmd=%04X w=%s h=%s lrskip=%s",state("PC"),val,shadow[6] and tostring(shadow[6]&0x3ff) or "?",shadow[7] and tostring(shadow[7]&0x3ff) or "?",lr and string.format("%04X",lr) or "--")
        lrskip_seen[k]=(lrskip_seen[k] or 0)+1
        if rink_hits <= MAX_LOG then
          out:write(string.format(
            "RINK n=%d cmd=%04X LRSKIP=%s startskip=0 endskip=%s "..
            "WIDTH=%s HEIGHT=%s XSTART=%s YSTART=%s pc=%08X\n",
            rink_hits, val,
            lr and string.format("%04X", lr) or "UNWRITTEN",
            lr and tostring(lr) or "UNWRITTEN",
            shadow[6] and tostring(shadow[6] & 0x3ff) or "?",
            shadow[7] and tostring(shadow[7] & 0x3ff) or "?",
            shadow[4] and tostring(shadow[4]) or "?",
            shadow[5] and tostring(shadow[5]) or "?",
            state("PC")))
          out:flush()
        end
      end
    end
    return data
  end)

local ok, err = pcall(function()
  for _ = 1, 240000 do
    if rink_hits >= MAX_LOG then break end
    emu.wait(0.001)
  end
end)

out:write(string.format("DONE writes=%d triggers=%d rink_hits=%d ok=%s err=%s\n",
                        writes, triggers, rink_hits, tostring(ok), tostring(err)))

-- The verdict, computed here so it cannot be mis-grepped later.
-- Histogram keyed by CODE SITE. HHD.ASM:384 do_rink issues cmd 0x8022 with
-- size [1,400] (DY=1, DX=400) 192 times, decrementing Y by 1 per line; the
-- two_line_rink variant at :280 issues [2,width]. Identify the rink by the pc
-- that issues it, NOT by a guessed command value -- guessing 0x8023 from the
-- literal 0x802301CC captured 200 blits of something else entirely.
for k, n in pairs(lrskip_seen) do
  out:write(string.format("SITE %s count=%d\n", k, n))
end

-- VACUITY GUARD (NARC 2026-07-27): a GC'd tap or a run that never reaches the
-- face-off produces a LOW COUNT, and a low count reads as a NEGATIVE RESULT.
-- Declare TEST-INVALID rather than answering.
if writes < 1 then
  out:write("TEST-INVALID: no DMA register writes observed at all -- tap never "..
            "fired, address base is wrong, or the run never reached gameplay. "..
            "NOT a negative result.\n")
elseif triggers < 1 then
  out:write("TEST-INVALID: DMA writes seen but ZERO command triggers -- the "..
            "COMMAND index is wrong (Y-unit ordering?). NOT a negative result.\n")
elseif rink_hits < 1 then
  out:write(string.format(
    "TEST-INVALID: %d triggers but ZERO cmd==%04X -- the run never reached the "..
    "rink draw, or the rink uses a different command. NOT a negative result.\n",
    triggers, RINK_CMD))
end

out:close()
mach:exit()
