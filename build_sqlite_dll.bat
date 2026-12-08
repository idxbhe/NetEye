@echo off
rem build_sqlite_dll.bat - rebuild the shipped sqlite3_64.dll from the official
rem SQLite amalgamation (https://sqlite.org/download.html).
rem
rem Usage: build_sqlite_dll.bat <dir-containing-sqlite3.c> <version>
rem   <version> is dotted, e.g. 3.55.0 (stamped into the file version resource)
rem
rem Notes:
rem   * Keep THREADSAFE=1. The app opens the DB with SQLITE_OPEN_FULLMUTEX and
rem     runs engine + GUI threads on that one connection.
rem   * _WIN32_WINNT=0x0601 enables the SRW-lock mutex fast path (Windows 7+).
rem   * Verify the zip against its SHA3-256 from sqlite.org/download.html first;
rem     print the hash of the result with
rem       uvx python -c "import hashlib;print(hashlib.sha3_256(open('sqlite3_64.dll','rb').read()).hexdigest())"
setlocal
cd /d "%~dp0"
set "SRC=%~1"
set "VER=%~2"
if "%SRC%"=="" goto usage
if "%VER%"=="" goto usage
set "FVER=%VER:.=,%"

if defined MINGW_BIN set "PATH=%MINGW_BIN%;%PATH%"

gcc --version >nul 2>nul
if errorlevel 1 goto fail
windres --version >nul 2>nul
if errorlevel 1 goto fail
if not exist "%SRC%\sqlite3.c" goto fail

set "RC=%TEMP%\neteye_sqlite.rc"
> "%RC%" echo 1 VERSIONINFO
>> "%RC%" echo FILEVERSION %FVER%,0
>> "%RC%" echo PRODUCTVERSION %FVER%,0
>> "%RC%" echo FILEOS 0x40004
>> "%RC%" echo FILETYPE 0x2
>> "%RC%" echo BEGIN
>> "%RC%" echo   BLOCK "StringFileInfo"
>> "%RC%" echo   BEGIN
>> "%RC%" echo     BLOCK "040904B0"
>> "%RC%" echo     BEGIN
>> "%RC%" echo       VALUE "CompanyName", "SQLite Development Team"
>> "%RC%" echo       VALUE "FileDescription", "SQLite is a software library that implements a self-contained, serverless, zero-configuration, transactional SQL database engine."
>> "%RC%" echo       VALUE "FileVersion", "%VER%"
>> "%RC%" echo       VALUE "ProductVersion", "%VER%"
>> "%RC%" echo       VALUE "LegalCopyright", "Public Domain - http://www.sqlite.org/copyright.html"
>> "%RC%" echo       VALUE "OriginalFilename", "sqlite3_64.dll"
>> "%RC%" echo     END
>> "%RC%" echo   END
>> "%RC%" echo   BLOCK "VarFileInfo"
>> "%RC%" echo   BEGIN
>> "%RC%" echo     VALUE "Translation", 0x409, 1200
>> "%RC%" echo   END
>> "%RC%" echo END

windres -i "%RC%" -O coff -o "%TEMP%\neteye_sqlite_res.o"
if errorlevel 1 goto fail
gcc -O2 -s -shared -D_WIN32_WINNT=0x0601 -DSQLITE_THREADSAFE=1 -DSQLITE_ENABLE_COLUMN_METADATA -o sqlite3_64.dll "%SRC%\sqlite3.c" "%TEMP%\neteye_sqlite_res.o" -lkernel32
if errorlevel 1 goto fail
del /q "%RC%" "%TEMP%\neteye_sqlite_res.o" 2>nul
echo BUILD OK: sqlite3_64.dll %VER%
exit /b 0

:usage
echo Usage: build_sqlite_dll.bat ^<dir-containing-sqlite3.c^> ^<version^>
echo   e.g. build_sqlite_dll.bat C:\sqlite-amalgamation-3550000 3.55.0
exit /b 1

:fail
echo BUILD FAILED - periksa pesan di atas (MinGW gcc/windres dan sqlite3.c wajib ada)
exit /b 1
