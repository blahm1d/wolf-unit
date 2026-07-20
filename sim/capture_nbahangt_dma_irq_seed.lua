-- Capture NBA Hangtime at the actual CODE113L/NDSP1.ASM dma_irq entry.
--
-- This is deliberately an assembly-level seed, not a DMA-register-only trace.
-- It records the complete TMS34010 register file, main RAM (including the DMA
-- queue and interrupt stack), the warm DMA register file visible to software,
-- every ROM fetch, and every DMA access through the first handler invocation.

local mach = manager.machine
local cpu = assert(mach.devices[":maincpu"])
local sp = assert(cpu.spaces["program"])
local root = assert(os.getenv("NBAHANGT_IRQ_DIR"), "NBAHANGT_IRQ_DIR is required")

local ENTRY = 0xFF800000
local active = false
local done = false
local fetches = 0
local dma_accesses = 0
local go_count = 0

local function path(name)
  return root .. "/" .. name
end

local function state(name)
  local item = cpu.state[name]
  return item and item.value or 0
end

local trace = assert(io.open(path("irq_full_state.txt"), "w"))
local bus = assert(io.open(path("irq_dma_bus.txt"), "w"))
local status = assert(io.open(path("irq_status.txt"), "w"))

local function dump_seed()
  local regs = assert(io.open(path("irq_seed_regs.txt"), "w"))
  regs:write(string.format("SEED_PC %08X\n", ENTRY))
  regs:write(string.format("ST %08X\n", state("ST")))
  regs:write(string.format("SP %08X\n", state("SP")))
  for i = 0, 14 do
    regs:write(string.format("A%d %08X\n", i, state(string.format("A%d", i))))
  end
  for i = 0, 14 do
    regs:write(string.format("B%d %08X\n", i, state(string.format("B%d", i))))
  end
  regs:close()

  local ram = assert(io.open(path("irq_seed_ram.hex"), "w"))
  for addr = 0x01000000, 0x010FFFF0, 0x10 do
    ram:write(string.format("%04X\n", sp:read_u16(addr) & 0xFFFF))
  end
  ram:close()

  -- dma_r aliases raw offset zero to COMMAND, just as the real board does.
  -- The first long write from dma_irq overwrites the unobservable LRSKIP half
  -- before COMMAND is started, so this is sufficient to warm-seed the device.
  local dma = assert(io.open(path("irq_seed_dma.txt"), "w"))
  for raw = 0, 15 do
    local addr = 0x01A00000 + raw * 0x10
    dma:write(string.format("RAW%d %04X\n", raw, sp:read_u16(addr) & 0xFFFF))
  end
  dma:close()
end

_G.nbahangt_irq_rom_tap = sp:install_read_tap(
  0xFF800000, 0xFFFFFFFF, "nbahangt_irq_rom",
  function(off, data, mask)
    local aligned = off & 0xFFFFFFF0
    if not active and aligned == ENTRY then
      active = true
      dump_seed()
    end
    if active and fetches < 512 then
      fetches = fetches + 1
      trace:write(string.format("%08X %08X", off, state("ST")))
      for i = 0, 14 do
        trace:write(string.format(" %08X", state(string.format("A%d", i))))
      end
      for i = 0, 14 do
        trace:write(string.format(" %08X", state(string.format("B%d", i))))
      end
      trace:write(string.format(" %08X\n", state("SP")))
      trace:flush()
    end
    return data
  end)

_G.nbahangt_irq_dma_write_tap = sp:install_write_tap(
  0x01A00000, 0x01A800FF, "nbahangt_irq_dma_w",
  function(off, data, mask)
    if active then
      dma_accesses = dma_accesses + 1
      bus:write(string.format(
        "W %d PC=%08X B12=%08X B13=%08X B14=%08X OFF=%08X DATA=%04X MASK=%04X\n",
        dma_accesses, state("PC"), state("B12"), state("B13"), state("B14"),
        off, data & 0xFFFF, mask & 0xFFFF))
      bus:flush()
      local raw = (off >> 4) & 0xF
      if raw == 1 and (data & mask & 0x8000) ~= 0 then
        go_count = go_count + 1
      end
    end
    return data
  end)

_G.nbahangt_irq_dma_read_tap = sp:install_read_tap(
  0x01A00000, 0x01A800FF, "nbahangt_irq_dma_r",
  function(off, data, mask)
    if active then
      dma_accesses = dma_accesses + 1
      bus:write(string.format(
        "R %d PC=%08X B12=%08X B13=%08X B14=%08X OFF=%08X DATA=%04X MASK=%04X\n",
        dma_accesses, state("PC"), state("B12"), state("B13"), state("B14"),
        off, data & 0xFFFF, mask & 0xFFFF))
      bus:flush()
    end
    return data
  end)

local ok, err = pcall(function()
  for _ = 1, 180000 do
    if go_count > 0 then break end
    emu.wait(0.001)
  end
  if go_count > 0 then
    -- Retain the RETI and the first caller instructions after COMMAND starts.
    emu.wait(0.002)
    done = true
  end
end)

status:write(string.format(
  "active=%s done=%s fetches=%d dma_accesses=%d gos=%d PC=%08X B12=%08X B13=%08X B14=%08X",
  tostring(active), tostring(done), fetches, dma_accesses, go_count,
  state("PC"), state("B12"), state("B13"), state("B14")))
if not ok then status:write(" error=" .. tostring(err)) end
status:write("\n")
status:close()
trace:close()
bus:close()
mach:exit()

