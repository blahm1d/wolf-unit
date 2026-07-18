-- Capture every Wolf DMA GO and frame boundary around the attract montage ->
-- biography transition. Unlike the peak-frame capture, this preserves the
-- history that can leave queues or caches primed before the bio is drawn.
local mach = manager.machine
local sp = mach.devices[":maincpu"].spaces["program"]
local scr = mach.screens[":screen"]
local out = assert(io.open(os.getenv("UMK3_TRANSITION_OUT") or
                           "umk3_bio_transition_timed.txt", "w"))

local start_frame = tonumber(os.getenv("UMK3_TRANSITION_START")) or 2950
local end_frame = tonumber(os.getenv("UMK3_TRANSITION_END")) or 3060
local CYCLES_PER_SECOND = 80000000
local ATTOSECONDS_PER_CYCLE = 12500000000

local function now_cycles()
  local t = mach.time
  return t.seconds * CYCLES_PER_SECOND +
         math.floor(t.attoseconds / ATTOSECONDS_PER_CYCLE)
end

local function log(line)
  out:write(line)
  out:flush()
end

local regs = {}
for i = 0, 17 do regs[i] = 0 end

local regmap = {
  [0] = {[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,[8]=8,[9]=9,
         [10]=10,[11]=11,[12]=16,[13]=17,[14]=14,[15]=15},
  [1] = {[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,[8]=8,[9]=9,
         [10]=10,[11]=11,[12]=12,[13]=13,[14]=14,[15]=15},
}

local blit_index = 0
_G.umk3_transition_dma_tap = sp:install_write_tap(
  0x01a00000, 0x01a800ff, "bio_transition_timed",
  function(offset, data, mask)
    local bank = (regs[15] >> 5) & 1
    local regnum = regmap[bank][(offset >> 4) & 0xf]
    regs[regnum] = data & 0xffff
    local frame = scr:frame_number()
    if frame >= start_frame and frame <= end_frame and regnum == 1 then
      log(string.format("DGO %d %d %04X\n", now_cycles(), frame,
                        data & 0xffff))
      if (data & 0x8000) ~= 0 then
        blit_index = blit_index + 1
        local words = {}
        for i = 0, 17 do words[#words + 1] = string.format("%04X", regs[i]) end
        log(string.format("TBLIT %d %d %d %s\n", now_cycles(), frame,
                          blit_index, table.concat(words, " ")))
      end
    end
    return data
  end)

local ok, err = pcall(function()
  local last_frame = -1
  while scr:frame_number() <= end_frame + 1 do
    emu.wait(1 / 54.5)
    local frame = scr:frame_number()
    if frame ~= last_frame and frame >= start_frame - 1 then
      log(string.format("FRAME %d %d\n", now_cycles(), frame))
      last_frame = frame
    end
  end
  log(string.format("DONE blits=%d start=%d end=%d\n",
                    blit_index, start_frame, end_frame))
end)

if not ok then log("ERROR " .. tostring(err) .. "\n") end
out:close()
