local mach = manager.machine
local out = assert(io.open(os.getenv("NBAHANGT_INPUTS_OUT") or
                           "nbahangt_inputs.txt", "w"))

for tag, port in pairs(mach.ioport.ports) do
  out:write(string.format("PORT %s\n", tag))
  for name, field in pairs(port.fields) do
    out:write(string.format("  FIELD %-32s mask=%08X type=%s player=%s\n",
      tostring(name), field.mask or 0, tostring(field.type),
      tostring(field.player)))
  end
end

out:close()
mach:exit()
