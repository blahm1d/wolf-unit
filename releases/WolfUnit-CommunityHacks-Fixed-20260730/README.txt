Wolf-Unit community hacks -- fixed for the current family-master core
=====================================================================
2026-07-30. Use these INSTEAD of the community-packaged MRAs.

Why the community MRAs failed on the current core:
  1. They point at retired RBF names (Arcade-WolfUnit, Arcade-UMK3_SRT_ERASE).
     Best case nothing loads; worst case a stale pre-DCS-fix engineering build
     boots and hangs at the DCS sound warning.
  2. They omit the index-3 game-profile byte the family master REQUIRES
     (PIC response, input harness, socket map). These are MK3 / Maximum
     Hangtime code-base hacks: MK1 v5.1 -> profile 02, MK2 L3.1W -> profile 02,
     NBA Jam TE SE 5.0.5 -> profile 05.
  3. They omit the NVRAM index (no CMOS persistence).
  4. NBA TE SE only: the community MRA sends FIVE sound chips (U2-U6, 5 MB).
     On core builds BEFORE 2026-07-30 the DCS window was 4 MB -- U6 wrapped to
     offset zero and overwrote U2, the ADSP boot page, so the DCS never
     synced: stuck at the sound warning even with a correct MRA. The core's
     DCS window is now 8 MB (2026-07-30 build) and this MRA loads the full
     U2-U6 set. If you still see the sound warning on this game, update
     Arcade-WolfUnit-CRT-Adjust.rbf to the 2026-07-30 or later build.

Install:
  MRAs -> _Arcade/          ROM zips (unchanged, as downloaded) -> games/mame/
  Requires Arcade-WolfUnit-CRT-Adjust.rbf from WolfUnit-Master in _Arcade/cores/.
  ROM zips referenced: MK1_rel5.5.zip + mk1_wolf.zip, mk2_wolf_32w.zip +
  mk2_wolf_31w.zip, NBAJAM_TE_SE_EDITION_5.0.5_Wolf-UNIT.zip.

First boot of each title may run a one-time CMOS/factory init; that is normal.
Credit: hacks by Asure & Creeping1. No ROM data is distributed here.
