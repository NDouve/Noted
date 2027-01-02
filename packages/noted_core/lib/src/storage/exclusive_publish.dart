// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'coordination.dart';
import 'dataless.dart' show debugDatalessAbi, hasStub, isDataless, lstatBytes, lstatKnown, sfDataless, statFields, statLayoutFor;
import 'drop_verified.dart' show debugSharingAsWindows, noStampsHere, refusedCode;

/// Moves the finished file [tmp] to [target] only if nothing is at [target]
/// at the moment of publishing. There is no check-then-rename window: the
/// operating system makes the decision atomically.
///
/// Returns true when published; [tmp] is then gone, except on POSIX in the
/// rare case that removing the temporary name failed after two tries: the page
/// is published, and [tmp] stays as a second hard link to the same file, so
/// writing through it would change the target. Callers must use a unique temp
/// name per call and never reopen it.
/// Returns false when a file is at [target] now (it existed, or was created
/// while this ran); [tmp] is left in place for the caller to remove or retry,
/// and [target] is never touched.
/// Throws a [FileSystemException] for any other failure (for example [tmp] or
/// the target's folder is missing), including a platform or file system that
/// can't do this. Volumes without hard links (exFAT/FAT, some FUSE and SMB
/// mounts, Android shared storage) throw on POSIX; callers must then choose
/// their own non-replacing fallback. It never falls back to replacing.
///
/// This blocks the calling isolate while the OS call runs (one short file
/// system call). Write and flush [tmp] before calling, in the same folder as
/// [target] so the publish stays on one volume.
///
/// [beforeOsCall] runs immediately before the OS call, after any checking the
/// implementation does; it is a seam for tests.
///
/// - **Windows**: `MoveFileExW` without `MOVEFILE_REPLACE_EXISTING`, on `\\?\`
///   paths so long paths work.
/// - **Linux, macOS, iOS**, and **Android where `link` works**: `link(tmp,
///   target)` (fails with EEXIST), then `unlink(tmp)`.
/// - **Android with `link` refused (EACCES, EPERM), API 30 and up**:
///   `renameat2(RENAME_NOREPLACE)`. The kernel decides atomically; EEXIST is
///   false.
/// - **Android with `link` refused, API 26 to 29** (no `renameat2`, and the raw
///   syscall may be killed by seccomp), **or `renameat2` returning ENOSYS or
///   EINVAL**: an lstat, then `rename(2)`, in the same synchronous call (no
///   `await` between them). Noted is then the only writer in its private
///   storage, and the check and the rename run in its only writing isolate.
/// - **Android with no publisher registered** (see [nonLinkPublisher]): `link`,
///   which throws.
///
/// Under a registered coordinator (`coordination.dart`) the call runs inside
/// it, naming the folders as writes and [tmp] as a move; a [StorageBusy] means
/// nothing was written. With none registered it runs directly.
///
/// [expect], when given, is the caller's [CoordinationCheck]: it is asked at the
/// entry and again, synchronously, right before the OS call. A no is a
/// [StorageBusy] and nothing was written.
///
/// It only knows yes and no: a publish that landed and lost its answer is false
/// here when a file is at the name. Only for callers that can't be told more
/// (the sync package, and the closed writer, which asks [publishAnswerOf]); any
/// other calls [publishNew] or [publishForAnswer].
Future<bool> publishExclusive(
  File tmp,
  String target, {
  void Function()? beforeOsCall,
  CoordinationCheck? expect,
}) => coordinated(
  _publishIntents(tmp, target),
  () => publishExclusiveUncoordinated(tmp, target, beforeOsCall: _busyUnless(expect, target, beforeOsCall)),
  expect: expect,
);

/// How a publish ended.
enum PublishAnswer {
  /// The file is, or was, at the target: the OS said so, or the file there after
  /// a failed call is the one that was sent.
  landed,

  /// Nothing was published: a file was at the target before the call, or the OS
  /// said that one is or refused the call for certain, and it isn't the one that
  /// was sent.
  taken,

  /// The call failed without saying which. The file may have landed and been
  /// replaced since, so it is neither counted as published nor published again.
  unknown,
}

/// A new file that may or may not have been published at [path], where something
/// else may be by now ([PublishAnswer.unknown]). Not a [FileSystemException]: a
/// handler that says "nothing was written" must not catch it.
class PublicationUnconfirmed implements Exception {
  const PublicationUnconfirmed(this.path);

  final String path;

  @override
  String toString() => 'The file may have been written. Check it before trying again. ($path)';
}

/// [publishExclusive] with all three answers. It throws only when nothing was
/// published and nothing is at [target].
Future<PublishAnswer> publishForAnswer(
  File tmp,
  String target, {
  void Function()? beforeOsCall,
  CoordinationCheck? expect,
}) => coordinated(
  _publishIntents(tmp, target),
  () => publishForAnswerUncoordinated(tmp, target, beforeOsCall: _busyUnless(expect, target, beforeOsCall)),
  expect: expect,
);

/// [publishForAnswer] for a caller with one thing to do when the name is taken:
/// true when [tmp] landed, false when it surely did not because a file is there.
/// Throws [PublicationUnconfirmed] when that isn't known.
Future<bool> publishNew(
  File tmp,
  String target, {
  void Function()? beforeOsCall,
  CoordinationCheck? expect,
}) async => switch (await publishForAnswer(tmp, target, beforeOsCall: beforeOsCall, expect: expect)) {
  PublishAnswer.landed => true,
  PublishAnswer.taken => false,
  PublishAnswer.unknown => throw PublicationUnconfirmed(target),
};

final Expando<PublishAnswer> _answers = Expando();

/// The answer of the last publish of this [tmp] object, for a caller of
/// [publishExclusive]. Null when it threw, or none was made with it.
PublishAnswer? publishAnswerOf(File tmp) => _answers[tmp];

// [hook], then a [StorageBusy] when [expect] no longer holds.
void Function()? _busyUnless(CoordinationCheck? expect, String target, void Function()? hook) {
  if (expect == null) return hook;
  return () {
    hook?.call();
    if (!expect.holds()) {
      throw StorageBusy(StorageBusyReason.coordination, [target], 'The folder\'s coordination changed');
    }
  };
}

// What a publish of [tmp] at [target] tells the coordinator.
CoordinatedWrite _publishIntents(File tmp, String target) {
  final targetFolder = folderOf(target), sourceFolder = folderOf(tmp.path);
  return CoordinatedWrite([
    CoordinationIntent(targetFolder, CoordinationKind.write),
    if (sourceFolder != targetFolder) CoordinationIntent(sourceFolder, CoordinationKind.write),
    CoordinationIntent(tmp.path, CoordinationKind.move),
  ]);
}

/// How [publishExclusiveIf] ended. Neither is exported by the package's
/// libraries.
enum ExclusivePublish {
  /// The file is at the target.
  published,

  /// A file is at the target; the target is untouched and the source stays.
  exists,

  /// See [PublishAnswer.unknown].
  unknown,

  /// The guard said no right before the OS call: nothing was published, and
  /// the source stays.
  refused,
}

/// Thrown by the `beforeOsCall` hook of a guarded publish when its guard says
/// no: before the OS call, so nothing was published. A [FileSystemException] so
/// the publish rethrows it as it is. Not exported by the package's libraries.
class PublishRefused extends FileSystemException {
  const PublishRefused() : super('the publish was refused');
}

/// [publishExclusive] with [stillAllowed] asked inside the coordinated body,
/// synchronously right before the OS call (nothing awaited between), so an
/// authority that lapsed during a coordination wait publishes nothing (0229,
/// 0239). The result tells a refusal from a taken target. A [StorageBusy] from
/// the coordinator means nothing was written and the guard was not asked.
Future<ExclusivePublish> publishExclusiveIf(
  File tmp,
  String target, {
  required bool Function() stillAllowed,
  CoordinationCheck? expect,
}) => coordinated(_publishIntents(tmp, target), () async {
  try {
    final answer = await publishForAnswerUncoordinated(
      tmp,
      target,
      beforeOsCall: _busyUnless(expect, target, () {
        if (!stillAllowed()) throw const PublishRefused();
      }),
    );
    return switch (answer) {
      PublishAnswer.landed => ExclusivePublish.published,
      PublishAnswer.taken => ExclusivePublish.exists,
      PublishAnswer.unknown => ExclusivePublish.unknown,
    };
  } on PublishRefused {
    return ExclusivePublish.refused;
  }
}, expect: expect);

/// Android's publisher, registered once at start by `useRenamePublishOnAndroid`
/// (`exclusive_move.dart`, which is outside the MCP server's import graph).
/// `(tmp, target, beforeOsCall)` gives true when published and false when
/// something is at the target, and throws a [FileSystemException] otherwise.
/// With none registered, Android uses its own `link` as every POSIX system
/// does: it fails safe (throws) and never replaces. Not exported by the
/// package's libraries. `retainLink` is that of [publishExclusiveUncoordinated].
bool Function(String from, String to, void Function()? beforeOsCall, {bool retainLink})?
nonLinkPublisher;

/// Set by [nonLinkPublisher] when it answers false without the OS having said
/// that a file is at the target. Read right after the call.
bool nonLinkPublisherInDoubt = false;

/// A test seam: makes every `link` call of the publish fail with this errno
/// without calling. Null in production. Not exported by the package's libraries.
int? debugLinkErrno;

/// A test seam: how many times the publish tried `link` (a forced failure
/// counts). Not exported by the package's libraries.
int debugLinkCalls = 0;

/// A test seam: true takes the Android branch on any platform, false never
/// does. Null in production (the platform decides). Not exported by the
/// package's libraries.
bool? debugPublishAsAndroid;

/// [publishExclusive] without the coordination hook, for the primitives that
/// are already inside their one coordinated call. Not exported by the
/// package's libraries.
///
/// With [retainLink], a publish by `link` leaves [tmp] in place as a second
/// hard link instead of unlinking it unchecked; the caller drops it with a
/// checked delete. A publish by move or rename still consumes [tmp].
Future<bool> publishExclusiveUncoordinated(
  File tmp,
  String target, {
  void Function()? beforeOsCall,
  bool retainLink = false,
}) async {
  final r = _publishExclusiveSync(tmp, target, beforeOsCall: beforeOsCall, retainLink: retainLink);
  if (r.error case final e?) Error.throwWithStackTrace(e, r.trace!);
  return r.ok;
}

/// [publishForAnswer] without the coordination hook, as
/// [publishExclusiveUncoordinated] is of [publishExclusive]. Not exported by the
/// package's libraries.
Future<PublishAnswer> publishForAnswerUncoordinated(
  File tmp,
  String target, {
  void Function()? beforeOsCall,
  bool retainLink = false,
}) async {
  final r = _publishExclusiveSync(tmp, target, beforeOsCall: beforeOsCall, retainLink: retainLink);
  return r.answer ?? Error.throwWithStackTrace(r.error!, r.trace!);
}

// Both views of one publish: [answer], null when nothing was published and
// nothing is at the target ([error] then says why); and [ok] or [error], what
// [publishExclusive] gives.
typedef _Publish = ({PublishAnswer? answer, bool ok, FileSystemException? error, StackTrace? trace});

bool _present(String path) => FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.notFound;

// The volume and file id of the plain file at [path]; null when there are none.
Object? _fileKey(String path) => switch (publicationStamp(path)) {
  (final Object volume, final Object id, Object _, Object _) => (volume, id),
  (final Object volume, final Object id, Object _, Object _, Object _) => (volume, id),
  _ => null,
};

_Publish _publishExclusiveSync(
  File tmp,
  String target, {
  void Function()? beforeOsCall,
  bool retainLink = false,
}) {
  final from = tmp.path;
  _answers[tmp] = null;
  _Publish done(PublishAnswer? answer, {bool ok = false, FileSystemException? error, StackTrace? trace}) {
    _answers[tmp] = answer;
    return (answer: answer, ok: ok, error: error, trace: trace);
  }

  // A stubbed name (`.<name>.icloud`) is taken: nothing is published over a
  // file that is not downloaded.
  if (hasStub(target)) return done(PublishAnswer.taken);
  // What tells afterwards whether a call that failed landed all the same.
  final sent = _present(from);
  final key = sent ? _fileKey(from) : null;
  var asked = true; // false once the caller's hook threw: nothing was tried
  var wasTaken = false;
  final callers = beforeOsCall;
  beforeOsCall = () {
    asked = false;
    callers?.call();
    asked = true;
    wasTaken = _present(target);
  };
  final bool ok;
  // The failed call itself said that a file is at the target.
  var saidTaken = false;
  // The Windows error code of a failed move, so the exception can carry it.
  var errorCode = 0;
  try {
    if (debugPublishAsAndroid ?? Platform.isAndroid) {
      final publisher = nonLinkPublisher;
      nonLinkPublisherInDoubt = false;
      ok = publisher != null
          ? publisher(from, target, beforeOsCall, retainLink: retainLink)
          : _linkPosix(from, target, beforeOsCall, retainLink);
      saidTaken = publisher != null && !ok && !nonLinkPublisherInDoubt;
    } else if (Platform.isWindows) {
      checkWindowsName(target);
      final moved = _moveWindows(windowsPath(from), windowsPath(target), beforeOsCall);
      ok = moved.ok;
      errorCode = moved.error;
      // ERROR_FILE_EXISTS, ERROR_ALREADY_EXISTS.
      saidTaken = errorCode == 80 || errorCode == 183 || refusedCode(errorCode, windows: debugSharingAsWindows);
    } else if (Platform.isLinux ||
        Platform.isMacOS ||
        Platform.isIOS ||
        Platform.isAndroid) {
      ok = _linkPosix(from, target, beforeOsCall, retainLink);
    } else {
      throw FileSystemException(
        'Exclusive publish is not supported here',
        target,
      );
    }
  } on FileSystemException catch (e, st) {
    if (!asked) rethrow;
    return done(
      _answerOfFailed(from, target, key, sent: sent, taken: wasTaken, saidTaken: refusedCode(e.osError?.errorCode, windows: debugSharingAsWindows)),
      error: e,
      trace: st,
    );
  } catch (e) {
    // FFI unavailable or a symbol is missing: fail safe, never replace.
    throw FileSystemException('Exclusive publish failed: $e', target);
  }
  if (ok) return done(PublishAnswer.landed, ok: true);
  final answer = _answerOfFailed(from, target, key, sent: sent, taken: wasTaken, saidTaken: saidTaken);
  // The call failed. If something is at the target, [publishExclusive] takes
  // that for the reason.
  if (_present(target)) return done(answer ?? PublishAnswer.taken);
  // The code is only so messages and [isSharingViolation] can tell why.
  return done(
    answer,
    error: FileSystemException(
      'Could not publish the file',
      target,
      errorCode == 0 ? null : OSError('Could not publish the file.', errorCode),
    ),
    trace: StackTrace.current,
  );
}


// What a publish of [from], which was the file [key] before the call, came to
// when the call failed. [taken]: a file was at [target] right before the call.
// [saidTaken]: the call said there is one, or was refused for certain. Null: nothing was published and
// nothing is at [target]. A POSIX `link` doesn't say why it failed, so a file
// that took the name between the look and the call is in doubt too.
PublishAnswer? _answerOfFailed(
  String from,
  String target,
  Object? key, {
  required bool sent,
  required bool taken,
  required bool saidTaken,
}) {
  final there = _present(target);
  if (there && key != null && _fileKey(target) == key) return PublishAnswer.landed;
  if (!sent || taken) return there ? PublishAnswer.taken : null;
  // Still under its own name: a move did nothing.
  final still = _present(from);
  if (!there) return still ? null : PublishAnswer.unknown;
  return saidTaken && still ? PublishAnswer.taken : PublishAnswer.unknown;
}

// --- Windows ---------------------------------------------------------------

typedef _MoveFileExC = Int32 Function(Pointer<Uint16>, Pointer<Uint16>, Uint32);
typedef _MoveFileExD = int Function(Pointer<Uint16>, Pointer<Uint16>, int);
typedef _AllocC = Pointer<Void> Function(Uint32, IntPtr);
typedef _AllocD = Pointer<Void> Function(int, int);
typedef _FreeC = Pointer<Void> Function(Pointer<Void>);
typedef _FreeD = Pointer<Void> Function(Pointer<Void>);

typedef _LastErrorC = Uint32 Function();
typedef _LastErrorD = int Function();

// The move's result, with GetLastError read right after the call (both are
// leaf calls, so nothing runs in between and clobbers it); 0 when it worked.
({bool ok, int error}) _moveWindows(String from, String to, void Function()? hook) {
  final k32 = DynamicLibrary.open('kernel32.dll');
  final move = k32.lookupFunction<_MoveFileExC, _MoveFileExD>('MoveFileExW', isLeaf: true);
  final lastError = k32.lookupFunction<_LastErrorC, _LastErrorD>('GetLastError', isLeaf: true);
  final alloc = k32.lookupFunction<_AllocC, _AllocD>('LocalAlloc');
  final free = k32.lookupFunction<_FreeC, _FreeD>('LocalFree');
  final a = _wide(alloc, from);
  final b = _wide(alloc, to);
  lastError(); // warm up the call, so nothing is compiled between move and read
  try {
    // Flags 0: no MOVEFILE_REPLACE_EXISTING, so an existing target fails.
    hook?.call();
    final ok = move(a, b, 0) != 0;
    return (ok: ok, error: ok ? 0 : lastError());
  } finally {
    free(a.cast());
    free(b.cast());
  }
}

Pointer<Uint16> _wide(_AllocD alloc, String s) {
  final units = s.codeUnits;
  final p = alloc(
    0x40 /* LPTR: zeroed */,
    (units.length + 1) * 2,
  ).cast<Uint16>();
  if (p.address == 0) throw StateError('out of memory');
  p.asTypedList(units.length + 1).setAll(0, units);
  return p;
}

// --- Publication identity ----------------------------------------------------

typedef _CreateFileC = IntPtr Function(Pointer<Uint16>, Uint32, Uint32, Pointer<Void>, Uint32, Uint32, IntPtr);
typedef _CreateFileD = int Function(Pointer<Uint16>, int, int, Pointer<Void>, int, int, int);
typedef _GetInfoC = Int32 Function(IntPtr, Int32, Pointer<Void>, Uint32);
typedef _GetInfoD = int Function(int, int, Pointer<Void>, int);
typedef _CloseC = Int32 Function(IntPtr);
typedef _CloseD = int Function(int);

/// The identity of the published file at [path] for `dropVerified`'s brackets
/// (discovery R-1): volume, file id, size and modification time, compared as a
/// record. [noStampsHere] when it is a regular, downloaded file reached without
/// a link, and the file system says it has no file ids ([fileIdUnsupported]) or
/// the ABI's `struct stat` is unknown. Null for anything else (doubt), which
/// keeps the aside. Metadata only: the handle on Windows asks for attributes
/// and nothing else, and no data is read or written.
Object? publicationStamp(String path) {
  try {
    if (hasStub(path)) return null;
    // An ABI set by a test stands in only when it is one with no stamps.
    final abi = debugDatalessAbi ?? Abi.current();
    if (!lstatKnown(abi) && !_windowsAbi(abi)) {
      final plain = FileSystemEntity.typeSync(path, followLinks: false) == FileSystemEntityType.file;
      return plain && !isDataless(path) ? noStampsHere : null;
    }
    if (Platform.isWindows) return readWindowsMetadata(path, publicationStampOfWindows, withError: true);
    return _stampPosix(path);
  } on Object {
    return null;
  }
}

bool _windowsAbi(Abi abi) => abi == Abi.windowsX64 || abi == Abi.windowsArm64 || abi == Abi.windowsIA32;

/// A test seam: makes the file id query of [publicationStamp] fail with this
/// Windows error, on any platform, once the file was found plain and
/// downloaded. Null in production. Not exported by the package's libraries.
int? debugFileIdError;

/// Whether [error], from a file id query whose other metadata calls on the same
/// handle worked, says the file system has no file ids: invalid function (1),
/// not supported (50), invalid parameter (87, the answer of FAT and exFAT,
/// *unverified*) and invalid level (124). Any other error (access denied, a
/// lock, a lost network) may pass, so it is doubt.
bool fileIdUnsupported(int error) => error == 1 || error == 50 || error == 87 || error == 124;

/// The publication identity of what [m] says; see [publicationStamp]. Not
/// exported by the package's libraries.
Object? publicationStampOfWindows(WindowsMetadata m) {
  // A folder, offline or recall-on-access data: not a publication that can be
  // confirmed. Nor is a link.
  if (m.isDirectory || m.notDownloaded || m.isLink) return null;
  // Last, once the file is known to be plain and downloaded.
  final idError = debugFileIdError ?? m.queryFileId();
  if (idError != null) return fileIdUnsupported(idError) ? noStampsHere : null;
  final id = [for (var i = 0; i < 16; i++) m.fileIdByte(i)].join(',');
  return (m.volume, id, m.size, m.writeTicks);
}

/// The identity of the folder at [path], as text: its volume and its own id
/// there on Windows, its inode elsewhere ([posixFolderIdentity]). Null when it
/// can't be had: no folder, a link, an unknown ABI, or a file system without file
/// ids (FAT, exFAT on Windows). Looked up by the path on every call, so a folder
/// put there in the other's place has another one. Metadata only, as
/// [publicationStamp].
String? folderIdentity(String path) {
  try {
    if (debugFileIdError != null) return null;
    if (Platform.isWindows) return readWindowsMetadata(path, _folderIdentityOfWindows);
    final stat = lstatBytes(path);
    return stat == null ? null : posixFolderIdentity(stat, Abi.current());
  } on Object {
    return null;
  }
}

String? _folderIdentityOfWindows(WindowsMetadata m) {
  if (!m.isDirectory || m.isLink || m.queryFileId() != null) return null;
  return [for (final at in const [64, 72, 80]) _hex(m.buffer.getInt64(at, Endian.little))].join('-');
}

/// Whether the folder at [path] is now the one that has [identity], a link on
/// the way followed. False when it can't be told. No wait between this and a
/// step after it, so it can stand right before a write.
bool isFolderOfIdentity(String path, String identity) {
  if (folderIdentity(path) case final own?) return own == identity;
  try {
    return folderIdentity(Directory(path).resolveSymbolicLinksSync()) == identity;
  } on FileSystemException {
    return false;
  }
}

/// [folderIdentity] from the raw `struct stat` of a path on [abi]: the inode of
/// a directory, null for anything else. The device number is left out, since it
/// can change when the computer restarts or the volume is mounted again.
String? posixFolderIdentity(Uint8List stat, Abi abi) {
  final layout = statLayoutFor(abi);
  if (layout == null) return null;
  final s = statFields(layout, stat);
  return s.mode & 0xF000 == 0x4000 ? _hex(s.ino) : null;
}

String _hex(int value) => BigInt.from(value).toUnsigned(64).toRadixString(16).padLeft(16, '0');

Object? _stampPosix(String path) {
  final layout = statLayoutFor(Abi.current());
  final bytes = lstatBytes(path);
  if (layout == null || bytes == null) return null;
  final s = statFields(layout, bytes);
  if (s.mode & 0xF000 != 0x8000) return null;
  if (s.flags & sfDataless != 0) return null;
  if (debugFileIdError case final e?) return fileIdUnsupported(e) ? noStampsHere : null;
  return (s.dev, s.ino, s.size, s.mtimeSec, s.mtimeNsec);
}

// --- Windows handle metadata -------------------------------------------------

/// What one attributes-only handle says about a path. The one reader of it:
/// [publicationStamp] and `fileStamp` each decide what to ask and what an
/// unanswered question means. Read by [readWindowsMetadata], and valid only
/// inside its callback.
///
/// [buffer] holds FILE_BASIC_INFO (40 bytes), FILE_STANDARD_INFO (24),
/// FILE_ID_INFO (24) and FILE_ATTRIBUTE_TAG_INFO (8). [query] fills the
/// information class at an offset of it and gives null, or the Windows error.
/// Not exported by the package's libraries.
final class WindowsMetadata {
  const WindowsMetadata(this.buffer, this.query);

  final ByteData buffer;
  final int? Function(int infoClass, int at, int length) query;

  /// The bytes [buffer] must have.
  static const int bufferSize = 96;

  int get _attributes => buffer.getUint32(32, Endian.little);
  bool get isDirectory => _attributes & 0x10 != 0;

  /// A reparse point of any kind (a Cloud Files file is one too).
  bool get isReparse => _attributes & 0x400 != 0;

  /// Offline, or recalled on open or on data access.
  bool get notDownloaded => _attributes & (0x1000 | 0x40000 | 0x400000) != 0;

  /// Whether this is a symbolic link or a mount point: the only two reparse
  /// tags that are links. A failed tag read counts as a link.
  bool get isLink {
    if (!isReparse) return false;
    if (query(9, 88, 8) != null) return true;
    final tag = buffer.getUint32(92, Endian.little);
    return tag == 0xA000000C || tag == 0xA0000003;
  }

  /// The last write, in 100 ns ticks since 1601.
  int get writeTicks => buffer.getInt64(16, Endian.little);
  int get size => buffer.getInt64(48, Endian.little);

  /// Asks for the file id: null, after which [volume] and [fileIdByte] hold
  /// it, or the Windows error.
  int? queryFileId() => query(18, 64, 24);
  int get volume => buffer.getInt64(64, Endian.little);

  /// Byte [i] (0 to 15) of the 128-bit file id.
  int fileIdByte(int i) => buffer.getUint8(72 + i);
}

// The metadata calls, looked up once. The file information query has two
// bindings: [publicationStamp]'s is a leaf call, so GetLastError is the failed
// query's own; `fileStamp`'s is not, so a slow volume holds no other isolate at
// a safepoint.
final DynamicLibrary _k32 = DynamicLibrary.open('kernel32.dll');
final _CreateFileD _createFile = _k32.lookupFunction<_CreateFileC, _CreateFileD>('CreateFileW');
final _GetInfoD _getInfo = _k32.lookupFunction<_GetInfoC, _GetInfoD>('GetFileInformationByHandleEx');
final _GetInfoD _getInfoLeaf = _k32.lookupFunction<_GetInfoC, _GetInfoD>('GetFileInformationByHandleEx', isLeaf: true);
final _LastErrorD _lastError = _k32.lookupFunction<_LastErrorC, _LastErrorD>('GetLastError', isLeaf: true);
final _CloseD _close = _k32.lookupFunction<_CloseC, _CloseD>('CloseHandle');
final _AllocD _alloc = _k32.lookupFunction<_AllocC, _AllocD>('LocalAlloc');
final _FreeD _freeLocal = _k32.lookupFunction<_FreeC, _FreeD>('LocalFree');

/// Opens [path] for its attributes only (a link is opened, not followed) and
/// gives what [read] makes of it; null when it can't be opened or its basic and
/// standard information can't be read. Throws when the calls can't be made. Not
/// exported by the package's libraries.
///
/// With [withError] the queries are leaf calls and a failed one gives its
/// Windows error (0 only if it was lost three times); without it they are
/// ordinary calls and it gives 0.
T? readWindowsMetadata<T>(String path, T? Function(WindowsMetadata m) read, {bool withError = false}) {
  // Everything a failed query needs is looked up and called once before the file
  // is opened: a lookup, or compiling a call on its first use, can set the
  // thread's last error to 0 between the failed query and GetLastError.
  final getInfo = withError ? _getInfoLeaf : _getInfo;
  final lastError = withError ? _lastError : null;
  lastError?.call(); // warm up the call, so nothing is compiled between query and read
  final close = _close;
  final free = _freeLocal;
  final name = _wide(_alloc, windowsPath(path));
  final buf = _alloc(0x40 /* LPTR: zeroed */, WindowsMetadata.bufferSize).cast<Uint8>();
  try {
    if (buf.address == 0) return null;
    // FILE_READ_ATTRIBUTES, share all, OPEN_EXISTING,
    // FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_BACKUP_SEMANTICS.
    final h = _createFile(name, 0x80, 0x7, nullptr, 3, 0x00200000 | 0x02000000, 0);
    if (h == -1) return null; // INVALID_HANDLE_VALUE
    try {
      int? query(int infoClass, int at, int length) {
        // A failed query never leaves 0. The VM can still lose the error between
        // the two calls (seen while other isolates allocate): ask again.
        for (var tries = 1; ; tries++) {
          if (getInfo(h, infoClass, (buf + at).cast(), length) != 0) return null;
          if (lastError == null) return 0;
          final e = lastError();
          if (e != 0 || tries == 3) return e;
        }
      }
      // FILE_BASIC_INFO (0) and FILE_STANDARD_INFO (1).
      if (query(0, 0, 40) != null || query(1, 40, 24) != null) return null;
      return read(WindowsMetadata(ByteData.sublistView(buf.asTypedList(WindowsMetadata.bufferSize)), query));
    } finally {
      close(h);
    }
  } finally {
    free(name.cast());
    if (buf.address != 0) free(buf.cast());
  }
}

// --- POSIX -----------------------------------------------------------------

typedef _Link2C = Int32 Function(Pointer<Uint8>, Pointer<Uint8>);
typedef _Link2D = int Function(Pointer<Uint8>, Pointer<Uint8>);
typedef _UnlinkC = Int32 Function(Pointer<Uint8>);
typedef _UnlinkD = int Function(Pointer<Uint8>);
typedef _MallocC = Pointer<Void> Function(IntPtr);
typedef _MallocD = Pointer<Void> Function(int);
typedef _FreeVC = Void Function(Pointer<Void>);
typedef _FreeVD = void Function(Pointer<Void>);

bool _linkPosix(String from, String to, void Function()? hook, bool retainLink) {
  if (debugLinkErrno != null) {
    hook?.call();
    debugLinkCalls++;
    return false;
  }
  final libc = DynamicLibrary.process();
  final link = libc.lookupFunction<_Link2C, _Link2D>('link');
  final unlink = libc.lookupFunction<_UnlinkC, _UnlinkD>('unlink');
  final malloc = libc.lookupFunction<_MallocC, _MallocD>('malloc');
  final free = libc.lookupFunction<_FreeVC, _FreeVD>('free');
  final a = _cString(malloc, from);
  final b = _cString(malloc, to);
  try {
    hook?.call();
    debugLinkCalls++;
    if (link(a, b) != 0) return false;
    // The target now exists with the full content; drop the temp name. If
    // this fails twice the page is still safely published, so don't report an
    // error; the temp name stays as a second link (see [publishExclusive]).
    if (!retainLink && unlink(a) != 0) unlink(a);
    return true;
  } finally {
    free(a.cast());
    free(b.cast());
  }
}

Pointer<Uint8> _cString(_MallocD malloc, String s) {
  final bytes = utf8.encode(s);
  final p = malloc(bytes.length + 1).cast<Uint8>();
  if (p.address == 0) throw StateError('out of memory');
  p.asTypedList(bytes.length + 1)
    ..setAll(0, bytes)
    ..[bytes.length] = 0;
  return p;
}

// --- Windows paths -----------------------------------------------------------

final _reservedName = RegExp(
  r'^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])$',
  caseSensitive: false,
);

/// Throws if the last name of [path] is one Windows would quietly change
/// (trailing dot or space) or treat as a device (CON, NUL, COM1, ... with or
/// without an extension).
///
/// Public for `exclusive_move.dart` and `file_stamp.dart`; not exported by the
/// package's libraries.
void checkWindowsName(String path) {
  final name = path.split(RegExp(r'[\\/]')).last;
  if (name.endsWith('.') || name.endsWith(' ')) {
    throw FileSystemException('Name ends with a dot or a space', path);
  }
  if (_reservedName.hasMatch(name.split('.').first.trimRight())) {
    throw FileSystemException('Reserved device name', path);
  }
}

/// [path] as Dart would see it (absolute, backslashes, no `.` or `..` parts),
/// with the `\\?\` (or `\\?\UNC\`) prefix added only when it is 260 characters
/// or longer, which turns off the length limit. `\\.\` and `\\?\` paths pass
/// through unchanged. A drive-relative path (`D:foo`) on another drive throws.
///
/// Public for `exclusive_move.dart` and `file_stamp.dart`; not exported by the
/// package's libraries.
String windowsPath(String path) {
  var s = path.replaceAll('/', r'\');
  if (s.startsWith(r'\\.\') || s.startsWith(r'\\?\')) return s;
  final drive = RegExp(r'^([A-Za-z]):(?!\\)').firstMatch(s);
  if (drive != null) {
    final cwd = Directory.current.path;
    if (cwd.length < 2 ||
        cwd[1] != ':' ||
        cwd[0].toLowerCase() != drive[1]!.toLowerCase()) {
      throw FileSystemException('Drive-relative path on another drive', path);
    }
    s = s.substring(2);
  }
  s = File(s).absolute.path.replaceAll('/', r'\');
  final unc = s.startsWith(r'\\');
  final parts = s
      .substring(unc ? 2 : 0)
      .split(r'\')
      .where((e) => e.isNotEmpty && e != '.')
      .toList();
  // The root ("C:" or "server" and "share") can't be removed by "..".
  final rootLen = unc ? 2 : 1;
  final out = <String>[];
  for (final e in parts) {
    if (e == '..') {
      if (out.length > rootLen) out.removeLast();
      continue;
    }
    out.add(e);
  }
  final plain = (unc ? r'\\' : '') + out.join(r'\');
  if (plain.length < 260) return plain;
  return (unc ? r'\\?\UNC\' : r'\\?\') + out.join(r'\');
}
