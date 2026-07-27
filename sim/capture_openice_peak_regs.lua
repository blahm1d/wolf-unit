-- Capture the twelve heaviest Open Ice display frames as complete Wolf DMA
-- register snapshots.  The game-specific workload is the perspective rink
-- emitted by CODE/HHD.ASM:do_rink and chained by CODE/HHC.ASM:DMAINT.

local sp = manager.machine.devices[":maincpu"].spaces["program"]
local iop = manager.machine.ioport
local scr = manager.machine.screens[":screen"]
local out_path = os.getenv("OPENICE_CAPTURE_OUT") or "openice_peak_regs.txt"
local out = assert(io.open(out_path, "w"))
local frame_edges = {}

emu.register_frame_done(function()
  frame_edges[scr:frame_number()] = manager.machine.time:as_double()
end, "openice_frame_edges")

local regs = {}
for i = 0, 17 do regs[i] = 0 end
local regmap = {
  [0] = {[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,[8]=8,[9]=9,
         [10]=10,[11]=11,[12]=16,[13]=17,[14]=14,[15]=15},
  [1] = {[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,[8]=8,[9]=9,
         [10]=10,[11]=11,[12]=12,[13]=13,[14]=14,[15]=15},
}

local enabled = false
local current_screen = -1
local frame_regs = {}
local frame_pixels = 0
local frame_rink_blits = 0
local frame_first_time = -1
local frame_last_time = -1
local candidates = {}
local rink_candidates = {}

local function retain_top(list, item, less)
  list[#list + 1] = item
  table.sort(list, less)
  while #list > 12 do table.remove(list) end
end

local function consider_frame()
  if not enabled or #frame_regs == 0 then return end
  local item = {
    score = frame_pixels,
    pixels = frame_pixels,
    rink = frame_rink_blits,
    screen = current_screen,
    first_time = frame_first_time,
    last_time = frame_last_time,
    regs = frame_regs,
  }
  retain_top(candidates, item, function(a, b)
    if a.score ~= b.score then return a.score > b.score end
    return a.screen < b.screen
  end)
  if item.rink > 0 then
    retain_top(rink_candidates, item, function(a, b)
      if a.rink ~= b.rink then return a.rink > b.rink end
      if a.pixels ~= b.pixels then return a.pixels > b.pixels end
      return a.screen < b.screen
    end)
  end
end

local function begin_screen(screen)
  if current_screen >= 0 and screen ~= current_screen then consider_frame() end
  current_screen = screen
  frame_regs = {}
  frame_pixels = 0
  frame_rink_blits = 0
  frame_first_time = -1
  frame_last_time = -1
end

_G.openice_peak_dma_tap = sp:install_write_tap(
  0x01a00000, 0x01a800ff, "openice_peak_regcap",
  function(offset, data, mask)
    local screen = scr:frame_number()
    if screen ~= current_screen then begin_screen(screen) end
    local regbank = (regs[15] >> 5) & 1
    local regnum = regmap[regbank][(offset >> 4) & 0xf]
    regs[regnum] = data & 0xffff
    if enabled and regnum == 1 and (data & 0x8000) ~= 0 then
      if #frame_regs == 0 then
        frame_first_time = manager.machine.time:as_double()
      end
      frame_last_time = manager.machine.time:as_double()
      local width = regs[6] & 0x3ff
      local height = regs[7] & 0x3ff
      local xstep = regs[10] & 0xffff
      local ystep = regs[11] & 0xffff
      if xstep == 0 then xstep = 0x100 end
      if ystep == 0 then ystep = 0x100 end
      local timer_pixels
      if xstep == 0x100 and ystep == 0x100 then
        timer_pixels = width * height
      else
        timer_pixels = ((width << 8) // xstep) * ((height << 8) // ystep)
      end
      frame_pixels = frame_pixels + timer_pixels
      -- HHD.ASM:do_rink emits command 0x8023 with an 860-pixel source
      -- strip. The DMA clip window selects the visible 400-pixel span.
      if (data & 0xffff) == 0x8023 and width == 860 and
         height >= 1 and height <= 4 then
        frame_rink_blits = frame_rink_blits + 1
      end
      local words = {}
      for i = 0, 17 do words[#words + 1] = string.format("%04X", regs[i]) end
      frame_regs[#frame_regs + 1] = {
        words = table.concat(words, " "),
        time = frame_last_time,
      }
    end
    return data
  end)

local ok, err = pcall(function()
  -- The prepared CMOS bypasses first-boot setup.  Unattended attract includes
  -- live rink demos, so no game-specific menu automation can contaminate the
  -- DMA workload being measured.
  emu.wait(4)
  enabled = true
  emu.wait(76)
  consider_frame()

  for rank, item in ipairs(candidates) do
    out:write(string.format(
      "CANDIDATE %d screen=%d pixels=%d rinkblits=%d blits=%d time=%.9f..%.9f phase=%.9f..%.9f\n",
      rank, item.screen, item.pixels, item.rink, #item.regs,
      item.first_time, item.last_time,
      item.first_time - item.screen * scr.frame_period,
      item.last_time - item.screen * scr.frame_period))
    out:write(string.format(
      "FRAME_EDGES %d prev=%s same=%s next=%s\n", item.screen,
      tostring(frame_edges[item.screen - 1]), tostring(frame_edges[item.screen]),
      tostring(frame_edges[item.screen + 1])))
    for index, entry in ipairs(item.regs) do
      out:write(string.format(
        "BLIT %d %d %d %s %d\n", rank, item.screen, index, entry.words,
        math.floor((entry.time - item.first_time) * 80000000 + 0.5)))
    end
  end
  for rank, item in ipairs(rink_candidates) do
    local trace_rank = 100 + rank
    out:write(string.format(
      "RINK_CANDIDATE %d screen=%d pixels=%d rinkblits=%d blits=%d time=%.9f..%.9f phase=%.9f..%.9f\n",
      trace_rank, item.screen, item.pixels, item.rink, #item.regs,
      item.first_time, item.last_time,
      item.first_time - item.screen * scr.frame_period,
      item.last_time - item.screen * scr.frame_period))
    out:write(string.format(
      "FRAME_EDGES %d prev=%s same=%s next=%s\n", item.screen,
      tostring(frame_edges[item.screen - 1]), tostring(frame_edges[item.screen]),
      tostring(frame_edges[item.screen + 1])))
    for index, entry in ipairs(item.regs) do
      out:write(string.format(
        "BLIT %d %d %d %s %d\n", trace_rank, item.screen, index, entry.words,
        math.floor((entry.time - item.first_time) * 80000000 + 0.5)))
    end
  end
  out:write("DONE\n")
end)

if not ok then out:write("ERROR " .. tostring(err) .. "\n") end
out:close()
