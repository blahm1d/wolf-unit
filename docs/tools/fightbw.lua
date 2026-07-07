-- UMK3 SUSTAINED FIGHT bandwidth. Adaptive START nudge: press START only when blitting has
-- stalled (begins round / unpauses); stop once the fight is running (avoids mid-fight pause).
local sp = manager.machine.devices[":maincpu"].spaces["program"]
local iop = manager.machine.ioport
local f = io.open("fightbw.txt","w")
local function gf(t,m) local p=iop.ports[t]; if not p then return nil end
  for _,x in pairs(p.fields) do if x.mask==m then return x end end end
local coin=gf(":IN2",0x0001); local start=gf(":IN2",0x0004)
local hp=gf(":IN0",0x0010); local right=gf(":IN0",0x0008); local left=gf(":IN0",0x0004); local down=gf(":IN0",0x0002)
local function pr(fl,v) if fl then fl:set_value(v) end end
local reg={}; for i=0,17 do reg[i]=0 end
local rmap={
 [0]={[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,[8]=8,[9]=9,[10]=10,[11]=11,[12]=16,[13]=17,[14]=14,[15]=15},
 [1]={[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,[8]=8,[9]=9,[10]=10,[11]=11,[12]=12,[13]=13,[14]=14,[15]=15}}
local t_blits,t_px,t_gfxB=0,0,0
sp:install_write_tap(0x01a00000,0x01a800ff,"dma",function(off,data,mask)
  local rn=rmap[(reg[15]>>5)&1][(off>>4)&0xf]; reg[rn]=data&0xffff
  if rn==1 and (data&0x8000)~=0 then
    local w=reg[6]&0x3ff; local h=reg[7]&0x3ff; local px=w*h
    local bpp=(data>>12)&7; if bpp==0 then bpp=8 end
    if (data&0x0f)~=0x0c then t_gfxB=t_gfxB+px*bpp/8 end
    t_blits=t_blits+1; t_px=t_px+px
  end
  return data
end)
local lpx,lg=0,0
pcall(function()
  emu.wait(6)
  for i=1,10 do pr(coin,1); emu.wait(0.1); pr(coin,0); emu.wait(0.1) end
  pr(start,1); emu.wait(0.3); pr(start,0); emu.wait(1)   -- start game -> character select
  f:write("# s blits/s gfx_MBs vram_MBs TOTAL_MBs px/s  note\n"); f:flush()
  for s=1,70 do
    for k=1,10 do   -- 1 s of fighting/navigation
      pr(hp,(k%2==0) and 1 or 0)          -- confirm / punch, 5x/s
      pr(down,(k==3) and 1 or 0); pr(right,(k==6) and 1 or 0); pr(left,(k==9) and 1 or 0)
      emu.wait(0.1)
    end
    local dpx=t_px-lpx; local dg=t_gfxB-lg
    local note=""
    if s>5 and dpx<800000 then          -- stalled (menu confirm / PUSH START / pause): nudge START once
      pr(start,1); emu.wait(0.12); pr(start,0); note="[start-nudge]"
    end
    local vram=dpx*2; local total=(dg+vram)/1e6+11.1
    f:write(string.format("%3d %7d %6.1f %6.1f %7.1f %d %s\n",s,t_blits,dg/1e6,vram/1e6,total,dpx,note)); f:flush()
    lpx=t_px; lg=t_gfxB
  end
end)
