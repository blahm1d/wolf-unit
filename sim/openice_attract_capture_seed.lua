-- Capture a complete, CPU-replayable Open Ice DISPLAY transaction.
--
-- The first dummy DMA command at PC FF80AA90 immediately after screen frame
-- 1783 is the real HHD.ASM DISPLAY queue opener.  Capture the live 34010,
-- writable memory, DMA, and display-I/O state before that command is committed.
-- The next dummy closes the transaction; capture the final framebuffer there.

local mach = manager.machine
local cpu = assert(mach.devices[":maincpu"])
local sp = assert(cpu.spaces["program"])
local scr = assert(mach.screens[":screen"])
local root = assert(os.getenv("OPENICE_ATTRACT_DIR"),
                    "OPENICE_ATTRACT_DIR is required")

local CONTROL = 0x01B00000
local VRAM_BASE = 0x00000000
local RAM_BASE = 0x01000000
local PAL_BASE = 0x01880000
local DMA_BASE = 0x01A00000
local IO_BASE = 0xC0000000
local TARGET_FRAME = 1783
local DISPLAY_PC = 0xFF80AA90
local DISPLAY_OPCODE = 0xFF80AA70
local DISPLAY_MASK = 0xFF80AA80

local active = false
local done = false
local dummy_count = 0
local command_count = 0
local regs = {}
for i = 0, 17 do regs[i] = 0 end
local regmap = {
  [0] = {[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,
         [8]=8,[9]=9,[10]=10,[11]=11,[12]=16,[13]=17,[14]=14,[15]=15},
  [1] = {[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,
         [8]=8,[9]=9,[10]=10,[11]=11,[12]=12,[13]=13,[14]=14,[15]=15},
}

local function path(name) return root .. "/" .. name end
local function state(name)
  local item = cpu.state[name]
  return item and item.value or 0
end

local status = assert(io.open(path("openice_attract_status.txt"), "w"))
local gos = assert(io.open(path("openice_attract_gos.txt"), "w"))

local function dump_regs()
  local out = assert(io.open(path("openice_attract_seed_regs.txt"), "w"))
  out:write(string.format("SEED_PC %08X\n", DISPLAY_OPCODE))
  out:write(string.format("ST %08X\n", state("ST")))
  out:write(string.format("SP %08X\n", state("SP")))
  for i = 0, 14 do out:write(string.format("A%d %08X\n", i, state("A" .. i))) end
  for i = 0, 14 do out:write(string.format("B%d %08X\n", i, state("B" .. i))) end
  out:close()
end

local function dump_stride_words(name, base, words)
  local out = assert(io.open(path(name), "w"))
  for index = 0, words - 1 do
    out:write(string.format("%04X\n",
      sp:read_u16(base + index * 0x10) & 0xFFFF))
  end
  out:close()
end

local function dump_vram(name)
  -- CPU VRAM reads expose two byte-wide planes selected by CONTROL bit 11.
  -- Recombine both planes into wolf_mem's 0x80000 {palette,pixel} entries.
  local old_control = sp:read_u16(CONTROL) & 0xFFFF
  local pixels = {}
  sp:write_u16(CONTROL, old_control | 0x0800)
  for index = 0, 0x3FFFF do
    pixels[index] = sp:read_u16(VRAM_BASE + index * 0x10) & 0xFFFF
  end
  sp:write_u16(CONTROL, old_control & 0xF7FF)
  local out = assert(io.open(path(name), "w"))
  for index = 0, 0x3FFFF do
    local high = sp:read_u16(VRAM_BASE + index * 0x10) & 0xFFFF
    local low = pixels[index]
    out:write(string.format("%04X\n",
      (((high & 0x00FF) << 8) | (low & 0x00FF)) & 0xFFFF))
    out:write(string.format("%04X\n",
      ((high & 0xFF00) | ((low >> 8) & 0x00FF)) & 0xFFFF))
  end
  out:close()
  sp:write_u16(CONTROL, old_control)
end

local function dump_dma()
  local out = assert(io.open(path("openice_attract_seed_dma.txt"), "w"))
  for raw = 0, 15 do
    out:write(string.format("RAW%d %04X\n", raw,
      sp:read_u16(DMA_BASE + raw * 0x10) & 0xFFFF))
  end
  out:close()
end

local function dump_io()
  local out = assert(io.open(path("openice_attract_seed_io.txt"), "w"))
  out:write(string.format("CONTROL %04X\n",
                          sp:read_u16(CONTROL) & 0xFFFF))
  for index = 0, 31 do
    out:write(string.format("IO%d %04X\n", index,
      sp:read_u16(IO_BASE + index * 0x10) & 0xFFFF))
  end
  out:close()
end

local function dump_seed()
  dump_regs()
  dump_stride_words("openice_attract_seed_ram.hex", RAM_BASE, 0x40000)
  dump_stride_words("openice_attract_seed_pal.hex", PAL_BASE, 0x8000)
  dump_vram("openice_attract_seed_vram.hex")
  dump_dma()
  dump_io()
end

local function dump_final()
  dump_stride_words("openice_attract_final_pal.hex", PAL_BASE, 0x8000)
  dump_vram("openice_attract_final_vram.hex")
  local out = assert(io.open(path("openice_attract_final_io.txt"), "w"))
  out:write(string.format("FRAME %d\n", scr:frame_number()))
  out:write(string.format("DPYSTRT %04X\n", sp:read_u16(0xC0000090) & 0xFFFF))
  out:write(string.format("DPYADR %04X\n", sp:read_u16(0xC00001E0) & 0xFFFF))
  out:write(string.format("DPYTAP %04X\n", sp:read_u16(0xC00001B0) & 0xFFFF))
  out:close()
end

_G.openice_attract_dma_tap = sp:install_write_tap(
  0x01A00000, 0x01A800FF, "openice_attract_dma",
  function(off, data, mask)
    local bank = (regs[15] >> 5) & 1
    local regnum = regmap[bank][(off >> 4) & 0xF]
    regs[regnum] = ((regs[regnum] & (~mask & 0xFFFF)) |
                    (data & mask)) & 0xFFFF
    if regnum == 1 and (regs[1] & 0x8000) ~= 0 then
      local is_dummy = regs[1] == 0x8000 and
                       (regs[6] & 0x3FF) == 400 and
                       (regs[7] & 0x3FF) == 2
      if active and not done then
        command_count = command_count + 1
        gos:write(string.format("BLIT 301 %d %d", scr:frame_number(),
                                command_count))
        for i = 0, 17 do gos:write(string.format(" %04X", regs[i])) end
        gos:write(string.format(" PC=%08X\n", state("PC")))
        gos:flush()
      end
    end
    return data
  end)

_G.openice_attract_display_tap = sp:install_read_tap(
  -- The DMA write tap reports FF80AA90 because MAME has already advanced PC
  -- past the side-effecting MOVE at FF80AA80.  Seed on the instruction fetch
  -- so its post-increment operands have their true pre-command values.
  0xFF80AA80, 0xFF80AA8F, "openice_attract_display_mask",
  function(off, data, mask)
    if scr:frame_number() >= TARGET_FRAME then
      dummy_count = dummy_count + 1
      if dummy_count == 1 then
        active = true
        dump_seed()
        status:write(string.format(
          "SEED frame=%d time=%.9f PC=%08X opcode=%08X mask=%08X write_pc=%08X ST=%08X SP=%08X DPYSTRT=%04X DPYADR=%04X\n",
          scr:frame_number(), mach.time:as_double(), state("PC"), DISPLAY_OPCODE,
          DISPLAY_MASK, DISPLAY_PC,
          state("ST"), state("SP"), sp:read_u16(0xC0000090) & 0xFFFF,
          sp:read_u16(0xC00001E0) & 0xFFFF))
        status:flush()
      elseif dummy_count == 2 then
        dump_final()
        done = true
      end
    end
    return data
  end)

local ok, err = pcall(function()
  for _ = 1, 240000 do
    if done then break end
    emu.wait(0.001)
  end
end)
status:write(string.format(
  "DONE active=%s done=%s dummy=%d commands=%d frame=%d PC=%08X ok=%s error=%s\n",
  tostring(active), tostring(done), dummy_count, command_count,
  scr:frame_number(), state("PC"), tostring(ok), tostring(err)))
status:close()
gos:close()
mach:exit()
