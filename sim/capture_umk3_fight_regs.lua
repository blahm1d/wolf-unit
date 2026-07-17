-- Capture full Wolf DMA register files for ten consecutive live-fight frames.
-- The navigation sequence matches mame-gospel/trace/audit_fight.lua.

local sp = manager.machine.devices[":maincpu"].spaces["program"]
local iop = manager.machine.ioport
local scr = manager.machine.screens[":screen"]
local out_path = os.getenv("UMK3_CAPTURE_OUT") or "umk3_fight_regs.txt"
local out = assert(io.open(out_path, "w"))

local function log(s)
  out:write(s)
  out:flush()
end

local function field(tag, mask)
  local port = iop.ports[tag]
  if not port then return nil end
  for _, candidate in pairs(port.fields) do
    if candidate.mask == mask then return candidate end
  end
  return nil
end

local function press(candidate, value)
  if candidate then candidate:set_value(value) end
end

local coin  = field(":IN2", 0x0001)
local start = field(":IN2", 0x0004)
local hp    = field(":IN0", 0x0010)
local right = field(":IN0", 0x0008)
local left  = field(":IN0", 0x0004)
local down  = field(":IN0", 0x0002)
local block = field(":IN0", 0x0020)
local hk    = field(":IN0", 0x0040)

local regs = {}
for i = 0, 17 do regs[i] = 0 end

local regmap = {
  [0] = {[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,[8]=8,[9]=9,
         [10]=10,[11]=11,[12]=16,[13]=17,[14]=14,[15]=15},
  [1] = {[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,[8]=8,[9]=9,
         [10]=10,[11]=11,[12]=12,[13]=13,[14]=14,[15]=15},
}

local capture_frame = nil
local blit_index = 0
_G.umk3_fight_dma_tap = sp:install_write_tap(
  0x01a00000, 0x01a800ff, "fightregcap",
  function(offset, data, mask)
    local regbank = (regs[15] >> 5) & 1
    local regnum = regmap[regbank][(offset >> 4) & 0xf]
    regs[regnum] = data & 0xffff
    if capture_frame and regnum == 1 and (data & 0x8000) ~= 0 then
      blit_index = blit_index + 1
      local words = {}
      for i = 0, 17 do words[#words + 1] = string.format("%04X", regs[i]) end
      log(string.format("BLIT %d %d %d %s\n", capture_frame,
        scr:frame_number(), blit_index, table.concat(words, " ")))
    end
    return data
  end)

local HZ = 54.5
local function frame()
  emu.wait(1 / HZ)
end

local ok, err = pcall(function()
  emu.wait(8)
  for _ = 1, 8 do
    press(coin, 1); emu.wait(0.1)
    press(coin, 0); emu.wait(0.15)
  end
  emu.wait(1)

  press(start, 1)
  for _ = 1, 27 do frame() end
  press(start, 0)
  for _ = 1, 90 do frame() end

  for i = 1, 25 do
    press(hp, 1); frame(); press(hp, 0)
    for _ = 1, 4 do frame() end
    if i == 5 then press(right, 1); frame(); press(right, 0) end
    if i == 10 then press(down, 1); frame(); press(down, 0) end
  end

  log(string.format("CAPTURE_BEGIN frame=%d\n", scr:frame_number()))
  for fight_frame = 1, 369 do
    local k = (fight_frame % 10) + 1
    press(hp, (k % 2 == 0) and 1 or 0)
    press(hk, (k == 3) and 1 or 0)
    press(right, (k == 1) and 1 or 0)
    press(left, (k == 5) and 1 or 0)
    press(down, (k == 6) and 1 or 0)
    press(block, (k == 8) and 1 or 0)

    if fight_frame >= 360 then
      capture_frame = fight_frame
      blit_index = 0
      log(string.format("FRAME_BEGIN %d %d\n", fight_frame, scr:frame_number()))
    end
    frame()
    if capture_frame then
      log(string.format("FRAME_END %d %d blits=%d\n", fight_frame,
        scr:frame_number(), blit_index))
      capture_frame = nil
    end
  end
  log("DONE\n")
end)

if not ok then log("ERROR " .. tostring(err) .. "\n") end
out:close()

