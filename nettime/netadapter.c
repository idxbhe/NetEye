/* netadapter.c - baca counter adapter lewat GetIfTable2 (IP Helper API).
 * Dipakai oleh nettime/traffic.nim via {.compile.}.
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

static PMIB_IF_ROW2 neta_find_row(PMIB_IF_TABLE2 table, const wchar_t *alias) {
  ULONG i;
  PMIB_IF_ROW2 row;
  if (table == NULL) {
    return NULL;
  }
  for (i = 0; i < table->NumEntries; i++) {
    row = &table->Table[i];
    if (_wcsicmp(row->Alias, alias) == 0) {
      return row;
    }
  }
  return NULL;
}

/* Baca counter satu adapter. 0 = sukses. */
int neta_read(const wchar_t *alias,
              unsigned long long *in_octets,
              unsigned long long *out_octets,
              unsigned int *oper_status) {
  PMIB_IF_TABLE2 table = NULL;
  PMIB_IF_ROW2 row;

  if (alias == NULL || in_octets == NULL || out_octets == NULL) {
    return 4;
  }
  if (GetIfTable2(&table) != NO_ERROR || table == NULL) {
    return 1;
  }
  if (table->NumEntries == 0) {
    FreeMibTable(table);
    return 3;
  }

  row = neta_find_row(table, alias);
  if (row == NULL) {
    FreeMibTable(table);
    return 2;
  }

  *in_octets = (unsigned long long)row->InOctets;
  *out_octets = (unsigned long long)row->OutOctets;
  if (oper_status != NULL) {
    *oper_status = (unsigned int)row->OperStatus;
  }

  FreeMibTable(table);
  return 0;
}

