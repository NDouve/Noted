// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'dataless.dart' show StatLayout, lstatInto, sfDataless, statFields, statLayoutFor;
import 'drop_verified.dart' show noStampsHere;
import 'exclusive_publish.dart' show WindowsMetadata, publicationStamp, readWindowsMetadata;

export 'dataless.dart' show lstatSymbolFor;

/// A file's identity by metadata alone: the volume, the file id, the size and
/// the modification time. It says nothing about the content, and taking it
/// never reads the file's data (so it never downloads a cloud placeholder:
/// *unverified* on Windows).
///
/// Two stamps are equal when all four fields are. A rename keeps the stamp; a
/// replace or an append changes it.
final class FileStamp {
  const FileStamp({
    required this.volume,
    required this.fileId,
    required this.size,
    required this.modifiedNs,
  });

  /// The volume serial (Windows) or device number (POSIX).
  final int volume;

  /// The file id as lower-case hex (128 bits on Windows, the inode on POSIX).
  final String fileId;

  /// The size in bytes.
  final int size;

  /// The modification time, nanoseconds since 1970 (only compared, never shown).
  final int modifiedNs;

  @override
  bool operator ==(Object other) =>
      other is FileStamp &&
      other.volume == volume &&
      other.fileId == fileId &&
      other.size == size &&
      other.modifiedNs == modifiedNs;

  @override
  int get hashCode => Object.hash(volume, fileId, size, modifiedNs);

  @override
  String toString() => 'FileStamp($volume, $fileId, $size, $modifiedNs)';
}

/// A test seam: true makes [fileStamp] answer null for every path, as on a platform
/// that can't give a stamp, and [publicationIdentity] answer [noStampsHere] for a
/// plain, downloaded file.
bool noFileStampsForTest = false;

/// A test seam: true makes [fileStamp] and [publicationIdentity] answer null for
/// every path, as when the metadata call fails (doubt). It wins over
/// [noFileStampsForTest].
bool stampDoubtForTest = false;

/// A test seam: hears the path of each [fileStamp], a call that blocks the isolate
/// and that no `IOOverrides` sees.
void Function(String path)? fileStampSeenForTest;

/// `publicationStamp` behind the test seams, for the core's own brackets: a
/// stamp, [noStampsHere], or null for doubt.
Object? publicationIdentity(String path) {
  if (stampDoubtForTest) return null;
  final stamp = publicationStamp(path);
  return noFileStampsForTest && stamp != null ? noStampsHere : stamp;
}

/// The stamp of the file or folder at [path] (a link is stamped, not followed),
/// from metadata only; no data access and no write call.
///
/// Returns null when the path is missing, and on any error from the platform
/// call or on a platform or file system that can't give the four fields (for
/// example no file id on FAT, or 32-bit Linux): a null stamp only means "read
/// it".
FileStamp? fileStamp(String path) {
  fileStampSeenForTest?.call(path);
  if (noFileStampsForTest || stampDoubtForTest) return null;
  try {
    return rawFileInfo(path)?.stamp;
  } catch (_) {
    return null;
  }
}

/// What one metadata call tells about a path. Shared with `exclusive_move.dart`;
/// not exported by the package's libraries.
final class RawFileInfo {
  const RawFileInfo({
    required this.stamp,
    required this.isDirectory,
    required this.isLink,
    required this.placeholder,
    this.reparse = false,
  });

  /// Null when the platform or file system can't give a complete stamp.
  final FileStamp? stamp;
  final bool isDirectory;
  final bool isLink;

  /// Windows: the path is a reparse point of any kind (a link, a junction, a
  /// cloud placeholder or another filter's stub). Always false elsewhere.
  final bool reparse;

  /// The attributes say the data is not on this device (a cloud placeholder,
  /// or `SF_DATALESS` on Apple).
  final bool placeholder;
}

/// The metadata of [path] without following a link; null when it is missing or
/// the call fails. Throws only for unexpected FFI trouble (callers catch).
RawFileInfo? rawFileInfo(String path) {
  if (Platform.isWindows) return readWindowsMetadata(path, rawFileInfoOfWindows);
  if (Platform.isLinux ||
      Platform.isAndroid ||
      Platform.isMacOS ||
      Platform.isIOS) {
    return _posixInfo(path);
  }
  return null;
}

// --- Native memory (shared with exclusive_move.dart) ------------------------

typedef _AllocC = Pointer<Void> Function(Uint32, IntPtr);
typedef _AllocD = Pointer<Void> Function(int, int);
typedef _LocalFreeC = Pointer<Void> Function(Pointer<Void>);
typedef _LocalFreeD = Pointer<Void> Function(Pointer<Void>);
typedef _MallocC = Pointer<Void> Function(IntPtr);
typedef _MallocD = Pointer<Void> Function(int);
typedef _FreeC = Void Function(Pointer<Void>);
typedef _FreeD = void Function(Pointer<Void>);

final DynamicLibrary _k32 = DynamicLibrary.open('kernel32.dll');
final _AllocD _localAlloc = _k32.lookupFunction<_AllocC, _AllocD>('LocalAlloc');
final _LocalFreeD _localFree = _k32.lookupFunction<_LocalFreeC, _LocalFreeD>(
  'LocalFree',
);
final DynamicLibrary _libc = DynamicLibrary.process();
final _MallocD _malloc = _libc.lookupFunction<_MallocC, _MallocD>('malloc');
final _FreeD _free = _libc.lookupFunction<_FreeC, _FreeD>('free');

/// A zeroed native block of [size] bytes (Windows: `LocalAlloc`; elsewhere
/// `malloc`). Release it with [freeNative].
Pointer<Uint8> allocNative(int size) {
  final Pointer<Uint8> p;
  if (Platform.isWindows) {
    p = _localAlloc(0x40 /* LPTR: zeroed */, size).cast<Uint8>();
  } else {
    p = _malloc(size).cast<Uint8>();
    if (p.address != 0) p.asTypedList(size).fillRange(0, size, 0);
  }
  if (p.address == 0) throw StateError('out of memory');
  return p;
}

void freeNative(Pointer<Uint8> p) {
  if (Platform.isWindows) {
    _localFree(p.cast());
  } else {
    _free(p.cast());
  }
}

/// [s] as a NUL-terminated UTF-16 string.
Pointer<Uint16> allocWide(String s) {
  final units = s.codeUnits;
  final p = allocNative((units.length + 1) * 2).cast<Uint16>();
  p.asTypedList(units.length + 1).setAll(0, units);
  return p;
}

/// [s] as a NUL-terminated UTF-8 string.
Pointer<Uint8> allocCString(String s) {
  final bytes = utf8.encode(s);
  final p = allocNative(bytes.length + 1);
  p.asTypedList(bytes.length + 1).setAll(0, bytes);
  return p;
}

// --- Windows ----------------------------------------------------------------

// 100 ns ticks from 1601 to the Unix epoch.
const int _unixEpochTicks = 116444736000000000;

/// What [m] says about a path, as [rawFileInfo] gives it. A seam for tests
/// (recorded buffers), not exported by the package's libraries.
RawFileInfo rawFileInfoOfWindows(WindowsMetadata m) {
  final idOk = m.queryFileId() == null;
  final isLink = m.isLink;
  FileStamp? stamp;
  if (idOk) {
    final id = StringBuffer();
    for (var i = 15; i >= 0; i--) {
      id.write(m.fileIdByte(i).toRadixString(16).padLeft(2, '0'));
    }
    stamp = FileStamp(
      volume: m.volume,
      fileId: id.toString(),
      size: m.size,
      modifiedNs: (m.writeTicks - _unixEpochTicks) * 100,
    );
  }
  return RawFileInfo(
    stamp: stamp,
    isDirectory: m.isDirectory,
    isLink: isLink,
    reparse: m.isReparse,
    placeholder: m.notDownloaded,
  );
}

// --- POSIX ------------------------------------------------------------------

RawFileInfo? _posixInfo(String path) {
  // Missing is not an error: null, and the caller reads.
  if (FileSystemEntity.typeSync(path, followLinks: false) ==
      FileSystemEntityType.notFound) {
    return null;
  }
  final abi = Abi.current();
  final layout = statLayoutFor(abi);
  if (layout == null) return null;
  // A failed lookup throws; fileStamp and placeholderState turn that into null
  // and `unknown`.
  final bytes = lstatInto(abi, Uint8List.fromList([...utf8.encode(path), 0]));
  return bytes == null ? null : rawFileInfoOfStat(layout, bytes);
}

/// What the `struct stat` buffer [bytes], laid out as [layout], says. A seam
/// for tests (recorded buffers), not exported by the package's libraries.
RawFileInfo rawFileInfoOfStat(StatLayout layout, Uint8List bytes) {
  final s = statFields(layout, bytes);
  final type = s.mode & 0xF000;
  return RawFileInfo(
    stamp: FileStamp(
      volume: s.dev,
      fileId: s.ino.toRadixString(16),
      size: s.size,
      modifiedNs: s.mtimeSec * 1000000000 + s.mtimeNsec,
    ),
    isDirectory: type == 0x4000,
    isLink: type == 0xA000,
    placeholder: s.flags & sfDataless != 0,
  );
}
