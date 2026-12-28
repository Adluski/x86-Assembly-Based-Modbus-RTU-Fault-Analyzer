# Assemble src/modbus.asm with JWasm, run it in DOSBox with keys "AQ",
# and compare the output against tools/reference.py.
$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $PSScriptRoot
Set-Location $RepoRoot

$DosBox = "C:\Program Files (x86)\DOSBox-0.74-3\DOSBox.exe"
if (-not (Test-Path $DosBox)) {
    Write-Error "DOSBox not found at $DosBox. Install via: winget install --id DOSBox.DOSBox -e"
    exit 1
}

$OutDir = "tests\out"
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
Remove-Item "$OutDir\ACTUAL.RAW", "$OutDir\modbus.exe" -ErrorAction SilentlyContinue

# 1. Assemble with JWasm
$AsmOut = & jwasm -W3 -mz -Fo="$OutDir\modbus.exe" src\modbus.asm 2>&1 | Out-String
if ($AsmOut -notmatch "0 warnings, 0 errors" -or -not (Test-Path "$OutDir\modbus.exe")) {
    Write-Host $AsmOut
    Write-Error "Assembly failed."
    exit 1
}
$ExeSize = (Get-Item "$OutDir\modbus.exe").Length
Write-Host "Assembled: $ExeSize bytes (0 warnings, 0 errors)"

# 2. Run in DOSBox: each test alone with its bytes (1-8), all tests (A), quit (Q)
[System.IO.File]::WriteAllText("$OutDir\keys.txt", "12345678AQ")
$ArgStr = "-noconsole -c `"mount c .`" -c `"c:`" -c `"modbus.exe < keys.txt > actual.raw`" -c `"exit`""
$Proc = Start-Process -FilePath $DosBox -WorkingDirectory $OutDir -ArgumentList $ArgStr -Wait -PassThru
if ($Proc.ExitCode -ne 0 -or -not (Test-Path "$OutDir\ACTUAL.RAW")) {
    Write-Error "DOSBox execution failed (exit code $($Proc.ExitCode))."
    exit 1
}

# 3. Compare output with tools/reference.py (strip non-echoed keys on Choice lines under < redirection)
$CheckPy = @"
import difflib, re, subprocess, sys

exp_raw = subprocess.check_output(['python', 'tools/reference.py', 'expected', '12345678AQ']).decode('ascii')
act_raw = open('tests/out/ACTUAL.RAW', 'rb').read().decode('ascii')

exp_lines = [re.sub('^Choice: .', 'Choice: ', l)
             for l in exp_raw.replace('\r\n', '\n').splitlines()]
act_lines = act_raw.replace('\r\n', '\n').splitlines()

if exp_lines == act_lines:
    for t in range(1, 9):
        print(f'T{t}: PASS')
    print('ALL 8 TESTS PASS IN DOSBOX (output identical to tools/reference.py)')
    sys.exit(0)

print('\n'.join(difflib.unified_diff(exp_lines, act_lines)))
sys.exit(1)
"@

$CheckPy | python -
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

# 4. Generate TRACE.BIN from factory_sample.csv and verify option F in DOSBox
python tools\import_trace.py csv tests\factory_sample.csv -o "$OutDir\TRACE.BIN" | Out-Null
[System.IO.File]::WriteAllText("$OutDir\keys_f.txt", "FQ")
$ArgStrF = "-noconsole -c `"mount c .`" -c `"c:`" -c `"modbus.exe < keys_f.txt > file_out.raw`" -c `"exit`""
$ProcF = Start-Process -FilePath $DosBox -WorkingDirectory $OutDir -ArgumentList $ArgStrF -Wait -PassThru
if ($ProcF.ExitCode -ne 0 -or -not (Test-Path "$OutDir\FILE_OUT.RAW")) {
    Write-Error "DOSBox TRACE.BIN execution failed (exit code $($ProcF.ExitCode))."
    exit 1
}

$CheckFilePy = @"
import sys
sys.path.insert(0, 'tools')
import import_trace as it, reference as ref

recs = it.load_csv('tests/factory_sample.csv')
lines, counts = ref.analyze(recs)
exp_lines = ['=== File: TRACE.BIN ===']
for no, d, cls in lines:
    exp_lines.append(f"Frame {no} ({'M' if d == ref.MASTER else 'S'}): {ref.CLASS_TEXT[cls]}")
exp_lines.append('--- Totals ---')
for i in range(8):
    exp_lines.append(f"{ref.TOTAL_TEXT[i]}{counts[i]}")
exp_lines.append(f"Total frames    : {sum(counts)}")

act = open('tests/out/FILE_OUT.RAW', 'rb').read().decode('ascii').replace('\r\n', '\n')
block = '\n'.join(exp_lines)
if block in act:
    print(f'TRACE.BIN (F): PASS ({len(lines)} factory sample frames verified)')
    sys.exit(0)
print('TRACE.BIN output mismatch:\n' + act)
sys.exit(1)
"@

$CheckFilePy | python -
exit $LASTEXITCODE
