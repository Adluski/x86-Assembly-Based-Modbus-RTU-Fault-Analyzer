# Modbus RTU Communication Fault Analyzer (8086 Assembly)

ADLD & CO Lab, Experiential Learning project, RVCE.

## What it does

This 8086 assembly program reads recorded Modbus RTU traffic and reports what
went wrong. The traffic is stored as test traces in the data segment. Each
record in a trace is a direction (master or slave), one data byte, and the gap
before that byte in ticks (1 tick = half a character time, about 0.573 ms at
9600 baud 8E1).

The program:

1. splits the byte stream into frames using the gap before each byte
   (0–3 ticks: same frame, 4–6 ticks: bad gap, 7+ ticks: new frame),
2. checks each frame's length, timing, CRC-16 and function code (03, 06 and
   exception replies),
3. matches each reply to its request and detects missing replies (timeouts),
4. prints one line per frame, e.g. `Frame 2 (S): CRC error`, and then the
   totals for each fault type.

All of the code is in one file, [src/modbus.asm](src/modbus.asm). It uses
11 procedures: INIT, READ_EVENT, FRAME_PARSER, CHECK_LENGTH, CHECK_TIMING,
CRC16, DECODE_FUNC, MATCH_REPLY, CLASSIFY_ERROR, UPDATE_COUNT and
PRINT_REPORT. Three small helpers (PRINT_STR, PRINT_NUM and PRINT_NTH) handle
the printing.

## How to run in EMU8086

**Not yet run in EMU8086.** It has only been assembled with JWasm and run in
the emu2 DOS emulator; see STATUS.md. These are the expected steps:

1. Open `src/modbus.asm` in EMU8086.
2. Click **Emulate**, then **Run**. Because of `.MODEL SMALL`, EMU8086 builds
   it as an .EXE.
3. The screen shows the CRC self-test result and a menu:
   - `1`–`8` runs one test,
   - `A` runs all eight in a row,
   - `Q` quits.

For a demo, run one test at a time. "Run all" prints about 120 lines, which
scrolls off the emulator screen. To show the CRC working, single-step the
`CRC16` procedure and watch AX, BL and CF change.

With MASM or TASM under DOSBox (not tried; see STATUS.md):
`masm modbus.asm;` then `link modbus;`, or `tasm modbus.asm` then `tlink modbus`.

## Test cases

| Test | Fault put in | Expected result |
|------|--------------|-----------------|
| T1 | None: normal 03 read and 06 write, each with its reply | All 4 frames OK |
| T2 | One data bit flipped in the 03 reply | Reply: CRC error |
| T3 | 5-tick gap inside a request; the master then repeats it | Frame 1: timing error (discarded), then OK, OK |
| T4 | Request with no reply; reply after 1800 ticks; last request with no reply | timeout, OK, timeout, timeout |
| T5 | Reply 83h with exception code 02 | Reply: exception |
| T6 | Reply from slave 2 instead of slave 1 | Reply: unmatched reply |
| T7 | 03 reply whose byte count says 4 but carries 2 data bytes | Reply: malformed |
| T8 | Valid reply that starts 300 ticks after the request | Reply: late reply |

[tests/expected.md](tests/expected.md) has the full trace bytes, the expected
lines and the totals for each test.

## Automated checking (Linux, optional)

`tools/` holds checking aids only. None of it is part of the program.

- `tools/reference.py` is a Python model of the same rules. It generates the
  T1–T8 trace data (with correct CRCs) in `src/modbus.asm` between the
  "generated" marker comments, and it prints the expected screen output.
- `tools/run_tests.sh` assembles the program with JWasm, runs it in the emu2
  DOS emulator with keys `A` then `Q`, and compares the whole screen output
  with the model.
- `tools/fuzz_compare.py` runs thousands of random traces through both the asm
  and the model and compares the results.

Both scripts expect JWasm and emu2 built in `~/tools` (or set `JWASM=` and
`EMU2=`).

## Team

- [Name 1, USN]
- [Name 2, USN]
- [Name 3, USN]

Guide: [Faculty name]
