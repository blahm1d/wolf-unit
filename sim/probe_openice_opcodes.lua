-- Dump the raw opcode words across the divergence window so the instruction at
-- FF80AAA0 (where the RTL replay traps) can be compared with FF80AC00 (where
-- MAME traps).
local mach = manager.machine
local cpu = assert(mach.devices[":maincpu"])
local sp = assert(cpu.spaces["program"])
local out = assert(io.open(assert(os.getenv("OPENICE_OPS_OUT")), "w"))
for a = 0xFF80AA60, 0xFF80AC50, 0x10 do
  out:write(string.format("%08X %04X\n", a, sp:read_u16(a) & 0xFFFF))
end
out:write("---builder---\n")
for a = 0xFF808200, 0xFF808270, 0x10 do
  out:write(string.format("%08X %04X\n", a, sp:read_u16(a) & 0xFFFF))
end
out:close()
mach:exit()
