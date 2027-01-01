// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

/// Why a page, binder file or attachment that is not downloaded is listed: the
/// text of the "Still downloading" row.
const String stillDownloading = 'Still downloading';

/// `SF_DATALESS` in Apple's `st_flags`: the file's data is not on this device.
const int sfDataless = 0x40000000;

/// Whether the data of the file at [path] is not on this device, so that
/// reading it would make the system download it. Reads metadata only.
///
/// - macOS and iOS: `st_flags & SF_DATALESS` from a leaf `lstat`. If that call
///   can't be made (the symbol is missing) the failure is remembered and every
///   existing file then counts as dataless: it is never read (fail closed).
///   An `lstat` that fails for a file that exists counts as dataless too.
/// - A `.<name>.icloud` stub with no `<name>` beside it makes `<name>`
///   dataless, on any platform. A missing file with no stub is not dataless.
/// - Elsewhere an existing file is never dataless.
///
/// [statFlags] stands in for `st_flags` of an existing file (a test seam).
bool isDataless(String path, {int? statFlags}) {
  final type = FileSystemEntity.typeSync(path, followLinks: false);
  if (type == FileSystemEntityType.notFound) return hasStub(path);
  final marked = debugDatalessPaths;
  if (marked != null && marked.contains(debugDatalessKey(path))) return true;
  if (statFlags != null) return statFlags & sfDataless != 0;
  return _flagsSayDataless(path);
}

/// The name of the stub that stands for the file called [name]:
/// `.<name>.icloud`.
String stubNameOf(String name) => '.$name.icloud';

/// The file name [stubName] stands for (`.<name>.icloud` gives `<name>`), or
/// null when [stubName] is not a stub's name.
String? stubTargetName(String stubName) {
  const end = '.icloud';
  if (stubName.length <= end.length + 1) return null;
  if (!stubName.startsWith('.') || !stubName.endsWith(end)) return null;
  return stubName.substring(1, stubName.length - end.length);
}

/// Whether the stub of [path] (`.<name>.icloud`, in the same folder) is there.
/// The stub's own file is not the file: this says nothing about [path] itself.
bool hasStub(String path) {
  final cut = path.lastIndexOf(RegExp(r'[\\/]'));
  final stub =
      '${path.substring(0, cut + 1)}${stubNameOf(path.substring(cut + 1))}';
  return FileSystemEntity.typeSync(stub, followLinks: false) !=
      FileSystemEntityType.notFound;
}

// --- Apple: st_flags through lstat ------------------------------------------

// Leaf calls, so a Dart byte list's address can be passed without native
// memory of our own. The symbol is found in the running process. On macOS on
// Intel the plain `lstat` is the 32-bit-inode one, so the 64-bit-inode name is
// used there (*unverified*, I4); the other Apple ABIs have 64-bit inodes only.
@Native<Int32 Function(Pointer<Uint8>, Pointer<Uint8>)>(
  symbol: 'lstat',
  isLeaf: true,
)
external int _lstat(Pointer<Uint8> path, Pointer<Uint8> buf);

@Native<Int32 Function(Pointer<Uint8>, Pointer<Uint8>)>(
  symbol: r'lstat$INODE64',
  isLeaf: true,
)
external int _lstatInode64(Pointer<Uint8> path, Pointer<Uint8> buf);

/// A test seam: existing files that count as dataless (present, not
/// downloaded), by [debugDatalessKey]; null in production. Fill it with
/// [debugMarkDataless], never by hand.
Set<String>? debugDatalessPaths;

/// Makes the existing file at [path] count as dataless (a test seam).
void debugMarkDataless(String path) =>
    (debugDatalessPaths ??= <String>{}).add(debugDatalessKey(path));

/// Makes the file at [path] count as downloaded again (a test seam).
void debugUnmarkDataless(String path) =>
    debugDatalessPaths?.remove(debugDatalessKey(path));

/// The key of [path] in [debugDatalessPaths]: the resolved absolute path, in
/// lower case on Windows. A file that is not there has its folder resolved and
/// its name kept, so an 8.3 short path matches the long one.
String debugDatalessKey(String path) {
  var p = File(path).absolute.path;
  try {
    p = File(p).resolveSymbolicLinksSync();
  } on FileSystemException {
    final cut = p.lastIndexOf(RegExp(r'[\\/]'));
    try {
      final dir = Directory(p.substring(0, cut)).resolveSymbolicLinksSync();
      p = '$dir${Platform.pathSeparator}${p.substring(cut + 1)}';
    } on FileSystemException {
      // The folder is not there either: the absolute path stands.
    }
  }
  return Platform.isWindows ? p.toLowerCase() : p;
}

/// A test seam: the [Abi] to act as, null in production.
Abi? debugDatalessAbi;

/// The first failure of the `lstat` lookup, remembered; null while none.
Object? get debugDatalessLookupFailure => _lookupFailure;

/// Forgets a remembered lookup failure (a test seam).
void debugResetDataless() => _lookupFailure = null;

Object? _lookupFailure;

bool _flagsSayDataless(String path) {
  final abi = debugDatalessAbi ?? Abi.current();
  final apple =
      abi == Abi.macosX64 ||
      abi == Abi.macosArm64 ||
      abi == Abi.iosArm64 ||
      abi == Abi.iosX64;
  if (!apple) return false;
  // Remembered: every later check counts an existing file as dataless.
  if (_lookupFailure != null) return true;
  final Uint8List? buf;
  try {
    buf = lstatInto(abi, _utf8z(path));
  } catch (e) {
    _lookupFailure = e;
    return true;
  }
  // An existing file that can't be examined is not read.
  if (buf == null) return true;
  return statFields(_apple, buf).flags & sfDataless != 0;
}

// --- POSIX: `struct stat`, read here for every caller ------------------------

/// Where the fields that are read of `struct stat` are, for one ABI.
final class StatLayout {
  const StatLayout._({
    required this.dev,
    required this.devWide,
    required this.ino,
    required this.mode,
    required this.modeWide,
    required this.size,
    required this.mtime,
    required this.flags,
    this.timeWide = true,
  });
  final int dev;
  final bool devWide; // 64-bit st_dev (Linux) or 32-bit (Apple)
  final int ino;
  final int mode;
  final bool modeWide; // 32-bit st_mode (Linux) or 16-bit (Apple)
  final int size;
  final int mtime; // seconds, then nanoseconds 8 bytes on (4 when not timeWide)
  final int? flags; // st_flags (Apple), `SF_DATALESS` is bit 30
  final bool timeWide; // 64-bit tv_sec and tv_nsec, or 32-bit (32-bit Android)
}

// x86-64 Linux and Android: st_mode after st_nlink (8 bytes).
const _linuxX64 = StatLayout._(
  dev: 0,
  devWide: true,
  ino: 8,
  mode: 24,
  modeWide: true,
  size: 48,
  mtime: 88,
  flags: null,
);
// aarch64 and riscv64 Linux and Android: the generic layout.
const _linuxGeneric = StatLayout._(
  dev: 0,
  devWide: true,
  ino: 8,
  mode: 16,
  modeWide: true,
  size: 48,
  mtime: 88,
  flags: null,
);
// macOS and iOS (64-bit inodes). The offset of st_flags is *unverified*
// (probe I4 of the cloud-parity note).
const _apple = StatLayout._(
  dev: 0,
  devWide: false,
  ino: 8,
  mode: 4,
  modeWide: false,
  size: 96,
  mtime: 48,
  flags: 116,
);
// 32-bit Android (bionic's `struct stat`, the same as its `stat64`): a 64-bit
// st_dev, a 32-bit st_mode, a 64-bit st_size, 32-bit timespecs and the full
// 64-bit st_ino at the end (the 32-bit `__st_ino` at 12 is cut). ARM aligns a
// 64-bit field to 8 bytes; x86 to 4, so its later fields sit 4 bytes earlier.
const _androidArm = StatLayout._(
  dev: 0,
  devWide: true,
  ino: 96,
  mode: 16,
  modeWide: true,
  size: 48,
  mtime: 80,
  flags: null,
  timeWide: false,
);
const _androidIA32 = StatLayout._(
  dev: 0,
  devWide: true,
  ino: 88,
  mode: 16,
  modeWide: true,
  size: 44,
  mtime: 72,
  flags: null,
  timeWide: false,
);

/// The `struct stat` layout of [abi], or null for an ABI not known here.
StatLayout? statLayoutFor(Abi abi) => switch (abi) {
  Abi.androidArm => _androidArm,
  Abi.androidIA32 => _androidIA32,
  Abi.macosX64 || Abi.macosArm64 || Abi.iosArm64 || Abi.iosX64 => _apple,
  Abi.linuxX64 || Abi.androidX64 => _linuxX64,
  Abi.linuxArm64 || Abi.androidArm64 || Abi.linuxRiscv64 => _linuxGeneric,
  _ => null,
};

/// The libc symbol [lstatInto] calls for [abi], or null for an ABI not known
/// here. On x86-64 macOS the plain `lstat` is the 32-bit-inode version, so the
/// 64-bit-inode one is named; on the other Apple ABIs plain `lstat` is it.
String? lstatSymbolFor(Abi abi) {
  if (!lstatKnown(abi)) return null;
  return abi == Abi.macosX64 ? r'lstat$INODE64' : 'lstat';
}

/// What a `struct stat` says, as numbers; each caller gives them its own
/// meaning.
typedef StatFields = ({int dev, int ino, int mode, int size, int mtimeSec, int mtimeNsec, int flags});

/// The fields of the buffer [bytes], laid out as [layout]. `flags` is 0 where
/// there is no `st_flags`.
StatFields statFields(StatLayout layout, Uint8List bytes) {
  final d = ByteData.sublistView(bytes);
  final flags = layout.flags;
  return (
    dev: layout.devWide ? d.getInt64(layout.dev, Endian.little) : d.getInt32(layout.dev, Endian.little),
    ino: d.getUint64(layout.ino, Endian.little),
    mode: layout.modeWide ? d.getUint32(layout.mode, Endian.little) : d.getUint16(layout.mode, Endian.little),
    size: d.getInt64(layout.size, Endian.little),
    mtimeSec: layout.timeWide ? d.getInt64(layout.mtime, Endian.little) : d.getInt32(layout.mtime, Endian.little),
    mtimeNsec: layout.timeWide ? d.getInt64(layout.mtime + 8, Endian.little) : d.getInt32(layout.mtime + 4, Endian.little),
    flags: flags == null ? 0 : d.getUint32(flags, Endian.little),
  );
}

/// The raw `struct stat` of the NUL-terminated [name] by the leaf `lstat` of
/// [abi] (a link is not followed), or null when the call fails. Throws when the
/// symbol can't be found. Metadata only.
Uint8List? lstatInto(Abi abi, Uint8List name) {
  final buf = Uint8List(256);
  // A separate call per ABI, each with its own symbol (see above).
  final code = abi == Abi.macosX64
      ? _lstatInode64(name.address, buf.address)
      : _lstat(name.address, buf.address);
  return code == 0 ? buf : null;
}

/// Whether the `struct stat` of [abi] is known here.
bool lstatKnown(Abi abi) => statLayoutFor(abi) != null;

/// The raw `struct stat` of [path] ([lstatInto], on this ABI), or null when the
/// call fails or can't be made. Read by `publicationStamp`
/// (`exclusive_publish.dart`).
Uint8List? lstatBytes(String path) {
  final abi = Abi.current();
  if (!lstatKnown(abi)) return null;
  try {
    return lstatInto(abi, _utf8z(path));
  } catch (_) {
    return null;
  }
}

/// [s] as NUL-terminated UTF-8.
Uint8List _utf8z(String s) {
  final out = <int>[];
  for (final r in s.runes) {
    if (r < 0x80) {
      out.add(r);
    } else if (r < 0x800) {
      out
        ..add(0xC0 | (r >> 6))
        ..add(0x80 | (r & 0x3F));
    } else if (r < 0x10000) {
      out
        ..add(0xE0 | (r >> 12))
        ..add(0x80 | ((r >> 6) & 0x3F))
        ..add(0x80 | (r & 0x3F));
    } else {
      out
        ..add(0xF0 | (r >> 18))
        ..add(0x80 | ((r >> 12) & 0x3F))
        ..add(0x80 | ((r >> 6) & 0x3F))
        ..add(0x80 | (r & 0x3F));
    }
  }
  out.add(0);
  return Uint8List.fromList(out);
}
