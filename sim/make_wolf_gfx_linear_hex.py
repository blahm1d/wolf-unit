#!/usr/bin/env python3
# make_wolf_gfx_linear_hex.py -- the RAW linear concatenation of the 20 gfx chips in MRA
# <rom index="1"> part order (u133,u132,u131,u130, u129,...,u110) -- i.e. exactly the byte
# stream that arrives via ioctl_download BEFORE wolf_gfx_interleave transforms it. Used only
# to verify the RTL transform against the already-verified interleaved sim/build/umk3_gfx.hex
# (make_wolf_gfx_hex.py); NOT used at runtime (the real ioctl_download stream comes from the
# MRA directly).
import sys, zipfile

ZIP = sys.argv[1] if len(sys.argv) > 1 else r"D:/deck/fpga/umk3/roms/umk3.zip"
DST = "sim/build/umk3_gfx_linear.hex"
CHIP_SIZE = 0x100000

CHIPS = [
    "l1_mortal_kombat_3_u133_game_rom.u133", "l1_mortal_kombat_3_u132_game_rom.u132",
    "l1_mortal_kombat_3_u131_game_rom.u131", "l1_mortal_kombat_3_u130_game_rom.u130",
    "l1_mortal_kombat_3_u129_game_rom.u129", "l1_mortal_kombat_3_u128_game_rom.u128",
    "l1_mortal_kombat_3_u127_game_rom.u127", "l1_mortal_kombat_3_u126_game_rom.u126",
    "l1_mortal_kombat_3_u125_game_rom.u125", "l1_mortal_kombat_3_u124_game_rom.u124",
    "l1_mortal_kombat_3_u123_game_rom.u123", "l1_mortal_kombat_3_u122_game_rom.u122",
    "umk-u121.bin", "umk-u120.bin", "umk-u119.bin", "umk-u118.bin",
    "umk-u113.bin", "umk-u112.bin", "umk-u111.bin", "umk-u110.bin",
]

def main():
    z = zipfile.ZipFile(ZIP)
    out = bytearray(len(CHIPS) * CHIP_SIZE)
    for i, name in enumerate(CHIPS):
        d = z.read(name)
        assert len(d) == CHIP_SIZE, f"{name}: expected {CHIP_SIZE}, got {len(d)}"
        out[i*CHIP_SIZE:(i+1)*CHIP_SIZE] = d
    with open(DST, "w", newline="\n") as f:
        f.write("\n".join(f"{b:02x}" for b in out) + "\n")
    print(f"wrote {DST}: {len(out)} bytes ({len(CHIPS)} chips x {CHIP_SIZE})")

if __name__ == "__main__":
    main()
