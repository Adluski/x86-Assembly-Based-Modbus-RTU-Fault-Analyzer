# STATUS

Last updated 2026-12-22.

## Summary

- **All 8 tests (T1–T8) pass in DOSBox 0.74-3 (Windows) and emu2 (Linux).**
  On Windows, `tools/run_tests.ps1` assembles `src/modbus.asm` with JWasm
  v2.12pre (`-W3 -mz`, 0 warnings, 0 errors), runs `modbus.exe` in DOSBox
  0.74-3 with `< keys.txt` (`AQ`), and matches `tools/reference.py` across all
  8 tests and totals (only differing on `Choice: ` because DOS `<` redirection
  does not echo input keys). On Linux, `tools/run_tests.sh` passes byte for
  byte in `emu2`.
- **External `TRACE.BIN` file loading passes in DOSBox 0.74-3.** Menu option `F`
  loads `TRACE.BIN` via DOS `INT 21h` (`3Dh`/`3Fh`/`3Eh`) into `file_buf`
  (up to 1023 records). Tested with `tests/factory_sample.csv`
  converted by `tools/import_trace.py` (18 hand-written frames: 11 OK and each
  of the 7 faults once, all visible on one 25-line screen) and tested missing
  `TRACE.BIN` handling (`Could not open/read TRACE.BIN`).
- **Real device capture passes in DOSBox.** `tests/sigrok_io16do_03_06.csv`
  (8 frames decoded from a public sigrok recording of a Brainchild IO-16DO
  module) gives 8 OK. All 30 frames in the recording have valid CRCs.
- **Known problem: live COM-port capture** (`import_trace.py capture`) is not
  reliable. In a simulation with healthy traffic it merged or mislabelled
  most frames.
- **The CRC16 self-test passes.** `01 03 00 00 00 0A` gives CRC bytes C5 CD.
  INIT runs this check every time the program starts and prints PASS or FAIL.
- **Random differential test: 0 mismatches.** On the final committed code,
  `tools/fuzz_compare.py 2000 21` ran 2000 rounds of 8 random traces (16,000
  traces) through the asm in emu2 and through the Python model. The traces
  cover:
  - every classification,
  - bad gaps and direction changes inside frames,
  - frames of 255, exactly 256 and more than 256 bytes,
  - gaps of 0, 175/176, 1745/1746 and 65535.
- **The checks catch real bugs.** I made 5 deliberate one-line bugs in the
  asm. The fuzz run caught all 5:
  - gap limit 6→5,
  - gap limit 7→8,
  - exception flag never set,
  - late limit off by one,
  - length limit 256→255.

  The last one was missed at first, because the generator never built a
  valid frame of exactly 256 bytes. That case was added, and it is caught
  now. run_tests.sh also failed, as it should, on a broken CRC polynomial.
- **Menu checked in emu2:** single tests (`3`, `4`, `7`), an invalid key
  (`x` just shows the menu again), and `Q`.
- **Not tested:** EMU8086 GUI itself, real MASM, real TASM. See "Things that
  may differ in EMU8086" below.

## Toolchain (built outside the repo, in ~/tools)

- JWasm v2.22, built from github.com/Baron-von-Riedesel/JWasm with
  `make -f GccUnix.mak`.
- emu2, built from github.com/dmsc/emu2 with `make`.
- Assemble: `jwasm -mz -Fo=modbus.exe src/modbus.asm`. JWasm writes a DOS MZ
  .EXE directly, so no linker is needed.
- Run: `printf 'AQ' | emu2 modbus.exe`. Piped keys reach INT 21h AH=01h, so
  the "skip the menu" assemble-time constant was never needed and does not
  exist.
- I checked that `.8086` is enforced: adding `PUSHA` or `SHL AX,3` makes
  JWasm report "Instruction or register not accepted in current CPU mode".

## Decisions not spelled out in the prompt

1. **When a request's line is printed.** A valid request's fate (OK or
   timeout) is not known when its frame closes. Rule 8 says one
   classification per frame, so a valid master frame is held as *pending*.
   Its line is printed only when its fate is decided: when the next frame
   closes, or at the end of the trace. It is printed just before that next
   frame's line, so the lines stay in frame-number order.
2. **Rule 6, read literally.** A pending request is a timeout only if the
   next frame is a master frame or the trace ends. *Any* slave frame resolves
   it as OK (the slave answered something), even a reply with a CRC error, a
   timing error, the wrong address or a timeout. This keeps T2, T3 and T6 at
   one fault each. It follows that a timing-error *master* frame also times
   out a pending request.
3. **A slave reply that starts more than 1745 ticks after the request.**
   The reply frame is classed "timeout" (rule 5), and the request it answers
   is printed as OK (see 2).
4. **Which frames can be pending.** Only master frames classed OK. A master
   frame that is malformed or has a CRC error is printed at once and never
   becomes pending.
5. **Direction of a frame.** It comes from the frame's first byte. If the
   direction changes inside a frame (gap 0–3), the change is ignored. The
   response time is the gap before that first byte.
6. **Bad-gap edge cases.**
   - A 4–6 gap while the frame is empty (only possible at the start of a
     trace) has nothing to discard, so the byte simply starts a frame.
   - A 4–6 gap while already ignoring keeps ignoring.
   - The 7+ gap that ends ignore mode starts a new frame *with that byte*.
   - The end of the trace while ignoring closes nothing.
7. **The ignored bytes** after a bad gap are not counted as a frame.
8. **Frame numbers** count every reported frame, including timing-error
   frames. They restart at 1 for each test.
9. **Counters, totals and parser state** are reset at the start of each test
   by inline code in MAIN, so INIT still runs only once. "Run all" prints
   totals after each test; there are no grand totals across all 8.
10. **Malformed frames.**
    - A master frame whose function code has bit 7 set is malformed.
    - An exception reply is accepted only for functions 03 and 06 (83h,
      86h); any other code with bit 7 set, such as 81h, is malformed.
    - Expected lengths depend on direction (03 request 8, 03 reply
      5 + byte count).
    - Frames longer than 256 bytes are malformed. Bytes past 256 are counted
      but not stored, and the CRC is skipped for any malformed-length frame,
      so it never reads past the buffer.
11. **The CRC is checked even for frames later found malformed by
    DECODE_FUNC.** It is skipped only when CHECK_LENGTH fails. Because
    malformed has the higher priority, this does not change any output.
12. **The CRC check is done in MAIN, not in CRC16.** CRC16 only computes the
    CRC over (length − 2) bytes. MAIN then compares AX with the word at the
    frame's last two bytes; because the low byte is sent first, a single
    word compare works.
13. **UPDATE_COUNT both counts and prints** the frame's one-line result.
    This keeps the printing in one place, since it is used for the current
    frame and for a resolved pending request (from MATCH_REPLY and from the
    final timeout check). PRINT_REPORT prints only the totals.
14. **Test data.**
    - T1 also has a 06 write pair, so the 06 path of DECODE_FUNC is tested.
    - T4 has three cases: a request with no reply (next frame is a request),
      a reply after 1800 ticks (rule 5 timeout), and a request still pending
      at the end of the trace.
    - T3: the master repeats the request after the bad gap and gets a normal
      reply.
15. **Gaps inside a frame** are 0 ticks in the test data. First-byte gaps
    are 20 ticks for requests and 30 ticks for normal replies.
16. **Lookups use plain scanning.** The traces are stored back to back, and
    test N is found by skipping N−1 end records. Text lists (class names,
    total labels, test titles) are `$`-terminated strings back to back,
    picked by PRINT_NTH. This avoids tables of `DW OFFSET label`, which some
    assemblers handle differently.
17. **Six small helpers** besides the 11 procedures: PRINT_STR, PRINT_NUM,
    PRINT_NTH, PRINT_COLOR, PRINT_HEX and PRINT_BYTES. They have short comments, not the full header. Each of
    the 11 procedures has a 3–5 line header. The detailed rules (the gap
    table, the length table, the priority order) are in comments next to
    the code that implements them.
18. **Register use.** All procedures save the registers they change, except
    their documented outputs (and the flags).
19. **Line endings.** The .asm file is written with CRLF line endings in the
    working tree (checked with `file`). `.gitattributes` keeps them CRLF.

## Things that may differ in EMU8086 (untested there)

- **`.8086` directive.** I am not certain EMU8086 accepts it. If EMU8086
  reports an error on that line, delete or comment out the `.8086` line;
  nothing else depends on it.
- **"Run all" output (~126 lines)** will scroll past the 25-line emulator
  screen. For a demo, use single tests 1–8.
- **Memory operand syntax.** `MOV AL, frame_buf+1`, `MOV frame_buf[DI], AL`
  and `CMP AX, [DI-2]` are standard MASM syntax and I believe EMU8086 accepts
  them, but this has not been run in EMU8086.
- **Colours (menu key `C`)** use INT 10h AH=09h. They are off at startup, so
  the plain output does not depend on them. Checked in DOSBox only, not in
  EMU8086 or emu2.
- **Key echo.** INT 21h AH=01h echoes the key. EMU8086 should behave the
  same way.
- **Timing ticks** are only numbers in the trace. Nothing depends on real
  time or on the emulator's speed.
- **MASM 6 scoped labels.** Every jump stays inside its own PROC, so labels
  local to a procedure (MASM 6's default) are fine.

## Open issues / ideas

- Run it once in EMU8086 (or with MASM/TASM in DOSBox in the lab), and record
  the result here. (JWasm + DOSBox 0.74-3 on Windows has been verified via
  `tools/run_tests.ps1`.)
- The synopsis lists "based indexed (`MOV AL, [BX+SI]`)" among its addressing
  modes; `DECODE_FUNC` now uses `MOV AL, [BX+SI]` (and `MOV BL, [BX+SI]`),
  alongside immediate, register, direct, register indirect (`[SI]`, `[DI]`),
  register relative (`[SI+1]`, `[DI-2]`), indexed (`frame_buf[DI]`) and stack
  (`PUSH`/`POP`).
- The synopsis lists 9 procedures and 7 tests; the prompt's 11 procedures
  and 8 tests were followed (CHECK_TIMING, CLASSIFY_ERROR and T8 are
  additions).
