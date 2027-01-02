// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// [UpdateSystem] on Windows: the known-folder call, a file held with sharing for
// reading only, and CreateProcessW with the program given apart.
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'update_run.dart';

class WindowsUpdateSystem implements UpdateSystem {
  /// [updateFolder] replaces R: the test build's only.
  WindowsUpdateSystem({this.updateFolder});

  final String? updateFolder;

  late final String? _local = _localAppData();

  @override
  String get runningExe => Platform.resolvedExecutable;

  @override
  String? get programDirectory => _local == null ? null : '$_local\\Programs\\Noted';

  @override
  String? get updateDirectory => updateFolder ?? (_local == null ? null : '$_local\\Noted\\update');

  @override
  int get processId => pid;

  @override
  HeldFile holdForReading(String path) {
    final name = _wide(path);
    try {
      // GENERIC_READ, FILE_SHARE_READ, OPEN_EXISTING.
      final handle = _createFile(name, 0x80000000, 1, nullptr, 3, 0x80, 0);
      if (handle == -1) throw FileSystemException('could not be opened', path);
      return _Held(handle, path);
    } finally {
      _localFree(name.cast());
    }
  }

  @override
  StartedProcess start(String program, String commandLine, String currentDirectory) {
    final app = _wide(program);
    final line = _wide(commandLine);
    final folder = _wide(currentDirectory);
    // STARTUPINFOW and PROCESS_INFORMATION of 64-bit Windows.
    final startup = _alloc(0x40, 104);
    final process = _alloc(0x40, 24);
    try {
      startup.cast<Uint32>().value = 104;
      final ok = _createProcess(app, line, nullptr, nullptr, 0, 0, nullptr, folder, startup, process);
      if (ok == 0) throw ProcessException(program, const [], 'could not be started');
      final handles = process.cast<IntPtr>();
      _closeHandle(handles[1]);
      return _Process(handles[0]);
    } finally {
      for (final p in [app.cast<Void>(), line.cast<Void>(), folder.cast<Void>(), startup, process]) {
        _localFree(p);
      }
    }
  }
}

class _Held implements HeldFile {
  _Held(this.handle, this.path);

  final int handle;
  final String path;

  @override
  List<int> read(int max) {
    final buffer = _alloc(0x40, max);
    final count = _alloc(0x40, 4).cast<Uint32>();
    try {
      if (_readFile(handle, buffer, max, count, nullptr) == 0) {
        throw FileSystemException('could not be read', path);
      }
      return Uint8List.fromList(buffer.cast<Uint8>().asTypedList(count.value));
    } finally {
      _localFree(buffer);
      _localFree(count.cast());
    }
  }

  @override
  void release() => _closeHandle(handle);
}

class _Process implements StartedProcess {
  _Process(this.handle);

  final int handle;

  // WAIT_OBJECT_0.
  @override
  bool get ended => _wait(handle, 0) == 0;

  @override
  void release() => _closeHandle(handle);
}

final DynamicLibrary _kernel = DynamicLibrary.open('kernel32.dll');

final _alloc = _kernel.lookupFunction<Pointer<Void> Function(Uint32, IntPtr), Pointer<Void> Function(int, int)>(
  'LocalAlloc',
);
final _localFree = _kernel.lookupFunction<Pointer<Void> Function(Pointer<Void>), Pointer<Void> Function(Pointer<Void>)>(
  'LocalFree',
);
final _closeHandle = _kernel.lookupFunction<Int32 Function(IntPtr), int Function(int)>('CloseHandle');
final _wait = _kernel.lookupFunction<Uint32 Function(IntPtr, Uint32), int Function(int, int)>('WaitForSingleObject');
final _createFile = _kernel
    .lookupFunction<
      IntPtr Function(Pointer<Uint16>, Uint32, Uint32, Pointer<Void>, Uint32, Uint32, IntPtr),
      int Function(Pointer<Uint16>, int, int, Pointer<Void>, int, int, int)
    >('CreateFileW');
final _readFile = _kernel
    .lookupFunction<
      Int32 Function(IntPtr, Pointer<Void>, Uint32, Pointer<Uint32>, Pointer<Void>),
      int Function(int, Pointer<Void>, int, Pointer<Uint32>, Pointer<Void>)
    >('ReadFile');
final _createProcess = _kernel
    .lookupFunction<
      Int32 Function(
        Pointer<Uint16>,
        Pointer<Uint16>,
        Pointer<Void>,
        Pointer<Void>,
        Int32,
        Uint32,
        Pointer<Void>,
        Pointer<Uint16>,
        Pointer<Void>,
        Pointer<Void>,
      ),
      int Function(
        Pointer<Uint16>,
        Pointer<Uint16>,
        Pointer<Void>,
        Pointer<Void>,
        int,
        int,
        Pointer<Void>,
        Pointer<Uint16>,
        Pointer<Void>,
        Pointer<Void>,
      )
    >('CreateProcessW');

// A zero-terminated UTF-16 copy, freed by the caller.
Pointer<Uint16> _wide(String text) {
  final units = text.codeUnits;
  final out = _alloc(0x40, (units.length + 1) * 2).cast<Uint16>();
  for (var i = 0; i < units.length; i++) {
    out[i] = units[i];
  }
  return out;
}

// FOLDERID_LocalAppData {F1B32785-6FBA-4FCF-9D55-7B8E7F157091} as in memory.
const List<int> _localAppDataId = [
  0x85, 0x27, 0xB3, 0xF1, 0xBA, 0x6F, 0xCF, 0x4F, //
  0x9D, 0x55, 0x7B, 0x8E, 0x7F, 0x15, 0x70, 0x91,
];

/// The local application data folder as Windows reports it, whatever
/// `LOCALAPPDATA` says; null when it gives none.
String? _localAppData() {
  try {
    final get = DynamicLibrary.open('shell32.dll')
        .lookupFunction<
          Int32 Function(Pointer<Void>, Uint32, IntPtr, Pointer<IntPtr>),
          int Function(Pointer<Void>, int, int, Pointer<IntPtr>)
        >('SHGetKnownFolderPath');
    final coFree = DynamicLibrary.open('ole32.dll')
        .lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>('CoTaskMemFree');
    final guid = _alloc(0x40, 16);
    final out = _alloc(0x40, sizeOf<IntPtr>()).cast<IntPtr>();
    try {
      guid.cast<Uint8>().asTypedList(16).setAll(0, _localAppDataId);
      final result = get(guid, 0, 0, out);
      final address = out.value;
      if (address == 0) return null;
      final text = Pointer<Void>.fromAddress(address);
      try {
        if (result != 0) return null;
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
      _localFree(guid);
      _localFree(out.cast());
    }
  } on Object {
    return null;
  }
}

/// The system folder as Windows reports it, not as PATH or an environment
/// variable has it; null when it gives none.
String? windowsSystemDirectory() {
  try {
    final get = _kernel
        .lookupFunction<Uint32 Function(Pointer<Uint16>, Uint32), int Function(Pointer<Uint16>, int)>(
          'GetSystemDirectoryW',
        );
    const size = 520;
    final buffer = _alloc(0x40, size * 2).cast<Uint16>();
    try {
      final n = get(buffer, size);
      return n == 0 || n >= size ? null : String.fromCharCodes(buffer.asTypedList(n));
    } finally {
      _localFree(buffer.cast());
    }
  } on Object {
    return null;
  }
}
