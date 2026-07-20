-- Capture the first real NBA Hangtime graphics-DMA submissions with the
-- software queue state that produced them.  CODE113L/NDSP1.ASM:dma_irq emits
-- six long writes, expected as logical 16-bit registers
--   10,11,8,9,6,7,4,5,2,3,0,1
-- with COMMAND (1) last.  The callback also records the executing PC and the
-- persistent queue registers B12/B13/B14 so the MAME event stream can be tied
-- back to the assembly rather than treated as an anonymous register trace.

local mach = manager.machine
local cpu = assert(mach.devices[":maincpu"])
local sp = assert(cpu.spaces["program"])
local scr = assert(mach.screens[":screen"])
local out = assert(io.open(os.getenv("NBAHANGT_DMA_OUT") or
  "nbahangt_first_dma.txt", "w"))

local CYCLES_PER_SECOND = 50000000
local ATTOSECONDS_PER_CYCLE = 20000000000
local function cycles()
  local t = mach.time
  return t.seconds * CYCLES_PER_SECOND +
    math.floor(t.attoseconds / ATTOSECONDS_PER_CYCLE)
end

local function state(name)
  local item = cpu.state[name]
  return item and item.value or 0
end

local function log(fmt, ...)
  out:write(string.format(fmt, ...))
  out:flush()
end

local reg = {}
for i = 0, 17 do reg[i] = 0 end
local rmap = {
  [0] = {[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,
         [8]=8,[9]=9,[10]=10,[11]=11,[12]=16,[13]=17,[14]=14,[15]=15},
  [1] = {[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,
         [8]=8,[9]=9,[10]=10,[11]=11,[12]=12,[13]=13,[14]=14,[15]=15},
}

local go_count = 0
local write_count = 0
local poll_count = 0
local last_poll_busy = -1
local max_seconds = tonumber(os.getenv("NBAHANGT_DMA_SECONDS")) or 180

_G.nbahangt_dma_write_tap = sp:install_write_tap(
  0x01a00000, 0x01a800ff, "nbahangt_dma_w",
  function(off, data, mask)
    local raw = (off >> 4) & 0xf
    local bank = (reg[15] >> 5) & 1
    local logical = rmap[bank][raw]
    local merged = ((reg[logical] & (~mask & 0xffff)) | (data & mask)) & 0xffff
    reg[logical] = merged
    write_count = write_count + 1
    log("W %d %d %d PC=%08X B12=%08X B13=%08X B14=%08X " ..
        "OFF=%08X RAW=%d BANK=%d REG=%d DATA=%04X MASK=%04X\n",
        cycles(), scr:frame_number(), write_count, state("PC"), state("B12"),
        state("B13"), state("B14"), off, raw, bank, logical,
        data & 0xffff, mask & 0xffff)

    if logical == 1 and (merged & 0x8000) ~= 0 then
      go_count = go_count + 1
      local words = {}
      for i = 0, 17 do words[#words + 1] = string.format("%04X", reg[i]) end
      log("GO %d %d %d PC=%08X B12=%08X B13=%08X B14=%08X REGS=%s\n",
          cycles(), scr:frame_number(), go_count, state("PC"), state("B12"),
          state("B13"), state("B14"), table.concat(words, " "))
    end
    return data
  end)

_G.nbahangt_dma_read_tap = sp:install_read_tap(
  0x01a00000, 0x01a8001f, "nbahangt_dma_r",
  function(off, data, mask)
    local raw = (off >> 4) & 0xf
    -- MAME aliases offset 0 reads to COMMAND; record only status reads.
    if raw == 0 or raw == 1 then
      poll_count = poll_count + 1
      local is_busy = ((data & 0x8000) ~= 0) and 1 or 0
      if poll_count <= 12 or is_busy ~= last_poll_busy then
        log("R %d %d %d PC=%08X B13=%08X OFF=%08X RAW=%d DATA=%04X BUSY=%d\n",
            cycles(), scr:frame_number(), poll_count, state("PC"), state("B13"),
            off, raw, data & 0xffff, is_busy)
      end
      last_poll_busy = is_busy
    end
    return data
  end)

local ok, err = pcall(function()
  for _ = 1, max_seconds * 1000 do
    if go_count >= 4 then break end
    emu.wait(0.001)
  end
  -- Let the fourth completion IRQ execute so the next queue state is visible.
  emu.wait(0.020)
  log("DONE cycles=%d frame=%d gos=%d writes=%d polls=%d PC=%08X " ..
      "B12=%08X B13=%08X B14=%08X\n",
      cycles(), scr:frame_number(), go_count, write_count, poll_count,
      state("PC"), state("B12"), state("B13"), state("B14"))
end)
if not ok then log("ERROR %s\n", tostring(err)) end
out:close()
mach:exit()
