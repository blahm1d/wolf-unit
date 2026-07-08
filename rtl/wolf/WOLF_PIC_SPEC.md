# WOLF_PIC_SPEC — Midway serial-PIC security chip (UMK3 / Wolf-unit)

Transcription spec for `wolf_pic.sv`: the one faithful wrapper that replaces the
per-gate TB-stub cadence tower (io_r case4 bit12 whack-a-mole). Every rule below is
**transcribed from MAME 0.280 source** (`mame-gospel/midway/midwayic.cpp`,
`midwunit_m.cpp`, `midwunit.cpp`) and then **MAME-diffed** against the measured gospel
traces `mame-gospel/trace/picpoll.txt` and `mame-gospel/trace/freshreg.tr`. Source was
fetched verbatim from `mamedev/mame` tag `mame0280` (raw
`src/mame/midway/midwayic.{cpp,h}`).

Guardrail honored: the state machine is NOT guessed from traces — it is transcribed
from `midwayic.cpp`; the traces only *verify* the transcription.

---

## 0. Which device UMK3 uses (load-bearing)

`GAME( 1994, umk3, ..., wunit_picemu, ... init_umk3 ...)` — **midwunit.cpp:1742**.
`wunit_picemu(config)` instantiates `MIDWAY_SERIAL_PIC_EMU(config, m_midway_serial_pic_emu, 0)`
— **midwunit.cpp:666-670**. So UMK3's security chip is the **emu** device
(`midway_serial_pic_emu_device`), which wraps a **real PIC16C57** running its own ROM
(`required_device<pic16c57_device>`, **midwayic.h:79**; `PIC16C57(config, m_pic, 4000000)`,
**midwayic.cpp:316**).

**HW-fit consequence (architect-ratified):** we do NOT synthesize a PIC16C57. The PIC's
observable job is a *fixed, deterministic* byte-shift oracle. Its host-visible behavior
is byte-for-byte identical to the C++-modeled base device
`midway_serial_pic_device::{write,read,status_r}` (**midwayic.cpp:190-223**), whose
serial protocol is fully documented in source. The 17 response bytes are a per-game
constant (serial-number-derived; here captured live). So `wolf_pic.sv` = **a small
byte-shift FSM + a 16/17-entry response ROM + a status bit** — a few regs + one init
array on Cyclone V, no DSP/BRAM pressure. Structure ports 1:1 to the existing
`io_r case4 = (pic_status<<12) | snd_stat` mux already in `wolf_mem.sv`.

---

## 1. Host interface (the four bus taps)

All addresses are the 34010 logical addresses the boot code uses (from picpoll.txt
disassembly). Byte payload is bits [7:0] of the 34010 word.

| host op | 34010 access | MAME entry | device method |
|---|---|---|---|
| **command write** | `MOVE A0,@01600000h` (byte) | `security_w` **midwunit_m.cpp:347-353** (offset0, ACCESSING_BITS_0_7) | `pic.write(data)` |
| **response read** | `MOVE @01600000h,A0` | `security_r` **midwunit_m.cpp:338-343** | `A0 = pic.read()` |
| **status poll** | `MOVE @0187FFC0h,A0`, `BTST Ch,A0` | `io_r` case 4 **midwunit_m.cpp:118-124** | `(pic.status_r()<<12) | sound_state_r()` |
| **reset** | `io_w` off1 bit5 | `io_w` case 1 **midwunit_m.cpp:78-82** | `pic.reset_w(newword & 0x20)` |

`io_r`/`io_w` apply `m_ioshuffle[offset%16]` then `%8` (**midwunit_m.cpp:64,108**);
the wolf_mem io decode already reproduces this — the `0187FFC0` word decodes to io index 4.

`status_r` is placed in **bit 12** of the io word (`picret << 12`, **midwunit_m.cpp:124**).
The boot poll tests **bit 12 only** (`BTST Ch,A0`; picpoll.txt VERDICT (a)). The low 12
bits are `sound_state_r() = m_dcs->control_r()` (**midwunit_m.cpp:373-375**) and are a
**DON'T-CARE for the poll** (picpoll.txt VERDICT (c); observed low12 = 0xC00 throughout).

---

## 2. Behavioral contract — transcribed from the base device (byte-shift protocol)

The emu PIC reproduces the base `midway_serial_pic_device` protocol. That protocol is the
authoritative, synthesizable model:

### 2a. reset_w  (`midwayic.cpp:179-187`)
On **reset asserted** (`state` true; from io_w case1 with `newword & 0x20`): `m_idx = 0;
m_status = 0; m_buff = 0`. => FSM: clear read index, clear status, clear output latch.

### 2b. status_r  (`midwayic.cpp:190-193`)
Returns `m_status`. `m_status` = "the clock bit last written" (see 2d) — i.e. the poll's
bit12 mirrors the command-clock line. picpoll VERDICT (a): bit12 = "PIC has a response
bit ready"; a command write drops it, and it re-asserts after the PIC turnaround.

### 2c. read  (`midwayic.cpp:196-204`)
Returns `m_buff`; **side effect**: sets `m_status = 1`. This is the response byte the host
clocked out on the previous falling edge (2d).

### 2d. write  (`midwayic.cpp:207-223`) — the core shift engine
```
m_status = (data >> 4) & 1;          // status mirrors clock bit (bit4)
if (!m_status) {                     // on the FALLING edge of the clock
    if (data & 0x0f) m_buff = data & 0x0f;          // self-test echo: 0x1F/0x0F -> low nibble F
    else             m_buff = m_data[m_idx++ % 16]; // else clock out next response byte
}
```
Two rules, both load-bearing:
- **Self-test echo:** a write whose low nibble is nonzero (the boot's `0x1F` then `0x0F`)
  makes the next read return that low nibble (F). Comment at **midwayic.cpp:217**.
- **Response advance:** a write of `0x_0` (low nibble zero) on the falling edge clocks
  `m_data[m_idx++]` into `m_buff`; the next `read()` returns it and sets status=1.

`m_data[16]` is the serial-number response array, generated by `generate_serial_data`
(**midwayic.cpp:73-121**) — a deterministic function of game year + serial digits + the
`set_upper(528)` prefix (**midwunit.cpp:663**). For the emu PIC the equivalent 17-byte
stream is fixed per game; we capture it as a constant ROM (§3).

### 2e. emu host glue (for exact bit wiring, `midwayic.cpp:287-297`)
`write`: `m_command = data & 0x0f; m_clk = bit4`. `read`: returns `m_data_out`.
`status_r`: returns `m_status` (set by PIC port-C bit6, **midwayic.cpp:307-312**). This
confirms **bit4 = serial clock**, **low nibble = command**, matching 2d's `(data>>4)&1`
clock and `data&0x0f` command decomposition.

---

## 3. The response ROM (MEASURED oracle for the emu device)

The emu PIC's live output for **umk3** (fresh CMOS), captured in picpoll.txt SEC_R #1..#17
(the pre-blit anti-piracy read-back). This is the byte stream `read()` must return on
successive response-advance writes:

```
index:  0   1   2   3   4   5   6   7   8   9  10  11  12  13  14  15  16
byte:  00  F6  9A  01  DB  09  25  08  B4  60  6C  17  02  0E  4A  1E  2B
```
Index 0 = `00` is the first byte the host discards/aligns on; bytes 1..16 are the 16
`m_data[]` entries clocked through `m_idx % 16`. `wolf_pic.sv` holds these as an init
array `pic_rom[0:16]` (17 × 8-bit = trivial LUT init, no BRAM).

**NOTE:** these bytes are the serial-number-derived security response for THIS ROM set
(umk3 rev1.2). If the MRA/ROM changes revision, re-capture via the same picpoll method.

---

## 4. Status cadence (poll release) — MAME-diffed against picpoll.txt / freshreg.tr

From picpoll.txt VERDICT (a) + picstat.txt (the bit12 waveform):

- The boot poll loop (`@FFBBEC80`) writes command `0x10` once (`security_w`), then spins
  reading io_r case4 and testing bit12; it **releases on the first bit12 = 1**.
- **Contract for the FSM:** a command write with clock bit4=1 → status(bit0)=1; clock
  bit4=0 → status=0 (mirrors the clock, exactly `m_status=(data>>4)&1`, 2d). The real PIC
  adds a turnaround so status re-asserts ~3,120 maincpu cyc (~62 µs) after a write; for
  a *status-ready* stub the poll unsticks as soon as status can read back 1.
- **freshreg.tr diff:** the `;A0=.. A1=.. ST=..` maincpu trace (freshreg.dbg = `trace
  ...,noloop,{tracelog A0/A1/ST}; go 2000000`) is the register oracle the boot TB's
  `NOTE:` instrumentation diffs against at the poll PC. Poll release requires
  `A0 bit12 == 1` after the `BTST Ch` — i.e. `status_r()` bit0 having propagated into
  io word bit12. (This is also the P0017 discriminator: `BTST Ch` = bit12 via the TI
  1's-complement bit index; a status stub of 1 here retires the poll, exactly as the
  live release measured at cyc≈880,808 in picpoll.txt.)

**Two release modes the wrapper must satisfy:**
1. **io_r case4 poll** (early boot): status bit12 goes 1 → poll exits. Pure status gate;
   no response content consumed (picpoll VERDICT (b): 0 security_r reads before the flip).
2. **serial read-back** (downstream, gates factory init / first blit): 37 command writes
   toggle `0x10`/`0x00` (the serial clock) to clock out the 17 §3 bytes via `security_r`;
   the boot validates them. This is the `data & 0x0f == 0` response-advance path in 2d.

---

## 5. wolf_pic.sv — required structure (architect-ratified MAME-faithful)

```
module wolf_pic (
  input  clk, rst,
  input  cmd_we,  input [7:0] cmd_data,   // security_w  (@1600000 byte write)
  input  resp_re,                          // security_r  (@1600000 read, side-effect status=1)
  input  reset_w, input reset_val,         // io_w case1 bit5  -> reset_w(newword&0x20)
  output [7:0] resp_data,                  // -> security_r result (A0)
  output       status                       // -> io_r case4 bit12
);
  reg [7:0] pic_rom [0:16];  // §3 init: 00 F6 9A 01 DB 09 25 08 B4 60 6C 17 02 0E 4A 1E 2B
  reg [7:0] buff;            // m_buff
  reg [4:0] idx;             // m_idx (mod 16)  -- 5 bits so wrap is explicit
  reg       stat;            // m_status
  // reset_w: on (reset_val active per io_w&0x20 sense) -> idx=0; stat=0; buff=0   (2a)
  // cmd_we : stat <= cmd_data[4];                                                 (2d)
  //          if (!cmd_data[4]) buff <= (cmd_data[3:0]!=0) ? {4'h0,cmd_data[3:0]}  (self-test echo)
  //                                                       : pic_rom[idx], idx<=idx+1 (mod16)
  // resp_re: stat <= 1;                                                           (2c)
  assign resp_data = buff;
  assign status    = stat;
endmodule
```
`wolf_mem` io_r case4 stays `{status_bit? , ... , snd_stat[11:0]}` with status at bit12.
The reset sense: `io_w case1` passes `newword & 0x20` as `state`; base `reset_w` treats
**state-true = reset** (**midwayic.cpp:181** `if (state) { idx=status=buff=0; }`). Wire
`reset_val = io_word[5]` and reset the FSM when it is high.

**Optional turnaround:** to reproduce the ~3,120-cyc status re-assert delay (not required
for correctness — the poll only needs bit12=1 eventually), a small down-counter can hold
`stat` low after a write before letting it reflect the clock. For the poll+read-back
gates a direct `stat=cmd_data[4]` mirror is sufficient and matches the byte oracle.

---

## 6. Acceptance mapping (how §1-5 satisfy the gate)

- Every rule cites `midwayic.cpp` / `midwunit_m.cpp` / `midwunit.cpp` file:line (§1-5).
- §3 reproduces the 16/17 gospel read-back bytes
  `00,F6,9A,01,DB,09,25,08,B4,60,6C,17,02,0E,4A,1E,2B` (picpoll.txt SEC_R #1..#17).
- §4 reproduces `status_r` bit0 cadence = clock-bit mirror + first-bit12=1 release,
  matched against picstat.txt / freshreg.tr.
- The spec changes NO RTL yet (documentation only) → fresh-CMOS boot smoke stays
  8000/8000.
