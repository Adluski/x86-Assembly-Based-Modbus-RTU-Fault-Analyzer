#!/bin/sh
# Assemble src/modbus.asm with JWasm, run it in emu2 with the keys "AQ"
# (run all tests, then quit) and compare the screen output with the
# output predicted by tools/reference.py. Exit code 0 = all tests pass.
#
# Needs: jwasm and emu2 (default: built in ~/tools), python3.
set -u
cd "$(dirname "$0")/.."
JWASM=${JWASM:-$HOME/tools/JWasm/build/GccUnixR/jwasm}
EMU2=${EMU2:-$HOME/tools/emu2/emu2}
OUT=tests/out
mkdir -p "$OUT"

# 1. assemble; any warning or error is a failure
if ! "$JWASM" -q -W3 -mz -Fo="$OUT/modbus.exe" -Fl="$OUT/modbus.lst" src/modbus.asm > "$OUT/asm.log" 2>&1 \
   || grep -qi -e warning -e error "$OUT/asm.log"; then
    echo "ASSEMBLY FAILED:"; cat "$OUT/asm.log"; exit 1
fi
echo "assembled: $(wc -c < "$OUT/modbus.exe") bytes"

# 2. run with keys A (all tests) then Q (quit)
printf 'AQ' | timeout 20 "$EMU2" "$OUT/modbus.exe" > "$OUT/actual.raw" 2>&1
tr -d '\r' < "$OUT/actual.raw" > "$OUT/actual.txt"

# 3. expected output from the reference model
python3 tools/reference.py expected AQ | tr -d '\r' > "$OUT/expected.txt"

# 4. compare
if diff -u "$OUT/expected.txt" "$OUT/actual.txt" > "$OUT/diff.txt"; then
    for t in 1 2 3 4 5 6 7 8; do echo "T$t: PASS"; done
    echo "ALL 8 TESTS PASS (output identical to tools/reference.py)"
    exit 0
fi
# report per test which sections differ
python3 - "$OUT/expected.txt" "$OUT/actual.txt" <<'PY'
import sys, re
def split(p):
    secs, cur = {}, None
    for line in open(p):
        m = re.match(r"=== (T\d):", line)
        if m: cur = m.group(1); secs[cur] = []
        elif line.startswith("Menu:"): cur = None
        if cur: secs[cur].append(line)
    return secs
e, a = split(sys.argv[1]), split(sys.argv[2])
for t in sorted(e):
    print("%s: %s" % (t, "PASS" if e[t] == a.get(t) else "FAIL"))
PY
echo "OUTPUT DIFFERS - see $OUT/diff.txt:"
cat "$OUT/diff.txt"
exit 1
