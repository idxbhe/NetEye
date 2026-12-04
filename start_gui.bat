@echo off
rem NetEye GUI - Win32 native
cd /d "%~dp0"
if exist NetEye.exe (
    NetEye.exe
) else (
    echo NetEye.exe tidak ada. Jalankan build.bat dulu.
    pause
)
