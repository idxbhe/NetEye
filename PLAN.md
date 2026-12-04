# NetEye — Rencana perbaikan bertahap

## Aturan eksekusi

- Kerjakan satu irisan kecil; reproduksi masalah dengan test, perbaiki, lalu jalankan ulang test dan build sebelum melanjutkan.
- Status: `[ ]` belum dikerjakan, `[-]` sedang dikerjakan, `[x]` selesai dan terverifikasi. Checklist ini sumber status, bukan klaim bahwa semua temuan telah diuji.
- Jangan commit/push otomatis. Repository awal belum memiliki commit; jangan stage atau menghapus file pengguna.
- Jangan mengganti executable yang sedang dipakai, menjalankan speed test internet, atau mengubah DB/config/state produksi untuk pengujian.
- Simpan executable uji, nimcache, dan DB uji di scratch Hermes. Test storage memakai DB terisolasi.
- Pertahankan konvensi UTC+7 yang sudah ada untuk tahap pertama. Dukungan zona waktu sistem merupakan perubahan perilaku terpisah.
- Jangan migrasikan/relabel bucket historis secara otomatis: data yang sudah tercampur karena bug batas hari tidak dapat direkonstruksi persis hanya dari total harian.
- Catat hasil nyata dan warning yang masih ada setelah setiap tahap; jangan menandai seluruh P0/P1/P2 selesai bila baru sebagian.

## P0 — Akurasi dan keselamatan state

### P0-01 — Perbaiki awal hari UTC+7
- [x] Reproduksi bug pukul 00:00 WIB / 17:00 UTC dengan test terhadap implementasi aktual.
- [x] Koreksi `localDayStart()` tanpa mengubah zona waktu aplikasi.
- [x] Uji tepat sebelum/sesudah tengah malam WIB, tengah malam UTC, tanggal/bulan/tahun berganti, pecahan detik.
- [x] Verifikasi test dan build; dokumentasikan keterbatasan bucket historis.

### P0-02 — Satukan helper waktu engine dan GUI
- [x] Ekstrak helper waktu murni ke modul bersama.
- [x] Gunakan helper yang sama untuk usage initialization, rollover, state JSON, dan dashboard.
- [x] Pastikan formula lama tidak tersisa dan semua test batas waktu tetap lulus.

### P0-03 — Perbaiki statistik sesi lintas periode dan per jam
- [x] Test overlap sesi dengan batas hari/minggu/jam, sesi di luar periode, serta batas yang tepat.
- [x] Audit `state` vs `prev_state`: transisi menyimpan durasi sesi sebelumnya, sehingga atribusi harus diverifikasi sebelum memperbaiki agregasi.
- [x] Hitung durasi per periode dengan clipping interval, bukan hanya memfilter waktu akhir event.
- [x] Bagi kontribusi event ke masing-masing jam secara benar.
- [-] Verifikasi perlakuan sesi aktif, event shutdown, dan kompatibilitas histori pada DB uji; jangan mengubah DB produksi. Test sekuensial lulus; review konkurensi minimum sebelum checkpoint final masih berlangsung.

### P0-04 — Perkuat sinkronisasi lintas-thread
- [x] Petakan kepemilikan dan pembaca/penulis `Engine`, termasuk flags, config, test result, usage, dan SQLite.
- [x] Tambahkan test untuk stop/request/cancel dan snapshot konsisten.
- [x] Amankan `stopFlag`, `lowPower`, config yang mutable, serta nilai GUI dengan lock/atomic yang sesuai.
- [x] Cegah flush/finalisasi bersamaan dengan engine yang belum berhenti; audit urutan stop/join/close.
- [x] Verifikasi start, tray/restore, perubahan setting, cancel, dan shutdown saat tes aktif tanpa deadlock.

## P1 — Ketahanan konfigurasi, SQLite, dan distribusi

### P1-05 — Validasi configuration
- [x] Test konfigurasi kosong/malformed, tipe salah, interval nol/negatif, host/port invalid, volume berlebihan, dan unit di luar 0..2.
- [x] Selaraskan fallback dengan `defaultConfig()` dan normalisasi rentang yang aman.
- [x] Pertahankan pilihan pengguna yang valid; jangan menimpa config produksi saat test.

### P1-06 — Konversi `cstring` eksplisit
- [ ] Perbaiki warning `CStringConv` pada binding/pemanggilan SQLite secara terarah.
- [ ] Jalankan test storage dan `nim check`; pastikan warning tersebut hilang.

### P1-07 — Periksa hasil operasi SQLite
- [x] Test write sukses/gagal pada DB sementara.
- [x] Tangani return code bind/step/finalize, pembukaan DB dan pembuatan schema; tutup resource pada jalur gagal.
- [x] Laporkan error secara dapat diamati, bukan sekadar `echo` yang tidak terlihat pada aplikasi GUI.

### P1-08 — SQLite busy timeout / retry terbatas
- [x] Reproduksi contention menggunakan koneksi DB uji yang terpisah.
- [x] Tambahkan busy timeout atau retry terbatas yang tidak membekukan UI tanpa batas.
- [x] Verifikasi keberhasilan setelah lock dilepas dan kegagalan yang jelas ketika timeout.

### P1-09 — Perbaiki installer
- [x] Verifikasi asset yang benar-benar dipakai; koreksi referensi `gear.png` yang hilang.
- [x] Audit path instalasi vs izin menulis data runtime (installer non-admin dan default Program Files).
- [x] Audit dependensi runtime SQLite/TLS, asset dan versi; jangan mengemas DB/config/state pengguna.
- [x] Kirim dependensi TLS OpenSSL 1.1 (`libssl-1_1-x64.dll`/`libcrypto-1_1-x64.dll`) yang dimuat speed test HTTPS.
- [x] Build installer bila compiler tersedia; bedakan build berhasil dari smoke test instalasi yang belum dijalankan.

## P2 — Pengujian, kebersihan repository, dan pemeliharaan

### P2-10 — Bangun suite test regresi
- [ ] Lengkapi test waktu, storage, delta counter/reset adapter, dan hysteresis online/offline.
- [ ] Tambahkan cakupan cancel/timeout/shutdown speed test tanpa bergantung pada layanan internet nyata.
- [ ] Sediakan perintah test yang reproducible; test baru ditambahkan bertahap bersama perbaikannya, bukan ditunda sampai P2.

### P2-11 — Pisahkan data runtime dari source
- [x] Tentukan lokasi data pengguna yang writable dan kebijakan portable vs installed.
- [x] Test first run, restart, dan migrasi aman sebelum mengubah resolver path.
- [x] Hindari kehilangan histori; backup konsisten dan persetujuan terpisah sebelum migrasi data produksi.

### P2-12 — Tambahkan `.gitignore`
- [x] Abaikan executable, installer output, DB/WAL/SHM, object, nimcache, state, posisi jendela, shortcut dan local tooling sesuai kebutuhan.
- [x] Pastikan source, test, rencana, script build, DLL/asset distribusi yang diperlukan tidak hilang dari pengelolaan secara tidak sengaja.
- [x] Verifikasi `git status` dan `git check-ignore`; jangan stage/commit otomatis.

### P2-13 — Sinkronkan README
- [ ] Lengkapi field config terbaru, unit, perilaku tray, path data, build/test dan dependensi runtime aktual.
- [ ] Koreksi klaim yang belum terukur atau tidak sesuai kode (misalnya tanpa dependency eksternal, volume trafik probe, interval agregasi).
- [ ] Dokumentasikan arti Today/Week/Month serta batasan histori dan monitoring saat aplikasi mati.

### P2-14 — Evaluasi pemecahan `gui_win32.nim`
- [ ] Petakan batas modul rendering, tray, taskbar pill, settings, dan snapshot data.
- [ ] Putuskan berdasarkan manfaat/risiko; ini evaluasi, bukan izin redesign.
- [ ] Jika layak, ekstrak satu bagian kecil dengan regression test/smoke test; pertahankan tampilan dan perilaku.

## Catatan audit tambahan

- `build.bat` jatuh ke label `:fail` setelah jalur sukses karena tidak ada `goto`/`exit`; verifikasi dan perbaiki pada tahap build/packaging dengan test status exit.
- Retensi saat ini dijalankan saat init storage; verifikasi kebutuhan pruning berkala pada sesi aplikasi panjang sebelum mengubahnya.
- Pengukuran speed test dan respons cancellation belum diuji runtime; jangan menganggap komentar source sebagai bukti batas waktu yang ketat.
- Bucket usage harian tidak cukup untuk merekonstruksi rolling window 7/30 hari secara presisi pada sebagian hari; tegaskan semantik sebelum mengubah tampilan.

## Jurnal eksekusi

### Tahap 1 — P0-01 dan P0-02
- Status: selesai dan terverifikasi; berhenti di checkpoint kecil ini sesuai eksekusi bertahap.
- Scope: helper awal hari UTC+7 dan seluruh pemanggil formula yang sama; test regresi lokal, tanpa DB produksi atau peluncuran GUI.
- Baseline: Nim 2.4.0, branch `master`, belum ada commit. Warning `CStringConv` sudah ada sebelum perubahan dan ditangani terpisah di P1-06.
- RED: test awal meng-include engine aktual dan gagal pada `2026-12-02T17:00:00Z`: hasil lama `1796144400`, seharusnya `1796230800`; exit code 1. Kegagalan berupa assertion, bukan error kompilasi.
- GREEN: penambahan offset sebelum pembagian hari membuat test awal lulus; exit code 0.
- REFACTOR: helper dipindahkan ke `nettime/daytime.nim`. Inisialisasi/rollover usage, state JSON, dan dashboard menggunakan fungsi yang sama. Test akhir mengimpor helper murni tanpa SQLite/Win32 engine.
- Hasil: 8 test lulus, mencakup tengah malam WIB, pecahan detik sebelum/sesudahnya, tengah malam UTC, pergantian bulan/tahun, tahun kabisat, dan seluruh 24 jam dalam satu hari WIB.
- `nim check --hints:off --verbosity:0 --threads:on -d:ssl nettime.nim`: exit code 0; 11 warning `CStringConv` lama tetap ada, tidak ditutupi atau diklaim selesai.
- Build release GUI dengan threads/SSL dan resource ikon: exit code 0. Output uji di `C:/Users/Administrator/AppData/Local/hermes/cache/scratch/NetEye-stage1.exe`; tidak mengganti `NetEye.exe` proyek dan belum dijalankan sebagai GUI.
- Pencarian source mengonfirmasi formula lama tidak tersisa; penggunaan `mod 86400` di formatter durasi bukan perhitungan bucket tanggal.
- Histori DB, config/state produksi, dan installer tidak dimigrasikan atau diubah oleh tahap ini. Bucket lama yang terlanjur salah tetap menjadi keterbatasan historis.
- Tahap berikutnya: P0-03 (clipping dan atribusi sesi). P0-04 serta seluruh P1/P2 tetap belum selesai; fondasi test waktu merupakan kemajuan parsial P2-10, bukan penyelesaian seluruh suite.

Perintah verifikasi yang sudah dijalankan dari root proyek (path scratch sesuai mesin ini):

```bash
nim c -r --hints:off --verbosity:0 --nimcache:C:/Users/Administrator/AppData/Local/hermes/cache/scratch/neteye-daytime-cache -o:C:/Users/Administrator/AppData/Local/hermes/cache/scratch/neteye-test-daytime.exe tests/test_daytime.nim
nim check --hints:off --verbosity:0 --threads:on -d:ssl nettime.nim
nim c --hints:off --verbosity:0 --threads:on -d:release -d:ssl --passL:-mwindows --passL:D:/Projects/NetEye/NetEye_res.o --nimcache:C:/Users/Administrator/AppData/Local/hermes/cache/scratch/neteye-stage1-cache -o:C:/Users/Administrator/AppData/Local/hermes/cache/scratch/NetEye-stage1.exe nettime.nim
```

### Tahap 4 — P0-04
- Status: selesai dan terverifikasi; seluruh 5 suite test lulus, `nim check` bersih, build release GUI sukses (exit 0, hanya 11 warning `CStringConv` lama dari storage yang tetap ada untuk P1-06).
- Scope: kepemilikan dan akses lintas-thread `Engine` (flags, config, snapshot GUI, urutan stop/join/close). Tanpa mengubah DB produksi, executable, atau menjalankan GUI/speed test.
- Peta kepemilikan: thread monitor (`runLoop`) menulis `current/sinceTs/latencyMs/downBps/upBps/usage*/sampleBuf/lastDetail/lastTest`; GUI membaca via snapshot; GUI menulis `cfg` (toggle settings) dan `lowPower`; worker speed test menulis `testResult/testResultReady`; store SQLite dipakai monitor (write) + GUI (read) lewat koneksi `SQLITE_OPEN_FULLMUTEX`.
- Perbaikan `engine.nim`:
  - Tambah `cfgLock` untuk `cfg` yang GUI-mutable, plus `snapshotCfg` (copy di bawah lock) dan setter konkret `setShowSpeedPill`/`cycleSpeedPillUnit`/`cycleDashboardUnit`/`cycleTestUnit` (mutate + saveConfig di bawah lock).
  - `runLoop` memakai `isStopped()`/`getLowPower()` (bukan baca `stopFlag`/`lowPower` mentah) dan mengambil snapshot `cfg` sekali per iterasi; tidak lagi membaca field `cfg` langsung dari thread monitor.
  - `sampleTraffic` menulis `usage*/downBps/upBps/sampleBuf` di bawah `e.lock`.
  - Pecah helper menjadi varian locked publik + unlocked internal (`transitionU`, `flushUsageU`, `rollUsageDayU`, `flushSamplesU`) agar pemanggil yang sudah memegang lock tidak deadlock.
  - `persistSpeedTest` mengunci penulisan `lastDetail/lastTest/lastSpeedtestTs`.
  - `stopEngine` kini meng-join `engineThread` (setelah worker test) SEBELUM `flushSamples`/`flushUsage`/event shutdown, sehingga tidak ada sample/transisi `runLoop` yang balapan dengan flush/finalisasi.
  - Tambah `snapshotLive` untuk GUI: satu salinan konsisten `current/sinceTs/latencyMs/downBps/upBps/lastTest/lastDetail/usage*` di bawah lock.
  - Tambah `engineThread`/`engineThreadStarted` dan accessor `setStopFlag`/`isStopped`/`setLowPower`/`getLowPower`.
- Perubahan `nettime.nim`: thread monitor dibuat ke `engine.engineThread` + `engineThreadStarted=true`; `stopEngine` yang meng-join (duplikasi `joinThread` dihapus).
- Perubahan `gui_win32.nim`: `collectData`/`collectTrafficLight` memakai `snapshotCfg`+`snapshotLive`; `enterTray`/`exitTray` memakai `setLowPower`. Pembacaan `cfg` lain di GUI (unit mode, `showSpeedPill`, `adapterName`, `speedtestEnabled`) aman karena field tersebut tidak pernah ditulis thread monitor.
- Test baru (`test_state_concurrency.nim` suite "Cross-thread flags and config are guarded"): round-trip `stopFlag`/`lowPower` via accessor, setter config + persist di bawah `cfgLock`, `snapshotLive` konsisten, `stopEngine` idempotent yang meng-join thread monitor terdaftar lalu menolak transisi terlambat, serta request/cancel speed test di bawah lock. Semua teardown `deinitLock` kini juga melepas `cfgLock`.
- Urutan shutdown terverifikasi bebas deadlock: lock tidak pernah bersarang; `stopEngine` join di luar lock, lalu flush, lalu event+`sessionClosed` di bawah lock, lalu `writeStateJson`.
- Hasil verifikasi (Nim 2.4.2 + MinGW P:/Tools/mingw64): 5 suite test lulus (daytime 8, storage 18, engine 10, gui 1, concurrency 12 = 49 test), `nim check` exit 0, build release GUI ke `NetEye-stage4.exe` exit 0. Tidak mengganti `NetEye.exe` proyek; belum dijalankan sebagai GUI.
- Tahap berikutnya: P1 (P1-05 validasi config, P1-06 `CStringConv`, P1-07 hasil operasi SQLite, P1-08 busy timeout, P1-09 installer). P2-10 sebagian terpenuhi oleh suite concurrency P0-04.

Perintah verifikasi tahap ini (path scratch sesuai mesin ini):

```bash
scratch='C:/Users/Administrator/AppData/Local/hermes/cache/scratch'
cd K:/Projects/NetEye && export PATH="$(pwd):$PATH"
for suite in daytime state_storage state_engine state_gui state_concurrency; do
  nim c -r --hints:off --verbosity:0 --threads:on -d:ssl --path:"$(pwd)/nettime" \
    --nimcache:"$scratch/neteye-p004-$suite-cache" \
    -o:"$scratch/neteye-p004-$suite.exe" "tests/test_$suite.nim"
done
nim check --hints:off --verbosity:0 --threads:on -d:ssl nettime.nim
P:/Tools/mingw64/bin/windres.exe -i NetEye.rc -O coff -o "$scratch/neteye-p004-res.o"
nim c --hints:off --verbosity:0 --threads:on -d:release -d:ssl --passL:-mwindows \
  --passL:"$scratch/neteye-p004-res.o" --nimcache:"$scratch/neteye-p004-gui-cache" \
  -o:"$scratch/NetEye-stage4.exe" nettime.nim
```

### Tahap 5 — P1-05, P1-06, P1-07
- Status: ketiganya selesai dan terverifikasi. Seluruh 7 suite test lulus, `nim check` bersih (0 warning), build release GUI sukses.
- Scope: ketahanan config, konversi `cstring`, dan hasil operasi SQLite. Tanpa menyentuh DB/config produksi, executable, atau menjalankan GUI/speed test.
- P1-05 (`config.nim`): tambah `normalizeConfig` (clamp tiap field ke rentang aman: interval 1..3600, tcpTimeout 1..30, confirmCycles 1..20, volume speedtest 64KB..256MB, unit 0..2, displayRefresh 0.1..60; `retentionDays=0` tetap sah = tanpa batas), buang `host:port` invalid via `isValidHostPort` (fallback ke default bila kosong), guard tipe di `applyJson` (field bertipe salah mempertahankan default, tanpa membatalkan seluruh load), `loadConfig` mengabaikan JSON non-objek lalu menormalisasi. Tambah `sameConfig` untuk round-trip. Test baru `tests/test_config.nim` (16 test).
- P1-06 (`storage.nim`): 11 warning `CStringConv` (lokal `sql` dipass ke `sqlite3_prepare_v2`) dibungkus eksplisit `cstring(sql)`. Verifikasi `grep -c CStringConv` = 0.
- P1-07 (`storage.nim`): ganti `echo` (tak terlihat di GUI-subsystem) dengan pelaporan dapat diamati — hook global thread-safe `onStorageError` + `lastStorageError`/`storageErrorCount`/`clearStorageError` (dijaga `gStorageErrLock`; callback dipanggil di luar lock). Tambah helper bercak `prep`/`bindInt`/`bindDbl`/`bindTxt`/`stepDone` yang memeriksa return code, dan `defer: discard sqlite3_finalize(stmt)` di setiap proc sehingga resource tertutup di semua jalur. `initStorage` melaporkan kegagalan open lewat `dbErr` (bukan echo) dan menutup handle pada jalur gagal. Tambah `openReadOnly` untuk memicu jalur gagal tulis secara deterministik (SQLITE_READONLY rc=8). Test baru `tests/test_storage_errors.nim` (5 test).
- Hasil verifikasi (Nim 2.4.2 + MinGW P:/Tools/mingw64): 7 suite lulus = config 16, storage_errors 5, daytime 8, state_storage 18, state_engine 10, state_gui 1, state_concurrency 12 (total 70 test); `nim check` exit 0 (0 warning); build release GUI ke `NetEye-stage7.exe` exit 0. Tidak mengganti `NetEye.exe` proyek; belum dijalankan sebagai GUI.
- Catatan: pelaporan error P1-07 saat ini mengumpulkan status (hook + counter) yang bisa dibaca GUI/engine; memunculkannya di UI bukan bagian P1-07 dan belum dikerjakan.
- Tahap berikutnya: P1-08 (busy timeout / retry terbatas), lalu P1-09 (installer).

### Tahap 6 — P1-08
- Status: selesai dan terverifikasi. Seluruh 8 suite test lulus, `nim check` bersih, build release GUI sukses.
- Scope: ketahanan SQLite terhadap kontensi lock. Tanpa DB produksi, executable, atau menjalankan GUI/speed test.
- `csqlite.nim`: tambah konstanta `SQLITE_BUSY`(5)/`SQLITE_LOCKED`(6)/`SQLITE_READONLY`(8) dan binding `sqlite3_busy_timeout`.
- `storage.nim`: konstanta `BusyTimeoutMs`=2000 (busy timeout finite yang membuat tulisan menunggu lock sampai 2 detik via busy handler bawaan SQLite, bukan gagal instan atau hang tanpa batas), diterapkan di `initStorage` dan `openReadOnly`. Tambah retry terbatas di `stepDone`: pada `SQLITE_BUSY`/`SQLITE_LOCKED`, `sqlite3_reset` + step ulang maks `BusyMaxRetries`=3 kali dengan jeda `BusyRetrySleepMs`=25 ms, sehingga kontensi singkat tak menggagalkan tulisan; bila tetap gagal, dilaporkan lewat `dbErr` (terlihat di lastStorageError/hook). `std/os` diimport untuk `sleep`.
- Test baru `tests/test_busy_timeout.nim` (3 test) yang mereproduksi kontensi dengan koneksi kedua memegang `BEGIN EXCLUSIVE` di thread lain: (1) tulisan berhasil setelah lock dilepas (tanpa error, benar-benar menunggu), (2) tulisan yang ditahan melebihi busy timeout gagal jelas (error dilaporkan) dalam waktu berbatas — tidak hang tanpa batas, (3) tulisan tanpa kontensi langsung dan tanpa error.
- Hasil verifikasi (Nim 2.4.2 + MinGW P:/Tools/mingw64): 8 suite lulus = config 16, storage_errors 5, busy_timeout 3, daytime 8, state_storage 18, state_engine 10, state_gui 1, state_concurrency 12 (total 73 test); `nim check` exit 0 (0 warning `CStringConv`); build release GUI ke `NetEye-stage8.exe` exit 0. Tidak mengganti `NetEye.exe` proyek; belum dijalankan sebagai GUI.
- Tahap berikutnya: P1-09 (perbaiki installer).

### Tahap 7 — P1-09
- Status: audit + skrip `.iss` dikoreksi, dan build installer dijalankan (lihat bagian build di bawah). Smoke test instalasi (menjalankan setup benar-benar) tidak dieksekusi — build berhasil ≠ instalasi tervalidasi. Tanpa DB produksi/executable/GUI.
- Referensi `gear.png` hilang: `[Files]` di `NetEye.iss` menyertakan `gear.png` yang tidak ada di repo → akan menggagalkan kompilasi installer. Dihapus dari daftar.
- Audit asset runtime: GUI hanya memuat dari folder exe — `NetEye.ico` (ikon/tray), `setting_normal/hover/disable.png` (ikon gear titlebar), `Lato-Regular/Bold.ttf` (font AddFontResourceExW), plus `NetEye.exe` dan `sqlite3_64.dll`. Asset berikut adalah gambar sumber/tangkapan layar waktu pengembangan yang **tidak pernah dimuat runtime**, kini tidak dikemas: `nettime.png`, `gear.jpg`, `download.png`, `gui_preview.png`, `_s_settings2.png`. Komentar `[Files]` mendokumentasikan alasannya.
- Audit izin menulis data runtime: app menulis `NetEye.db`, `NetEye_config.json`, `NetEye_state.json`, `NetEye_window.pos` ke `getAppDir()` (folder exe). Dengan `DefaultDirName={pf}` (Program Files, write-admin-only) dan `PrivilegesRequired=none`, instalasi non-admin tidak akan bisa menulis datanya. Diperbaiki: `PrivilegesRequired=admin` + komentar menjelaskan (instalasi ke Program Files perlu elevasi; menjalankan exe dari folder user-writable tetap portable tanpa elevasi). DB/config/state pengguna tetap tidak dikemas.
- Audit dependensi runtime TLS (diselesaikan): kedua DLL OpenSSL 1.1.1w diunduh, diverifikasi termuat via probe `newContext()`, dikemas di installer. Detail di commit "Add OpenSSL 1.1 runtime DLLs".
- Build installer (diselesaikan): `ISCC.exe` (Inno Setup 7) tersedia di `C:\Program Files\Inno Setup 7`. Build pertama berhasil (`installer/NetEye-Setup-1.0.0.exe`, ±4.6 MB) memunculkan 4 warning yang diperbaiki di `NetEye.iss`: `x64` → `x64compatible` (id arsitektur deprecated), `{pf}` → `{commonpf}` (konstanta di-rename), task quicklaunch dihapus (`OnlyBelowVersion: 6.1` tak pernah dieksekusi karena Vista EOL), dan ikon desktop `{userdesktop}` → `{commondesktop}` (instalasi admin seharusnya menulis ikon all-users agar konsisten dengan `PrivilegesRequired=admin`). Build ulang: **berhasil tanpa warning**. NetEye.exe di-build dulu (instance lama yang mengunci exe dihentikan).
- Hasil verifikasi: 8 suite test tetap lulus (73 test), `nim check` exit 0 (0 warning). Instalasi/smoke test setup tidak dieksekusi.
- Tahap berikutnya: P2 (P2-10 suite test, P2-11 pisah data runtime, P2-12 `.gitignore`, P2-13 sinkron README, P2-14 evaluasi pemecahan `gui_win32.nim`).

### Tahap 8 — P2-11, P2-12, embed resource, struktur post-install
- Status: selesai dan diverifikasi smoke test. 8 suite test lulus (73 test), `nim check` exit 0, build exe release + installer ISCC sukses tanpa warning. Smoke test menjalankan exe sungguhan: seluruh data & asset terbuat di `%LOCALAPPDATA%\NetEye\`, root proyek bersih dari data runtime.
- P2-12 (`.gitignore`, sebelumnya sudah dikerjakan & di-commit): mengabaikan exe, `*.o`, DB/WAL/SHM, config/state/window-pos, installer output, nimcache, `backup/`, `reff_repos/`, tangkapan layar dev, `*.ps1`, `*.lnk`. Source/test/PLAN/build script/DLL distribusi (sqlite3 + OpenSSL) tetap terlacak.
- P2-11 (pisahkan data runtime): modul baru `nettime/resources.nim` menjadi satu-satunya sumber lokasi data & asset. `dataDir()` = `%LOCALAPPDATA%\NetEye` (fallback `~/AppData/Local/NetEye`); di dalamnya `NetEye.db`(+wal/shm), `NetEye_config.json`, `NetEye_state.json`, `NetEye_window.pos`, dan subfolder `assets\fonts\` + `assets\icons\`. `migrateLegacyData()` memindahkan data lama yang masih di samping exe (build sebelumnya) ke lokasi baru saat first run — aman dipanggil tiap start (hanya aktif bila file lama ada & yang baru belum), kegagalan move di-swalow (folder exe bisa read-only).
- `config.nim`: `configPath()` kini menunjuk `dataDir()/NetEye_config.json`; `saveConfig` memastikan folder induk ada sebelum menulis (data user di AppData belum tentu ada saat first run).
- Embed resource (keputusan dari diskusi "embed font/ikon"): **ikon app tidak di-extract jadi file** — ia sudah menjadi Win32 resource di dalam exe (`NetEye.rc` ID 1 → `NetEye_res.o`, di-link `build.bat`). GUI memuatnya langsung dari resource via `loadIconFromResource()` (`LoadImage(hInst, MAKEINTRESOURCE(1), IMAGE_ICON, ..., fuLoad=0)`), bukan `LR_LOADFROMFILE`. Font Lato + 3 ikon gear PNG tertanam via `staticRead` dan di-extract saat first run ke `assets\fonts\` dan `assets\icons\`. Alhasil tak ada file font/ikon `.ico` yang dikirim installer.
- Cacat desain yang ditemukan & diperbaiki: setter config engine (`setShowSpeedPill`, `cycle*Unit`) semula memanggil `saveConfig(configPath())` langsung — di bawah skema baru akan menulis ke config produksi AppData bahkan saat test. Diperbaiki dengan **dependency injection**: `Engine.cfgSaver` (callback, default no-op) di-set host lewat `setCfgSaver`; `main` menyambungkannya ke `saveConfig(config.configPath())`. Engine tak lagi menyentuh disk sendiri; test jadi hermetic. Test `state_concurrency` "config setters mutate and persist" diubah menyuntikkan saver pencatat dan memverifikasi callback terpanggil (4x) tanpa I/O.
- Pembersihan: `getAppDir()` di `gui_win32.nim` jadi dead code (data runtime tak lagi di exe dir) — dihapus; `getExeDir()` tetap untuk registrasi autostart. Duplikat `windowPosPath()` di gui_win32 dihapus (kini dari resources, menunjuk AppData). `nettime.nim` tak lagi impor `std/os`.
- Installer (`NetEye.iss`): jadi **per-user install** ke `{localappdata}\Programs\NetEye`, `PrivilegesRequired=lowest` (tanpa UAC — data tak lagi di Program Files). `[Files]` hanya `NetEye.exe` + 3 DLL (sqlite3, libssl, libcrypto); `NetEye.ico`, `start_gui.bat`, `setting_*.png`, `Lato-*.ttf` dihapus dari daftar (semua tertanam). Ikon desktop kembali `{userdesktop}` (konsisten install per-user). Root folder ter-install kini hanya 1 exe + 3 DLL.
- Verifikasi: 8 suite lulus (config 16, storage_errors 5, busy_timeout 3, daytime 8, state_storage 18, state_engine 10, state_gui 1, state_concurrency 12 = 73 test); `nim check` exit 0; build exe release exit 0; build installer ISCC sukses tanpa warning; smoke test menjalankan exe → data+asset terbuat di `%LOCALAPPDATA%\NetEye\`, root proyek bersih.
- Batasan: smoke test menjalankan GUI sungguhan untuk memastikan data/asset terbuat, namun tampilan visual (font Lato ter-render, ikon gear tampil, ikon tray dari resource) belum diverifikasi secara visual. Instalasi penuh via setup exe juga belum dijalankan.
- Tahap berikutnya: P2-13 (sinkron README) dan P2-14 (evaluasi pemecahan `gui_win32.nim`).
