-- PAGE-B PROVENANCE probe.
--
-- Question: by what mechanism, and at exactly which in-window moment, do
-- Open Ice's VRAM rows 254..507 ("page B", entry base 0x1FC00, bit-address
-- base 0x000FE000) come to hold a byte-exact copy of the SEED contents of
-- rows 0..253 ("page A")?  That relocation is the sole remaining content of
-- the replay bench's vram_errors=104401.
--
-- The capture window is byte-identical to the golden's:
--   sim/openice_attract_capture_seed.lua:153-176 -- read tap on
--   0xFF80AA80..0xFF80AA8F, TARGET_FRAME=1783, dummy_count==1 => seed point,
--   dummy_count==2 => final point.
--
-- Measurements:
--   1. CPU-bus write taps over page B AND page A (page A is the CONTROL:
--      the 126 DMA blits provably rewrite page A in this window, so if the
--      page-A tap also reports 0 writes the tap simply cannot see the
--      renderer at all and a 0 on page B proves nothing on its own).
--   2. Full page-B rescan at every display-register write in the window
--      (the six mainline PCs measured by sim/probe_openice_dpy.lua) and at
--      the final point, counting mismatches against the SEED snapshots of
--      page A and page B.
--
-- Read-only: no register is written by this probe.  sp:read_u16 goes through
-- midwunit_vram_r, not through the TMS34010 pixel functions, so it does not
-- itself generate shift-register-transfer cycles even while DPYCTL.SRT=1.

local mach = manager.machine
local cpu = assert(mach.devices[":maincpu"])
local sp = assert(cpu.spaces["program"])
local scr = assert(mach.screens[":screen"])
local out = assert(io.open(assert(os.getenv("OPENICE_PAGEB_OUT")), "w"))

local TARGET_FRAME = 1783
local MASK_PC = 0xFF80AA80

local CONTROL = 0x01B00000
local DPYCTL = 0xC0000080
local DPYSTRT = 0xC0000090
local DPYADR = 0xC00001E0

-- Geometry, derived from the seeded CRTC regs in
-- sim/build/openice_attract_seed/openice_attract_seed_io.txt:
--   IO5 VEBLNK=0x014=20, IO6 VSBLNK=0x112=274  -> 254 visible rows
--   row pitch 512 px @ PSIZE=8 (IO21=0008)     -> 512 entries/row
-- page stride = 254 * 512 = 0x1FC00 entries = 0xFE00 16-bit words.
local PAGE_WORDS = 0xFE00           -- 65024 words = 130048 8bpp entries
local PAGEB_WORD = 0xFE00           -- page B first word index
local PAGEB_BIT_LO = 0x000FE000     -- director-specified tap range
local PAGEB_BIT_HI = 0x001FFFFF
local PAGEA_BIT_LO = 0x00000000
local PAGEA_BIT_HI = 0x000FDFFF

local seeded, done, dummy = false, false, 0
local ckpt = 0
local seedA, seedB = {}, {}

local function st(n) local i = cpu.state[n] return i and i.value or 0 end
local function rd(a) return sp:read_u16(a) & 0xFFFF end
local function word(w) return sp:read_u16(w * 0x10) & 0xFFFF end

-- ---------------------------------------------------------------- write taps
local function mk_counter()
  return { total = 0, pc = {}, inrange = 0 }
end
local pageb_w, pagea_w = mk_counter(), mk_counter()

local function tap_counter(c, lo, hi, name, proper_hi)
  return sp:install_write_tap(lo, hi, name,
    function(off, data, mask)
      if seeded and not done then
        c.total = c.total + 1
        if off <= proper_hi then c.inrange = c.inrange + 1 end
        local p = st("PC")
        c.pc[p] = (c.pc[p] or 0) + 1
      end
      return data
    end)
end

_G.oi_pb_wtap = tap_counter(pageb_w, PAGEB_BIT_LO, PAGEB_BIT_HI,
                            "oi_pageb_w", 0x001FBFFF)
_G.oi_pa_wtap = tap_counter(pagea_w, PAGEA_BIT_LO, PAGEA_BIT_HI,
                            "oi_pagea_w", PAGEA_BIT_HI)

-- ---------------------------------------------------------------- checkpoints
local function scan(tag, pc)
  ckpt = ckpt + 1
  local mmA, mmB, chgA = 0, 0, 0
  for w = 0, PAGE_WORDS - 1 do
    local b = word(PAGEB_WORD + w)
    if b ~= seedA[w] then mmA = mmA + 1 end
    if b ~= seedB[w] then mmB = mmB + 1 end
    if word(w) ~= seedA[w] then chgA = chgA + 1 end
  end
  local dc = rd(DPYCTL)
  out:write(string.format(
    "CKPT %d tag=%s pc=%08X frame=%d t=%.6f dpyctl=%04X srt=%d dpystrt=%04X dpyadr=%04X control=%04X " ..
    "mismatch_vs_seed_pageA=%d mismatch_vs_seed_pageB=%d pageA_changed_vs_seed=%d words=%d\n",
    ckpt, tag, pc, scr:frame_number(), mach.time:as_double(), dc,
    ((dc & 0x0800) ~= 0) and 1 or 0, rd(DPYSTRT), rd(DPYADR), rd(CONTROL),
    mmA, mmB, chgA, PAGE_WORDS))
  out:flush()
end

local function dtap(base, name)
  return sp:install_write_tap(base, base + 0x0F, name,
    function(off, data, mask)
      if seeded and not done then
        scan(string.format("%s_W:%04X", name, data & 0xFFFF), st("PC"))
      end
      return data
    end)
end

_G.oi_pb_dpyctl = dtap(DPYCTL, "DPYCTL")
_G.oi_pb_dpystrt = dtap(DPYSTRT, "DPYSTRT")
_G.oi_pb_dpyadr = dtap(DPYADR, "DPYADR")

-- ---------------------------------------------------------------- window
_G.oi_pb_window = sp:install_read_tap(MASK_PC, MASK_PC + 0x0F, "oi_pageb_window",
  function(off, data, mask)
    if scr:frame_number() >= TARGET_FRAME then
      dummy = dummy + 1
      if dummy == 1 then
        for w = 0, PAGE_WORDS - 1 do
          seedA[w] = word(w)
          seedB[w] = word(PAGEB_WORD + w)
        end
        local diff = 0
        for w = 0, PAGE_WORDS - 1 do
          if seedA[w] ~= seedB[w] then diff = diff + 1 end
        end
        seeded = true
        out:write(string.format(
          "SEEDPOINT pc=%08X frame=%d t=%.6f dpystrt=%04X dpyadr=%04X dpyctl=%04X control=%04X " ..
          "seed_pageA_ne_pageB=%d words=%d\n",
          st("PC"), scr:frame_number(), mach.time:as_double(), rd(DPYSTRT),
          rd(DPYADR), rd(DPYCTL), rd(CONTROL), diff, PAGE_WORDS))
        out:flush()
        scan("SEEDPOINT", st("PC"))
      elseif dummy == 2 then
        scan("FINALPOINT", st("PC"))
        done = true
      end
    end
    return data
  end)

-- ---------------------------------------------------------------- run
local ok, err = pcall(function()
  for _ = 1, 600000 do
    if done then break end
    emu.wait(0.0005)
  end
end)

local function dump_tap(c, name)
  out:write(string.format("WRITETAP %s total=%d in_page_proper=%d\n",
                          name, c.total, c.inrange))
  local list = {}
  for p, n in pairs(c.pc) do list[#list + 1] = { p, n } end
  table.sort(list, function(a, b) return a[2] > b[2] end)
  for i = 1, math.min(10, #list) do
    out:write(string.format("WRITETAP %s PC %08X %d\n", name, list[i][1], list[i][2]))
  end
end

dump_tap(pageb_w, "pageB")
dump_tap(pagea_w, "pageA")
out:write(string.format("DONE seeded=%s done=%s dummy=%d ckpts=%d frame=%d pc=%08X ok=%s err=%s\n",
  tostring(seeded), tostring(done), dummy, ckpt, scr:frame_number(), st("PC"),
  tostring(ok), tostring(err)))
out:close()
mach:exit()
