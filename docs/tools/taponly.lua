local sp = manager.machine.devices[":maincpu"].spaces["program"]
local f = io.open("taponly.txt","w")
local w,h,total,nblits,nwrites = 0,0,0,0,0
local function dump() f:seek("set",0); f:write(string.format("nwrites=%d blits=%d blit_px=%d last_wh=%dx%d\n", nwrites,nblits,total,w,h)); f:flush() end
sp:install_write_tap(0x01a00000,0x01a800ff,"dma",function(off,data,mask)
  nwrites=nwrites+1
  local reg=(off>>4)&0xf
  if reg==0 and (data&0x8000)~=0 then total=total+w*h; nblits=nblits+1
  elseif reg==5 then w=data&0x3ff
  elseif reg==6 then h=data&0x3ff end
  if nwrites==1 or nwrites%50==0 then dump() end
  return data
end)
pcall(function() emu.add_machine_stop_notifier(dump) end)
