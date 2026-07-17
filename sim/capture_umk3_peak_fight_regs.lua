-- Capture the full DMA register files for the twelve heaviest frames.
-- UMK3_CAPTURE_MODE=fight uses the fightpeak input sequence; attract records
-- the unattended story, biography, and demo cycle. UMK3_CAPTURE_FILTER=char
-- keeps only frames issuing Wolf's digitized-character command (low byte 42).

local sp = manager.machine.devices[":maincpu"].spaces["program"]
local iop = manager.machine.ioport
local scr = manager.machine.screens[":screen"]
local out_path = os.getenv("UMK3_CAPTURE_OUT") or "umk3_peak_fight_regs.txt"
local capture_mode = os.getenv("UMK3_CAPTURE_MODE") or "fight"
local capture_filter = os.getenv("UMK3_CAPTURE_FILTER") or "all"
local large_threshold = tonumber(os.getenv("UMK3_CAPTURE_LARGE_MIN")) or 4096
local snapshot_screens = {}
for token in string.gmatch(os.getenv("UMK3_CAPTURE_SNAPSHOT_SCREENS") or "", "[^,]+") do
  snapshot_screens[tonumber(token)] = true
end
local out = assert(io.open(out_path, "w"))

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
local p1hp  = field(":IN0", 0x0010)
local p1r   = field(":IN0", 0x0008)
local p1l   = field(":IN0", 0x0004)
local p1d   = field(":IN0", 0x0002)
local p1u   = field(":IN0", 0x0001)
local p1blk = field(":IN0", 0x0020)
local p1hk  = field(":IN0", 0x0040)
local p1lp  = field(":IN1", 0x0001)
local p1lk  = field(":IN1", 0x0002)
local p1run = field(":IN1", 0x0004)
local p2hp  = field(":IN0", 0x1000)
local p2r   = field(":IN0", 0x0800)
local p2l   = field(":IN0", 0x0400)
local p2d   = field(":IN0", 0x0200)
local p2blk = field(":IN0", 0x2000)
local p2hk  = field(":IN0", 0x4000)
local p2lp  = field(":IN1", 0x0010)
local p2lk  = field(":IN1", 0x0020)

local all_inputs = {p1hp,p1r,p1l,p1d,p1u,p1blk,p1hk,p1lp,p1lk,p1run,
                    p2hp,p2r,p2l,p2d,p2blk,p2hk,p2lp,p2lk}
local function all_off()
  for _, candidate in ipairs(all_inputs) do press(candidate, 0) end
end

local regs = {}
for i = 0, 17 do regs[i] = 0 end
local regmap = {
  [0] = {[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,[8]=8,[9]=9,
         [10]=10,[11]=11,[12]=16,[13]=17,[14]=14,[15]=15},
  [1] = {[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,[8]=8,[9]=9,
         [10]=10,[11]=11,[12]=12,[13]=13,[14]=14,[15]=15},
}

local enabled = false
local frame_regs = {}
local frame_pixels = 0
local frame_gfx_bits = 0
local frame_char_blits = 0
local frame_max_gfx_area = 0
local candidates = {}

_G.umk3_peak_dma_tap = sp:install_write_tap(
  0x01a00000, 0x01a800ff, "peakfightregcap",
  function(offset, data, mask)
    local regbank = (regs[15] >> 5) & 1
    local regnum = regmap[regbank][(offset >> 4) & 0xf]
    regs[regnum] = data & 0xffff
    if enabled and regnum == 1 and (data & 0x8000) ~= 0 then
      local cmd = data & 0xffff
      if (cmd & 0xff) == 0x42 then frame_char_blits = frame_char_blits + 1 end
      local width = regs[6] & 0x3ff
      local height = regs[7] & 0x3ff
      local source_pixels = width * height
      local bpp = (cmd >> 12) & 7
      if bpp == 0 then bpp = 8 end
      local xstep = regs[10] & 0xffff
      local ystep = regs[11] & 0xffff
      if xstep == 0 then xstep = 0x100 end
      if ystep == 0 then ystep = 0x100 end
      local timer_pixels
      if xstep == 0x100 and ystep == 0x100 then
        timer_pixels = source_pixels
      else
        timer_pixels = ((width << 8) // xstep) * ((height << 8) // ystep)
      end
      frame_pixels = frame_pixels + timer_pixels
      if (cmd & 0x0f) ~= 0x0c then
        frame_gfx_bits = frame_gfx_bits + source_pixels * bpp
        if source_pixels > frame_max_gfx_area then frame_max_gfx_area = source_pixels end
      end

      local words = {}
      for i = 0, 17 do words[#words + 1] = string.format("%04X", regs[i]) end
      frame_regs[#frame_regs + 1] = table.concat(words, " ")
    end
    return data
  end)

local function consider_frame()
  if not enabled or #frame_regs == 0 then return end
  if capture_filter == "char" and frame_char_blits == 0 then return end
  if capture_filter == "large" and frame_max_gfx_area < large_threshold then return end
  if snapshot_screens[scr:frame_number()] then
    pcall(function() manager.machine.video:snapshot() end)
  end
  local item = {
    score = (capture_filter == "large") and frame_max_gfx_area or frame_pixels,
    pixels = frame_pixels,
    gfx_bits = frame_gfx_bits,
    char_blits = frame_char_blits,
    max_gfx_area = frame_max_gfx_area,
    screen = scr:frame_number(),
    regs = frame_regs,
  }
  candidates[#candidates + 1] = item
  table.sort(candidates, function(a, b) return a.score > b.score end)
  while #candidates > 12 do table.remove(candidates) end
end

local HZ = 54.5
local function frame()
  frame_regs = {}
  frame_pixels = 0
  frame_gfx_bits = 0
  frame_char_blits = 0
  frame_max_gfx_area = 0
  emu.wait(1 / HZ)
  consider_frame()
end
local function frames(count)
  for _ = 1, count do frame() end
end

local ok, err = pcall(function()
  frames(200)
  if capture_mode == "attract" then
    enabled = true
    frames(4000)
  else
    for _ = 1, 8 do press(coin, 1); frames(6); press(coin, 0); frames(8) end
  press(start, 1); frames(27); press(start, 0); frames(90)
  for i = 1, 28 do
    press(p1hp, 1); press(p2hp, 1); frames(3)
    press(p1hp, 0); press(p2hp, 0); frames(4)
    if i == 8 then
      press(p1r, 1); press(p2l, 1); frames(3)
      press(p1r, 0); press(p2l, 0)
    end
  end
  frames(160)

  enabled = true
  for _ = 1, 40 do
    press(p1r, 1); press(p2l, 1); frames(8); press(p1r, 0); press(p2l, 0)
    press(p1l, 1); frames(2); press(p1l, 0)
    press(p1r, 1); frames(2); press(p1r, 0)
    press(p1hp, 1); frames(3); press(p1hp, 0)
    press(p2r, 1); frames(2); press(p2r, 0)
    press(p2l, 1); frames(2); press(p2l, 0)
    press(p2hp, 1); frames(3); press(p2hp, 0)
    press(p1d, 1); press(p1hp, 1); press(p2d, 1); press(p2hp, 1); frames(5)
    press(p1d, 0); press(p1hp, 0); press(p2d, 0); press(p2hp, 0)
    press(p1hk, 1); press(p2hk, 1); frames(5); press(p1hk, 0); press(p2hk, 0)
    press(p1u, 1); frames(3); press(p1u, 0)
    press(p1hk, 1); frames(4); press(p1hk, 0)
    all_off(); frames(4)
  end
  end

  for rank, item in ipairs(candidates) do
    out:write(string.format("CANDIDATE %d screen=%d pixels=%d gfxbits=%d charblits=%d maxgfx=%d blits=%d\n",
      rank, item.screen, item.pixels, item.gfx_bits, item.char_blits,
      item.max_gfx_area, #item.regs))
    for index, words in ipairs(item.regs) do
      out:write(string.format("BLIT %d %d %d %s\n", rank, item.screen, index, words))
    end
  end
  out:write("DONE\n")
end)

if not ok then out:write("ERROR " .. tostring(err) .. "\n") end
out:close()
