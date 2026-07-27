focus :maincpu
trace sim/build/wolf_profile_mame_probe.tr,:maincpu,noloop,{tracelog "A0=%08X A1=%08X ST=%08X ",a0,a1,st}
step 575
traceflush
trace off,:maincpu
quit
