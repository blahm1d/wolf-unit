-- Capture the first large NBA Hangtime DMA queue at the real dma_irq entry.
--
-- The statistics/startup pages submit 186 objects.  Waiting for B13>=180
-- finds that assembly path without relying on a fragile external frame number.
-- The complete CPU/RAM seed can then replay every CODE113L/NDSP1.ASM dma_irq
-- invocation through the RTL CPU, not merely inject the final DMA registers.

local mach = manager.machine
local cpu = assert(mach.devices[":maincpu"])
local sp = assert(cpu.spaces["program"])
local root = assert(os.getenv("NBAHANGT_HEAVY_IRQ_DIR"),
                    "NBAHANGT_HEAVY_IRQ_DIR is required")

local ENTRY = 0xFF800000
local active = false
local done = false
local target_gos = 0
local go_count = 0
local entry_count = 0
local max_b13 = 0

local function path(name) return root .. "/" .. name end
local function state(name)
  local item = cpu.state[name]
  return item and item.value or 0
end

local status = assert(io.open(path("heavy_irq_status.txt"), "w"))
local bus = assert(io.open(path("heavy_irq_dma_bus.txt"), "w"))
local gos = assert(io.open(path("heavy_irq_gos.txt"), "w"))

local regs = {}
for i = 0, 17 do regs[i] = 0 end
local regmap = {
  [0] = {[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,
         [8]=8,[9]=9,[10]=10,[11]=11,[12]=16,[13]=17,[14]=14,[15]=15},
  [1] = {[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,
         [8]=8,[9]=9,[10]=10,[11]=11,[12]=12,[13]=13,[14]=14,[15]=15},
}

local function dump_seed()
  local seed = assert(io.open(path("heavy_irq_seed_regs.txt"), "w"))
  seed:write(string.format("SEED_PC %08X\n", ENTRY))
  seed:write(string.format("ST %08X\n", state("ST")))
  seed:write(string.format("SP %08X\n", state("SP")))
  for i = 0, 14 do seed:write(string.format("A%d %08X\n", i, state("A" .. i))) end
  for i = 0, 14 do seed:write(string.format("B%d %08X\n", i, state("B" .. i))) end
  seed:close()

  local ram = assert(io.open(path("heavy_irq_seed_ram.hex"), "w"))
  for addr = 0x01000000, 0x010FFFF0, 0x10 do
    ram:write(string.format("%04X\n", sp:read_u16(addr) & 0xFFFF))
  end
  ram:close()

  local dma = assert(io.open(path("heavy_irq_seed_dma.txt"), "w"))
  for raw = 0, 15 do
    local addr = 0x01A00000 + raw * 0x10
    dma:write(string.format("RAW%d %04X\n", raw,
                            sp:read_u16(addr) & 0xFFFF))
  end
  dma:close()
end

_G.nbahangt_heavy_irq_rom_tap = sp:install_read_tap(
  -- MAME may coalesce the opcode and extension into a 32-bit fetch, so the
  -- tap range must cover the full access rather than only the first 16 bits.
  0xFF800000, 0xFF8000FF, "nbahangt_heavy_irq_entry",
  function(off, data, mask)
    if not active and (off & 0xFFFFFFF0) == ENTRY then
      local b13 = state("B13")
      local cur_frame = mach.screens[":screen"]:frame_number()
      entry_count = entry_count + 1
      if b13 < 0x80000000 and b13 > max_b13 then max_b13 = b13 end
      if entry_count <= 12 or (cur_frame >= 595 and cur_frame <= 610) then
        status:write(string.format("ENTRY n=%d frame=%d B13=%08X B14=%08X\n",
          entry_count, cur_frame, b13, state("B14")))
        status:flush()
      end
      -- The statistics page starts its top-right quadrant as a one-command
      -- queue at frame 602, then keeps building the other 185 entries while
      -- that command runs.  Seed the *first* handler so the RTL replay covers
      -- the timing-dependent IRQ/build interleaving, not just a full queue.
      if cur_frame >= 600 and cur_frame <= 605 and b13 == 0 then
        active = true
        target_gos = 186
        dump_seed()
        status:write(string.format(
          "SEED PC=%08X ST=%08X SP=%08X B12=%08X B13=%08X B14=%08X target_gos=%d\n",
          state("PC"), state("ST"), state("SP"), state("B12"), b13,
          state("B14"), target_gos))
        status:flush()
      end
    end
    return data
  end)

_G.nbahangt_heavy_irq_dma_tap = sp:install_write_tap(
  0x01A00000, 0x01A800FF, "nbahangt_heavy_irq_dma",
  function(off, data, mask)
    local bank = (regs[15] >> 5) & 1
    local regnum = regmap[bank][(off >> 4) & 0xF]
    regs[regnum] = ((regs[regnum] & (~mask & 0xFFFF)) |
                    (data & mask)) & 0xFFFF
    if active then
      bus:write(string.format(
        "W PC=%08X B12=%08X B13=%08X B14=%08X OFF=%08X DATA=%04X MASK=%04X\n",
        state("PC"), state("B12"), state("B13"), state("B14"), off,
        data & 0xFFFF, mask & 0xFFFF))
      if regnum == 1 and (regs[1] & 0x8000) ~= 0 then
        go_count = go_count + 1
        gos:write(string.format("BLIT 1 0 %d", go_count))
        for i = 0, 17 do gos:write(string.format(" %04X", regs[i])) end
        gos:write("\n")
        gos:flush()
      end
    end
    return data
  end)

local ok, err = pcall(function()
  for _ = 1, 240000 do
    if active and go_count >= target_gos then break end
    emu.wait(0.001)
  end
  if active and go_count >= target_gos then
    emu.wait(0.010)
    done = true
  end
end)

status:write(string.format(
  "DONE active=%s done=%s entries=%d max_b13=%08X gos=%d target=%d PC=%08X B12=%08X B13=%08X B14=%08X",
  tostring(active), tostring(done), entry_count, max_b13, go_count, target_gos, state("PC"),
  state("B12"), state("B13"), state("B14")))
if not ok then status:write(" error=" .. tostring(err)) end
status:write("\n")
status:close(); bus:close(); gos:close()
mach:exit()
