-- Deterministic NBA Hangtime attract-to-game exercise for the predictive CPU
-- and DMA audit. The debugger records the retired main-CPU instruction stream;
-- this script supplies inputs, records phase/frame markers and every DMA GO,
-- and exits after a bounded run.

local mach = manager.machine
local iop = mach.ioport
local sp = assert(mach.devices[":maincpu"].spaces["program"])
local scr = assert(mach.screens[":screen"])
local out = assert(io.open(os.getenv("NBAHANGT_PREDICT_OUT") or
                           "nbahangt_predictive_events.txt", "w"))
local pal2_path = os.getenv("NBAHANGT_PAL2_OUT")
local pal2_out = pal2_path and assert(io.open(pal2_path, "w")) or nil
local gfxcount_path = os.getenv("NBAHANGT_GFXCOUNT_OUT")
local gfxcount_out = gfxcount_path and assert(io.open(gfxcount_path, "w")) or nil
local dgo_path = os.getenv("NBAHANGT_DGO_OUT")
local dgo_out = dgo_path and assert(io.open(dgo_path, "w")) or nil
local snap_every = tonumber(os.getenv("NBAHANGT_SNAP_EVERY") or "0") or 0
local snap_ui = (os.getenv("NBAHANGT_SNAP_UI") or "0") == "1"
local stop_after_ui = (os.getenv("NBAHANGT_STOP_AFTER_UI") or "0") == "1"
local log_min_frame = tonumber(os.getenv("NBAHANGT_LOG_MIN_FRAME") or "0") or 0
local snap_min_frame = tonumber(os.getenv("NBAHANGT_SNAP_MIN_FRAME") or "0") or 0
local ui_tail_frames = tonumber(os.getenv("NBAHANGT_UI_TAIL_FRAMES") or "0") or 0
local CYCLES_PER_SECOND = 80000000
local ATTOSECONDS_PER_CYCLE = 12500000000

local function now_cycles()
  local t = mach.time
  return t.seconds * CYCLES_PER_SECOND +
         math.floor(t.attoseconds / ATTOSECONDS_PER_CYCLE)
end

local function log(fmt, ...)
  out:write(string.format(fmt, ...))
  out:write("\n")
  out:flush()
end

local function field(tag, mask)
  local port = iop.ports[tag]
  if not port then return nil end
  for _, candidate in pairs(port.fields) do
    if candidate.mask == mask then return candidate end
  end
  return nil
end

local coin  = assert(field(":IN2", 0x0001), "Coin 1 unavailable")
local start = assert(field(":IN2", 0x0004), "1 Player Start unavailable")
local up    = assert(field(":IN0", 0x0001), "P1 Up unavailable")
local down  = assert(field(":IN0", 0x0002), "P1 Down unavailable")
local left  = assert(field(":IN0", 0x0004), "P1 Left unavailable")
local right = assert(field(":IN0", 0x0008), "P1 Right unavailable")
local shoot = assert(field(":IN0", 0x0010), "P1 Shoot unavailable")
local pass  = assert(field(":IN0", 0x0020), "P1 Pass unavailable")
local turbo = assert(field(":IN0", 0x0040), "P1 Turbo unavailable")

local function press(input, seconds)
  input:set_value(1)
  emu.wait(seconds)
  input:set_value(0)
end

local HZ = 54.5
local function frames(count)
  for _ = 1, count do emu.wait(1 / HZ) end
end

local regs = {}
for i = 0, 17 do regs[i] = 0 end
local regmap = {
  [0] = {[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,
         [8]=8,[9]=9,[10]=10,[11]=11,[12]=16,[13]=17,[14]=14,[15]=15},
  [1] = {[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,
         [8]=8,[9]=9,[10]=10,[11]=11,[12]=12,[13]=13,[14]=14,[15]=15},
}
local phase = "boot"
local blits = 0
local gfx_reads = 0

-- Optional CPU graphics-window load census. This is intentionally count-only:
-- logging every access would perturb and bloat the visual DMA oracle. Addresses
-- are TMS34010 bit addresses, matching wolf_mem's 0x02000000..0x06ffffff window.
if gfxcount_out then
  _G.nbahangt_predictive_gfxread_tap = sp:install_read_tap(
    0x02000000, 0x06ffffff, "nbahangt_predictive_gfxread",
    function(offset, data, mask)
      gfx_reads = gfx_reads + 1
      return data
    end)
  emu.register_frame_done(function()
    gfxcount_out:write(string.format(
      "GFXREAD phase=%s frame=%d reads=%d\n",
      phase, scr:frame_number(), gfx_reads))
    gfx_reads = 0
    if (scr:frame_number() % 50) == 0 then gfxcount_out:flush() end
  end)
end

-- Optional visual oracle for correlating gameplay pixels with the DMA ledger.
-- MAME owns the snapshot directory/name through its normal command-line
-- options; this hook only chooses deterministic gameplay frames.
if snap_every > 0 then
  emu.register_frame_done(function()
    local frame = scr:frame_number()
    local phase_selected = phase == "gameplay_exercise" or
                           (snap_ui and (phase == "coin_start" or
                                         phase == "selection"))
    if phase_selected and frame >= snap_min_frame and
       (frame % snap_every) == 0 then
      local ok = pcall(function() mach.video:snapshot() end)
      log("SNAP phase=%s frame=%d ok=%s", phase, frame, tostring(ok))
    end
  end)
end

_G.nbahangt_predictive_dma_tap = sp:install_write_tap(
  0x01A00000, 0x01A800FF, "nbahangt_predictive_dma",
  function(offset, data, mask)
    local bank = (regs[15] >> 5) & 1
    local regnum = regmap[bank][(offset >> 4) & 0xF]
    regs[regnum] = ((regs[regnum] & (~mask & 0xFFFF)) |
                    (data & mask)) & 0xFFFF
    if dgo_out and regnum == 1 and scr:frame_number() >= log_min_frame then
      local words = {}
      for i = 0, 17 do words[#words + 1] = string.format("%04X", regs[i]) end
      dgo_out:write(string.format(
        "DGO cycle=%d phase=%s frame=%d pc=%08X value=%04X data=%04X mask=%04X regs=%s\n",
        now_cycles(), phase, scr:frame_number(),
        mach.devices[":maincpu"].state["PC"].value,
        regs[1], data & 0xFFFF, mask & 0xFFFF, table.concat(words, " ")))
      dgo_out:flush()
    end
    if regnum == 1 and (regs[1] & 0x8000) ~= 0 then
      blits = blits + 1
      if scr:frame_number() >= log_min_frame then
        local words = {}
        for i = 0, 17 do words[#words + 1] = string.format("%04X", regs[i]) end
        log("BLIT phase=%s frame=%d n=%d pc=%08X regs=%s", phase,
            scr:frame_number(), blits,
            mach.devices[":maincpu"].state["PC"].value,
            table.concat(words, " "))
      end
    end
    return data
  end)

-- Optional palette-slot-2 oracle. Wolf palette addresses are bit addresses:
-- COLRAM + (entry * 16), so slot 2 occupies 0x01882000..0x01882fff.
-- This captures both complete replacements and the small nonzero-start updates
-- used by Hangtime's floor-reflection palette code without bloating the normal
-- predictive DMA ledger.
if pal2_out then
  _G.nbahangt_predictive_pal2_tap = sp:install_write_tap(
    0x01882000, 0x01882fff, "nbahangt_predictive_pal2",
    function(offset, data, mask)
      local entry = (offset >> 4) & 0x7fff
      pal2_out:write(string.format(
        "PAL2 phase=%s frame=%d pc=%08X entry=%04X data=%08X mask=%08X\n",
        phase, scr:frame_number(),
        mach.devices[":maincpu"].state["PC"].value,
        entry, data & 0xffffffff, mask & 0xffffffff))
      pal2_out:flush()
      return data
    end)
end

local function mark(name)
  phase = name
  log("PHASE %s frame=%d pc=%08X blits=%d", phase, scr:frame_number(),
      mach.devices[":maincpu"].state["PC"].value, blits)
end

local ok, err = pcall(function()
  mark("boot")
  emu.wait(10)

  -- Preserve several no-input UI/ball-wipe transitions before inserting coins.
  mark("attract_transitions")
  emu.wait(20)

  mark("coin_start")
  for _ = 1, 8 do
    press(coin, 0.10)
    emu.wait(0.12)
  end
  press(start, 0.50)
  frames(90)

  -- Exercise team/player selection aggressively but deterministically. Most
  -- screens accept Shoot/Block as the affirmative input; Start is repeated as
  -- a fallback, with direction changes to cover alternate selection handlers.
  mark("selection")
  for i = 1, 90 do
    if i % 9 == 1 then press(right, 1 / HZ) end
    if i % 13 == 2 then press(down, 1 / HZ) end
    if i % 5 == 0 then press(shoot, 1 / HZ) end
    if i % 17 == 0 then press(pass, 1 / HZ) end
    if i % 23 == 0 then press(start, 1 / HZ) end
    frames(2)
  end

  if ui_tail_frames > 0 then frames(ui_tail_frames) end

  if not stop_after_ui then
    -- Continue through any remaining versus/lineup screens, then exercise live
    -- player/ball handlers if gameplay has started.
    mark("gameplay_exercise")
    for i = 1, 900 do
      shoot:set_value((i % 12) < 2 and 1 or 0)
      pass:set_value((i % 29) == 3 and 1 or 0)
      turbo:set_value((i % 20) < 8 and 1 or 0)
      right:set_value((i % 120) < 45 and 1 or 0)
      left:set_value((i % 120) >= 75 and (i % 120) < 105 and 1 or 0)
      up:set_value((i % 97) < 12 and 1 or 0)
      down:set_value((i % 83) >= 60 and (i % 83) < 70 and 1 or 0)
      frames(1)
    end
    shoot:set_value(0); pass:set_value(0); turbo:set_value(0)
    right:set_value(0); left:set_value(0); up:set_value(0); down:set_value(0)
  end

  mark("done")
end)

if not ok then log("ERROR %s", tostring(err)) end
log("DONE frame=%d pc=%08X blits=%d", scr:frame_number(),
    mach.devices[":maincpu"].state["PC"].value, blits)
out:close()
if pal2_out then pal2_out:close() end
if gfxcount_out then gfxcount_out:close() end
if dgo_out then dgo_out:close() end
mach:exit()
