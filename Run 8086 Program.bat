@echo off
rem Opens the 8086 program in a large DOSBox window.
cd /d "%~dp0"
set "DOSBOX=%ProgramFiles(x86)%\DOSBox-0.74-3\DOSBox.exe"
if not exist "%DOSBOX%" (
  echo DOSBox 0.74-3 was not found. Install it with: winget install --id DOSBox.DOSBox -e
  pause
  exit /b 1
)
if not exist "tests\out\modbus.exe" goto build
if not exist "tests\out\TRACE.BIN" goto build
goto run
:build
echo Building the program and running the tests first...
powershell -NoProfile -ExecutionPolicy Bypass -File "tools\run_tests.ps1"
if errorlevel 1 (
  pause
  exit /b 1
)
:run
set SDL_VIDEO_CENTERED=1
start "" "%DOSBOX%" -noconsole -conf "tools\dosbox.conf" -c "mount c tests\out" -c "c:" -c "cls" -c "modbus.exe"
