import sys
# Ported opcode table from andlabs/tms34010disasm opcodetbl.go
def ui16(bits):
    x=0
    for b in bits: x=(x<<1)|b
    x <<= (16-len(bits))
    return x & 0xffff
def op(name,*bits): return (name, ui16(bits), ui16([1]*len(bits)))
def ja(name,c0,c1,c2,c3): return op(name,1,1,0,0,c0,c1,c2,c3,1,0,0,0,0,0,0,0)
T=[
 op("ABS",0,0,0,0,0,0,1,1,1,0,0), op("ADD",0,1,0,0,0,0,0), op("ADDC",0,1,0,0,0,0,1),
 op("ADDI_W",0,0,0,0,1,0,1,1,0,0,0), op("ADDI_L",0,0,0,0,1,0,1,1,0,0,1), op("ADDK",0,0,0,1,0,0),
 op("ADDXY",1,1,1,0,0,0,0), op("AND",0,1,0,1,0,0,0), op("ANDN",0,1,0,1,0,0,1),
 op("ANDNI",0,0,0,0,1,0,1,1,1,0,0), op("BTST_i",0,0,0,1,1,1), op("BTST_r",0,1,0,0,1,0,1),
 op("CALL",0,0,0,0,1,0,0,1,0,0,1), op("CALLA",0,0,0,0,1,1,0,1,0,1,0,1,1,1,1,1),
 op("CALLR",0,0,0,0,1,1,0,1,0,0,1,1,1,1,1,1), op("CLR",0,1,0,1,0,1,1),
 op("CLRC",0,0,0,0,0,0,1,1,0,0,1,0,0,0,0,0), op("CMP",0,1,0,0,1,0,0),
 op("CMPI_W",0,0,0,0,1,0,1,1,0,1,0), op("CMPI_L",0,0,0,0,1,0,1,1,0,1,1),
 op("CMPXY",1,1,1,0,0,1,0), op("CPW",1,1,1,0,0,1,1), op("CVXYL",1,1,1,0,1,0,0),
 op("DEC",0,0,0,1,0,1,0,0,0,0,1), op("DINT",0,0,0,0,0,0,1,1,0,1,1,0,0,0,0,0),
 op("DIVS",0,1,0,1,1,0,0), op("DIVU",0,1,0,1,1,0,1), op("DRAV",1,1,1,1,0,1,1),
 op("DSJ",0,0,0,0,1,1,0,1,1,0,0), op("DSJEQ",0,0,0,0,1,1,0,1,1,0,1),
 op("DSJNE",0,0,0,0,1,1,0,1,1,1,0), op("DSJS",0,0,1,1,1),
 op("EINT",0,0,0,0,1,1,0,1,0,1,1,0,0,0,0,0), op("EMU",0,0,0,0,0,0,0,1,0,0,0,0,0,0,0,0),
 op("EXGF0",1,1,0,1,0,1,0,1,0,0,0), op("EXGF1",1,1,0,1,0,1,1,1,0,0,0),
 op("EXGPC",0,0,0,0,0,0,0,1,0,0,1), op("FILL_L",0,0,0,0,1,1,1,1,1,1,0,0,0,0,0,0),
 op("FILL_XY",0,0,0,0,1,1,1,1,1,1,1,0,0,0,0,0), op("GETPC",0,0,0,0,0,0,0,1,0,1,0),
 op("GETST",0,0,0,0,0,0,0,1,1,0,0), op("INC",0,0,0,1,0,0,0,0,0,0,1),
 ja("JAUC",0,0,0,0), ja("JALO/JAC",1,0,0,0), ja("JALS",0,0,1,0), ja("JAHI",0,0,1,1),
 ja("JAHS/JANC",1,0,0,1), ja("JAEQ/JAZ",1,0,1,0), ja("JANE/JANZ",1,0,1,1),
 # a few more common ones the base table omits (from the TMS34010 UG), added for coverage:
 op("JRcc",1,1,0,0), op("MOVE_rr",0,1,0,0,1,1),  # crude MOVE reg,reg (0x4Cxx family)
 op("MOVI_W",0,0,0,0,1,0,0,1,1,0,0), op("MOVI_L",0,0,0,0,1,0,0,1,1,1,0),
 op("MOVK",0,0,0,1,1,0), op("MOVB_rm",0,0,1,0,1), op("MOVE_mr",1,0,0,0,1),
 op("SLL_k",0,0,1,0,0,0), op("SUB",0,1,0,0,0,1,0), op("SETF",0,0,0,0,0,1,0,1,1),
 op("RETS",0,0,0,0,1,0,0,1,0,1,1), op("TRAP",0,0,0,0,1,0,0,1,0,0,0),
]
# sort by mask descending so the most-specific match wins
T.sort(key=lambda e:-e[2])
def dis(w):
    for n,exp,mask in T:
        if (w & mask)==exp:
            # crude operand hints
            rd=w&0x1f; return f"{n:10s} (rd/field bits={rd:#04x})"
    return "???"
words=[int(x,16) for x in open(sys.argv[1]).read().split()]
start=int(sys.argv[2],16)  # program word index
n=int(sys.argv[3])
base=0xfff4edd0  # display address of start (adjust)
for i in range(n):
    w=words[start+i]
    print(f"{base+i*0x10:08x}: {w:04x}  {dis(w)}")
