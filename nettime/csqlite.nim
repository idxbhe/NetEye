# csqlite.nim - minimal SQLite C API bindings for NetEye.
# stdlib sqlite3 is not in this Nim install; import straight from the DLL.
{.push raises: [].}

const CUri = "sqlite3_64.dll"

const
  SQLITE_OK* = 0.cint
  SQLITE_ROW* = 100.cint
  SQLITE_DONE* = 101.cint
  SQLITE_BUSY* = 5.cint
  SQLITE_LOCKED* = 6.cint
  SQLITE_READONLY* = 8.cint
  SQLITE_OPEN_READWRITE* = 0x00000002.cint
  SQLITE_OPEN_CREATE* = 0x00000004.cint
  SQLITE_OPEN_READONLY* = 0x00000001.cint
  SQLITE_OPEN_FULLMUTEX* = 0x00010000.cint

const
  SqliteStatic* = cast[pointer](0)
  SqliteTransient* = cast[pointer](-1)

type
  Sqlite3* = object
  Sqlite3Stmt* = object
  PSqlite3* = ptr Sqlite3
  PSqlite3Stmt* = ptr Sqlite3Stmt

proc sqlite3_open_v2*(filename: cstring, ppDb: ptr PSqlite3,
                      flags: cint, vfs: cstring): cint {.
  importc: "sqlite3_open_v2", dynlib: CUri, cdecl.}

proc sqlite3_close_v2*(db: PSqlite3): cint {.
  importc: "sqlite3_close_v2", dynlib: CUri, cdecl.}

proc sqlite3_errmsg*(db: PSqlite3): cstring {.
  importc: "sqlite3_errmsg", dynlib: CUri, cdecl.}

proc sqlite3_exec*(db: PSqlite3, sql: cstring,
                   callback: pointer, cbArg: pointer,
                   errMsgOut: ptr cstring): cint {.
  importc: "sqlite3_exec", dynlib: CUri, cdecl.}

proc sqlite3_prepare_v2*(db: PSqlite3, sql: cstring, nBytes: cint,
                         stmt: ptr PSqlite3Stmt,
                         tail: ptr cstring): cint {.
  importc: "sqlite3_prepare_v2", dynlib: CUri, cdecl.}

proc sqlite3_step*(stmt: PSqlite3Stmt): cint {.
  importc: "sqlite3_step", dynlib: CUri, cdecl.}

proc sqlite3_finalize*(stmt: PSqlite3Stmt): cint {.
  importc: "sqlite3_finalize", dynlib: CUri, cdecl.}

proc sqlite3_reset*(stmt: PSqlite3Stmt): cint {.
  importc: "sqlite3_reset", dynlib: CUri, cdecl.}

proc sqlite3_bind_int64*(stmt: PSqlite3Stmt, idx: cint,
                         v: int64): cint {.
  importc: "sqlite3_bind_int64", dynlib: CUri, cdecl.}

proc sqlite3_bind_double*(stmt: PSqlite3Stmt, idx: cint,
                          v: cdouble): cint {.
  importc: "sqlite3_bind_double", dynlib: CUri, cdecl.}

proc sqlite3_bind_text*(stmt: PSqlite3Stmt, idx: cint, v: cstring,
                        n: cint, destructor: pointer): cint {.
  importc: "sqlite3_bind_text", dynlib: CUri, cdecl.}

proc sqlite3_column_int64*(stmt: PSqlite3Stmt, col: cint): int64 {.
  importc: "sqlite3_column_int64", dynlib: CUri, cdecl.}

proc sqlite3_column_double*(stmt: PSqlite3Stmt, col: cint): cdouble {.
  importc: "sqlite3_column_double", dynlib: CUri, cdecl.}

proc sqlite3_column_text*(stmt: PSqlite3Stmt, col: cint): ptr uint8 {.
  importc: "sqlite3_column_text", dynlib: CUri, cdecl.}

proc sqlite3_column_type*(stmt: PSqlite3Stmt, col: cint): cint {.
  importc: "sqlite3_column_type", dynlib: CUri, cdecl.}

proc sqlite3_busy_timeout*(db: PSqlite3, ms: cint): cint {.
  importc: "sqlite3_busy_timeout", dynlib: CUri, cdecl.}

proc sqlite3_libversion*(): cstring {.
  importc: "sqlite3_libversion", dynlib: CUri, cdecl.}

proc sqlite3_free*(p: pointer): void {.
  importc: "sqlite3_free", dynlib: CUri, cdecl.}

{.pop.}
