# Modbus RTU Communication Fault Analyzer (8086 Assembly)

ADLD & CO Lab, Experiential Learning project, RVCE.

## What it does

This 8086 assembly program reads recorded Modbus RTU traffic and reports what
went wrong. The traffic is stored as test traces (`T1`–`T8`) in the data
segment. Each record in a trace contains:

- **Direction** (`0` = master, `1` = slave, `0FFh` = end of trace),
- **Data byte** (1 byte),
- **Gap before the byte** in ticks (`1` tick = half a character time, ~0.573 ms
  at 9600 baud 8E1).

The program:

1. **Splits the byte stream into frames** using the inter-byte gap:
   - `0–3` ticks: same frame
   - `4–6` ticks: bad gap (frame discarded as a timing error; bytes ignored until a `7+` tick gap)
   - `7+` ticks: closes the previous frame and starts a new frame
2. **Checks each frame** in order:
   - Length (`4–256` bytes)
   - Response timing on slave frames (`> 175` ticks = late reply, `> 1745` ticks = timeout)
   - Modbus CRC-16 (`FFFFh` initial value, polynomial `0A001h`)
   - Function code (`03` Read Holding Registers, `06` Write Single Register, and `83h`/`86h` exception replies)
3. **Matches replies to requests** and detects missing replies (`timeout`) or mismatched slave/function replies (`unmatched reply`).
4. **Prints a fault report**: one line per frame (e.g. `Frame 2 (S): CRC error`), followed by the totals for each fault category.

### Program structure

All assembly code is in [src/modbus.asm](src/modbus.asm). It uses **11 procedures**
(`INIT`, `READ_EVENT`, `FRAME_PARSER`, `CHECK_LENGTH`, `CHECK_TIMING`, `CRC16`,
`DECODE_FUNC`, `MATCH_REPLY`, `CLASSIFY_ERROR`, `UPDATE_COUNT`, `PRINT_REPORT`)
and **6 small print helpers** (`PRINT_STR`, `PRINT_NUM`, `PRINT_NTH`,
`PRINT_COLOR`, `PRINT_HEX`, `PRINT_BYTES`).

## Project layout

```text
├── demo/
│   └── index.html                               # Dashboard: 8086 basics, faults, CRC steps (no setup)
├── docs/
│   ├── ADLD_Components_Explanation.md / .pdf    # Which ADLD & CO blocks the program uses
│   ├── Modbus RTU Fault Analyzer Synopsis.pdf   # Project synopsis & block diagram
│   └── Simple Project and Demo Guide.pdf        # Plain-language guide, demo script & likely questions
├── src/
│   └── modbus.asm                               # Complete 8086 assembly program + T1–T8 traces
├── tests/
│   ├── expected.md                              # Byte-by-byte traces & expected outputs
│   ├── factory_sample.csv                       # Demo data: made-up factory line, every fault once
│   ├── real_industrial_capture.csv              # Earlier PLC/meter/VFD sample trace
│   ├── brainchild-io-16do.sr                    # Logic-analyzer capture of a real Modbus module (sigrok)
│   ├── sigrok_io16do_03_06.csv                  # Its 03 and 06 frames (8 frames, all OK)
│   └── sigrok_io16do_all.csv                    # All 30 frames, including unsupported functions
├── tools/
│   ├── import_trace.py                          # Convert CSV or live COM-port traffic -> TRACE.BIN
│   ├── reference.py                             # Python reference model & trace generator
│   ├── run_tests.ps1                            # Windows assemble + DOSBox test runner
│   ├── run_tests.sh                             # Linux assemble + emu2 test runner
│   └── fuzz_compare.py                          # Random differential fuzzer (Linux)
├── README.md
└── STATUS.md                                    # Build/test status & implementation notes
```

## Live Interactive Demo (For Teachers — Zero Setup)

Teachers and evaluators can try everything directly in any web browser without
installing DOSBox, JWasm, or EMU8086:

1. Open [demo/index.html](demo/index.html) directly in Chrome/Edge/Firefox (works
   offline via `file://`, or host the repo with **GitHub Pages** for a live URL).
2. Inside the demo:
   - **8086:** the 14 registers and what we use them for, data and address
     lines, and flags.
   - **Faults:** each fault in one line. Click one to see an example from the
     factory data, or play "Guess the fault".
   - **Watch it work:** an animation of how the program reads a message, with
     the registers changing at each step, and then the result.
   - **CRC steps** (link at the bottom): watch `AX`, `BL`, `CX` and the carry flag bit by bit.
   - **Edit the data** (link at the bottom): change the CSV, check it, and download a `TRACE.BIN`
     for `modbus.exe`. It also opens `.csv` and `.bin` files.

## How to run (8086 Executable)

### 1. Menu controls (once running)

At startup, the program runs a built-in CRC-16 self-test on `01 03 00 00 00 0A`
(expects `C5 CD`, prints `PASS` or `FAIL`) and shows the menu:

- `1`–`8`: run a single test (`T1`–`T8`) and show each frame's bytes, the expected and received CRC, and the gap
- `A`: run all 8 tests in sequence (~126 lines total)
- `F`: load and analyze an external `TRACE.BIN` file from the same folder (DOS `INT 21h` file I/O)
- `C`: turn colours on or off (off at startup): OK in green, exception and late reply in yellow, all other faults in red
- `Q`: quit to DOS

> **Demo tip:** Run one test at a time (`1`–`8`) so the output fits on a 25-line
> emulator screen. To demonstrate the CRC calculation, single-step `CRC16` and
> watch `AX`, `BL`, and `CF` change.

---

### 2. Option A — Windows with JWasm + DOSBox (tested & automated)

**Prerequisites:**
- `jwasm` on `PATH`
- [DOSBox 0.74-3](https://www.dosbox.com/) installed at `C:\Program Files (x86)\DOSBox-0.74-3\DOSBox.exe` (via `winget install --id DOSBox.DOSBox -e`)
- Python 3 (for automated output checking)

**Automated test run (assembles, runs `AQ` in DOSBox, checks `T1`–`T8`):**

```powershell
powershell -ExecutionPolicy Bypass -File tools\run_tests.ps1
```

**Easiest way:** double-click `Run 8086 Program.bat`. It opens the program in a large
DOSBox window (settings in `tools/dosbox.conf`). `Alt + Enter` makes it full screen.

**Interactive run in DOSBox (to use the menu + factory data in `TRACE.BIN` yourself):**

```powershell
mkdir tests\out -Force
jwasm -W3 -mz -Fo="tests\out\modbus.exe" src\modbus.asm
python tools\import_trace.py csv tests\factory_sample.csv -o tests\out\TRACE.BIN
& "C:\Program Files (x86)\DOSBox-0.74-3\DOSBox.exe" -c "mount c tests\out" -c "c:" -c "modbus.exe"
```

Inside DOSBox, press `F` to analyze the factory data (expected: 18 frames, 11 OK and each fault once). It is sample data written by hand, not a recording.

*(Note: WinLibs JWasm v2.12pre outputs a valid `modbus.exe` with `0 warnings, 0 errors`, even if it prints `Error A2168: General Failure` on exit.)*

---

### 3. Option B — EMU8086 (Windows GUI)

**Not yet run in EMU8086** (see [STATUS.md](STATUS.md)). Expected steps:

1. Open [src/modbus.asm](src/modbus.asm) in EMU8086.
2. Click **Emulate**, then **Run** (`.MODEL SMALL` builds it as an `.EXE`).
3. If EMU8086 reports an error on line 16 (`.8086`), delete or comment out that
   line—nothing else depends on it.

---

### 4. Option C — MASM / TASM under DOSBox

Not yet tested with real MASM/TASM, expected steps inside DOSBox:

```bat
masm modbus.asm;
link modbus;
modbus.exe
```

Or with TASM:

```bat
tasm modbus.asm
tlink modbus
modbus.exe
```

---

### 5. Option D — Linux with JWasm + `emu2`

Expects `jwasm` and `emu2` built in `~/tools` (or override `JWASM=` / `EMU2=`):

```sh
./tools/run_tests.sh
```

## Test cases (`T1`–`T8`)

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

See [tests/expected.md](tests/expected.md) for the full byte traces, expected
frame lines, and totals for every test.

## Using the helper tools (`tools/`)

Everything in `tools/` is for testing and generating traces—none of it is part
of the 8086 executable.

### `tools/reference.py`

Python reference implementation of the exact analyzer rules:

```sh
# Print expected screen output for keys "AQ" (or e.g. "1Q", "34Q")
python tools/reference.py expected AQ

# Print the DB/DW assembly block for T1–T8
python tools/reference.py asm

# Regenerate tests/expected.md content
python tools/reference.py markdown

# Update the generated trace block inside src/modbus.asm in place
python tools/reference.py splice src/modbus.asm
```

### `tools/import_trace.py` (CSV or live RS-485 COM port -> `TRACE.BIN`)

Converts real Modbus RTU captures into the 4-byte binary format (`TRACE.BIN`, up to 1023 records) read by menu option `F`:

```powershell
# Convert the made-up factory data (every fault once)
python tools\import_trace.py csv tests\factory_sample.csv -o tests\out\TRACE.BIN

# Or capture live traffic from a USB-to-RS-485 adapter (requires: pip install pyserial)
python tools\import_trace.py capture --port COM3 --baud 9600 --seconds 5 -o tests\out\TRACE.BIN
```

#### Real device capture (Brainchild IO-16DO)

`tests/brainchild-io-16do.sr` is a logic-analyzer recording of a real Modbus RTU
module at 19200 baud, 8E1. It comes from the public-domain
[sigrok-dumps](https://github.com/sigrokproject/sigrok-dumps/tree/master/uart/modbus_rtu/brainchild_io_16do)
collection; the traffic was produced by a test script, not by a running plant.

```powershell
# Load the 03/06 frames with menu option F (expected: 8 frames, all OK)
python tools\import_trace.py csv tests\sigrok_io16do_03_06.csv -o tests\out\TRACE.BIN

# Recreate the CSV files from the recording
python tools\import_trace.py sigrok tests\brainchild-io-16do.sr --functions 3,6 -o tests\sigrok_io16do_03_06.csv
python tools\import_trace.py sigrok tests\brainchild-io-16do.sr -o tests\sigrok_io16do_all.csv
```

The full file also holds functions 01, 02, 04, 05, 0Fh and 10h. The analyzer
does not support them and reports those valid frames as `malformed`. The
`# baud: 19200` line in the CSV sets the tick length (default: 9600 baud).

### `tools/fuzz_compare.py` (Linux / `emu2`)

Runs thousands of random Modbus traces through both the assembled 8086 binary
(in `emu2`) and `tools/reference.py`, checking that outputs match:

```sh
python3 tools/fuzz_compare.py [rounds] [seed]
# Example:
python3 tools/fuzz_compare.py 2000 21
```
