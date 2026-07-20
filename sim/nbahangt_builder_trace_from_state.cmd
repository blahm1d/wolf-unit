focus maincpu
trace nbahangt_mame_builder_operands.tr,maincpu,noloop,{tracelog "ST=%08X A0=%08X A1=%08X A2=%08X A3=%08X A4=%08X A5=%08X A6=%08X A7=%08X A8=%08X A9=%08X A10=%08X A11=%08X A12=%08X A13=%08X A14=%08X B13=%08X B14=%08X SP=%08X ",st,a0,a1,a2,a3,a4,a5,a6,a7,a8,a9,a10,a11,a12,a13,a14,b13,b14,sp}
step 100
traceflush
trace off,maincpu
quit
