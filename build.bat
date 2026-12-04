@echo off
rem build.bat - compile NetEye (GUI-only build), Nim stdlib only
setlocal
set PATH=F:\Tools\nim-2.4.0\dist\mingw64\bin;%PATH%
cd /d "%~dp0"

echo Compiling icon resource (NetEye.ico -^> NetEye_res.o) ...
windres -i NetEye.rc -O coff -o NetEye_res.o
if %ERRORLEVEL% neq 0 goto fail

echo Compiling NetEye.exe (GUI, no console window) ...
nim c --hints:off --verbosity:0 --threads:on -d:release -d:ssl --passL:-mwindows --passL:NetEye_res.o -o:NetEye.exe nettime.nim
if %ERRORLEVEL% neq 0 goto fail

echo BUILD OK: NetEye.exe
pause


:fail
echo BUILD FAILED - periksa pesan di atas
pause
