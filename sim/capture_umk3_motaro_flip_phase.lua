-- capture_umk3_motaro_flip_phase.lua -- THE MOTARO PHASE ANCHOR.
--
-- Combines two proven scripts into one run:
--   * navigation: sim/capture_umk3_stress_scenes.lua (motaro mode) -- coins,
--     2P start, Kombat Kode 969-141 "Winner Fights Motaro", scripted attacks
--     until the Motaro fight is live.  Input choreography is verbatim.
--   * phase anchor: sim/capture_openice_flip_phase.lua -- exact VSBLNK edges
--     (screen:time_until_vblank_start), every DPYADR/DPYSTRT/DPYCTL write, and
--     every DMA GO, all in 80 MHz cycles from T0 = first VSBLNK in the window.
--
-- Additions over both parents:
--   * RBLIT lines: the FULL 18-word register image of every GO in the capture
--     window WITH its 80 MHz cycle stamp -- convertible to the peak-regs BLIT
--     format (+ capture-cycle field) for tb_wolf_peak_fight_budget EXACT_REPLAY,
--     so the render_busy shape can be replayed from the SAME frames the phase
--     anchor describes.
--   * scene identity (lessons_scene_identity_goldens): snapshots at every phase
--     mark AND at capture arm/disarm; per-frame FRAME totals from the versus
--     screen onward act as the per-second event timeline that exposes a GC'd
--     tap (lessons_mame_tap_gc; every tap is anchored in _G).
--
-- Output: one file, WOLF_MOTARO_PHASE_OUT.  GEOM/T0/VS/DPYADR/DPYSTRT/DPYCTL/
-- BLIT lines match the openice flip-phase format; RBLIT/FRAME/PHASE lines are
-- the additions.  DONE terminates a healthy run.

local mach = manager.machine
local iop  = mach.ioport
local cpu  = assert(mach.devices[":maincpu"])
local sp   = assert(cpu.spaces["program"])
local scr  = assert(mach.screens[":screen"])

local out_path  = assert(os.getenv("WOLF_MOTARO_PHASE_OUT"),
                         "WOLF_MOTARO_PHASE_OUT is required")
local cap_frames = tonumber(os.getenv("WOLF_MOTARO_PHASE_FRAMES") or "12")
local out = assert(io.open(out_path, "w"))

local CLK = 80000000.0   -- DUT / bench clock (wolf_top.sv)

local function log(fmt, ...)
  out:write(string.format(fmt, ...), "\n")
  out:flush()
end

-- ---------------------------------------------------------------- inputs ----
local function field(tag, mask)
  local port = assert(iop.ports[tag], "missing port " .. tag)
  for _, candidate in pairs(port.fields) do
    if candidate.mask == mask then return candidate end
  end
  error(string.format("missing input %s/%08X", tag, mask))
end

local coin1  = field(":IN2", 0x0001)
local coin2  = field(":IN2", 0x0002)
local start1 = field(":IN2", 0x0004)
local start2 = field(":IN2", 0x0020)
local p1u    = field(":IN0", 0x0001)
local p1d    = field(":IN0", 0x0002)
local p1l    = field(":IN0", 0x0004)
local p1r    = field(":IN0", 0x0008)
local p1hp   = field(":IN0", 0x0010)
local p1blk  = field(":IN0", 0x0020)
local p1hk   = field(":IN0", 0x0040)
local p1lp   = field(":IN1", 0x0001)
local p1lk   = field(":IN1", 0x0002)
local p1run  = field(":IN1", 0x0004)
local p2u    = field(":IN0", 0x0100)
local p2hp   = field(":IN0", 0x1000)
local p2l    = field(":IN0", 0x0400)
local p2blk  = field(":IN0", 0x2000)
local p2lp   = field(":IN1", 0x0010)
local p2lk   = field(":IN1", 0x0020)

local HZ = 54.5
local function frames(n)
  for _ = 1, n do emu.wait(1 / HZ) end
end
local function press(input, on_frames, off_frames)
  input:set_value(1)
  frames(on_frames or 2)
  input:set_value(0)
  frames(off_frames or 2)
end
local function presses(input, count)
  for _ = 1, count do press(input, 2, 2) end
end

-- ------------------------------------------------------------- phase state --
local phase = "boot"
local telemetry = false        -- FRAME totals on (from versus onward)
local cap_first, cap_last = -1, -2   -- phase-anchor window (inclusive frames)
local frame_blits, frame_pixels = 0, 0
local total_blits, window_blits = 0, 0
local live_consec = 0          -- consecutive frames with >= LIVE_BLITS GOs
local LIVE_BLITS = 20

local function phase_mark(name)
  phase = name
  log("PHASE name=%s frame=%d pc=%08X total_blits=%d", name,
      scr:frame_number(), cpu.state["PC"].value, total_blits)
  pcall(function() mach.video:snapshot() end)
end

-- ---------------------------------------------------- pending event buffer --
-- Everything time-stamped is buffered with its ABSOLUTE machine time and
-- rendered to 80 MHz cycles from T0 in the epilogue (openice pattern).
local pending = {}
local function emit(t_abs, fmt, ...)
  pending[#pending + 1] = { t = t_abs, s = string.format(fmt, ...) }
end
local function in_window()
  local f = scr:frame_number()
  return f >= cap_first and f <= cap_last
end

local function st(n) local i = cpu.state[n] return i and i.value or 0 end

-- ---------------------------------------------------------------- VSBLNK ----
local vs_times = {}
emu.register_frame_done(function()
  local f = scr:frame_number()
  if f >= cap_first - 1 and f <= cap_last + 1 then
    local now = mach.time:as_double()
    local tv  = scr:time_until_vblank_start():as_double()
    vs_times[#vs_times + 1] = { t = now + tv, f = f }
  end
  if telemetry then
    log("FRAME phase=%s frame=%d blits=%d pixels=%d", phase, f,
        frame_blits, frame_pixels)
  end
  if frame_blits >= LIVE_BLITS then
    live_consec = live_consec + 1
  else
    live_consec = 0
  end
  frame_blits, frame_pixels = 0, 0
end, "motaro_flipphase_vs")

-- ------------------------------------------------------------ DPY writes ----
local function wtap(base, name)
  return sp:install_write_tap(base, base + 0x0F, "motaro_fp_" .. name,
    function(off, data, mask)
      if in_window() then
        emit(mach.time:as_double(), "%s %d %%d %04X %04X %08X",
             name, scr:frame_number(), data & 0xFFFF, mask & 0xFFFF, st("PC"))
      end
      return data
    end)
end
_G.mo_fp_dpyadr  = wtap(0xC00001E0, "DPYADR")
_G.mo_fp_dpystrt = wtap(0xC0000090, "DPYSTRT")
_G.mo_fp_dpyctl  = wtap(0xC0000080, "DPYCTL")

-- ----------------------------------------------------------- DMA GO taps ----
local regs = {}
for i = 0, 17 do regs[i] = 0 end
local regmap = {
  [0] = {[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,
         [8]=8,[9]=9,[10]=10,[11]=11,[12]=16,[13]=17,[14]=14,[15]=15},
  [1] = {[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,
         [8]=8,[9]=9,[10]=10,[11]=11,[12]=12,[13]=13,[14]=14,[15]=15},
}
_G.mo_fp_dma = sp:install_write_tap(
  0x01A00000, 0x01A800FF, "motaro_fp_dma",
  function(offset, data, mask)
    local bank = (regs[15] >> 5) & 1
    local regnum = regmap[bank][(offset >> 4) & 0xF]
    regs[regnum] = ((regs[regnum] & (~mask & 0xFFFF)) |
                    (data & mask)) & 0xFFFF
    if regnum == 1 and (regs[1] & 0x8000) ~= 0 then
      local width  = regs[6] & 0x3FF
      local height = regs[7] & 0x3FF
      local xstep  = regs[10] & 0xFFFF
      local ystep  = regs[11] & 0xFFFF
      if xstep == 0 then xstep = 0x100 end
      if ystep == 0 then ystep = 0x100 end
      local drawn = ((width << 8) // xstep) * ((height << 8) // ystep)
      frame_blits  = frame_blits + 1
      frame_pixels = frame_pixels + drawn
      total_blits  = total_blits + 1
      if in_window() then
        window_blits = window_blits + 1
        local f = scr:frame_number()
        emit(mach.time:as_double(), "BLIT %d %%d %04X %d %d %d",
             f, regs[1], drawn, width, height)
        local words = {}
        for i = 0, 17 do words[#words + 1] = string.format("%04X", regs[i]) end
        emit(mach.time:as_double(), "RBLIT %d %d %s %%d",
             window_blits, f, table.concat(words, " "))
      end
    end
    return data
  end)

-- ------------------------------------------------------------- navigation ---
local function set_code_digit(button, up, value)
  if value <= 5 then
    presses(button, value)
  else
    up:set_value(1)
    presses(button, 10 - value)
    up:set_value(0)
  end
end

local function enter_code(p1a, p1b, p1c, p2a, p2b, p2c)
  set_code_digit(p1lp,  p1u, p1a)
  set_code_digit(p1blk, p1u, p1b)
  set_code_digit(p1lk,  p1u, p1c)
  set_code_digit(p2lp,  p2u, p2a)
  set_code_digit(p2blk, p2u, p2b)
  set_code_digit(p2lk,  p2u, p2c)
end

local function attack_cycles(count)
  for _ = 1, count do
    p1r:set_value(1)
    p2l:set_value(1)
    frames(8)
    p1r:set_value(0)
    p2l:set_value(0)
    press(p1hp, 2, 1)
    press(p1hk, 2, 1)
    p1d:set_value(1)
    p1hp:set_value(1)
    frames(3)
    p1hp:set_value(0)
    p1d:set_value(0)
    frames(1)
  end
  p1r:set_value(0)
end

local function select_two_players()
  emu.wait(8)
  for _ = 1, 8 do press(coin1, 6, 8) end
  press(coin2, 6, 8)
  frames(55)
  press(start1, 27, 8)
  frames(100)
  press(start2, 8, 8)
  frames(30)
  press(p1hp, 5, 3)
  press(p1lp, 5, 3)
  press(p2hp, 5, 3)
  press(p2lp, 5, 3)
  press(start1, 3, 3)
  press(start2, 3, 3)
  frames(100)
end

log("GEOM width=%d height=%d refresh=%.9f period=%.12f scan_period=%.14f pixel_period=%.14f clk=%.1f",
    scr.width, scr.height, scr.refresh, scr.frame_period, scr.scan_period,
    scr.pixel_period, CLK)

local ok, err = pcall(function()
  select_two_players()
  telemetry = true
  phase_mark("kode_969_141")
  enter_code(9, 6, 9, 1, 4, 1)
  phase_mark("versus_to_round1")
  frames(360)
  phase_mark("round1_attack")
  -- CONDITION-BASED ARMING.  Two frame-count-based cuts both missed:
  -- v1 armed after the fight ended (attract bio, snapshot-proven) and v2
  -- armed inside the round-intro freeze (timer 99, zero blits -- the Wolf
  -- framebuffer is persistent, a static screen simply does not blit).
  -- Arm only after the fight is DEMONSTRABLY live: >= LIVE_BLITS GOs per
  -- frame for 5 consecutive frames, while the attack choreography runs.
  live_consec = 0
  local armed_deadline = scr:frame_number() + 1200
  while live_consec < 5 and scr:frame_number() < armed_deadline do
    attack_cycles(1)
  end
  cap_first = scr:frame_number() + 2
  cap_last  = cap_first + cap_frames - 1
  phase_mark("fight_phase_capture_armed")
  attack_cycles(30)                       -- keep sprites heavy through the window
  while scr:frame_number() <= cap_last + 1 do frames(2) end
  phase_mark("fight_phase_capture_done")
  -- Continue the original Motaro navigation for the snapshot record (does the
  -- 969-141 flow ever reach Motaro under scripted play?) -- informational.
  attack_cycles(110)
  frames(360)
  phase_mark("motaro_window")
  frames(240)
end)

-- --------------------------------------------------------------- epilogue ---
table.sort(vs_times, function(a, b) return a.t < b.t end)
local vs = {}
for _, e in ipairs(vs_times) do
  if #vs == 0 or (e.t - vs[#vs].t) > 1e-9 then vs[#vs + 1] = e end
end
local t0 = vs[1] and vs[1].t or nil

if t0 == nil then
  log("ERROR no VSBLNK edge captured (cap_first=%d cap_last=%d frame=%d)",
      cap_first, cap_last, scr:frame_number())
else
  log("T0 abs=%.12f frame=%d nvs=%d", t0, vs[1].f, #vs)
  local lines = {}
  for _, e in ipairs(vs) do
    lines[#lines + 1] = { t = e.t,
      s = string.format("VS %d %d", e.f, math.floor((e.t - t0) * CLK + 0.5)) }
  end
  for _, e in ipairs(pending) do
    lines[#lines + 1] = { t = e.t,
      s = string.format(e.s, math.floor((e.t - t0) * CLK + 0.5)) }
  end
  table.sort(lines, function(a, b) return a.t < b.t end)
  for _, l in ipairs(lines) do out:write(l.s .. "\n") end
end

if not ok then log("ERROR %s", tostring(err)) end
log("NBLITS %d NVS %d window=%d..%d ok=%s err=%s",
    window_blits, #vs, cap_first, cap_last, tostring(ok), tostring(err))
log("DONE")
out:close()
mach:exit()
