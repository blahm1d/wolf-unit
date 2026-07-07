local cpu = manager.machine.devices[":maincpu"]
local sp  = cpu.spaces["program"]
local f = io.open("blitbw.txt","w")
local w,h,total,nblits,dbg = 0,0,0,0,0
sp:install_write_tap(0x01a00000, 0x01a800ff, "dma", function(off, data, mask)
    local reg = (off >> 4) & 0xf
    if reg == 0 and (data & 0x8000) ~= 0 then
        if dbg < 8 then f:write(string.format("BLIT off=%08X cmd=%04X w=%d h=%d\n", off, data & 0xffff, w, h)); f:flush(); dbg=dbg+1 end
        total = total + w*h; nblits = nblits + 1
    elseif reg == 5 then w = data & 0x3ff
    elseif reg == 6 then h = data & 0x3ff end
    return data
end)
emu.add_machine_stop_notifier(function()
    f:write(string.format("TOTAL blits=%d blit_pixels=%d\n", nblits, total)); f:flush()
end)
