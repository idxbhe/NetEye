# Test regresi NetEye

Jalankan dari root proyek dengan Nim + MinGW yang sama seperti build aplikasi.
Tidak ada GUI yang dibuka, worker/loop koneksi tidak dijalankan, dan tidak ada speed test internet.

- `test_daytime.nim`: batas hari UTC+7.
- `test_state_storage.nim`: SQLite `:memory:`; atribusi `prev_state`, clipping, batas jam/hari, legacy NULL/kosong, dan oracle per detik dengan seed tetap.
- `test_state_engine.nim`: engine aktual tanpa thread, DB in-memory/DB sementara, JSON sementara, sesi aktif, shutdown, dan reopen histori.
- `test_state_gui.nim`: fungsi pengumpulan data dashboard aktual melalui `include`, tanpa membuat jendela; membutuhkan `--path` ke folder `nettime` untuk import internal.
- `test_state_concurrency.nim`: thread penulis/pembaca dengan gate setelah INSERT SQLite aktual, untuk memaksa interleaving transisi/shutdown; memastikan total dan bucket jam tidak melihat sesi setengah dipublikasikan serta menolak transisi setelah finalisasi.

Semua output compiler, cache, dan file sementara harus berada di folder scratch, bukan menimpa `NetEye.exe` atau DB/config/state proyek. SQLite DLL proyek harus dapat ditemukan melalui `PATH`.

Contoh Git Bash untuk mesin proyek ini (ubah `root` dan `scratch` bila lokasinya berbeda):

```bash
root='D:/Projects/NetEye'
scratch='C:/Users/Administrator/AppData/Local/hermes/cache/scratch'
cd "$root" || exit 1
export PATH="$root:$PATH"
for suite in daytime state_storage state_engine state_gui state_concurrency; do
  nim c -r --hints:off --verbosity:0 --threads:on -d:ssl \
    --path:"$root/nettime" \
    --nimcache:"$scratch/neteye-p003-final-$suite-cache" \
    -o:"$scratch/neteye-p003-final-$suite.exe" "tests/test_$suite.nim" || exit 1
done
nim check --hints:off --verbosity:0 --threads:on -d:ssl nettime.nim
```

Warning `CStringConv` di storage sudah ada sebelum P0-03 dan dijadwalkan untuk P1-06. Suite konkurensi hanya membuktikan atomic publication histori+sesi aktif untuk query uptime dan penutupan sesi. Ini bukan bukti thread-safety seluruh aplikasi: flags, config, trafik, konsistensi antar-widget, urutan stop/join/flush, dan lifecycle speed test tetap P0-04.

Semantik histori: `ts` adalah waktu akhir event, `duration_sec` milik `prev_state`. Untuk baris lama dengan `prev_state` NULL/kosong, gunakan `state` tanpa mengubah baris. Nilai `prev_state` lain yang bukan online/offline tidak dihitung. Interval memakai `[awal, akhir)` dan hanya waktu yang terekam ketika aplikasi hidup yang dihitung. Format lama menyimpan timestamp event dalam detik bulat; test pecahan durasi tidak berarti histori memiliki presisi timestamp subdetik yang telah hilang.
