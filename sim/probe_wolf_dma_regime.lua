-- Which BLITTER REGIMES does this Wolf title actually use?
--
-- WHY: the black ice bug (2026-07-27) lived in a regime the golden cross-diff
-- matrix barely covered -- of 113 hand-authored cases exactly ONE was 8 bpp, a
-- 6x1 blit with lrskip=0, and the rink is 860 wide with endskip 460. The matrix
-- had been green for months while silent about the only configuration the game
-- issues. Hand-authored sweeps cover the space you IMAGINED; this covers the
-- space the ROM USES.
--
-- Output is a histogram keyed by REGIME, not a per-blit dump: the question is
-- "which combinations of (bpp, mode, skip, endskip, scale, flip) occur, and how
-- often", so the matrix can be generated from real numbers instead of guesses.
--
-- Register file: 16-bit words on TMS34010 BIT addresses, 0x10 apart, based at
-- 0x01A00000 (wolf_pkg.sv WMAP_DMA_BASE). Index order is the Wolf/T-unit one:
-- 0 = LRSKIP, 1 = COMMAND (NOT Y-unit's). Command bit layout per
-- midtunit_v.cpp:660-670 + :722: bpp = (cmd>>12)&7 with 0 meaning 8.

local mach = manager.machine
local cpu  = assert(mach.devices[":maincpu"])
local sp   = assert(cpu.spaces["program"])

local out = assert(io.open(assert(os.getenv("WOLF_REGIME_OUT"),
                                  "WOLF_REGIME_OUT is required"), "w"))
local TITLE = os.getenv("WOLF_REGIME_TITLE") or "?"

local DMA_BASE, DMA_TOP = 0x01A00000, 0x01A000FF
-- THE MIRROR IS NOT OPTIONAL (2026-07-27). nbahangt writes GEOMETRY to the base
-- and COMMAND/LRSKIP/OFFSET to the mirror at +0x80000, so a base-only tap sees
-- 5.2M writes and ZERO triggers -- which reads as "never reached gameplay" when
-- the game is in fact blitting 655,144 times. wolf_mem.sv:522 decodes both off
-- region 12'h01a, so both are the SAME register file and must share one shadow.
local DMA_MBASE, DMA_MTOP = 0x01A80000, 0x01A800FF
local I_LRSKIP, I_CMD   = 0, 1
local I_WIDTH, I_HEIGHT = 6, 7
local I_SCALEX, I_SCALEY = 10, 11

local shadow  = {}
local regimes = {}          -- regime key -> count
local widths  = {}          -- (bpp,endskip!=0) -> max width seen
local writes, triggers = 0, 0

local function make_tap(base)
  return function(off, data, mask)
    local idx = (off - base) // 0x10
    shadow[idx] = data & 0xFFFF
    writes = writes + 1

    if idx == I_CMD and ((data & 0x8000) ~= 0) then
      triggers = triggers + 1
      local cmd    = data & 0xFFFF
      local bppf   = (cmd >> 12) & 7
      local bpp    = (bppf == 0) and 8 or bppf
      local mode   = cmd & 0x1f
      local skip   = ((cmd & 0x80) ~= 0) and 1 or 0      -- :787 preskip/postskip form
      local lrsplit= ((cmd & 0x40) ~= 0) and 1 or 0      -- :787 command & 0x40
      local yflip  = ((cmd & 0x20) ~= 0) and 1 or 0      -- :501
      local lrskip = shadow[I_LRSKIP] or 0
      -- endskip per :789-795: split -> high byte, else the FULL word
      local endskip = (lrsplit == 1) and (lrskip >> 8) or lrskip
      local sx = shadow[I_SCALEX] or 0
      local sy = shadow[I_SCALEY] or 0
      local scaled = ((sx ~= 0 and sx ~= 0x100) or (sy ~= 0 and sy ~= 0x100)) and 1 or 0
      local w = (shadow[I_WIDTH] or 0) & 0x3ff
      local h = (shadow[I_HEIGHT] or 0) & 0x3ff

      local key = string.format(
        "bpp=%d mode=%02X skip=%d lrsplit=%d yflip=%d scaled=%d endskip=%s",
        bpp, mode, skip, lrsplit, yflip, scaled,
        (endskip == 0) and "0" or "NONZERO")
      regimes[key] = (regimes[key] or 0) + 1

      -- Track the widest blit per (bpp, endskip-present) so generated cases use
      -- REAL extents. The ice bug needed w=860 AND endskip!=0 together; a narrow
      -- case in the same regime would not have caught it.
      local wk = string.format("bpp=%d endskip=%s", bpp,
                               (endskip == 0) and "0" or "NONZERO")
      local prev = widths[wk]
      if (not prev) or (w > prev.w) then
        widths[wk] = {w = w, h = h, endskip = endskip, cmd = cmd}
      end
    end
    return data
  end
end

_G.wolf_regime_tap  = sp:install_write_tap(DMA_BASE,  DMA_TOP,  "wolf_regime",  make_tap(DMA_BASE))
_G.wolf_regime_tapm = sp:install_write_tap(DMA_MBASE, DMA_MTOP, "wolf_regime_m", make_tap(DMA_MBASE))

-- Bound the wait BELOW MAME's own -seconds_to_run. If the Lua coroutine is
-- still waiting when the machine tears down, MAME segfaults and the probe
-- writes nothing -- which the runner then reports as INCONCLUSIVE. Budget is
-- passed in so the two can never drift apart.
local budget_ms = tonumber(os.getenv("WOLF_REGIME_WAIT_MS") or "100000")
local ok, err = pcall(function()
  for _ = 1, budget_ms do emu.wait(0.001) end
end)

out:write(string.format("TITLE %s\n", TITLE))
out:write(string.format("DONE writes=%d triggers=%d ok=%s err=%s\n",
                        writes, triggers, tostring(ok), tostring(err)))
for k, n in pairs(regimes) do
  out:write(string.format("REGIME %s count=%d\n", k, n))
end
for k, v in pairs(widths) do
  out:write(string.format("WIDEST %s w=%d h=%d endskip=%d cmd=%04X\n",
                          k, v.w, v.h, v.endskip, v.cmd))
end

-- VACUITY GUARD: a low count is NOT a negative result. A title that never
-- reached gameplay, or a tap that was GC'd, produces an empty histogram which
-- reads identically to "this title uses no interesting regimes".
if writes < 1 then
  out:write("TEST-INVALID: no DMA register writes at all -- tap never fired or "..
            "the address base is wrong. NOT a negative result.\n")
elseif triggers < 5000 then
  -- THRESHOLD RAISED FROM 20 (2026-07-27). At 20, mk3 reported "OK, 3 regimes"
  -- on 331 triggers -- which reads identically to "mk3 uses only 3 regimes"
  -- while actually meaning "mk3 never reached gameplay". Measured population in
  -- the same 100s window: openice 384,432, wwfmania 433,547, rmpgwt 302,908,
  -- umk3 108,982. A title that is actually rendering does THOUSANDS PER SECOND.
  -- A guard that passes is not a guard that verified -- pick the threshold from
  -- the measured population, not from a round number that feels safe.
  out:write(string.format(
    "TEST-INVALID: only %d command triggers (peers do 100k+ in this window) -- "..
    "the run never reached gameplay, so this regime list is NOT this title's "..
    "regime list. NOT a negative result.\n", triggers))
end

out:close()
mach:exit()
