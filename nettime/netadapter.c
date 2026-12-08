/* netadapter.c - baca counter adapter lewat GetIfTable2 (IP Helper API).
 * Dipakai oleh nettime/traffic.nim via {.compile.}.
 *
 * NetEye tidak dikhususkan untuk satu adapter: pemilihan jalur ada di sini
 * supaya config tidak perlu menyebut nama adapter sama sekali.
 *
 *   NETA_MODE_AUTO - interface yang dipakai default route (GetBestInterfaceEx).
 *                    Ikut berpindah sendiri saat Wi-Fi -> LAN -> tether.
 *   NETA_MODE_PICK - satu adapter pilihan user, by LUID (fallback: alias).
 *   NETA_MODE_ALL  - jumlahkan semua adapter Up non-loopback (termasuk tunnel:
 *                    bisa dobel saat VPN/tether, itu pilihan sadar user).
 *
 * Mode AUTO dan PICK yang tidak menemukan apa pun jatuh ke AUTO lalu ke
 * "adapter Up pertama", jadi angka tidak pernah diam-diam nol hanya karena
 * sebuah nama adapter berubah.
 *
 * Instans filter miniport (WFP/QoS/Native WiFi Filter "-0000") dilewati di
 * ketiga mode: counternya menyalin adapter induk, jadi menghitungnya berarti
 * melipat-gandakan angka, dan menawarkannya sebagai pilihan hanya memperpanjang
 * siklus dropdown dengan nama yang mirip semua.
 *
 * Urutan include WAJIB: winsock2.h, ws2ipdef.h, windows.h, iphlpapi.h,
 * netioapi.h. MIB_IF_ROW2 hanya dideklarasikan bila _WS2IPDEF_ sudah
 * terdefinisi (lihat "#ifdef _WS2IPDEF_" di header mingw-w64).
 */

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif

#include <winsock2.h>
#include <ws2ipdef.h>
#include <windows.h>
#include <iphlpapi.h>
#include <netioapi.h>
#include <wchar.h>

#define NETA_MODE_AUTO 0
#define NETA_MODE_PICK 1
#define NETA_MODE_ALL  2

/* Adapter yang boleh dihitung: Up dan bukan loopback. */
static int neta_usable(const PMIB_IF_ROW2 row) {
  return row->OperStatus == IfOperStatusUp &&
         row->Type != IF_TYPE_SOFTWARE_LOOPBACK;
}

/* Adapter yang boleh DIPILIH / DIJUMLAH: usable dan bukan instans filter.
 * Setiap adapter fisik punya satu instans per filter driver ("-WFP Native MAC
 * Layer LightWeight Filter-0000", "-QoS Packet Scheduler-0000", ...) yang
 * menduplikasi counter induknya. Kalau ikut dihitung, mode ALL melipat-gandakan
 * angka sampai ~6x, dan kalau ikut ditawarkan di dropdown, pilihan jadi panjang
 * (11 dari 16 entri di mesin uji) serta pilihan pada lane yang menganggur
 * membuat trafik diam-diam nol padahal app terlihat sehat. */
static int neta_listable(const PMIB_IF_ROW2 row) {
  return neta_usable(row) && !row->InterfaceAndOperStatusFlags.FilterInterface;
}

static PMIB_IF_ROW2 neta_find_luid(PMIB_IF_TABLE2 table, ULONG64 luid) {
  ULONG i;
  if (table == NULL || luid == 0) {
    return NULL;
  }
  for (i = 0; i < table->NumEntries; i++) {
    if (table->Table[i].InterfaceLuid.Value == luid) {
      return &table->Table[i];
    }
  }
  return NULL;
}

static PMIB_IF_ROW2 neta_find_alias(PMIB_IF_TABLE2 table, const wchar_t *alias) {
  ULONG i;
  if (table == NULL || alias == NULL || alias[0] == L'\0') {
    return NULL;
  }
  for (i = 0; i < table->NumEntries; i++) {
    if (_wcsicmp(table->Table[i].Alias, alias) == 0) {
      return &table->Table[i];
    }
  }
  return NULL;
}

/* Interface index yang dipakai OS untuk keluar; 0 kalau tidak ada route.
 * Dua host dicoba supaya probe tetap jalan saat salah satu tak terjangkau. */
static DWORD neta_best_ifindex(void) {
  static const char *probe[2] = {"1.1.1.1", "8.8.8.8"};
  SOCKADDR_IN dst;
  DWORD idx = 0;
  int i;
  for (i = 0; i < 2; i++) {
    memset(&dst, 0, sizeof(dst));
    dst.sin_family = AF_INET;
    dst.sin_port = htons(443);
    dst.sin_addr.s_addr = inet_addr(probe[i]);
    idx = 0;
    if (GetBestInterfaceEx((SOCKADDR *)&dst, &idx) == NO_ERROR && idx != 0) {
      break;
    }
  }
  return idx;
}

static PMIB_IF_ROW2 neta_find_ifindex(PMIB_IF_TABLE2 table, DWORD idx) {
  ULONG i;
  if (table == NULL || idx == 0) {
    return NULL;
  }
  for (i = 0; i < table->NumEntries; i++) {
    if (table->Table[i].InterfaceIndex == idx &&
        neta_usable(&table->Table[i])) {
      return &table->Table[i];
    }
  }
  return NULL;
}

static PMIB_IF_ROW2 neta_first_usable(PMIB_IF_TABLE2 table) {
  ULONG i;
  if (table == NULL) {
    return NULL;
  }
  for (i = 0; i < table->NumEntries; i++) {
    if (neta_usable(&table->Table[i])) {
      return &table->Table[i];
    }
  }
  return NULL;
}

static unsigned long long neta_bytes(const PMIB_IF_ROW2 row) {
  return (unsigned long long)row->InOctets + (unsigned long long)row->OutOctets;
}

/* Jalur paling banyak byte di antara yang boleh dipilih. */
static PMIB_IF_ROW2 neta_busiest_listable(PMIB_IF_TABLE2 table) {
  PMIB_IF_ROW2 pick = NULL;
  unsigned long long pickBytes = 0;
  ULONG i;
  if (table == NULL) {
    return NULL;
  }
  for (i = 0; i < table->NumEntries; i++) {
    PMIB_IF_ROW2 row = &table->Table[i];
    unsigned long long b;
    if (!neta_listable(row)) {
      continue;
    }
    b = neta_bytes(row);
    if (pick == NULL || b > pickBytes) {
      pick = row;
      pickBytes = b;
    }
  }
  return pick;
}

/* Pemilihan mode AUTO.
 *
 * Mengikuti default route saja tidak cukup: adapter virtual (PdaNet/WinUSB,
 * tunnel) bisa berstatus Up dan memegang default route dengan counter yang
 * TETAP 0 (tidak pernah melaporkan byte). Dashboard lalu diam di angka nol
 * padahal trafik nyata mengalir di jalur lain (mis. Wi-Fi hasil Wi-Fi Direct),
 * dan pengguna menyimpulkan data "tidak terdeteksi".
 *
 * Aturan: route dipakai selama jalur itu sudah pernah membawa byte. Kalau
 * route masih 0 byte sementara ada jalur lain yang punya byte, ikuti jalur
 * paling banyak byte-nya - jadi Auto tetap menempel ke jalur yang hidup.
 */
static PMIB_IF_ROW2 neta_pick_auto(PMIB_IF_TABLE2 table) {
  PMIB_IF_ROW2 route = neta_find_ifindex(table, neta_best_ifindex());
  PMIB_IF_ROW2 busy;
  if (route != NULL && !neta_listable(route)) {
    route = NULL;   /* route lewat instans filter: abaikan */
  }
  busy = neta_busiest_listable(table);
  if (route != NULL) {
    if (neta_bytes(route) > 0) {
      return route;
    }
    if (busy != NULL && neta_bytes(busy) > 0) {
      return busy;
    }
    return route;
  }
  if (busy != NULL) {
    return busy;
  }
  return neta_first_usable(table);
}

static void neta_copy_str(wchar_t *dst, int cch, const wchar_t *src) {
  if (dst == NULL || cch <= 0) {
    return;
  }
  if (src == NULL) {
    dst[0] = L'\0';
    return;
  }
  wcsncpy(dst, src, (size_t)(cch - 1));
  dst[cch - 1] = L'\0';
}

/* Baca counter. 0 = sukses, 1 = GetIfTable2 gagal, 2 = tidak ada adapter
 * yang bisa dipakai, 3 = argumen buruk. */
int neta_read(int mode,
              unsigned long long match_luid,
              const wchar_t *alias,
              unsigned long long *in_octets,
              unsigned long long *out_octets,
              unsigned long long *used_luid,
              wchar_t *used_alias,
              int used_alias_cch,
              unsigned int *used_count) {
  PMIB_IF_TABLE2 table = NULL;
  PMIB_IF_ROW2 row = NULL;
  PMIB_IF_ROW2 first = NULL;
  unsigned long long sum_in = 0;
  unsigned long long sum_out = 0;
  unsigned int count = 0;
  ULONG i;

  if (in_octets == NULL || out_octets == NULL) {
    return 3;
  }
  *in_octets = 0;
  *out_octets = 0;
  if (used_luid != NULL) {
    *used_luid = 0;
  }
  if (used_count != NULL) {
    *used_count = 0;
  }
  neta_copy_str(used_alias, used_alias_cch, NULL);

  if (GetIfTable2(&table) != NO_ERROR || table == NULL) {
    return 1;   /* tanpa tabel pun tetap ada sinyal "gagal", bukan "nol" */
  }
  if (table->NumEntries == 0) {
    FreeMibTable(table);
    return 2;
  }

  if (mode == NETA_MODE_ALL) {
    for (i = 0; i < table->NumEntries; i++) {
      row = &table->Table[i];
      if (!neta_listable(row)) {
        continue;
      }
      sum_in += (unsigned long long)row->InOctets;
      sum_out += (unsigned long long)row->OutOctets;
      if (first == NULL) {
        first = row;
      }
      count++;
    }
  } else {
    if (mode == NETA_MODE_PICK) {
      row = neta_find_luid(table, (ULONG64)match_luid);
      if (row == NULL) {
        row = neta_find_alias(table, alias);
      }
      if (row != NULL && !neta_listable(row)) {
        row = NULL;   /* adapter pilihan sedang Down / instans filter: jatuh ke AUTO */
      }
    } else {
      row = neta_pick_auto(table);
    }
    if (row == NULL && mode == NETA_MODE_PICK) {
      row = neta_pick_auto(table);   /* pilihan tidak layak: jatuh ke AUTO */
    }
    if (row != NULL) {
      sum_in = (unsigned long long)row->InOctets;
      sum_out = (unsigned long long)row->OutOctets;
      first = row;
      count = 1;
    }
  }

  if (first == NULL || count == 0) {
    FreeMibTable(table);
    return 2;
  }

  *in_octets = sum_in;
  *out_octets = sum_out;
  if (used_luid != NULL) {
    *used_luid = (unsigned long long)first->InterfaceLuid.Value;
  }
  if (used_count != NULL) {
    *used_count = count;
  }
  neta_copy_str(used_alias, used_alias_cch, first->Alias);

  FreeMibTable(table);
  return 0;
}

/* Daftar adapter Up non-loopback untuk dropdown settings.
 * Alias ditulis NUL-terpisah, diakhiri NUL ganda; luids paralel (boleh NULL).
 * Return jumlah entri yang ditulis (maksimal max_items). */
int neta_list_adapters(wchar_t *aliases, int aliases_cch,
                       unsigned long long *luids, int max_items) {
  PMIB_IF_TABLE2 table = NULL;
  PMIB_IF_ROW2 row;
  ULONG i;
  int n = 0;
  int pos = 0;

  if (aliases == NULL || aliases_cch < 2 || max_items <= 0) {
    return 0;
  }
  aliases[0] = L'\0';
  if (GetIfTable2(&table) != NO_ERROR || table == NULL) {
    return 0;
  }
  for (i = 0; i < table->NumEntries && n < max_items; i++) {
    int len;
    row = &table->Table[i];
    if (!neta_listable(row)) {
      continue;
    }
    len = (int)wcslen(row->Alias);
    if (pos + len + 1 >= aliases_cch) {
      break;
    }
    wmemcpy(aliases + pos, row->Alias, (size_t)len);
    pos += len;
    aliases[pos++] = L'\0';
    if (luids != NULL) {
      luids[n] = (unsigned long long)row->InterfaceLuid.Value;
    }
    n++;
  }
  aliases[pos] = L'\0';   /* penutup daftar */
  FreeMibTable(table);
  return n;
}
