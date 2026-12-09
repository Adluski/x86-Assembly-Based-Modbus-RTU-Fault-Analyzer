# STATUS

Work in progress (unattended session, 2026-12-09).

## Toolchain (built outside the repo, in ~/tools)
- JWasm v2.22 built from github.com/Baron-von-Riedesel/JWasm (`make -f GccUnix.mak`).
- emu2 built from github.com/dmsc/emu2 (`make`).
- Assemble: `jwasm -mz -Fo=modbus.exe src/modbus.asm` (JWasm writes a DOS MZ .EXE directly, no linker).
- Run: `printf 'AQ' | emu2 modbus.exe` - piped keys reach INT 21h AH=01h, so no "skip menu" constant was needed.
