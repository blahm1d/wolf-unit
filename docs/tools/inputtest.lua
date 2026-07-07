local iop = manager.machine.ioport
local f = io.open("inputtest.txt","w")
local function getfield(tag,mask)
  local p=iop.ports[tag]; if not p then return nil end
  for _,fld in pairs(p.fields) do if fld.mask==mask then return fld end end
  return nil
end
local IN2=iop.ports[":IN2"]
local coin=getfield(":IN2",0x0001); local start=getfield(":IN2",0x0004)
local function press(fld,v) if fld then fld:set_value(v) end end
local ok,err=pcall(function()
  emu.wait(12)
  local v0 = IN2:read()
  press(coin,1); emu.wait(0.1)
  local v1 = IN2:read(); press(coin,0)
  press(start,1); emu.wait(0.1)
  local v2 = IN2:read(); press(start,0)
  f:write(string.format("IN2 unpressed=%04X  coin_held=%04X (bit0->0?)  start_held=%04X (bit2->0?)\n", v0&0xffff, v1&0xffff, v2&0xffff))
  f:write(string.format("coin field=%s  start field=%s\n", tostring(coin~=nil), tostring(start~=nil)))
  f:flush()
end)
if not ok then f:write("ERR:"..tostring(err).."\n"); f:flush() end
