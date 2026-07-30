-- reach_umk3_motaro_cheat.lua -- reach the UMK3 Motaro fight via memory cheats.
--
-- The scripted-ladder approach could not survive to Motaro (CPU wins ~opponent
-- 3) and the 2P "winner-fights-Motaro" join never triggered.  This uses the
-- MAME cheat-DB addresses (cheat0279 umk3.xml) directly:
--   P1 energy @ 0x1060A60  -- held FULL every frame => P1 is invincible, so the
--                             1P ladder NEVER ends and WILL reach Motaro.
--   P2 energy @ 0x1061610  -- zeroed at each healthy round start => P1 auto-wins
--                             every round and advances up the ladder fast.
--
-- At each round start (P2 healthy, both fighters drawn) we snapshot AND save a
-- MAME state BEFORE zeroing P2, so every opponent -- Motaro included -- is
-- captured with both fighters alive.  Scene identity is snapshot-proven offline
-- (lessons_scene_identity_goldens); the Motaro state is then loaded to capture
-- his real GO/render load.  Core is UMK3 (matches umk3_gfx.hex); Motaro is a
-- sub-boss in both MK3 and UMK3, but the regression needs UMK3's gfx set.

local mach = manager.machine
local iop  = mach.ioport
local cpu  = assert(mach.devices[":maincpu"])
local sp   = assert(cpu.spaces["program"])
local scr  = assert(mach.screens[":screen"])

local out = assert(io.open(os.getenv("MOTARO_REACH_OUT") or "motaro_cheat.txt", "w"))
local function log(f, ...) out:write(string.format(f, ...), "\n") out:flush() end

local P1E = 0x1060A60
local P2E = 0x1061610
local FULL = 0xA6
local TARGET = tonumber(os.getenv("MOTARO_TARGET_WIN") or "43")
local CAPW = tonumber(os.getenv("MOTARO_CAP_FRAMES") or "16")
local CLK = 80000000.0
local capturing=false
local cap_first,cap_last=1<<30,-1
local window_blits=0
local pending={}
local vs_times={}
local function emitc(t,f,...) pending[#pending+1]={t=t,s=string.format(f,...)} end
local function inwin() local f=scr:frame_number() return f>=cap_first and f<=cap_last end
local function stv(n) local i=cpu.state[n] return i and i.value or 0 end
local treg={} for i=0,17 do treg[i]=0 end
local tregmap={[0]={[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,[8]=8,[9]=9,[10]=10,[11]=11,[12]=16,[13]=17,[14]=14,[15]=15},[1]={[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,[8]=8,[9]=9,[10]=10,[11]=11,[12]=12,[13]=13,[14]=14,[15]=15}}
_G.rc_dpyadr=sp:install_write_tap(0xC00001E0,0xC00001EF,"rc_dpyadr",function(off,data,mask) if inwin() then emitc(mach.time:as_double(),"DPYADR %d %%d %04X %04X %08X",scr:frame_number(),data&0xFFFF,mask&0xFFFF,stv("PC")) end return data end)
_G.rc_dma=sp:install_write_tap(0x01A00000,0x01A800FF,"rc_dma",function(offset,data,mask) local bank=(treg[15]>>5)&1 local rn=tregmap[bank][(offset>>4)&0xF] treg[rn]=((treg[rn]&(~mask&0xFFFF))|(data&mask))&0xFFFF if rn==1 and (treg[1]&0x8000)~=0 and inwin() then local w=treg[6]&0x3FF local h=treg[7]&0x3FF local xs=treg[10]&0xFFFF if xs==0 then xs=0x100 end local ys=treg[11]&0xFFFF if ys==0 then ys=0x100 end local drawn=((w<<8)//xs)*((h<<8)//ys) window_blits=window_blits+1 emitc(mach.time:as_double(),"BLIT %d %%d %04X %d %d %d",scr:frame_number(),treg[1],drawn,w,h) local words={} for i=0,17 do words[#words+1]=string.format("%04X",treg[i]) end emitc(mach.time:as_double(),"RBLIT %d %d %s %%d",window_blits,scr:frame_number(),table.concat(words," ")) end return data end)

local function field(tag, mask)
  local p = iop.ports[tag]; if not p then return nil end
  for _, c in pairs(p.fields) do if c.mask == mask then return c end end
  return nil
end
local coin1  = field(":IN2", 0x0001)
local start1 = field(":IN2", 0x0004)
local p1hp   = field(":IN0", 0x0010)
local p1lp   = field(":IN1", 0x0001)

local HZ = 54.5
local function frames(n) for _ = 1, n do emu.wait(1 / HZ) end end
local function press(inp, on, off) inp:set_value(1) frames(on or 2) inp:set_value(0) frames(off or 2) end

local function snap() pcall(function() mach.video:snapshot() end) end
local saves = 0
local function savestate(name)
  saves = saves + 1
  pcall(function() mach:save(name) end)
  log("SAVESTATE %s frame=%d", name, scr:frame_number())
end

local cheat_on = false
local wins = 0
local cooldown = 0       -- frames to wait after a KO before counting the next
local last_p2 = 0

-- Cheats + round detection run every frame.
emu.register_frame_done(function()
  if not cheat_on then return end
  -- P1 invincible.
  pcall(function() sp:write_u8(P1E, FULL) end)
  local p2 = 0
  pcall(function() p2 = sp:read_u8(P2E) end)
  local f = scr:frame_number()
  if cooldown > 0 then cooldown = cooldown - 1 end
  -- Round detection + auto-win runs only while NOT capturing. A healthy P2
  -- (round live, both fighters drawn) not just KO'd = a round start.
  if not capturing and p2 >= 0x60 and cooldown == 0 then
    wins = wins + 1
    snap()
    savestate(string.format("op%02d_f%06d", wins, f))
    log("ROUNDSTART win=%d frame=%d p2=%02X", wins, f, p2)
    if wins >= TARGET then
      -- reached the Motaro round: STOP draining, let the fight run, record GOs.
      capturing = true
      cap_first = f + 30      -- let the round-intro clear so the fight is live
      cap_last  = cap_first + CAPW - 1
      log("CAPTURE_ARM win=%d frame=%d cap=%d..%d", wins, f, cap_first, cap_last)
    else
      pcall(function() sp:write_u8(P2E, 0x00) end) -- auto-win this round
      cooldown = 40
    end
  end
  -- VS edges for the capture window (records during capture; P1 stays invincible
  -- via the write at the top, P2 is NOT drained so Motaro keeps fighting/blitting).
  if f >= cap_first - 1 and f <= cap_last + 1 then
    vs_times[#vs_times+1] = { t = mach.time:as_double() + scr:time_until_vblank_start():as_double(), f = f }
  end
  last_p2 = p2
end)

local ok, err = pcall(function()
  -- seeded CMOS -> clean attract; credit + 1P start
  frames(560)
  snap(); log("PHASE attract frame=%d", scr:frame_number())
  for _ = 1, 10 do press(coin1, 6, 8) end
  frames(20)
  press(start1, 8, 6)              -- 1-player game
  frames(120)
  snap(); log("PHASE mode frame=%d", scr:frame_number())
  -- pick P1 fighter (punch selects); also confirm/advance any destiny prompt
  press(p1lp, 5, 3); press(p1hp, 5, 3)
  frames(20)
  press(p1hp, 3, 3)               -- CHOOSE YOUR DESTINY: pick a tower
  frames(120)
  snap(); log("PHASE fight1 frame=%d", scr:frame_number())
  -- Enable cheats now; P1 invincible + auto-win drives the ladder to Motaro.
  cheat_on = true
  log("PHASE cheat_on frame=%d", scr:frame_number())
  -- run the ladder; occasionally tap start/HP to clear FINISH-HIM / continue /
  -- destiny prompts between matches so the ladder keeps advancing.
  local deadline = scr:frame_number() + 12000
  while scr:frame_number() < deadline do
    press(p1hp, 2, 2)             -- clear finish/continue prompts, harmless in-fight
    frames(20)
  end
end)

table.sort(vs_times,function(a,b) return a.t<b.t end)
local vs={} for _,e in ipairs(vs_times) do if #vs==0 or (e.t-vs[#vs].t)>1e-9 then vs[#vs+1]=e end end
local t0=vs[1] and vs[1].t or nil
if t0 then
  log("GEOM width=%d height=%d refresh=%.9f period=%.12f scan_period=%.14f pixel_period=%.14f clk=%.1f",scr.width,scr.height,scr.refresh,scr.frame_period,scr.scan_period,scr.pixel_period,CLK)
  log("T0 abs=%.12f frame=%d nvs=%d",t0,vs[1].f,#vs)
  local lines={}
  for _,e in ipairs(vs) do lines[#lines+1]={t=e.t,s=string.format("VS %d %d",e.f,math.floor((e.t-t0)*CLK+0.5))} end
  for _,e in ipairs(pending) do lines[#lines+1]={t=e.t,s=string.format(e.s,math.floor((e.t-t0)*CLK+0.5))} end
  table.sort(lines,function(a,b) return a.t<b.t end)
  for _,l in ipairs(lines) do out:write(l.s.."\n") end
end
if not ok then log("ERROR %s", tostring(err)) end
log("NBLITS %d NVS %d", window_blits, #vs)
log("DONE wins=%d saves=%d ok=%s", wins, saves, tostring(ok))
out:close()
mach:exit()
