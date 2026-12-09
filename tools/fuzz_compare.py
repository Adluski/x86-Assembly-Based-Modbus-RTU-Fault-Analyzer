#!/usr/bin/env python3
"""Differential check: random traces through the asm (in emu2) vs reference.py.

Checking only. For each round it replaces the T1-T8 traces with random ones
in a TEMPORARY copy of src/modbus.asm, assembles it, runs keys "AQ" and
compares the screen with reference.py. src/modbus.asm is not changed.

Usage: python3 tools/fuzz_compare.py [rounds] [seed]
"""
import os, random, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import reference as ref

JWASM = os.environ.get("JWASM", os.path.expanduser("~/tools/JWasm/build/GccUnixR/jwasm"))
EMU2 = os.environ.get("EMU2", os.path.expanduser("~/tools/emu2/emu2"))


def rand_frame(rng):
    kind = rng.randrange(12)
    addr = rng.choice([1, 1, 1, 2])
    if kind == 0:
        body = [addr, 3, 0, rng.randrange(256), 0, rng.randrange(1, 10)]
    elif kind == 1:
        n = rng.randrange(0, 6)
        body = [addr, 3, 2 * n] + [rng.randrange(256) for _ in range(2 * n)]
    elif kind == 2:
        body = [addr, 6, 0, rng.randrange(256), rng.randrange(256), rng.randrange(256)]
    elif kind == 3:
        body = [addr, rng.choice([0x83, 0x86, 0x85, 0x81]), rng.randrange(1, 5)]
    elif kind == 4:
        body = [addr, rng.choice([1, 4, 16, 0x90])] + [rng.randrange(256) for _ in range(rng.randrange(0, 6))]
    elif kind == 5:                       # very short
        return [rng.randrange(256) for _ in range(rng.randrange(1, 4))]
    elif kind == 6:                       # long 03 reply: 255, exactly 256, or 266 bytes
        bc, n = rng.choice([(250, 250), (251, 251), (251, 251), (251, 261)])
        body = [addr, 3, bc] + [rng.randrange(256) for _ in range(n)]
    elif kind == 7:                       # bad byte count
        n = rng.randrange(1, 5)
        body = [addr, 3, 2 * n + rng.choice([-1, 1, 2])] + [0] * (2 * n)
    else:
        body = [addr, 3, 0, 0, 0, 2] if rng.random() < .5 else [addr, 3, 4, 0, 1, 0, 2]
    data = ref.with_crc(body)
    if rng.random() < 0.15:               # corrupt one bit
        i = rng.randrange(len(data))
        data[i] ^= 1 << rng.randrange(8)
    return data


def rand_trace(rng):
    """Mostly request/reply pairs with clean gaps, plus random faults."""
    recs = []
    for _ in range(rng.randrange(0, 6)):
        pair = []
        if rng.random() < 0.85:
            pair.append((0, ref.REQ03 if rng.random() < .6 else ref.REQ06))
        if rng.random() < 0.8:
            reply = ref.REP03 if pair and pair[0][1] is ref.REQ03 else ref.REP06
            pair.append((1, reply if rng.random() < .6 else rand_frame(rng)))
        if rng.random() < 0.2:
            pair.append((rng.randrange(2), rand_frame(rng)))
        for d, data in pair:
            data = list(data)
            if d == 1:
                first = rng.choice([7, 30, 175, 176, 300, 1745, 1746, 2000, 65535])
            else:
                first = rng.choice([7, 20, 2000, 0, 4, 6])
            noisy = rng.random() < 0.2
            for i, b in enumerate(data):
                gap = first if i == 0 else (rng.choice([0, 1, 2, 3, 4, 5, 6, 7, 9]) if noisy and rng.random() < .3 else 0)
                dd = d if (i == 0 or rng.random() > .03) else 1 - d
                recs.append((dd, b, gap))
    return recs


def main():
    rounds = int(sys.argv[1]) if len(sys.argv) > 1 else 50
    seed = int(sys.argv[2]) if len(sys.argv) > 2 else 1
    rng = random.Random(seed)
    src = open(os.path.join(HERE, "..", "src", "modbus.asm"), "rb").read().decode("ascii")
    orig = list(ref.TESTS)
    tmp = tempfile.mkdtemp()
    fails = 0
    for r in range(rounds):
        ref.TESTS[:] = [(n, t, rand_trace(rng)) for n, t, _ in orig]
        asm = os.path.join(tmp, "f.asm")
        open(asm, "wb").write(src.encode("ascii"))
        ref.splice(asm)
        exe = os.path.join(tmp, "f.exe")
        p = subprocess.run([JWASM, "-q", "-mz", "-Fo=" + exe, asm], capture_output=True, text=True)
        if p.returncode:
            print("assemble failed", p.stdout, p.stderr); return 1
        act = subprocess.run([EMU2, exe], input=b"AQ", capture_output=True, timeout=30).stdout
        exp = ref.screen_for_keys("AQ").encode("ascii")
        if act != exp:
            fails += 1
            print("round %d: MISMATCH" % r)
            open(os.path.join(tmp, "exp%d.txt" % r), "wb").write(exp)
            open(os.path.join(tmp, "act%d.txt" % r), "wb").write(act)
            open(os.path.join(tmp, "f%d.asm" % r), "wb").write(open(asm, "rb").read())
    print("%d rounds (8 random traces each), %d mismatches; files in %s" % (rounds, fails, tmp))
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
