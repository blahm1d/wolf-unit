// Stop on the unique first f603 startup-background dma_irq, then record the
// exact MAME instruction/register stream after it for RTL differential use.
focus maincpu
bpset FF800000,b13==0&&a0==01002660&&a11==015DAB7D&&a12==E0020000
go
trace sim/build/nbahangt_mame_builder_exact.tr,maincpu,noloop,{tracelog "ST=%08X A0=%08X A1=%08X A2=%08X A4=%08X A5=%08X A6=%08X A7=%08X B13=%08X B14=%08X SP=%08X ",st,a0,a1,a2,a4,a5,a6,a7,b13,b14,sp}
step 200000
traceflush
trace off,maincpu
quit
