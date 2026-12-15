// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:ffi';
import 'dart:io';

/// The user's roaming application data folder as Windows reports it
/// (`SHGetKnownFolderPath(FOLDERID_RoamingAppData)`), whatever `APPDATA` says in
/// this process. Null off Windows, or when Windows gives no folder or the call
/// can't be made. The app only: `noted_mcp` may not import `dart:ffi`.
String? windowsRoamingAppData() {
  if (!Platform.isWindows) return null;
  try {
    return _roaming();
  } on Object {
    return null;
  }
}

typedef _GetC = Int32 Function(Pointer<Uint8>, Uint32, IntPtr, Pointer<IntPtr>);
typedef _GetD = int Function(Pointer<Uint8>, int, int, Pointer<IntPtr>);
typedef _CoFreeC = Void Function(Pointer<Void>);
typedef _CoFreeD = void Function(Pointer<Void>);
typedef _AllocC = Pointer<Void> Function(Uint32, IntPtr);
typedef _AllocD = Pointer<Void> Function(int, int);
typedef _LocalFreeC = Pointer<Void> Function(Pointer<Void>);
typedef _LocalFreeD = Pointer<Void> Function(Pointer<Void>);

// FOLDERID_RoamingAppData {3EB685DB-65F9-4CF6-A03A-E3EF65729F3D} as a GUID in
// memory: three little-endian fields, then eight bytes.
const List<int> _roamingAppData = [
  0xDB, 0x85, 0xB6, 0x3E, 0xF9, 0x65, 0xF6, 0x4C, //
  0xA0, 0x3A, 0xE3, 0xEF, 0x65, 0x72, 0x9F, 0x3D,
];

String? _roaming() {
  final shell = DynamicLibrary.open('shell32.dll');
  final ole = DynamicLibrary.open('ole32.dll');
  final k32 = DynamicLibrary.open('kernel32.dll');
  final get = shell.lookupFunction<_GetC, _GetD>('SHGetKnownFolderPath');
  final coFree = ole.lookupFunction<_CoFreeC, _CoFreeD>('CoTaskMemFree');
  final alloc = k32.lookupFunction<_AllocC, _AllocD>('LocalAlloc');
  final localFree = k32.lookupFunction<_LocalFreeC, _LocalFreeD>('LocalFree');
  final guid = alloc(0x40, 16).cast<Uint8>();
  final out = alloc(0x40, sizeOf<IntPtr>()).cast<IntPtr>();
  try {
    for (var i = 0; i < 16; i++) {
      guid[i] = _roamingAppData[i];
    }
    final hr = get(guid, 0, 0, out);
    final address = out.value;
    if (address == 0) return null;
    final text = Pointer<Void>.fromAddress(address);
    try {
      if (hr != 0) return null;
      final chars = text.cast<Uint16>();
      var n = 0;
      while (chars[n] != 0) {
        n++;
      }
      return n == 0 ? null : String.fromCharCodes(chars.asTypedList(n));
    } finally {
      coFree(text); // the shell allocates it, whatever the result
    }
  } finally {
    localFree(guid.cast());
    localFree(out.cast());
  }
}
