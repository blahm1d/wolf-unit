-- NBA Hangtime startup/frame-publication oracle.
--
-- This records all three producers/consumers that matter to the cabinet bugs:
--   * graphics DMA GO register files (including XFLIP geometry),
--   * CPU writes to VRAM (the TMS34010 FILL used by WIPEOUT), and
--   * DPYSTRT/DPYCTL/DPYTAP publication writes.
-- Periodic MAME snapshots make the register timeline visually nameable.

local mach = manager.machine
local cpu = assert(mach.devices[":maincpu"])
local sp = assert(cpu.spaces["program"])
local scr = assert(mach.screens[":screen"])
local out = assert(io.open(os.getenv("NBAHANGT_STARTUP_OUT") or
                           "nbahangt_startup_oracle.txt", "w"))

local function state(name)
  local item = cpu.state[name]
  return item and item.value or 0
end

local function log(fmt, ...)
  out:write(string.format(fmt, ...))
  out:write("\n")
end

local regs = {}
for i = 0, 17 do regs[i] = 0 end
local regmap = {
  [0] = {[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,
         [8]=8,[9]=9,[10]=10,[11]=11,[12]=16,[13]=17,[14]=14,[15]=15},
  [1] = {[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,
         [8]=8,[9]=9,[10]=10,[11]=11,[12]=12,[13]=13,[14]=14,[15]=15},
}

local frame = 0
local first_blit_frame = nil
local blits = 0
local f_blits = 0
local f_xflip = 0
local f_dma_page0 = 0
local f_dma_page1 = 0

_G.nbahangt_startup_dma_tap = sp:install_write_tap(
  0x01A00000, 0x01A800FF, "nbahangt_startup_dma",
  function(offset, data, mask)
    local bank = (regs[15] >> 5) & 1
    local regnum = regmap[bank][(offset >> 4) & 0xF]
    regs[regnum] = ((regs[regnum] & (~mask & 0xFFFF)) |
                    (data & mask)) & 0xFFFF
    if regnum == 1 and (regs[1] & 0x8000) ~= 0 then
      blits = blits + 1
      f_blits = f_blits + 1
      if not first_blit_frame then first_blit_frame = scr:frame_number() end
      local cmd = regs[1]
      local x = regs[4] & 0x3FF
      local y = regs[5] & 0x1FF
      local w = regs[6] & 0x3FF
      local xflip = (cmd & 0x10) ~= 0
      if xflip then f_xflip = f_xflip + 1 end
      if y < 0x100 then f_dma_page0 = f_dma_page0 + 1
      else f_dma_page1 = f_dma_page1 + 1 end
      local left = x
      if xflip and w ~= 0 then left = (x - (w - 1)) & 0x3FF end
      local words = {}
      for i = 0, 17 do words[#words + 1] = string.format("%04X", regs[i]) end
      log("GO f=%d n=%d pc=%08X cmd=%04X xf=%d src=%04X%04X x=%03X left=%03X y=%03X w=%d h=%d regs=%s",
          scr:frame_number(), blits, state("PC"), cmd, xflip and 1 or 0,
          regs[3], regs[2], x, left, y, w, regs[7] & 0x3FF,
          table.concat(words, " "))
    end
    return data
  end)

-- CPU-visible VRAM traffic excludes the blitter's private local-videoram
-- writes in MAME.  It therefore isolates the CPU FILL/WIPEOUT path.
local cpuw = 0
local cpuw_page0 = 0
local cpuw_page1 = 0
local cpuw_min = 0xFFFFFFFF
local cpuw_max = 0
local cpuw_first = 0
local cpuw_same = true

_G.nbahangt_startup_vram_tap = sp:install_write_tap(
  0x00000000, 0x003FFFFF, "nbahangt_startup_cpu_vram",
  function(offset, data, mask)
    local word = (offset >> 4) & 0x3FFFF
    local value = data & mask & 0xFFFF
    if cpuw == 0 then
      cpuw_first = value
      log("CPUW_BEGIN f=%d pc=%08X off=%08X word=%05X data=%04X mask=%04X",
          scr:frame_number(), state("PC"), offset, word, data & 0xFFFF,
          mask & 0xFFFF)
    elseif value ~= cpuw_first then cpuw_same = false end
    cpuw = cpuw + 1
    if word < 0x20000 then cpuw_page0 = cpuw_page0 + 1
    else cpuw_page1 = cpuw_page1 + 1 end
    if word < cpuw_min then cpuw_min = word end
    if word > cpuw_max then cpuw_max = word end
    return data
  end)

local vreg = { DPYCTL=0, DPYSTRT=0, DPYADR=0, DPYTAP=0, PSIZE=0, CONTROL=0 }
local vname = {
  [0x080]="DPYCTL", [0x090]="DPYSTRT", [0x0B0]="CONTROL",
  [0x150]="PSIZE", [0x1B0]="DPYTAP", [0x1E0]="DPYADR",
}

_G.nbahangt_startup_vreg_tap = sp:install_write_tap(
  0xC0000000, 0xC00001FF, "nbahangt_startup_vregs",
  function(offset, data, mask)
    local raw = offset & 0x1F0
    local name = vname[raw]
    if name then
      local old = vreg[name]
      local value = ((old & (~mask & 0xFFFF)) | (data & mask)) & 0xFFFF
      vreg[name] = value
      log("VREG f=%d v=%d h=%d pc=%08X %s=%04X old=%04X mask=%04X",
          scr:frame_number(), scr:vpos(), scr:hpos(), state("PC"), name,
          value, old, mask & 0xFFFF)
    end
    return data
  end)

local snapshot_index = 0
local function want_snapshot(rel)
  if rel < 0 or rel > 1800 then return false end
  return rel == 0 or rel == 1 or rel == 2 or rel == 5 or
         rel == 10 or (rel <= 700 and (rel % 10) == 0) or
         (rel > 700 and (rel % 20) == 0)
end

emu.register_frame_done(function()
  frame = scr:frame_number()
  local rel = first_blit_frame and (frame - first_blit_frame) or -1
  if f_blits ~= 0 or cpuw ~= 0 or first_blit_frame then
    log("FRAME f=%d rel=%d dpystart=%04X dpyadr=%04X ctl=%04X tap=%04X psize=%04X blits=%d xf=%d dma0=%d dma1=%d cpuw=%d cpu0=%d cpu1=%d min=%05X max=%05X val=%04X same=%d",
        frame, rel, vreg.DPYSTRT, vreg.DPYADR, vreg.DPYCTL, vreg.DPYTAP, vreg.PSIZE,
        f_blits, f_xflip, f_dma_page0, f_dma_page1,
        cpuw, cpuw_page0, cpuw_page1,
        cpuw == 0 and 0 or cpuw_min, cpuw == 0 and 0 or cpuw_max,
        cpuw_first, cpuw_same and 1 or 0)
  end
  if (not first_blit_frame and (frame % 20) == 0) or
     (first_blit_frame and want_snapshot(rel)) then
    snapshot_index = snapshot_index + 1
    local ok = pcall(function() mach.video:snapshot() end)
    log("SNAP f=%d rel=%d index=%d ok=%s", frame, rel, snapshot_index,
        tostring(ok))
  end
  f_blits = 0
  f_xflip = 0
  f_dma_page0 = 0
  f_dma_page1 = 0
  cpuw = 0
  cpuw_page0 = 0
  cpuw_page1 = 0
  cpuw_min = 0xFFFFFFFF
  cpuw_max = 0
  cpuw_first = 0
  cpuw_same = true
  if (frame % 50) == 0 then out:flush() end
end)

local ok, err = pcall(function()
  while not first_blit_frame or scr:frame_number() < first_blit_frame + 1805 do
    if scr:frame_number() > 5000 then break end
    emu.wait(1 / 54.5)
  end
end)

if not ok then log("ERROR %s", tostring(err)) end
log("DONE frame=%d first_blit=%s blits=%d snapshots=%d pc=%08X",
    scr:frame_number(), tostring(first_blit_frame), blits, snapshot_index,
    state("PC"))
out:flush()
out:close()
mach:exit()
