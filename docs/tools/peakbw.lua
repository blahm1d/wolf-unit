-- UMK3 blitter-bandwidth TIME SERIES (robust: per-second deltas, no frame bucketing).
-- exact decode: DMA_COMMAND=reg1(+bit15), WIDTH=reg6, HEIGHT=reg7, CONFIG=reg15. bpp=(cmd>>12)&7.
-- VRAM=16bpp -> write bytes = px*2. gfx read bytes = px*bpp/8 (bpp0 treated as 8).
local sp  = manager.machine.devices[":maincpu"].spaces["program"]
local iop = manager.machine.ioport
local f = io.open("peakbw.txt","w")
local function gf(tag,mask) local p=iop.ports[tag]; if not p then return nil end
  for _,x in pairs(p.fields) do if x.mask==mask then return x end end end
local coin=gf(":IN2",0x0001); local start=gf(":IN2",0x0004); local hp=gf(":IN0",0x0010)
local right=gf(":IN0",0x0008); local down=gf(":IN0",0x0002); local blk=gf(":IN0",0x0020)
local function press(fl,v) if fl then fl:set_value(v) end end

local reg={}; for i=0,17 do reg[i]=0 end
local rmap={
 [0]={[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,[8]=8,[9]=9,[10]=10,[11]=11,[12]=16,[13]=17,[14]=14,[15]=15},
 [1]={[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,[8]=8,[9]=9,[10]=10,[11]=11,[12]=12,[13]=13,[14]=14,[15]=15},
}
local t_blits,t_px,t_gfxB=0,0,0   -- running totals (gfxB = gfx read BYTES)
sp:install_write_tap(0x01a00000,0x01a800ff,"dma",function(off,data,mask)
  local offset=(off>>4)&0xf
  local regnum=rmap[(reg[15]>>5)&1][offset]
  reg[regnum]=data&0xffff
  if regnum==1 and (data&0x8000)~=0 then
    local cmd=data&0xffff
    local w=reg[6]&0x3ff; local h=reg[7]&0x3ff; local px=w*h
    local bpp=(cmd>>12)&7; if bpp==0 then bpp=8 end
    local fill=((cmd&0x0f)==0x0c)
    t_blits=t_blits+1; t_px=t_px+px
    if not fill then t_gfxB=t_gfxB+px*bpp/8 end
  end
  return data
end)

local lb,lpx,lg=0,0,0
-- 0.1s injection tick: keeps navigating menus AND keeps a fighter active in-fight
local function tick(k)
  press(hp,   (k%3==0) and 1 or 0)     -- confirm fighter / punch (NO start: it PAUSES the fight)
  press(down, (k==4)  and 1 or 0)      -- move cursor / crouch
  press(right,(k==7)  and 1 or 0)      -- move cursor / walk
  press(blk,  (k==9)  and 1 or 0)      -- block (harmless in menus)
  emu.wait(0.1)
end
pcall(function()
  emu.wait(6)
  for i=1,10 do press(coin,1); emu.wait(0.10); press(coin,0); emu.wait(0.12) end
  press(start,1); emu.wait(0.4); press(start,0); emu.wait(1)
  f:write("# t   blits/s   gfx_read   vram_write   TOTAL(gfx+vram+raster11)   px/s\n"); f:flush()
  for sec=1,80 do
    for k=1,10 do tick(k) end           -- 1 s of measurement, with continuous light injection
    local db=t_blits-lb; local dpx=t_px-lpx; local dg=t_gfxB-lg
    local vram=dpx*2                      -- 16bpp VRAM write bytes
    local total=(dg+vram)/1e6 + 11.1      -- + raster read ~11 MB/s (400x254x2x54.5)
    f:write(string.format("%3d  %7d  %6.1f MB/s  %6.1f MB/s   %6.1f MB/s   %d\n",
       sec, db, dg/1e6, vram/1e6, total, dpx))
    f:flush()
    lb=t_blits; lpx=t_px; lg=t_gfxB
  end
end)
