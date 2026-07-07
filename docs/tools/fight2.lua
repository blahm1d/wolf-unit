local sp  = manager.machine.devices[":maincpu"].spaces["program"]
local iop = manager.machine.ioport
local f = io.open("fight2.txt","w")
local function getfield(tag,mask)
  local p=iop.ports[tag]; if not p then return nil end
  for _,fld in pairs(p.fields) do if fld.mask==mask then return fld end end
  return nil
end
local coin=getfield(":IN2",0x0001); local start=getfield(":IN2",0x0004)
local hp=getfield(":IN0",0x0010);  local right=getfield(":IN0",0x0008)
local w,h,total,nblits,nwrites=0,0,0,0,0
sp:install_write_tap(0x01a00000,0x01a800ff,"dma",function(off,data,mask)
  nwrites=nwrites+1
  local reg=(off>>4)&0xf
  if reg==0 and (data&0x8000)~=0 then total=total+w*h; nblits=nblits+1
  elseif reg==5 then w=data&0x3ff elseif reg==6 then h=data&0x3ff end
  return data
end)
local function log(s) f:seek("set",0); f:write(string.format("%-16s nwrites=%d blits=%d px=%d\n",s,nwrites,nblits,total)); f:flush() end
local function press(fld,v) if fld then fld:set_value(v) end end
local ok,err = pcall(function()
  log("start"); emu.wait(12); log("post-boot")
  for i=1,12 do press(coin,1); emu.wait(0.10); press(coin,0); emu.wait(0.15) end
  log("post-coin")
  emu.wait(1); press(start,1); emu.wait(0.5); press(start,0); emu.wait(2.5); log("post-start")
  for i=1,60 do press(hp,1); emu.wait(0.06); press(hp,0); emu.wait(0.10)
    if i%12==0 then press(right,1); emu.wait(0.05); press(right,0) end end
  log("post-select")
  local maxf,maxbl=0,0
  for i=1,2500 do
    press(hp,(i%8<4) and 1 or 0)
    local b=total
    emu.wait(0.0183)
    local dp=total-b
    if dp>maxf then maxf=dp; maxbl=nblits end
    if i%100==0 then log("fight peak_px="..maxf) end
  end
  log("FINAL peak_frame_px="..maxf)
end)
if not ok then log("LUA_ERR:"..tostring(err)) end
