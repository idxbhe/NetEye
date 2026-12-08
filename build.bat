@echo off
rem build.bat - compile NetEye (GUI-only build), Nim stdlib only
rem
rem Toolchain lookup, in order:
rem   nim       : NIM_BIN\nim.exe, otherwise "nim" from PATH
rem   windres   : MINGW_BIN (prepended to PATH), otherwise "windres" from PATH
rem Optional first argument = output exe path (default NetEye.exe).
rem Set NETEYE_NO_PAUSE=1 to skip the trailing pause (CI / scripted runs).
rem Exit status: 0 build OK, non-zero build failed (termasuk toolchain tidak ditemukan).
setlocal
cd /d "%~dp0"

set "OUT=%~1"
if "%OUT%"=="" set "OUT=NetEye.exe"

set "NIM=nim"
if defined NIM_BIN set "NIM=%NIM_BIN%\nim.exe"
if defined MINGW_BIN set "PATH=%MINGW_BIN%;%PATH%"

"%NIM%" --version >nul 2>nul
if errorlevel 1 goto fail_nim
windres --version >nul 2>nul
if errorlevel 1 goto fail_windres

echo Compiling icon resource (NetEye.ico -^> NetEye_res.o) ...
windres -i NetEye.rc -O coff -o NetEye_res.o
if errorlevel 1 goto fail

rem -d:sslVersion=3-x64 selects OpenSSL 3.x DLL names (libssl-3-x64.dll /
rem libcrypto-3-x64.dll, shipped next to the exe by NetEye.iss) and turns on
rem the OpenSSL 3 code paths in Nim's wrapper. OpenSSL 1.1.1 is end-of-life.
echo Compiling %OUT% (GUI, no console window) ...
"%NIM%" c --hints:off --verbosity:0 --threads:on -d:release -d:ssl -d:sslVersion=3-x64 --passL:-mwindows --passL:NetEye_res.o -o:"%OUT%" nettime.nim
if errorlevel 1 goto fail

echo BUILD OK: %OUT%
goto success

:fail_nim
echo BUILD FAILED - Nim tidak ditemukan. Pasang Nim atau set NIM_BIN ke folder bin-nya.
goto finish_fail

:fail_windres
echo BUILD FAILED - windres (MinGW) tidak ditemukan. Pasang MinGW atau set MINGW_BIN ke folder bin-nya.
goto finish_fail

:fail
echo BUILD FAILED - periksa pesan di atas
goto finish_fail

:success
if not defined NETEYE_NO_PAUSE pause
exit /b 0

:finish_fail
if not defined NETEYE_NO_PAUSE pause
exit /b 1
