# NetEye — Monitor Internet Online/Offline + Statistik Kecepatan

Aplikasi pencatat **waktu internet hidup/mati** dan **statistik kecepatan** dari
interface WiFi. Ditulis penuh dalam **Nim** (stdlib murni, tanpa dependency
eksternal), dengan **GUI Win32 native** yang digambar sendiri memakai GDI (plus
GDI+ untuk lingkaran anti-aliased).

## Fitur

- **Deteksi online/offline** — cek TCP connect ke beberapa host (handshake saja,
  praktis **0 byte** terpakai). Multi-host + histeresis 2 siklus agar tidak
  salah deteksi.
- **Penghitungan terus-menerus** — sesi online & offline dihitung dan disimpan
  ke SQLite (`NetEye.db`), termasuk saat program di-stop (sesi terakhir selalu
  di-flush).
- **Dashboard GUI modern** — kartu-kartu dengan sudut membulat halus, indikator
  status **ONLINE/OFFLINE** berwarna dengan titik anti-aliased, **counter sesi**,
  info perangkat (**adapter** + **nama jaringan/SSID** yang tersambung),
  **TRAFFIC** dengan badge latency melingkar (hijau/kuning/merah sesuai nilai)
  dan bar download/upload tipis ujung melengkung, tabel **UPTIME** & **INTERNET
  USAGE** (Today / Week / Month). Double-buffered agar tidak berkedip. Jendela
  **borderless** dengan **custom titlebar** owner-drawn: bisa di-drag, tombol
  minimize/close dengan efek hover. Ikon jendela, taskbar, dan tray memakai
  `NetEye.ico` (juga tertanam di dalam `.exe` lewat resource windres), dengan
  fallback ikon "N" yang digambar saat runtime bila file tidak ada. Tombol
  minimize menyembunyikan jendela ke tray.
- **System tray** — tombol minimize menyembunyikan jendela (hilang juga dari
  taskbar) dan **hanya saat itulah ikon tray muncul**. Klik dua kali ikon untuk
  membuka lagi, atau klik kanan untuk menu *Open dashboard* / *Exit*. Saat
  jendela terbuka, ikon tray dihapus. Di tray, sampling & penulisan DB
  diperlambat dan tidak ada repaint — jauh lebih hemat CPU dan daya.
- **Indikator kecepatan di taskbar** — angka kecepatan download (↓ hijau) &
  upload (↑ biru) secara **live** dalam **B/s, KB/s atau MB/s** (byte/detik,
  lebih mudah dibaca daripada kbps/Mbps), **menyatu secara visual dengan
  taskbar** (sebelah kiri area notifikasi) memakai jendela overlay transparan
  klik (tidak mengubah struktur jendela Explorer, jadi taskbar tetap responsif).
  Tetap terlihat walau jendela utama terbuka/diminimalkan ke tray, atau saat
  flyout ikon tersembunyi (^) / menu taskbar dibuka — tanpa kedip. Ikut terhapus
  saat aplikasi ditutup.
- **Satu instance saja** — mutex bernama dipakai oleh `NetEye.exe`, jadi tidak
  bisa ada dua NetEye aktif bersamaan. Meluncurkan ulang saat sudah jalan akan
  mengembalikan jendela yang sudah ada (termasuk dari tray) lalu keluar.
- **Tanpa jendela terminal** — `NetEye.exe` adalah aplikasi GUI-subsystem;
  tidak ada console hitam saat diluncurkan. Aplikasi ini **hanya GUI**, tanpa
  mode CLI/console.
- **Internet usage** — total byte yang **benar-benar tertransfer** (bukan
  throughput) ditampilkan dalam **B / KB / MB / GB / TB**, terpisah untuk
  download & upload, pada tiga periode: **Today**, **Week**, dan **Month**.
  Nilai hari ini dihitung langsung dari counter adapter (minor update tiap
  sampling), sedangkan hari sebelumnya dibaca dari bucket harian di SQLite.
- **Statistik waktu** — total hidup/mati: selamanya, 7 hari, hari ini, plus
  persentase availability.
- **Kecepatan saat dipakai (pasif)** — membaca counter adapter via
  `GetIfTable2` (API Windows lewat C, **tanpa proses ekstra, tanpa data**),
  throughput down/up dihitung per siklus, disimpan rata-rata per jam.
- **Speed test manual (detail)** — tombol **RUN TEST** di kartu atas dashboard
  membuka layar penuh **SPEED TEST** dan langsung menjalankan pengukuran ke
  Cloudflare. Tidak ada tes otomatis/berjadwal: tes hanya berjalan bila **Anda
  sendiri** yang memulainya (klik **RUN TEST** atau **START TEST**). Hasil
  lengkap: **ping & jitter**, **download/upload** dalam **Mbps/kbps** *dan*
  **MB/s/KB/s**, jumlah byte, durasi tiap fase, serta waktu tes. Nilai **ping
  langsung tampil** segera setelah fase latency selesai. Fase download dibatasi
  waktu (**maks ~10 detik**) dan diukur dari byte nyata yang masuk. **CANCEL
  TEST** langsung menghentikan tes di tengah jalan, dan **BACK** saat tes
  berjalan membatalkan lalu kembali ke dashboard tanpa mengunci UI. Tes berjalan
  di thread terpisah sehingga **indikator kecepatan di taskbar tetap hidup**
  selama pengukuran. Ada **progress bar live**, riwayat 3 tes terakhir, dan
  tombol **BACK**. Bisa disembunyikan lewat pengaturan di layar Settings.
- **Sangat ringan** — RAM kecil, CPU <1–2% (tidur antar cek), ukuran DB ~
  puluhan KB/hari (retensi default 180 hari, lalu dipangkas otomatis).

## Cara pakai

Klik `NetEye.exe` (atau `start_gui.bat`) untuk membuka dashboard. Tidak ada
argumen command line; seluruh pengaturan tersedia lewat layar **Settings** di UI.

## Build

Source ada di `nettime.nim` dan modul `nettime/*.nim` (nama internal modul
dipertahankan). Kompilasi dengan Nim (plus MinGW 64-bit untuk linker):

```bat
build.bat
```

`build.bat` menghasilkan satu file:
- `NetEye.exe` — GUI (subsystem Windows, tanpa console), dipakai `start_gui.bat`

Sesuaikan path Nim/MinGW di dalamnya jika berbeda.

### DLL pendamping

`NetEye.exe` memuat tiga DLL dari foldernya sendiri (ikut dipasang oleh
`NetEye.iss`):

- `sqlite3_64.dll` — SQLite (saat ini **3.55.0**, dibangun dari amalgamation
  resmi dengan `build_sqlite_dll.bat`; THREADSAFE=1 wajib karena app memakai
  `FULLMUTEX` pada satu koneksi bersama).
- `libssl-3-x64.dll` / `libcrypto-3-x64.dll` — OpenSSL 3.5.9 (pinned, perbarui
  berkala; OpenSSL 1.1.1 sudah EOL).

Untuk memperbarui SQLite: unduh `sqlite-amalgamation-<versi>.zip` dari
<https://sqlite.org/download.html>, cocokkan ukuran + SHA3-256 yang tertera di
halaman itu, ekstrak, lalu jalankan:

```bat
build_sqlite_dll.bat C:\path\sqlite-amalgamation-3550000 3.55.0
```

Setelah itu verifikasi: `PRAGMA integrity_check` masih `ok`, totals di
`NetEye_state.json` berlanjut (bukan reset), dan setelah keluar tidak ada
`-wal`/`-shm`. Selama app berjalan, jangan buka koneksi kedua ke `NetEye.db`
(bug WAL-reset SQLite membutuhkan dua koneksi; versi sekarang sudah dipatch,
tapi tetap jaga kebiasaan ini). DLL lama disimpan sebagai
`sqlite3_64-3.31.1.dll.bak` untuk rollback (tidak ikut dipasang).

## Release

Release diterbitkan otomatis lewat GitHub Actions. Cukup **push tag versi**:

```bat
git tag v1.2.3
git push origin v1.2.3
```

Workflow `.github/workflows/release.yml` lalu:

1. Membangun OpenSSL 3 **dari sumber resmi** (`openssl/openssl`, tag
   `openssl-3.5.9`) memakai MSYS2 MinGW - tidak memakai DLL prebuilt pihak
   ketiga, karena DLL ini ikut dikirim di dalam installer.
2. Mengompilasi `NetEye.exe` (`build.bat`, Nim + MinGW).
3. Mengompilasi installer dengan Inno Setup (`NetEye.iss`) - versi diambil
   dari tag lewat `/DNetEyeVersion=vX.Y.Z`, jadi nama file (`NetEye-Setup-X.Y.Z.exe`)
   dan `AppVersion` selalu cocok dengan tag.
4. Membungkus **portable zip** (`NetEye-Portable-X.Y.Z.zip`) berisi
   `NetEye.exe`, `NetEye.ico`, `sqlite3_64.dll`, `libssl-3-x64.dll`,
   `libcrypto-3-x64.dll`, dan `LICENSE.txt`.
5. Membuat **GitHub Release** dengan kedua aset + catatan rilis.

Aset yang terbit per rilis:

| Aset | Isi |
| --- | --- |
| `NetEye-Setup-X.Y.Z.exe` | Installer per-user (tanpa admin), ikut memasang DLL pendamping |
| `NetEye-Portable-X.Y.Z.zip` | Zip portabel: ekstrak lalu jalankan `NetEye.exe` |

Setup untuk push biasa (`ci.yml`) hanya **mengecek build** (compile + smoke
test) di setiap push/PR ke `master`, tanpa menerbitkan rilis.

Versi Nim, OpenSSL, dan SQLite yang dipakai CI di-pin lewat input composite
action `.github/actions/neteye-build/action.yml`. Saat memperbarui DLL
OpenSSL yang di-pin lokal, naikkan juga input `openssl-version` supaya versi
lokal dan CI tetap sinkron.

## Konfigurasi (`NetEye_config.json`)

Dibuat otomatis saat pertama kali dijalankan. Semua bisa diubah tanpa edit kode:

```json
{
  "check_interval_online_s": 5,
  "check_interval_offline_s": 3,
  "tcp_timeout_s": 3,
  "offline_confirm_cycles": 2,
  "hosts": ["1.1.1.1:443", "8.8.8.8:53",
            "cloudflare-dns.com:443", "one.one.one.one:53"],
  "adapter_name": "Wi-Fi",
  "traffic_sample_interval_s": 1,
  "traffic_flush_samples": 15,
  "speedtest_enabled": true,
  "speedtest_download_bytes": 5242880,
  "speedtest_upload_bytes": 1048576,
  "speedtest_timeout_s": 45,
  "display_refresh_s": 0.5,
  "retention_days": 180
}
```

> `speedtest_enabled` mengontrol apakah fitur speed test manual tersedia. Nilai
> ini punya baris toggle sendiri di layar **Settings** (*Speed test*): saat
> dimatikan, tombol **RUN TEST** disembunyikan dari dashboard dan tes yang
> sedang berjalan dibatalkan.
> `speedtest_download_bytes` / `speedtest_upload_bytes` menentukan volume tes
> (default 5 MB download + 1 MB upload), dan `speedtest_timeout_s` batas waktu
> tiap permintaan.

> Jika kecepatan tidak muncul karena nama adapter berbeda, buka layar
> **Settings** di UI untuk memeriksa/mengubah `adapter_name` pada berkas
> `NetEye_config.json`.

## File

| File | Fungsi |
|---|---|
| `nettime.nim` | Entry point aplikasi GUI (nama internal modul dipertahankan) |
| `nettime/gui_win32.nim` | Dashboard GUI native (owner-drawn GDI + GDI+) |
| `nettime/engine.nim` | Loop monitor: konektivitas, trafik, permintaan speed test manual |
| `nettime/storage.nim` | SQLite: sesi, sampel trafik, bucket usage harian & detail speed test |
| `nettime/speedtest.nim` | Speed test Cloudflare: ping/jitter, download streaming, upload, progres & batal |
| `nettime/*.nim` | Config, connmon, traffic, fmt, csqlite |
| `NetEye.exe` | Aplikasi GUI (tanpa console), ikon tertanam |
| `NetEye.ico` | Ikon aplikasi (16–256 px, 32-bit) untuk jendela/taskbar/tray + resource `.exe` |
| `nettime.png` | Gambar sumber resolusi tinggi (512×512); bukan HICON, dipakai bila perlu di UI |
| `NetEye.rc` / `NetEye_res.o` | Skrip resource Windres & objek hasil kompilasi (ikon `.exe`) |
| `NetEye.db` | Database SQLite: `state_events`, `speed_samples`, `usage_daily`, `speed_tests` |
| `NetEye_config.json` | Konfigurasi |
| `NetEye_state.json` | Status real-time (dibaca app lain) |
| `start_gui.bat` | Peluncur cepat |
| `build.bat` | Kompilasi resource ikon (windres) + `NetEye.exe` (dengan `-d:ssl`) |
| `build_sqlite_dll.bat` | Bangun ulang `sqlite3_64.dll` dari amalgamation resmi (lihat catatan DLL di bagian Build) |

## Cara kerja singkat

1. **Loop monitor** (thread daemon): setiap `check_interval*` detik lakukan
   TCP connect ke daftar host → tentukan online/offline (dengan konfirmasi
   2 siklus untuk offline).
2. Setiap transisi, sesi yang baru berakhir (state + durasi detik) disimpan ke
   `state_events`.
3. Setiap `traffic_sample_interval_s` detik, counter `InOctets`/`OutOctets`
   adapter dibaca → **delta byte** dikumpulkan ke total hari ini (live) dan
   throughput down/up di-flush berkelompok ke `speed_samples` (kind `traffic`).
   Total byte hari ini di-upsert ke tabel `usage_daily` (satu baris per hari),
   jadi agregat 7/30 hari tinggal `SUM` dan tidak menyimpan jutaan baris.
4. **Speed test hanya saat diminta**: klik **RUN TEST** → GUI membuka layar
   fokus dan memberi sinyal ke engine. Engine menjalankan tiga fase berurutan —
   latency (3x TCP connect, rata-rata + jitter), download 5 MB (streaming dengan
   progres nyata), upload 1 MB — lalu menyimpan satu baris lengkap ke
   `speed_tests` (plus satu baris kompatibel ke `speed_samples`). Selama tes,
   GUI menampilkan phase/progress dan bisa dibatalkan lewat **CANCEL TEST**.
5. Dashboard GUI me-refresh dari `Engine` + query agregat SQLite, termasuk
   detail speed test terakhir.

## Batasan yang diketahui

- Deteksi online/offline berbasis **konektivitas TCP** ke server publik;
  internet "terhubung tanpa akses penuh" (captive portal) tetap dianggap online
  selama handshake TCP diterima.
- Speed test mengukur throughput ke CDN Cloudflare (bukan server lokal ISP).
- Trafik pasif mencakup semua trafik pada adapter WiFi yang dikonfigurasi
  (jaringan lokal ke router ikut terhitung).
- Monitor harus berjalan agar statistik bertambah; saat mati, tidak ada
  pencatatan.
- Hanya untuk Windows (GUI & sampling trafik memakai API Win32).
