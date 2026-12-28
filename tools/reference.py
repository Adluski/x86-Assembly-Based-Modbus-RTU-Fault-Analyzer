#!/usr/bin/env python3
"""Reference model of the Modbus RTU fault analyzer (checking only).

This script is NOT part of the 8086 program. It does three things:
  1. builds the T1-T8 test traces (with correct CRCs),
  2. runs the same rules as src/modbus.asm on them,
  3. prints either the asm data block or the exact screen output expected.

Usage:
  python3 tools/reference.py asm        # DB lines for the trace data
  python3 tools/reference.py expected   # screen output for keys "AQ"
  python3 tools/reference.py markdown   # tests/expected.md
  python3 tools/reference.py splice src/modbus.asm   # replace data block in asm
"""
import sys

# ---- constants (must match the asm) ---------------------------------------
LATE_TICKS = 175      # > 175 ticks (~100 ms)  -> late reply
TIMEOUT_TICKS = 1745  # > 1745 ticks (~1000 ms) -> timeout
MASTER, SLAVE, END = 0, 1, 0xFF

# classification codes, in priority order (0 = OK is lowest priority)
OK, TIMING, MALFORMED, CRCERR, TIMEOUT, EXCEPTION, UNMATCHED, LATE = range(8)
CLASS_TEXT = ["OK", "timing error", "malformed", "CRC error", "timeout",
              "exception", "unmatched reply", "late reply"]
TOTAL_TEXT = ["OK              : ", "Timing error    : ", "Malformed       : ",
              "CRC error       : ", "Timeout         : ", "Exception       : ",
              "Unmatched reply : ", "Late reply      : "]


def crc16(data):
    crc = 0xFFFF
    for b in data:
        crc ^= b
        for _ in range(8):
            if crc & 1:
                crc = (crc >> 1) ^ 0xA001
            else:
                crc >>= 1
    return crc


def with_crc(body):
    c = crc16(body)
    return list(body) + [c & 0xFF, c >> 8]


assert with_crc([0x01, 0x03, 0x00, 0x00, 0x00, 0x0A])[-2:] == [0xC5, 0xCD]

# ---- frames used by the tests ---------------------------------------------
REQ03 = with_crc([0x01, 0x03, 0x00, 0x00, 0x00, 0x02])          # read 2 regs
REP03 = with_crc([0x01, 0x03, 0x04, 0x00, 0x0A, 0x00, 0x14])    # 2 regs back
REQ06 = with_crc([0x01, 0x06, 0x00, 0x01, 0x00, 0x64])          # write 100
REP06 = with_crc([0x01, 0x06, 0x00, 0x01, 0x00, 0x64])          # echo
REP03_FLIP = list(REP03)
REP03_FLIP[4] ^= 0x01            # register data 000Ah -> 000Bh, CRC left as is
EXC83 = with_crc([0x01, 0x83, 0x02])                            # illegal address
REP03_WRONG_SLAVE = with_crc([0x02, 0x03, 0x04, 0x00, 0x0A, 0x00, 0x14])
REP03_BAD_COUNT = with_crc([0x01, 0x03, 0x04, 0x00, 0x0A, 0x00])  # says 4, has 2


def frame(direction, data, first_gap, gap=0):
    """Records for one frame: first byte after first_gap, the rest after gap."""
    recs = []
    for i, b in enumerate(data):
        recs.append((direction, b, first_gap if i == 0 else gap))
    return recs


def t3_trace():
    # request whose 5th byte arrives after a 5-tick gap (bad gap),
    # then the master repeats the request and gets a normal reply
    bad = frame(MASTER, REQ03, 20)
    bad[4] = (MASTER, bad[4][1], 5)
    return bad + frame(MASTER, REQ03, 40) + frame(SLAVE, REP03, 30)


TESTS = [
    ("T1", "normal 03 and 06 request + reply",
     frame(MASTER, REQ03, 20) + frame(SLAVE, REP03, 30) +
     frame(MASTER, REQ06, 60) + frame(SLAVE, REP06, 25)),
    ("T2", "one data bit flipped in the reply",
     frame(MASTER, REQ03, 20) + frame(SLAVE, REP03_FLIP, 30)),
    ("T3", "4-6 tick gap inside a frame",
     t3_trace()),
    ("T4", "no reply from slave",
     frame(MASTER, REQ03, 20) + frame(MASTER, REQ03, 2000) +
     frame(SLAVE, REP03, 1800) + frame(MASTER, REQ06, 50)),
    ("T5", "exception reply 83h",
     frame(MASTER, REQ03, 20) + frame(SLAVE, EXC83, 30)),
    ("T6", "reply from wrong slave address",
     frame(MASTER, REQ03, 20) + frame(SLAVE, REP03_WRONG_SLAVE, 30)),
    ("T7", "03 reply byte count does not match length",
     frame(MASTER, REQ03, 20) + frame(SLAVE, REP03_BAD_COUNT, 30)),
    ("T8", "valid reply after 300 ticks",
     frame(MASTER, REQ03, 20) + frame(SLAVE, REP03, 300)),
]


# ---- the analyzer model ----------------------------------------------------
def expected_len(direction, buf):
    """Rule 4. Returns expected length, or None if unsupported."""
    func = buf[1]
    if func & 0x80:
        return 5 if direction == SLAVE and (func & 0x7F) in (3, 6) else None
    if func == 3:
        return 8 if direction == MASTER else 5 + buf[2]
    if func == 6:
        return 8
    return None


def frame_line(no, direction, cls):
    return "Frame %d (%s): %s" % (no, "M" if direction == MASTER else "S",
                                  CLASS_TEXT[cls])


def analyze(trace, log=None):
    """Returns (list of (frame_no, direction, class), counts)."""
    lines = []
    counts = [0] * 8
    pending = None            # (frame_no, addr, func) of a valid request
    frame_no = 0

    def report(no, direction, cls):
        counts[cls] += 1
        lines.append((no, direction, cls))
        if log is not None:
            log.append(frame_line(no, direction, cls))

    def close(buf, direction, first_gap, bad_gap, gap=0):
        nonlocal pending, frame_no
        frame_no += 1
        n = len(buf)
        malformed = n < 4 or n > 256
        crc_bad = False
        if not malformed:
            crc = crc16(buf[:-2])
            crc_bad = crc != (buf[-2] | (buf[-1] << 8))
            if log is not None:             # PRINT_BYTES (keys 1-8)
                log.append("%s: %s  CRC expected %02X%02X got %02X%02X  %s" % (
                    "M" if direction == MASTER else "S",
                    " ".join("%02X" % b for b in buf), crc & 0xFF, crc >> 8,
                    buf[-2], buf[-1],
                    "pause inside %d" % gap if bad_gap else "gap %d" % first_gap))
            if expected_len(direction, buf) != n:
                malformed = True
        timeout = late = False
        if direction == SLAVE:
            timeout = first_gap > TIMEOUT_TICKS
            late = LATE_TICKS < first_gap <= TIMEOUT_TICKS
        # MATCH_REPLY: resolve the pending request first (its line comes first)
        unmatched = False
        if direction == MASTER:
            if pending:                     # rule 6: another request came
                report(pending[0], MASTER, TIMEOUT)
        else:
            if pending is None:
                unmatched = True
            else:
                if n < 2 or buf[0] != pending[1] or (buf[1] & 0x7F) != pending[2]:
                    unmatched = True
                report(pending[0], MASTER, OK)
        pending = None
        exception = direction == SLAVE and n >= 2 and bool(buf[1] & 0x80)
        # CLASSIFY_ERROR: first true flag wins
        for cls, flag in ((TIMING, bad_gap), (MALFORMED, malformed),
                          (CRCERR, crc_bad), (TIMEOUT, timeout),
                          (EXCEPTION, exception), (UNMATCHED, unmatched),
                          (LATE, late)):
            if flag:
                break
        else:
            cls = OK
        if direction == MASTER and cls == OK:
            pending = (frame_no, buf[0], buf[1])     # wait for its reply
        else:
            report(frame_no, direction, cls)

    buf, direction, first_gap, ignoring = [], None, 0, False
    for d, b, gap in trace:
        if ignoring:
            if gap >= 7:
                ignoring = False
                buf, direction, first_gap = [b], d, gap
            continue
        if not buf:
            buf, direction, first_gap = [b], d, gap
        elif gap <= 3:
            buf.append(b)
        elif gap <= 6:
            close(buf, direction, first_gap, True, gap)
            buf, ignoring = [], True
        else:
            close(buf, direction, first_gap, False)
            buf, direction, first_gap = [b], d, gap
    if buf:
        close(buf, direction, first_gap, False)
    if pending:
        report(pending[0], MASTER, TIMEOUT)
    return lines, counts


# ---- output ----------------------------------------------------------------
BANNER = ("Modbus RTU Fault Analyzer (8086)\r\n"
          "CRC16 self-test (01 03 00 00 00 0A -> C5 CD): PASS\r\n")
MENU = ("\r\nMenu: 1=OK  2=CRC error  3=Timing error  4=Timeout  5=Exception  6=Unmatched\r\n"
        "      7=Malformed  8=Late reply  A=All tests  F=Factory data  C=Colour  Q=Quit\r\n"
        "Choice: ")


def test_output(idx, show_bytes=False):
    name, title, trace = TESTS[idx]
    out = "\r\n=== %s: %s ===\r\n" % (name, title)
    log = []
    lines, counts = analyze(trace, log)
    if not show_bytes:
        log = [frame_line(*line) for line in lines]
    out += "".join(line + "\r\n" for line in log)
    out += "--- Totals ---\r\n"
    for i in range(8):
        out += "%s%d\r\n" % (TOTAL_TEXT[i], counts[i])
    out += "Total frames    : %d\r\n" % sum(counts)
    return out


def screen_for_keys(keys):
    out = BANNER
    colour = False
    for k in keys:
        out += MENU + k + "\r\n"
        if k in "12345678":
            out += test_output(int(k) - 1, show_bytes=True)
        elif k in "aA":
            for i in range(8):
                out += test_output(i)
        elif k in "cC":            # colours are not visible in redirected text
            colour = not colour
            out += "Colour on\r\n" if colour else "Colour off\r\n"
        elif k in "qQ":
            out += "Bye.\r\n"
            break
    return out


def asm_block():
    rows = ["; ---- generated by tools/reference.py - do not edit by hand ----",
            "; record = direction (0 master, 1 slave, 0FFh end), data byte, gap word"]
    for name, title, trace in TESTS:
        rows.append("; %s: %s" % (name, title))
        label = "trace_" + name.lower()
        first = True
        for d, b, gap in trace:
            pre = label.ljust(11) if first else " " * 11
            first = False
            rows.append("%s DB %d, %03Xh" % (pre, d, b))
            rows.append("%s DW %d" % (" " * 11, gap))
        rows.append("%s DB 0FFh, 0" % (label.ljust(11) if first else " " * 11))
        rows.append("%s DW 0" % (" " * 11))
    rows.append("; ---- end of generated block ----")
    return "\r\n".join(rows) + "\r\n"


def markdown():
    md = ["# Expected results (generated by tools/reference.py)", "",
          "Gaps are in ticks (1 tick = half a character time = 0.573 ms at 9600 8E1).",
          "Late reply: response gap > %d ticks. Timeout: response gap > %d ticks." %
          (LATE_TICKS, TIMEOUT_TICKS), ""]
    faults = {
        "T1": "None. A 03 read (request + reply) and a 06 write (request + echo reply).",
        "T2": "Byte 5 of the 03 reply (register data) changed 0Ah -> 0Bh, CRC not updated.",
        "T3": "5-tick gap before byte 5 of the request. The 4 bytes before it are discarded, "
              "the 4 bytes after it are ignored, then the master repeats the request "
              "(gap 40) and gets a normal reply.",
        "T4": "Request 1 gets no reply (next frame is another request, 2000 ticks later). "
              "Request 2 is answered after 1800 ticks (> 1745, so the reply is a timeout). "
              "Request 3 (06) gets no reply before the trace ends.",
        "T5": "Slave answers 01 83 02 (exception, illegal data address), CRC correct.",
        "T6": "Reply comes from slave 02 instead of 01, CRC correct.",
        "T7": "03 reply says byte count 4 but carries only 2 data bytes (length 8, expected 9), CRC correct.",
        "T8": "Normal reply, but it starts 300 ticks after the request (> 175, < 1745).",
    }
    for name, title, trace in TESTS:
        lines, counts = analyze(trace)
        md.append("## %s: %s" % (name, title))
        md.append("")
        md.append("Fault injected: " + faults[name])
        md.append("")
        md.append("Trace (dir, byte, gap):")
        md.append("")
        md.append("```")
        cur = []
        for d, b, gap in trace:
            cur.append("%s %02X/%d" % ("M" if d == 0 else "S", b, gap))
        for i in range(0, len(cur), 8):
            md.append("  ".join(cur[i:i + 8]))
        md.append("```")
        md.append("")
        md.append("Expected output:")
        md.append("")
        md.append("```")
        for no, d, cls in lines:
            md.append("Frame %d (%s): %s" % (no, "M" if d == MASTER else "S",
                                             CLASS_TEXT[cls]))
        md.append("```")
        md.append("")
        totals = ", ".join("%s %d" % (TOTAL_TEXT[i].split(":")[0].strip(), counts[i])
                           for i in range(8) if counts[i])
        md.append("Expected totals: %s; total frames %d." % (totals, sum(counts)))
        md.append("")
    return "\n".join(md)


def splice(path):
    data = open(path, "rb").read().decode("ascii")
    start = data.index("; ---- generated by tools/reference.py")
    end = data.index("; ---- end of generated block ----")
    end = data.index("\n", end) + 1
    data = data[:start] + asm_block() + data[end:]
    data = data.replace("\r\n", "\n").replace("\n", "\r\n")   # CRLF for EMU8086
    open(path, "wb").write(data.encode("ascii"))


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else "expected"
    if cmd == "asm":
        sys.stdout.write(asm_block())
    elif cmd == "expected":
        keys = sys.argv[2] if len(sys.argv) > 2 else "AQ"
        sys.stdout.buffer.write(screen_for_keys(keys).encode("ascii"))
    elif cmd == "markdown":
        print(markdown())
    elif cmd == "splice":
        splice(sys.argv[2])
    else:
        sys.exit(__doc__)
