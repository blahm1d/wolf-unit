// ============================================================================
// adsp2105.sv  --  ADSP-2105 core, behavioral instruction-atomic model
// ----------------------------------------------------------------------------
// Path-A recursive-loop DUT, increment #1.  Goal of this increment: reproduce
// MAME 0.280's per-instruction PC stream (umk3_pc.ref) for the DCS firmware
// boot.  Strategy: the program sequencer's default is pc<-pc+1, so implementing
// only the CONTROL-FLOW ops (JUMP imm, DO-UNTIL/CE, CALL/RTS) + the loop counter
// makes the PC stream match through all straight-line code; the first
// divergence marks the next op to implement.  Data-path (ALU/MAC/shifter) and
// cycle-accurate pipelining come in later increments, validated the same way.
//
// Encodings + semantics taken verbatim from MAME 0.280 gospel:
//   2100dasm.cpp (opcode fields), 2100ops.h (CONDITION/CE, reg groups).
// ============================================================================
module adsp2105 #(
    parameter PMFILE    = "pm.hex",
    parameter RESETFILE = "reset_at.hex" // captured reset stimulus: retired-instr-counts at
                                         // which the DCS reboots (host reset + watchdog),
                                         // extracted from MAME's trace (the '0000' entries).
) (
    input  wire        clk,
    input  wire        rst,
    output reg  [13:0] o_ppc,     // address of instruction just executed
    output reg         o_valid,   // strobes once per retired instruction
    output reg         o_unimpl   // set when an opcode class isn't handled yet
);
    // ---- memories ----------------------------------------------------------
    reg [23:0] pm [0:16383];      // program memory, 24-bit words
    reg [15:0] dm [0:16383];      // data memory, 16-bit
    // ---- register file (MAME reg_grp layout) -------------------------------
    // grp0 index 0..15: AX0 AX1 MX0 MX1 AY0 AY1 MY0 MY1 SI SE AR MR0 MR1 MR2 SR0 SR1
    reg [15:0] g0 [0:15];
    reg [15:0] g0a [0:15];        // alternate (secondary) core bank, swapped on MSTAT bit0
    reg [15:0] iR [0:7];          // I0..I7
    reg [15:0] mR [0:7];          // M0..M7 (signed)
    reg [15:0] lR [0:7];          // L0..L7 (modulo length; 0 => linear)
    reg [15:0] astat, mstat, sstat, imask, icntl, sb, px;
    reg [15:0] af, afa;           // ALU feedback register (not in g0) + its alt-bank copy
    reg [15:0] mf, mfa;           // MAC feedback register + its alt-bank copy
    reg [15:0] sba;               // alt-bank copy of sb
    reg [13:0] cntr;
    // DCS memory system: U2 sound ROM + banked data window (DM 0x2000-0x2FFF)
    reg [7:0]  u2 [0:1048575];    // U2 sound ROM bytes (= low byte of dcs region word)
    reg [10:0] data_bank;         // ROM data bank (set by DM($3000)); window=bank*0x1000

    // ---- sequencer state ---------------------------------------------------
    reg [13:0] pc;
    // loop stack
    reg [13:0] loop_end  [0:3];
    reg [3:0]  loop_cond [0:3];
    integer    loop_sp;
    // pc stack (for DO-UNTIL top + CALL return)
    reg [13:0] pc_stack [0:15];
    integer    pc_sp;
    // cntr stack
    reg [13:0] cntr_stack [0:3];
    integer    cntr_sp;
    // captured reset stimulus: reboot at each retired-instr-count in reset_ats[]
    integer    instr_count;
    reg [31:0] reset_ats [0:15];
    integer    reset_ptr;
    // firmware-driven SYSCONTROL soft-reboot (DM($3FFF)=reg with bit9): reload PM
    // from the CURRENT data_bank + reset CPU (does NOT reset the bank).
    reg        reboot_pending;
    reg [10:0] reboot_bank;
    // interrupt status stack {MSTAT,IMASK,ASTAT} + captured IRQ replay (count->vector)
    reg [15:0] stat_mstat [0:15];
    reg [15:0] stat_imask [0:15];
    reg [15:0] stat_astat [0:15];
    integer    stat_sp;
    reg [31:0] irq_at  [0:4095];
    reg [13:0] irq_vec [0:4095];
    integer    irq_ptr;

    localparam [13:0] NO_LOOP = 14'h3FFF; // sentinel: no active loop end

    // ---- ASTAT flag bits (layout per MAME condition_table indexing) --------
    // condition_table is indexed [cond<<8 | astat]; astat low bits: az an av ac as ...
    // We keep astat but do not yet compute ALU flags (increment #1), so flag
    // conditions evaluate against 0.  CE(14) and TRUE(15) are exact.
    function automatic integer cond_true(input [3:0] c);
        reg az, an, av, ac, as, mv;
        begin
            az = astat[0]; an = astat[1]; av = astat[2];
            ac = astat[3]; as = astat[4]; mv = astat[5];
            case (c)
                4'h0: cond_true = az;              // EQ
                4'h1: cond_true = !az;             // NE
                4'h2: cond_true = !((an^av)|az);   // GT
                4'h3: cond_true = (an^av)|az;      // LE
                4'h4: cond_true = an^av;           // LT
                4'h5: cond_true = !(an^av);        // GE
                4'h6: cond_true = av;              // AV
                4'h7: cond_true = !av;             // NOT AV
                4'h8: cond_true = ac;              // AC
                4'h9: cond_true = !ac;             // NOT AC
                4'hA: cond_true = as;              // NEG
                4'hB: cond_true = !as;             // POS
                4'hC: cond_true = mv;              // MV
                4'hD: cond_true = !mv;             // NOT MV
                4'hE: cond_true = 1'bx;            // CE - handled inline (mutates cntr)
                4'hF: cond_true = 1'b1;            // TRUE (always)
            endcase
        end
    endfunction

    // ---- register write via (group,index), per MAME reg_grp ----------------
    task automatic wr_reg(input [1:0] grp, input [3:0] idx, input [15:0] val);
        begin
            case (grp)
              2'd0: g0[idx] <= val;
              2'd1: case (idx) // I0-3,M0-3,L0-3,-,-,PMOVLAY,DMOVLAY
                      4'd0,4'd1,4'd2,4'd3: iR[idx]        <= val;
                      4'd4,4'd5,4'd6,4'd7: mR[idx-4]      <= val;
                      4'd8,4'd9,4'd10,4'd11: lR[idx-8]    <= val;
                      default: ; // PMOVLAY/DMOVLAY: overlay regs (later increment)
                    endcase
              2'd2: case (idx) // I4-7,M4-7,L4-7
                      4'd0,4'd1,4'd2,4'd3: iR[idx+4]      <= val;
                      4'd4,4'd5,4'd6,4'd7: mR[idx]        <= val;   // M4..M7 -> mR[4..7]
                      4'd8,4'd9,4'd10,4'd11: lR[idx-4]    <= val;   // L4..L7 -> lR[4..7]
                      default: ;
                    endcase
              2'd3: case (idx) // ASTAT MSTAT SSTAT IMASK ICNTL CNTR SB PX ...
                      4'd0: astat <= val;
                      4'd1: set_mstat(val);   // may swap register bank
                      4'd2: sstat <= val;
                      4'd3: imask <= val;
                      4'd4: icntl <= val;
                      4'd5: begin // CNTR write: push cntr stack, then load (wr_cntr)
                              cntr_stack[cntr_sp] <= cntr; cntr_sp <= cntr_sp + 1;
                              cntr <= val[13:0];
                            end
                      4'd6: sb <= val;
                      4'd7: px <= val;
                      default: ;
                    endcase
            endcase
        end
    endtask

    function automatic [15:0] rd_reg(input [1:0] grp, input [3:0] idx);
        begin
            case (grp)
              2'd0: rd_reg = g0[idx];
              2'd1: case (idx)
                      4'd0,4'd1,4'd2,4'd3: rd_reg = iR[idx];
                      4'd4,4'd5,4'd6,4'd7: rd_reg = mR[idx-4];
                      4'd8,4'd9,4'd10,4'd11: rd_reg = lR[idx-8];
                      default: rd_reg = 16'h0;
                    endcase
              2'd2: case (idx)
                      4'd0,4'd1,4'd2,4'd3: rd_reg = iR[idx+4];
                      4'd4,4'd5,4'd6,4'd7: rd_reg = mR[idx];
                      4'd8,4'd9,4'd10,4'd11: rd_reg = lR[idx-4];
                      default: rd_reg = 16'h0;
                    endcase
              2'd3: case (idx)
                      4'd0: rd_reg = astat; 4'd1: rd_reg = mstat;
                      4'd2: rd_reg = sstat; 4'd3: rd_reg = imask;
                      4'd4: rd_reg = icntl; 4'd5: rd_reg = {2'b0,cntr};
                      4'd6: rd_reg = sb;    4'd7: rd_reg = px;
                      default: rd_reg = 16'h0;
                    endcase
            endcase
        end
    endfunction

    // ---- ALU (per MAME 2100ops.hxx). ASTAT: AZ=b0 AN=b1 AV=b2 AC=b3 AS=b4 ----
    function [15:0] alu_xread(input [2:0] xi); // {AX0 AX1 AR MR0 MR1 MR2 SR0 SR1}
        case (xi)
          3'd0: alu_xread=g0[0];  3'd1: alu_xread=g0[1];
          3'd2: alu_xread=g0[10]; 3'd3: alu_xread=g0[11];
          3'd4: alu_xread=g0[12]; 3'd5: alu_xread=g0[13];
          3'd6: alu_xread=g0[14]; 3'd7: alu_xread=g0[15];
        endcase
    endfunction
    function [15:0] alu_yread(input [1:0] yi); // {AY0 AY1 AF 0}
        case (yi)
          2'd0: alu_yread=g0[4]; 2'd1: alu_yread=g0[5];
          2'd2: alu_yread=af;    2'd3: alu_yread=16'h0;
        endcase
    endfunction
    function [15:0] c_nz(input [15:0] a, input [31:0] r); // N (bit15) + Z
        begin
            c_nz = a;
            if ((r & 32'h0000ffff)==0) c_nz = c_nz | 16'h0001;
            c_nz = c_nz | ((r >> 14) & 16'h0002);
        end
    endfunction
    function [15:0] c_v(input [15:0] a, input [31:0] s, input [31:0] d, input [31:0] r);
        c_v = a | (((s ^ d ^ r ^ (r>>1)) >> 13) & 16'h0004);   // V per MAME CALC_V
    endfunction

    task automatic alu_exec(input [3:0] sub, input [15:0] xv, input [15:0] yv, input dst_af);
        reg [16:0] r; reg [15:0] astn; reg cin; reg [31:0] s32,d32,r32;
        begin
            cin  = astat[3];                  // C flag as 0/1
            astn = astat & ~16'h000F;         // CLR_FLAGS (m_astat_clear = ~0x0F)
            case (sub)
              4'h0: r = {1'b0, yv};                                 // PASS Y
              4'h1: r = {1'b0, yv} + 17'd1;                         // Y+1
              4'h2: r = {1'b0, xv} + {1'b0, yv} + {16'h0,cin};      // X+Y+C
              4'h3: r = {1'b0, xv} + {1'b0, yv};                    // X+Y
              4'h4: r = {1'b0, (~yv)};                              // NOT Y
              4'h5: r = 17'h0 - {1'b0, yv};                         // -Y
              4'h6: r = {1'b0, xv} - {1'b0, yv} + {16'h0,cin} - 17'd1; // X-Y+C-1
              4'h7: r = {1'b0, xv} - {1'b0, yv};                    // X-Y
              4'h8: r = {1'b0, yv} - 17'd1;                         // Y-1
              4'h9: r = {1'b0, yv} - {1'b0, xv};                    // Y-X
              4'ha: r = {1'b0, yv} - {1'b0, xv} + {16'h0,cin} - 17'd1; // Y-X+C-1
              4'hb: r = {1'b0, (~xv)};                              // NOT X
              4'hc: r = {1'b0, (xv & yv)};                          // X AND Y
              4'hd: r = {1'b0, (xv | yv)};                          // X OR Y
              4'he: r = {1'b0, (xv ^ yv)};                          // X XOR Y
              4'hf: r = xv[15] ? (17'h0 - {1'b0,xv}) : {1'b0,xv};   // ABS X
            endcase
            astn = c_nz(astn, {15'h0, r});
            s32 = {16'h0, xv}; d32 = {16'h0, yv}; r32 = {15'h0, r};
            case (sub)
              4'h2,4'h3: begin astn=c_v(astn,s32,d32,r32); astn=astn | ((r32>>13)&16'h0008); end
              4'h6,4'h7: begin astn=c_v(astn,s32,d32,r32); astn=astn | (((~r32)>>13)&16'h0008); end
              4'h9,4'ha: begin astn=c_v(astn,d32,s32,r32); astn=astn | (((~r32)>>13)&16'h0008); end
              4'h1: if(yv==16'h7fff) astn=astn|16'h0004; else if(yv==16'hffff) astn=astn|16'h0008;
              4'h5: begin if(yv==16'h8000) astn=astn|16'h0004; if(yv==16'h0000) astn=astn|16'h0008; end
              4'h8: if(yv==16'h8000) astn=astn|16'h0004; else if(yv==16'h0000) astn=astn|16'h0008;
              4'hf: begin astn = astat & ~16'h001F; if(xv==16'h0) astn=astn|16'h0001;
                          if(xv==16'h8000) astn=astn|16'h0006; if(xv[15]) astn=astn|16'h0010; end
              default: ; // logical ops: N,Z only
            endcase
            astat <= astn;
            if (dst_af) af <= r[15:0]; else g0[10] <= r[15:0]; // AR = g0[10]
        end
    endtask

    // ---- MAC unit (per MAME 2100ops.h mac_op_mr). MR 40-bit = {MR2[7:0],MR1,MR0} --
    function [15:0] mac_xread(input [2:0] xi); // {MX0 MX1 AR MR0 MR1 MR2 SR0 SR1}
        case (xi)
          3'd0: mac_xread=g0[2];  3'd1: mac_xread=g0[3];
          3'd2: mac_xread=g0[10]; 3'd3: mac_xread=g0[11];
          3'd4: mac_xread=g0[12]; 3'd5: mac_xread=g0[13];
          3'd6: mac_xread=g0[14]; 3'd7: mac_xread=g0[15];
        endcase
    endfunction
    function [15:0] mac_yread(input [1:0] yi); // {MY0 MY1 MF 0}
        case (yi)
          2'd0: mac_yread=g0[6]; 2'd1: mac_yread=g0[7];
          2'd2: mac_yread=mf;    2'd3: mac_yread=16'h0;
        endcase
    endfunction
    task automatic mac_exec(input [3:0] sub);
        reg [15:0] xv, yv; reg xs, ys; reg [1:0] acc; reg rnd, sh;
        reg signed [32:0] xe, ye; reg signed [63:0] prod, r, mrold; reg [8:0] ov;
        begin
            if (sub != 4'h0) begin
                xv = mac_xread(op[10:8]); yv = mac_yread(op[12:11]);
                case (sub)  // X,Y signedness
                  4'h1,4'h2,4'h3,4'h4,4'h8,4'hC: begin xs=1'b1; ys=1'b1; end // SS
                  4'h5,4'h9,4'hD:                begin xs=1'b1; ys=1'b0; end // SU
                  4'h6,4'hA,4'hE:                begin xs=1'b0; ys=1'b1; end // US
                  default:                       begin xs=1'b0; ys=1'b0; end // UU
                endcase
                case (sub)  // accumulate
                  4'h2,4'h8,4'h9,4'hA,4'hB: acc=2'd1; // MR + X*Y
                  4'h3,4'hC,4'hD,4'hE,4'hF: acc=2'd2; // MR - X*Y
                  default:                  acc=2'd0; // X*Y
                endcase
                rnd = (sub==4'h1)||(sub==4'h2)||(sub==4'h3);
                sh  = ~mstat[4];   // shift = ((MSTAT_INTEGER)>>4)^1; fractional(default)=1
                xe  = xs ? $signed({{17{xv[15]}}, xv}) : $signed({17'b0, xv});
                ye  = ys ? $signed({{17{yv[15]}}, yv}) : $signed({17'b0, yv});
                prod = xe * ye;
                if (sh) prod = prod <<< 1;
                mrold = $signed({{24{g0[13][7]}}, g0[13][7:0], g0[12], g0[11]});
                case (acc)
                  2'd1:    r = mrold + prod;
                  2'd2:    r = mrold - prod;
                  default: r = prod;
                endcase
                if (rnd) begin
                    r = r + 64'sh8000;
                    if (prod[15:0] == 16'h8000) r[16] = 1'b0;   // round half to even
                end
                ov = r[39:31];
                if (ov != 9'h000 && ov != 9'h1ff) astat <= astat | 16'h0020; // SET_MV
                else                              astat <= astat & ~16'h0020; // CLR_MV
                g0[11] <= r[15:0]; g0[12] <= r[31:16]; g0[13] <= {{8{r[39]}}, r[39:32]};
            end
        end
    endtask

    // ---- hardware boot: reload internal PM from U2 bank 0 (load_boot_data) --
    // pagelen=(U2[3]+1)*8 opcodes; PM[j] = 3 bytes U2[4j..4j+2]. Matches MAME dcs_boot
    // on every reset (bank reset to 0). PM beyond the page keeps overlay content.
    task automatic boot_load(input [10:0] bank);
        integer bj, plen; reg [23:0] base;
        begin
            base = bank << 12;                     // bank*0x1000 byte-index into U2 (1 byte/word)
            plen = ({8'h0, u2[base+3]} + 1) * 8;   // pagelen from byte 3 of the bank
            for (bj=0; bj<plen; bj=bj+1)
                pm[bj] <= {u2[base+4*bj], u2[base+4*bj+1], u2[base+4*bj+2]};
        end
    endtask

    // ---- MSTAT write: swap core register bank when MSTAT_BANK(bit0) changes -
    task automatic set_mstat(input [15:0] nm);
        integer j; reg [15:0] t;
        begin
            if ((nm ^ mstat) & 16'h0001) begin  // secondary-register-bank toggle
                for (j=0;j<16;j=j+1) begin t=g0[j]; g0[j]<=g0a[j]; g0a[j]<=t; end
                afa <= af; af <= afa;
                mfa <= mf; mf <= mfa;
                sba <= sb; sb <= sba;
            end
            mstat <= nm;
        end
    endtask

    // ---- data-memory read with banked ROM window (DM 0x2000-0x2FFF) --------
    function [15:0] dm_read(input [15:0] addr);
        reg [19:0] ri;
        begin
            if (addr >= 16'h2000 && addr <= 16'h2fff) begin
                ri = (data_bank << 12) + {8'h0, addr[11:0]};  // word idx into ROM
                dm_read = {8'hFF, u2[ri]};                    // dcs word = FF|lowbyte
            end else
                dm_read = dm[addr[13:0]];
        end
    endfunction

    // ---- shifter (LSHIFT modes 0-3; SR mirrored in g0[14]=SR0, g0[15]=SR1) --
    task automatic shift_do(input [3:0] mode, input [2:0] xi, input signed [7:0] sc);
        reg [15:0] xr; reg [31:0] xext, res;
        begin
            case (xi) // shift_xop: SI ?? AR MR0 MR1 MR2 SR0 SR1
              3'd0: xr=g0[8];  3'd2: xr=g0[10]; 3'd3: xr=g0[11]; 3'd4: xr=g0[12];
              3'd5: xr=g0[13]; 3'd6: xr=g0[14]; 3'd7: xr=g0[15]; default: xr=16'h0;
            endcase
            xext = mode[1] ? {16'h0, xr} : {xr, 16'h0};       // bit1: 0=HI,1=LO
            if (sc >= 0) res = (sc < 32)      ? (xext << sc)     : 32'h0;
            else         res = ((-sc) < 32)   ? (xext >> (-sc))  : 32'h0;
            if (mode[0]) res = {g0[15], g0[14]} | res;         // bit0: OR variant
            g0[14] <= res[15:0]; g0[15] <= res[31:16];
        end
    endtask

    // ---- init --------------------------------------------------------------
    integer k;
    integer romfd;
    initial begin
        for (k=0;k<16384;k=k+1) begin pm[k]=24'h0; dm[k]=16'h0; end
        for (k=0;k<16;k=k+1) reset_ats[k]=32'hFFFFFFFF;
        data_bank = 11'h0;
        romfd = $fopen("../rom/u2.bin", "rb");
        if (romfd) begin k = $fread(u2, romfd); $fclose(romfd); end
        for (k=0;k<4096;k=k+1) begin irq_at[k]=32'hFFFFFFFF; irq_vec[k]=14'h0; end
        $readmemh(PMFILE, pm);
        $readmemh(RESETFILE, reset_ats);
        $readmemh("irq_at.hex",  irq_at);
        $readmemh("irq_vec.hex", irq_vec);
    end

    // ---- main instruction-atomic step -------------------------------------
    reg [23:0] op;
    reg [7:0]  hi;
    reg [13:0] tgt;
    reg [1:0]  grp;  reg [3:0] ridx;  reg [13:0] daddr;
    reg [2:0]  iidx, midx;
    reg        do_loop_back, do_loop_exit;
    reg [15:0] mstat_tmp, dmv;
    integer    li;

    always @(posedge clk) begin
        if (rst) begin
            pc <= 14'h0000; o_valid <= 1'b0; o_unimpl <= 1'b0; o_ppc <= 14'h0;
            loop_sp <= 0; pc_sp <= 0; cntr_sp <= 0; cntr <= 14'h0;
            astat<=0; mstat<=0; sstat<=0; imask<=0; icntl<=0; sb<=0; px<=0; af<=0; afa<=0; mf<=0; mfa<=0; sba<=0;
            for (k=0;k<8;k=k+1) begin iR[k]<=0; mR[k]<=0; lR[k]<=0; end
            for (k=0;k<16;k=k+1) begin g0[k]<=0; g0a[k]<=0; end
            for (k=0;k<4;k=k+1)  loop_end[k]<=NO_LOOP;
            instr_count <= 0; reset_ptr <= 0; stat_sp <= 0; irq_ptr <= 0;
            data_bank <= 11'h0; reboot_pending <= 1'b0; boot_load(11'h0); // power-on boot, bank 0
        end else if (reboot_pending) begin
            // ---- SYSCONTROL soft-reboot: reset CPU, reload PM from CURRENT bank ----
            pc <= 14'h0000; o_valid <= 1'b0; o_unimpl <= 1'b0;
            loop_sp <= 0; pc_sp <= 0; cntr_sp <= 0; cntr <= 14'h0; stat_sp <= 0;
            astat<=0; mstat<=0; sstat<=0; imask<=0; icntl<=0; sb<=0; px<=0; af<=0; afa<=0; mf<=0; mfa<=0; sba<=0;
            for (k=0;k<8;k=k+1) begin iR[k]<=0; mR[k]<=0; lR[k]<=0; end
            for (k=0;k<16;k=k+1) begin g0[k]<=0; g0a[k]<=0; end
            for (k=0;k<4;k=k+1)  loop_end[k]<=NO_LOOP;
            boot_load(reboot_bank);        // reload from the bank selected before the write
            reboot_pending <= 1'b0;
        end else if (reset_ptr < 16 && instr_count == reset_ats[reset_ptr]) begin
            // ---- captured async reset (host/watchdog): reset bank to 0 + reload bank 0 ----
            pc <= 14'h0000; o_valid <= 1'b0; o_unimpl <= 1'b0;
            loop_sp <= 0; pc_sp <= 0; cntr_sp <= 0; cntr <= 14'h0; stat_sp <= 0;
            astat<=0; mstat<=0; sstat<=0; imask<=0; icntl<=0; sb<=0; px<=0; af<=0; afa<=0; mf<=0; mfa<=0; sba<=0;
            for (k=0;k<8;k=k+1) begin iR[k]<=0; mR[k]<=0; lR[k]<=0; end
            for (k=0;k<16;k=k+1) begin g0[k]<=0; g0a[k]<=0; end
            for (k=0;k<4;k=k+1)  loop_end[k]<=NO_LOOP;
            reset_ptr <= reset_ptr + 1;
            data_bank <= 11'h0; boot_load(11'h0);
        end else if (irq_ptr < 4096 && instr_count == irq_at[irq_ptr]) begin
            // ---- captured interrupt: push return PC + status, vector, mask IMASK ----
            pc_stack[pc_sp]       <= pc;           pc_sp   <= pc_sp + 1;   // return addr
            stat_mstat[stat_sp]   <= mstat;
            stat_imask[stat_sp]   <= imask;
            stat_astat[stat_sp]   <= astat;        stat_sp <= stat_sp + 1;
            // mask per nesting (indx = (vec-4)/4); icntl bit4 = nesting enable
            imask <= icntl[4] ? (imask & ~(6'h3f >> ((irq_vec[irq_ptr]-14'h4) >> 2)))
                              : (imask & ~16'h003f);
            pc <= irq_vec[irq_ptr];
            irq_ptr <= irq_ptr + 1;
            o_valid <= 1'b0;                        // entry is a bubble (no retired instr)
        end else begin
            // -------- fetch --------
            o_ppc   <= pc;
            o_valid <= 1'b1;
            o_unimpl<= 1'b0;
            instr_count <= instr_count + 1;   // count retired instructions
            op = pm[pc];
            hi = op[23:16];

            // -------- sequencer default advance (with loop handling) --------
            do_loop_back = 1'b0; do_loop_exit = 1'b0;
            if (loop_sp != 0 && pc == loop_end[loop_sp-1]) begin
                if (loop_cond[loop_sp-1] == 4'hE) begin
                    // CE: predecrement cntr; >0 keep looping else exit+pop cntr
                    if ($signed({1'b0,cntr}) - 1 > 0) begin
                        cntr <= cntr - 1'b1; do_loop_back = 1'b1;
                    end else begin
                        cntr <= cntr - 1'b1;
                        cntr <= cntr_stack[cntr_sp-1]; cntr_sp <= cntr_sp - 1; // pop restores
                        do_loop_exit = 1'b1;
                    end
                end else if (cond_true(loop_cond[loop_sp-1])) begin
                    do_loop_back = 1'b1;          // condition not yet met -> loop
                end else begin
                    do_loop_exit = 1'b1;          // met -> fall through
                end
            end

            if (do_loop_back)      pc <= pc_stack[pc_sp-1];
            else if (do_loop_exit) begin
                loop_sp <= loop_sp - 1; pc_sp <= pc_sp - 1; pc <= pc + 1'b1;
            end else               pc <= pc + 1'b1;

            // -------- execute (control-flow + counter effects) --------------
            case (hi)
              8'h00: ; // NOP

              8'h0A: begin  // conditional RTS / RTI
                  if (op[3:0]==4'hF || cond_true(op[3:0])) begin
                      pc <= pc_stack[pc_sp-1]; pc_sp <= pc_sp - 1;   // pop return PC
                      if (op[4]) begin                               // RTI: restore status
                          set_mstat(stat_mstat[stat_sp-1]);          // may swap bank back
                          imask <= stat_imask[stat_sp-1];
                          astat <= stat_astat[stat_sp-1];
                          stat_sp <= stat_sp - 1;
                      end
                  end
              end

              8'h0C: begin  // mode control: set/clear MSTAT bits (swap bank if BANK toggles)
                  mstat_tmp = mstat;
                  if (op[5])  mstat_tmp = (mstat_tmp & ~16'h0001) | ((op>>4) & 16'h0001); // BANK
                  if (op[7])  mstat_tmp = (mstat_tmp & ~16'h0002) | ((op>>5) & 16'h0002); // REVERSE
                  if (op[9])  mstat_tmp = (mstat_tmp & ~16'h0004) | ((op>>6) & 16'h0004); // STICKYV
                  if (op[11]) mstat_tmp = (mstat_tmp & ~16'h0008) | ((op>>7) & 16'h0008); // SATURATE
                  set_mstat(mstat_tmp);
              end

              8'h0D: // internal data register move: reg_grp[a][b] = reg_grp[c][d]
                  wr_reg(op[11:10], op[7:4], rd_reg(op[9:8], op[3:0]));

              8'h0E: begin // conditional shift (sc = SE)
                  if (op[3:0]==4'hF || cond_true(op[3:0])) begin
                      if (op[14:11] < 4'd4) shift_do(op[14:11], op[10:8], g0[9][7:0]);
                      else o_unimpl <= 1'b1;
                  end
              end

              8'h0F: begin // shift immediate (sc = signed op[7:0])
                  if (op[14:11] < 4'd4) shift_do(op[14:11], op[10:8], op[7:0]);
                  else o_unimpl <= 1'b1;
              end

              8'h12,8'h13: begin // shift (sc=SE) + DM(I,M) r/w  [dag1 I0-3]
                  if (op[14:11] < 4'd4) shift_do(op[14:11], op[10:8], g0[9][7:0]);
                  else o_unimpl <= 1'b1;
                  iidx = {1'b0, op[3:2]}; midx = {1'b0, op[1:0]};
                  if (op[15]) dm[ iR[iidx][13:0] ] <= rd_reg(2'd0, op[7:4]);
                  else        wr_reg(2'd0, op[7:4], dm_read( iR[iidx] ));
                  iR[iidx] <= (iR[iidx] + mR[midx]) & 16'h3fff;
              end

              8'h14,8'h15,8'h16,8'h17: begin           // DO <addr> UNTIL <cond>
                  loop_end [loop_sp] <= op[17:4];
                  loop_cond[loop_sp] <= op[3:0];
                  loop_sp            <= loop_sp + 1;
                  pc_stack[pc_sp]    <= pc + 1'b1;      // loop top = next instr
                  pc_sp              <= pc_sp + 1;
              end

              8'h18,8'h19,8'h1A,8'h1B,                  // conditional JUMP/CALL imm (op[18]=CALL)
              8'h1C,8'h1D,8'h1E,8'h1F: begin
                  tgt = op[17:4];
                  if (op[3:0] == 4'hF || cond_true(op[3:0])) begin
                      if (op[18]) begin                 // CALL: push return address (pc+1)
                          pc_stack[pc_sp] <= pc + 1'b1; pc_sp <= pc_sp + 1;
                      end
                      pc <= tgt;                        // overrides default advance
                  end
              end

              8'h20,8'h21,8'h22,8'h23,8'h24,8'h25,8'h26,8'h27: begin // conditional ALU/MAC
                  // opindex=op[17:13]; bit4(op[17])=1 => ALU, =0 => MAC. dest=op[18] (0=AR,1=AF)
                  if (!op[4] && (op[3:0]==4'hF || cond_true(op[3:0]))) begin
                      if (op[17])       // ALU op
                          alu_exec(op[16:13], alu_xread(op[10:8]), alu_yread(op[12:11]), op[18]);
                      else if (!op[18]) // MAC op, dest MR
                          mac_exec(op[16:13]);
                      else
                          o_unimpl <= 1'b1;   // MAC dest MF — later
                  end
              end

              8'h30,8'h31,8'h32,8'h33,8'h34,8'h35,8'h36,8'h37, // load non-data reg imm (14b)
              8'h38,8'h39,8'h3A,8'h3B,8'h3C,8'h3D,8'h3E,8'h3F: begin
                  grp  = op[19:18]; ridx = op[3:0];
                  wr_reg(grp, ridx, {2'b0, op[17:4]});
              end

              8'h40,8'h41,8'h42,8'h43,8'h44,8'h45,8'h46,8'h47, // load data reg imm (16b)
              8'h48,8'h49,8'h4A,8'h4B,8'h4C,8'h4D,8'h4E,8'h4F: begin
                  wr_reg(2'd0, op[3:0], op[19:4]);
              end

              8'h50,8'h51,8'h52,8'h53,8'h54,8'h55,8'h56,8'h57, // ALU/MAC + PM(I,M) r/w
              8'h58,8'h59,8'h5A,8'h5B,8'h5C,8'h5D,8'h5E,8'h5F: begin
                  if (op[17:13] != 5'h0) begin   // parallel ALU/MAC
                      if (op[17])       alu_exec(op[16:13], alu_xread(op[10:8]), alu_yread(op[12:11]), op[18]);
                      else if (!op[18]) mac_exec(op[16:13]);
                      else              o_unimpl <= 1'b1;
                  end
                  iidx = {1'b1, op[3:2]};   // I4 + BIT(op,2,2)  -> index 4..7
                  midx = {1'b1, op[1:0]};   // M4 + BIT(op,0,2)
                  // PM data access is 24-bit via PX: reg=PM[23:8], px=PM[7:0]; PM=(reg<<8)|px
                  if (op[19]) begin
                      pm[ iR[iidx] ] <= {rd_reg(2'd0, op[7:4]), px[7:0]};      // PM(I,M)=reg
                  end else begin
                      wr_reg(2'd0, op[7:4], pm[ iR[iidx] ][23:8]);             // reg=PM[23:8]
                      px <= {8'h0, pm[ iR[iidx] ][7:0]};                       // px=PM[7:0]
                  end
                  iR[iidx] <= (iR[iidx] + mR[midx]) & 16'h3fff; // post-modify (L=0 linear)
              end

              8'h60,8'h61,8'h62,8'h63,8'h64,8'h65,8'h66,8'h67, // ALU/MAC + DM(I,M) r/w
              8'h68,8'h69,8'h6A,8'h6B,8'h6C,8'h6D,8'h6E,8'h6F,
              8'h70,8'h71,8'h72,8'h73,8'h74,8'h75,8'h76,8'h77,
              8'h78,8'h79,8'h7A,8'h7B,8'h7C,8'h7D,8'h7E,8'h7F: begin
                  if (op[17:13] != 5'h0) begin      // parallel ALU/MAC op
                      if (op[17])       alu_exec(op[16:13], alu_xread(op[10:8]), alu_yread(op[12:11]), op[18]);
                      else if (!op[18]) mac_exec(op[16:13]);
                      else              o_unimpl <= 1'b1;
                  end
                  iidx = {op[20], op[3:2]};  // (BIT20?4:0)+I(0..3)
                  midx = {op[20], op[1:0]};
                  if (op[19]) dm[ iR[iidx][13:0] ] <= rd_reg(2'd0, op[7:4]); // DM(I,M)=reg
                  else        wr_reg(2'd0, op[7:4], dm_read( iR[iidx] ));     // reg=DM(I,M) (ROM window)
                  iR[iidx] <= (iR[iidx] + mR[midx]) & 16'h3fff;
              end

              8'h80,8'h81,8'h82,8'h83,8'h84,8'h85,8'h86,8'h87, // DM(imm) r/w
              8'h88,8'h89,8'h8A,8'h8B,8'h8C,8'h8D,8'h8E,8'h8F,
              8'h90,8'h91,8'h92,8'h93,8'h94,8'h95,8'h96,8'h97,
              8'h98,8'h99,8'h9A,8'h9B,8'h9C,8'h9D,8'h9E,8'h9F: begin
                  daddr = op[17:4]; grp = op[19:18]; ridx = op[3:0];
                  if (op[20]) begin
                      dmv = rd_reg(grp, ridx);
                      if (daddr == 14'h3000) data_bank <= dmv;      // ROM bank select (low 11b)
                      else begin
                          dm[daddr] <= dmv;                          // DM(addr)=reg
                          if (daddr == 14'h3FFF && dmv[9])           // SYSCONTROL bit9 -> soft reboot
                              begin reboot_pending <= 1'b1; reboot_bank <= data_bank; end
                      end
                  end else
                      wr_reg(grp, ridx, dm_read({2'b0,daddr}));     // reg=DM(addr) (ROM window)
              end

              8'hB0,8'hB1,8'hB2,8'hB3,8'hB4,8'hB5,8'hB6,8'hB7, // DM(I,M)=imm
              8'hB8,8'hB9,8'hBA,8'hBB,8'hBC,8'hBD,8'hBE,8'hBF: begin
                  iidx = {op[20], op[3:2]}; midx = {op[20], op[1:0]};
                  dm[ iR[iidx] ] <= op[19:4];
                  iR[iidx] <= iR[iidx] + mR[midx];
              end

              default: o_unimpl <= 1'b1;  // not yet implemented: sequencer already did pc++
            endcase
        end
    end
endmodule
