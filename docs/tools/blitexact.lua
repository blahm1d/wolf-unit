-- EXACT replication of MAME midtunit_v.cpp dma_w decode.
-- enum: DMA_LRSKIP=0, DMA_COMMAND=1, ... DMA_WIDTH=6, DMA_HEIGHT=7, ... DMA_CONFIG=15
local sp = manager.machine.devices[":maincpu"].spaces["program"]
local f = io.open("blitexact.txt","w")
local reg = {}; for i=0,17 do reg[i]=0 end
local rmap = {
  [0]={[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,[8]=8,[9]=9,[10]=10,[11]=11,[12]=16,[13]=17,[14]=14,[15]=15},
  [1]={[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,[8]=8,[9]=9,[10]=10,[11]=11,[12]=12,[13]=13,[14]=14,[15]=15},
}
local blits,total,lastw,lasth,blitpx = 0,0,0,0,0
local function dump(tag)
  f:seek("set",0)
  f:write(string.format("%-6s total_dmaw=%d BLITS=%d last_wh=%dx%d blit_px=%d\n", tag, total, blits, lastw, lasth, blitpx))
  f:flush()
end
sp:install_write_tap(0x01a00000,0x01a800ff,"dma",function(off,data,mask)
  total = total + 1
  local offset  = (off >> 4) & 0xf
  local regbank = (reg[15] >> 5) & 1          -- DMA_CONFIG = 15
  local regnum  = rmap[regbank][offset]
  reg[regnum]   = data & 0xffff               -- COMBINE (full 16-bit write)
  if     regnum == 6 then lastw = data & 0x3ff   -- DMA_WIDTH
  elseif regnum == 7 then lasth = data & 0x3ff   -- DMA_HEIGHT
  elseif regnum == 1 and (data & 0x8000) ~= 0 then  -- DMA_COMMAND + go-bit
    blits = blits + 1; blitpx = blitpx + lastw*lasth
  end
  if total % 2000 == 0 then dump("run") end
  return data
end)
pcall(function() emu.add_machine_stop_notifier(function() dump("FINAL") end) end)
