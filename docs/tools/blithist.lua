local sp = manager.machine.devices[":maincpu"].spaces["program"]
local f = io.open("blithist.txt","w")
local hist = {}   -- writes per decoded reg (0..15)
local reg0samples = {}
local reg0bit15 = 0
local nwrites = 0
for i=0,15 do hist[i]=0 end
sp:install_write_tap(0x01a00000,0x01a800ff,"dma",function(off,data,mask)
  nwrites=nwrites+1
  local reg=(off>>4)&0xf
  hist[reg]=hist[reg]+1
  if reg==0 then
    if (data & 0x8000)~=0 then reg0bit15=reg0bit15+1 end
    if #reg0samples < 20 then reg0samples[#reg0samples+1]=string.format("%04X@%08X", data&0xffff, off) end
  end
  if nwrites%2000==0 or nwrites==1 then
    f:seek("set",0)
    local s="nwrites="..nwrites.." reg0_bit15="..reg0bit15.."\n"
    for i=0,15 do s=s.."  reg["..i.."]="..hist[i].."\n" end
    s=s.."  reg0 samples: "..table.concat(reg0samples,", ").."\n"
    f:write(s); f:flush()
  end
  return data
end)
