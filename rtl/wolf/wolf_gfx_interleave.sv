// wolf_gfx_interleave.sv — combinational transform: linear MRA-part-stream byte address
// (as the 20 gfx chips arrive back-to-back, ordered u133,u132,u131,u130, u129,...,u110 --
// matching sim/make_wolf_gfx_hex.py's GROUPS list) -> the correct byte-interleaved
// destination address in the 32MB gfx region (matching ROM_LOAD32_BYTE's lane layout,
// mame-gospel/midway/midwunit.cpp ROM_START(umk3):884-909). Same transform as
// make_wolf_gfx_hex.py, done at download time instead of pre-processing the ROM file --
// mirrors this project's OWN precedent for the prog-ROM u54/u63 byte-lane interleave
// (done on-chip in Arcade-SmashTV.sv, per the MRA's own header comment).
//
// CHIP_SIZE = 0x100000 (1MB) is a power of 2, so chip_index/chip_off fall out of the
// linear address as pure bit-slices (no divide): chip_index = addr[24:20] (0..19),
// chip_off = addr[19:0]. group = chip_index[4:2] (0..4), lane = chip_index[1:0] (0..3).
// GROUP_BASE skips 0x1000000-0x13FFFFF (sockets U114-U117 empty on this board revision).
// dest = GROUP_BASE[group] + {chip_off, lane} (chip_off<<2 | lane, disjoint bit ranges).
`default_nettype none
module wolf_gfx_interleave (
    input  logic [24:0] lin_addr,     // 0..0x13FFFFF (20 chips x 1MB, MRA part order)
    output logic [24:0] dest_addr     // byte address in the 32MB gfx region
);
    wire [4:0] chip_index = lin_addr[24:20];
    wire [19:0] chip_off  = lin_addr[19:0];
    wire [2:0] group      = chip_index[4:2];
    wire [1:0] lane       = chip_index[1:0];

    logic [24:0] group_base;
    always_comb begin
        case (group)
            3'd0: group_base = 25'h0000000;
            3'd1: group_base = 25'h0400000;
            3'd2: group_base = 25'h0800000;
            3'd3: group_base = 25'h0C00000;
            3'd4: group_base = 25'h1400000;   // skips the 0x1000000 U114-U117 gap
            default: group_base = 25'h0000000;
        endcase
    end
    assign dest_addr = group_base + {chip_off, lane};
endmodule
`default_nettype wire
