-- capture_umk3_from_state.lua -- load a saved MAME state (a specific UMK3
-- opponent, e.g. Motaro) and capture that fight's phase anchor + GO register
-- images, exactly the format tb_wolf_peak_fight_budget + the flip-replay gate
-- consume.  P1 is held invincible (energy full every frame) and P2 is NEVER
-- drained, so the fight sustains and the opponent keeps rendering.
--
-- Env: UMK3_STATE = state name to load (in -state_directory).
--      WOLF_MOTARO_PHASE_OUT = output path.
--      CAP_FRAMES = live frames to record after the fight is confirmed active.

local mach = manager.machine
local cpu  = assert(mach.devices[":maincpu"])
local sp   = assert(cpu.spaces["program"])
local scr  = assert(mach.screens[":screen"])

local out = assert(io.open(os.getenv("WOLF_MOTARO_PHASE_OUT") or "motaro_state_cap.txt", "w"))
local function log(f, ...) out:write(string.format(f, ...), "\n") out:flush() end

local STATE = assert(os.getenv("UMK3_STATE"), "UMK3_STATE required")
local CAP_FRAMES = tonumber(os.getenv("CAP_FRAMES") or "16")
local P1E, FULL = 0x1060A60, 0xA6
local CLK = 80000000.0

local function field(tag, mask)
  local p = mach.ioport.ports[tag]; if not p then return nil end
  for _, c in pairs(p.fields) do if c.mask == mask then return c end end
end
local p1r  = field(":IN0", 0x0008)
local p1hp = field(":IN0", 0x0010)
local p1lk = field(":IN1", 0x0002)

local HZ = 54.5
local function frames(n) for _ = 1, n do emu.wait(1 / HZ) end end
local function snap() pcall(function() mach.video:snapshot() end) end

-- ---- GO / DPYADR / VSBLNK taps (same decode as the flip-phase capture) ------
local regs = {} for i = 0, 17 do regs[i] = 0 end
local regmap = {
  [0] = {[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,
         [8]=8,[9]=9,[10]=10,[11]=11,[12]=16,[13]=17,[14]=14,[15]=15},
  [1] = {[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,
         [8]=8,[9]=9,[10]=10,[11]=11,[12]=12,[13]=13,[14]=14,[15]=15},
}
local cap_first, cap_last = -1, -2
local frame_blits, frame_pixels, frame_max_area = 0, 0, 0
local window_blits = 0
local pending = {}
local function emit(t, f, ...) pending[#pending+1] = { t=t, s=string.format(f, ...) } end
local function inwin() local f = scr:frame_number() return f >= cap_first and f <= cap_last end
local function st(n) local i = cpu.state[n] return i and i.value or 0 end

local vs_times = {}
emu.register_frame_done(function()
  local f = scr:frame_number()
  if f >= cap_first - 1 and f <= cap_last + 1 then
    vs_times[#vs_times+1] = { t = mach.time:as_double() + scr:time_until_vblank_start():as_double(), f = f }
  end
  frame_blits, frame_pixels, frame_max_area = 0, 0, 0
end, "state_cap_vs")

-- DPYADR only (base/row) -- keep it simple and matching the consumer
_G.scap_dpyadr = sp:install_write_tap(0xC00001E0, 0xC00001EF, "scap_dpyadr",
  function(off, data, mask)
    if inwin() then emit(mach.time:as_double(),
      "DPYADR %d %%d %04X %04X %08X", scr:frame_number(), data & 0xFFFF, mask & 0xFFFF, st("PC")) end
    return data
  end)

_G.scap_dma = sp:install_write_tap(0x01A00000, 0x01A800FF, "scap_dma",
  function(offset, data, mask)
    local bank = (regs[15] >> 5) & 1
    local rn = regmap[bank][(offset >> 4) & 0xF]
    regs[rn] = ((regs[rn] & (~mask & 0xFFFF)) | (data & mask)) & 0xFFFF
    if rn == 1 and (regs[1] & 0x8000) ~= 0 then
      local w = regs[6] & 0x3FF
      local h = regs[7] & 0x3FF
      local xs = regs[10] & 0xFFFF; if xs == 0 then xs = 0x100 end
      local ys = regs[11] & 0xFFFF; if ys == 0 then ys = 0x100 end
      local drawn = ((w << 8) // xs) * ((h << 8) // ys)
      frame_blits = frame_blits + 1
      frame_pixels = frame_pixels + drawn
      if w * h > frame_max_area then frame_max_area = w * h end
      if inwin() then
        window_blits = window_blits + 1
        emit(mach.time:as_double(), "BLIT %d %%d %04X %d %d %d",
             scr:frame_number(), regs[1], drawn, w, h)
        local words = {}
        for i = 0, 17 do words[#words+1] = string.format("%04X", regs[i]) end
        emit(mach.time:as_double(), "RBLIT %d %d %s %%d", window_blits, scr:frame_number(),
             table.concat(words, " "))
      end
    end
    return data
  end)

local ok, err = pcall(function()
  emu.wait(0.5)
  mach:load(STATE)
  emu.wait(0.5)
  log("LOADED state=%s frame=%d", STATE, scr:frame_number())
  snap()
  -- PURE OBSERVATION after load (memory writes right after a state load crashed
  -- MAME natively).  Let the fight run on its own; a round in progress keeps the
  -- opponent animating/blitting.  Light P1 taps only, well after the load settles.
  frames(40)
  snap()
  cap_first = scr:frame_number() + 2
  cap_last  = cap_first + CAP_FRAMES - 1
  log("ARM frame=%d..%d", cap_first, cap_last)
  snap()
  while scr:frame_number() <= cap_last + 1 do frames(1) end
  snap()
  log("CAP_DONE frame=%d max_seen=%d", scr:frame_number(), frame_max_area)
end)

-- epilogue: emit VS + buffered events in 80 MHz cycles from T0
table.sort(vs_times, function(a, b) return a.t < b.t end)
local vs = {}
for _, e in ipairs(vs_times) do if #vs == 0 or (e.t - vs[#vs].t) > 1e-9 then vs[#vs+1] = e end end
local t0 = vs[1] and vs[1].t or nil
log("GEOM width=%d height=%d refresh=%.9f period=%.12f scan_period=%.14f pixel_period=%.14f clk=%.1f",
    scr.width, scr.height, scr.refresh, scr.frame_period, scr.scan_period, scr.pixel_period, CLK)
if t0 then
  log("T0 abs=%.12f frame=%d nvs=%d", t0, vs[1].f, #vs)
  local lines = {}
  for _, e in ipairs(vs) do lines[#lines+1] = { t=e.t, s=string.format("VS %d %d", e.f, math.floor((e.t-t0)*CLK+0.5)) } end
  for _, e in ipairs(pending) do lines[#lines+1] = { t=e.t, s=string.format(e.s, math.floor((e.t-t0)*CLK+0.5)) } end
  table.sort(lines, function(a, b) return a.t < b.t end)
  for _, l in ipairs(lines) do out:write(l.s .. "\n") end
else
  log("ERROR no VSBLNK in window")
end
if not ok then log("ERROR %s", tostring(err)) end
log("NBLITS %d NVS %d window=%d..%d", window_blits, #vs, cap_first, cap_last)
log("DONE")
out:close()
mach:exit()
