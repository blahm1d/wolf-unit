-- Capture character-select DMA commands with their original MAME time.
-- The timed replay uses this to test overlap between adjacent component blits.
local mach = manager.machine
local sp = mach.devices[":maincpu"].spaces["program"]
local iop = mach.ioport
local scr = mach.screens[":screen"]
local out = assert(io.open(os.getenv("UMK3_SELECT_TIMED_OUT") or "umk3_select_timed.txt", "w"))
local CYC, ASC = 50000000, 20000000000
local function nc()
  local t = mach.time
  return t.seconds * CYC + math.floor(t.attoseconds / ASC)
end
local function log(s) out:write(s); out:flush() end
local function field(tag, mask)
  local port = iop.ports[tag]
  if not port then return nil end
  for _, candidate in pairs(port.fields) do
    if candidate.mask == mask then return candidate end
  end
  return nil
end
local function press(input, seconds)
  assert(input, "required input field is unavailable")
  input:set_value(1); emu.wait(seconds); input:set_value(0)
end
local function frames(n)
  for _ = 1, n do emu.wait(1 / 54.5) end
end

local coin, start = field(":IN2", 0x0001), field(":IN2", 0x0004)
local right = field(":IN0", 0x0008)
local reg = {}; for i = 0, 17 do reg[i] = 0 end
local rmap = {
  [0] = {[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,[8]=8,[9]=9,[10]=10,[11]=11,[12]=16,[13]=17,[14]=14,[15]=15},
  [1] = {[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,[8]=8,[9]=9,[10]=10,[11]=11,[12]=12,[13]=13,[14]=14,[15]=15},
}
local fighter, sample, blit = "", 0, 0
local capturing = false
local tap = sp:install_write_tap(0x01a00000, 0x01a800ff, "select_timed",
  function(off, data, mask)
    local bank = (reg[15] >> 5) & 1
    local regnum = rmap[bank][(off >> 4) & 0xf]
    reg[regnum] = data & 0xffff
    if capturing and regnum == 1 and (data & 0x8000) ~= 0 then
      blit = blit + 1
      local words = {}
      for i = 0, 17 do words[#words + 1] = string.format("%04X", reg[i]) end
      log(string.format("TBLIT %d %d %d %s %s\n", nc(), scr:frame_number(), blit,
        fighter, table.concat(words, " ")))
    end
    return data
  end)

local function capture(name, count)
  fighter, capturing = name, true
  for i = 1, count do sample, blit = i, 0; frames(1) end
  capturing = false
end

local ok, err = pcall(function()
  emu.wait(8)
  for _ = 1, 8 do press(coin, 0.10); emu.wait(0.15) end
  emu.wait(1); press(start, 0.5); frames(100)
  local names = {"kitana", "jade", "sindel", "jax", "nightwolf", "reptile", "scorpion"}
  for i, name in ipairs(names) do
    if i > 1 then press(right, 1 / 54.5); frames(2) end
    capture(name, 6)
  end
  log(string.format("DONE total_time=%d\n", nc()))
end)
if not ok then log("ERROR " .. tostring(err) .. "\n") end
out:close()
