local mach = manager.machine
local cpu = assert(mach.devices[":maincpu"])
local out = assert(io.open(os.getenv("NBAHANGT_STATE_OUT") or
                           "nbahangt_cpu_state.txt", "w"))
for name, entry in pairs(cpu.state) do
  out:write(string.format("%s=%X\n", name, entry.value))
end
out:close()
mach:exit()
