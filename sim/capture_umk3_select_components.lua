-- Capture the DMA draw list for each fighter on the top row of UMK3's
-- character-select screen. Identical UI/background commands can then be
-- removed, leaving the fighter-specific idle-animation components.
local mach = manager.machine
local sp = mach.devices[":maincpu"].spaces["program"]
local iop = mach.ioport
local scr = mach.screens[":screen"]

local out = os.getenv("UMK3_SELECT_COMPONENT_OUT") or "umk3_select_components.txt"
local f = assert(io.open(out, "w"))
local function log(s) f:write(s) end

local function field(tag, mask)
  local port = iop.ports[tag]
  if not port then return nil end
  for _, candidate in pairs(port.fields) do
    if candidate.mask == mask then return candidate end
  end
  return nil
end

local coin = field(":IN2", 0x0001)
local start = field(":IN2", 0x0004)
local right = field(":IN0", 0x0008)
local function press(input, seconds)
  assert(input, "required input field is unavailable")
  input:set_value(1)
  emu.wait(seconds)
  input:set_value(0)
end

local reg = {}
for i = 0, 17 do reg[i] = 0 end
local rmap = {
  [0] = {[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,
         [8]=8,[9]=9,[10]=10,[11]=11,[12]=16,[13]=17,[14]=14,[15]=15},
  [1] = {[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,
         [8]=8,[9]=9,[10]=10,[11]=11,[12]=12,[13]=13,[14]=14,[15]=15},
}

local capturing = false
local fighter = ""
local sample = 0
local blit = 0

dmatap = sp:install_write_tap(0x01a00000, 0x01a800ff, "select_components",
  function(off, data, mask)
    local regnum = rmap[(reg[15] >> 5) & 1][(off >> 4) & 0xf]
    reg[regnum] = data & 0xffff
    if capturing and regnum == 1 and (data & 0x8000) ~= 0 then
      local cmd = data & 0xffff
      local src = ((reg[3] & 0xffff) << 16) | (reg[2] & 0xffff)
      blit = blit + 1
      log(string.format(
        "BL fighter=%s sample=%d frame=%d n=%d cmd=%04X src=%08X " ..
        "x=%d y=%d w=%d h=%d pal=%04X col=%02X lr=%04X xs=%04X ys=%04X " ..
        "clip=%d,%d,%d,%d skip=%d pre=%d post=%d xf=%d yf=%d\n",
        fighter, sample, scr:frame_number(), blit, cmd, src,
        reg[4] & 0x3ff, reg[5] & 0x1ff, reg[6] & 0x3ff, reg[7] & 0x3ff,
        reg[8] & 0xffff, reg[9] & 0xff, reg[0] & 0xffff,
        reg[10] & 0xffff, reg[11] & 0xffff,
        reg[16] & 0x3ff, reg[17] & 0x3ff, reg[12] & 0x1ff, reg[13] & 0x1ff,
        (cmd >> 7) & 1, (cmd >> 8) & 3, (cmd >> 10) & 3,
        (cmd >> 4) & 1, (cmd >> 5) & 1))
    end
    return data
  end)

local hz = 54.5
local function frames(n)
  for _ = 1, n do emu.wait(1 / hz) end
end

local function capture(name, count)
  fighter = name
  log(string.format("BEGIN fighter=%s frame=%d\n", name, scr:frame_number()))
  capturing = true
  for i = 1, count do
    sample = i
    blit = 0
    frames(1)
  end
  capturing = false
  log(string.format("END fighter=%s frame=%d\n", name, scr:frame_number()))
  f:flush()
end

local ok, err = pcall(function()
  emu.wait(8)
  for _ = 1, 8 do
    press(coin, 0.10)
    emu.wait(0.15)
  end
  emu.wait(1)
  press(start, 0.5)

  -- Mortal Kombat is the default mode. Its transition to character-select is
  -- timed; the independent audit pins the first full draw list at frame 728.
  frames(100)
  local names = {"kitana", "jade", "sindel", "jax", "nightwolf", "reptile", "scorpion"}
  for i, name in ipairs(names) do
    if i > 1 then
      press(right, 1 / hz)
      frames(2)
    end
    capture(name, 6)
  end
  log("DONE\n")
  f:flush()
end)

if not ok then
  log("ERROR " .. tostring(err) .. "\n")
  f:flush()
end
