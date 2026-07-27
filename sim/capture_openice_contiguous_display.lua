-- Capture every Wolf DMA command across two adjacent deterministic Open Ice
-- attract frames.  Unlike the peak-frame sampler, this preserves both halves
-- of the double-buffered DISPLAY sequence and the exact page register values.

local mach = manager.machine
local sp = assert(mach.devices[":maincpu"].spaces["program"])
local scr = assert(mach.screens[":screen"])
local out_path = assert(os.getenv("OPENICE_CONTIG_OUT"),
                        "OPENICE_CONTIG_OUT is required")
local out = assert(io.open(out_path, "w"))

local first_frame = 1783
local last_frame = 1787
local regs = {}
for i = 0, 17 do regs[i] = 0 end
local regmap = {
  [0] = {[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,[8]=8,[9]=9,
         [10]=10,[11]=11,[12]=16,[13]=17,[14]=14,[15]=15},
  [1] = {[0]=0,[1]=1,[2]=2,[3]=3,[4]=4,[5]=5,[6]=6,[7]=7,[8]=8,[9]=9,
         [10]=10,[11]=11,[12]=12,[13]=13,[14]=14,[15]=15},
}
local command_count = 0

_G.openice_contiguous_dma_tap = sp:install_write_tap(
  0x01a00000, 0x01a800ff, "openice_contiguous_dma",
  function(offset, data, mask)
    local regbank = (regs[15] >> 5) & 1
    local regnum = regmap[regbank][(offset >> 4) & 0xf]
    regs[regnum] = data & 0xffff
    local frame = scr:frame_number()
    if frame >= first_frame and frame <= last_frame and
       regnum == 1 and (data & 0x8000) ~= 0 then
      command_count = command_count + 1
      local words = {}
      for i = 0, 17 do words[#words + 1] = string.format("%04X", regs[i]) end
      out:write(string.format(
        "BLIT %d %d %.9f %s PC=%08X\n", command_count, frame,
        mach.time:as_double(), table.concat(words, " "),
        mach.devices[":maincpu"].state["PC"].value))
    end
    return data
  end)

emu.register_frame_done(function()
  local frame = scr:frame_number()
  if frame >= first_frame and frame <= last_frame then
    local ok, dpyadr, dpystart, dpytap = pcall(function()
      return sp:read_u16(0xc00001e0),
             sp:read_u16(0xc0000090),
             sp:read_u16(0xc00001b0)
    end)
    out:write(string.format(
      "FRAME %d time=%.9f io_ok=%s dpyadr=%04X dpystart=%04X dpytap=%04X\n",
      frame, mach.time:as_double(), tostring(ok),
      ok and dpyadr or 0, ok and dpystart or 0, ok and dpytap or 0))
    out:flush()
  end
end, "openice_contiguous_frames")

local ok, err = pcall(function()
  while scr:frame_number() <= last_frame + 1 do emu.wait(0.010) end
end)
out:write(string.format("DONE commands=%d ok=%s error=%s\n",
                        command_count, tostring(ok), tostring(err)))
out:close()
mach:exit()
