// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:noted_canvas/noted_canvas.dart' show AttachmentState;
import 'package:noted_core/noted_core.dart';

/// Creates [dir] (and its missing parents) as one coordinated write on the
/// folder that holds it (N4). A folder that is there costs no call. Throws
/// [StorageBusy] when the coordination refuses: nothing was made, and the
/// caller must not fall back to another way of making it.
Future<void> createFolderCoordinated(Directory dir, {bool recursive = true, CoordinationCheck? expect}) async {
  if (await dir.exists()) return;
  await coordinated(
    CoordinatedWrite([CoordinationIntent(dir.parent.path, CoordinationKind.write)]),
    () async {
      await dir.create(recursive: recursive);
    },
    expect: expect,
  );
}

/// Removes the folder [dir] as one coordinated write on the folder that holds
/// it (N4); without [recursive] only if it is empty. Throws [StorageBusy] when
/// the coordination refuses: nothing was removed.
Future<void> removeFolderCoordinated(Directory dir, {bool recursive = false, CoordinationCheck? expect}) => coordinated(
  CoordinatedWrite([CoordinationIntent(dir.parent.path, CoordinationKind.write)]),
  () async {
    await dir.delete(recursive: recursive);
  },
  expect: expect,
);

/// Removes [d] only if it is empty (never recursively), under the caller's
/// [expect]; nothing happens when it holds anything, is gone, or the folder is
/// busy (it stays, and the next clean-up tries again). Returns whether it was refused as busy.
Future<bool> pruneEmptyFolder(Directory d, {required CoordinationCheck expect}) async {
  try {
    if (d.listSync(followLinks: false).isNotEmpty) return false;
    await removeFolderCoordinated(d, expect: expect);
  } on StorageBusy {
    return true; // kept: busy
  } on FileSystemException {
    // Not empty, or already gone.
  }
  return false;
}

/// Removes [d] and the empty folders under it, under the caller's [expect].
/// Never a folder that holds a file, and never one that is busy. Returns whether one was refused
/// as busy.
Future<bool> pruneEmptyDirs(Directory d, {required CoordinationCheck expect}) async {
  if (FileSystemEntity.typeSync(d.path, followLinks: false) != FileSystemEntityType.directory) return false;
  var refused = false;
  try {
    for (final e in d.listSync(followLinks: false)) {
      if (e is Directory && await pruneEmptyDirs(e, expect: expect)) refused = true;
    }
    if (d.listSync(followLinks: false).isEmpty) await removeFolderCoordinated(d, expect: expect);
  } on StorageBusy {
    return true; // it stays, and the next clean-up tries again
  } on FileSystemException {
    // Something is in it, or in use: it stays.
  }
  return refused;
}

/// A source attachment file and the copy that was verified equal to it.
class CopiedFile {
  const CopiedFile(this.source, this.target);

  final File source;
  final File target;
}

/// What copying an attachments folder did (see [copyAttachmentTree]).
class AttachmentCopy {
  /// The coordination check the copy ran under (set by the first
  /// [copyAttachmentTree] that fills it). A rollback ([removeCreated]) with no
  /// check of its own runs under this one, never a fresh one (t2c).
  CoordinationCheck? check;

  /// Files this copy published and folders it created, in creation order, so
  /// a rollback can remove just those (see [removeCreated]).
  final List<String> created = [];

  /// The content identity of each file in [created] as it was published, so a
  /// rollback deletes it only while it still holds that (see [removeCreated]).
  final Map<String, ContentIdentity> createdIdentity = {};

  /// The source path each file in [created] was copied from, so a rollback
  /// deletes the copy only while that source still holds its bytes.
  final Map<String, String> createdFrom = {};

  /// Copies the last rollback ([removeCreated]) kept because their source no
  /// longer holds the bytes, or the copy changed.
  final List<RetainedCopy> retained = [];

  /// Copies that were published and kept because their source changed while
  /// they were copied. Both files stay; the source is untouched.
  final List<CopiedFile> sourceChanged = [];

  /// Source files whose target holds exactly their bytes.
  final List<CopiedFile> verified = [];

  /// Targets that were left as they are because they hold something else (a
  /// different file, a link, a folder). Their sources are not deleted.
  final List<String> differing = [];

  /// Whether the source attachments folder existed when it was copied.
  bool sourceExisted = false;

  /// Leftover temporary files in the source that could not be put back or
  /// checked, and set-aside originals that could not be put back. They stay
  /// where they are and are reported to the user.
  final List<String> keptAside = [];

  /// Damaged or incomplete files found at a target, moved aside under
  /// `<name>.damaged-<12 hex>` (never deleted) while the good copy took their
  /// name. Reported to the user.
  final List<DamagedKept> damagedKept = [];

  /// Targets that were left alone because they were changing (a sync client
  /// still writing) or could not be read. Their sources are not deleted.
  final List<String> stillChanging = [];

  /// Files (a source, a target, a leftover) that are not downloaded: nothing was
  /// read, copied or written in their place. The caller asks for each through
  /// `Notebook.askDownload` and refuses or stops the copy (t2a).
  final List<String> notDownloaded = [];
}

/// A file found at a hash name that failed its hash, kept aside next to it.
class DamagedKept {
  DamagedKept({required this.folder, required this.name, required this.aside, required this.incomplete, this.unsure = false});

  /// The folder both files are in.
  final String folder;

  /// The hash file name the damaged bytes were found under.
  final String name;

  /// The name they were kept under (`<name>.damaged-<12 hex>`).
  final String aside;

  /// Shorter than the good file (an unfinished write) rather than a full-size
  /// file with other bytes.
  final bool incomplete;

  /// The damaged file left [name], but what is at [aside] could not be shown to
  /// be it (see [SetAside]): another writer's file may be there.
  final bool unsure;

  /// Whether the good copy is in place at [path] at the end: set once it was
  /// verified there, and cleared when a rollback removed it ([removeCreated]).
  bool replaced = false;

  /// Where the damaged bytes were found.
  String get path => '$folder${Platform.pathSeparator}$name';
}

/// The marker of a damaged attachment kept aside: `<name>.damaged-<12 hex>`,
/// the first 12 characters of the hash of its actual bytes. Such a file is not an
/// attachment (its name is not a hash name), is never promoted by the leftover
/// sweeps (they look for `.tmp`, `.cas-old` and `.cas-verified` only), and is
/// copied along with the folder like any other file that is not a hash name.
const String damagedMarker = '.damaged-';

/// The name a damaged copy of [name] is kept under, given the SHA-256 [hash]
/// of its actual bytes.
String damagedCopyName(String name, String hash) => '$name$damagedMarker${hash.substring(0, 12)}';

final RegExp _damagedName = RegExp(r'\.damaged-[0-9a-f]{12}$');

/// Whether [name] is a damaged copy kept aside (see [damagedMarker]).
bool isDamagedCopyName(String name) => _damagedName.hasMatch(name);

/// The hash an attachment file name stands for (`<64 hex>` or
/// `<64 hex>.<ext>`), or null for any other name.
String? attachmentNameHash(String fileName) => _hashName.firstMatch(fileName)?.group(1);

/// What [checkAttachmentFile] found.
class FileCheck {
  const FileCheck(this.state, {this.found, this.bytes, this.notDownloaded = false});

  final AttachmentState state;

  /// The file is there (or its stub is) but its data is not on this device:
  /// nothing was read. [state] is then `syncing`.
  final bool notDownloaded;

  /// The length and hash of what was read, when [state] is damaged.
  final ContentIdentity? found;

  /// The bytes, when asked for and the file is fine.
  final Uint8List? bytes;
}

/// Runs in [checkAttachmentFile] after the file was hashed and before its
/// size and time are checked again. For tests.
@visibleForTesting
Future<void> Function(File file)? attachmentAfterHashHook;

/// Runs in [setAsideDamaged] after the file was moved and before it is
/// checked there. For tests.
@visibleForTesting
void Function(String aside)? attachmentAfterSetAsideHook;

/// Runs in [setAsideDamaged] before the exclusive move. A test makes it throw
/// a [FileSystemException] to simulate a volume that can't set a file aside.
@visibleForTesting
void Function(String aside)? attachmentBeforeSetAsideHook;

/// Hashes [file] (streamed, once) and compares it with [expectedHash]. A file
/// shorter than [size] (the size the box recorded), one that changes while it
/// is read, or one that can't be read now is still syncing; only a file of at
/// least [size] bytes with another hash is damaged. With [keepBytes] the bytes
/// are collected while they are hashed (still chunk by chunk) and returned, so
/// what was checked is what the caller gets.
Future<FileCheck> checkAttachmentFile(
  File file,
  String expectedHash,
  int size, {
  bool keepBytes = false,
}) async {
  try {
    // Not downloaded (or only its stub): never read, never absent. Checked
    // before any stat.
    if (notDownloaded(file.path)) {
      return const FileCheck(AttachmentState.syncing, notDownloaded: true);
    }
    final before = await file.stat();
    if (before.type != FileSystemEntityType.file || before.size < size) {
      return const FileCheck(AttachmentState.syncing);
    }
    final builder = keepBytes ? BytesBuilder(copy: false) : null;
    final opened = await openStoredRead(file.path);
    if (opened is! StoredOpened<Stream<List<int>>>) {
      final refused = (opened as StoredRefused<Stream<List<int>>>).result;
      return FileCheck(AttachmentState.syncing, notDownloaded: refused is StoredNotDownloaded);
    }
    final hash = await contentHashOfStream(
      builder == null
          ? opened.value
          : opened.value.map((c) {
              builder.add(c);
              return c;
            }),
    );
    await attachmentAfterHashHook?.call(file);
    final after = await file.stat();
    if (after.size != before.size || after.modified != before.modified) {
      return const FileCheck(AttachmentState.syncing);
    }
    final bytes = builder?.takeBytes();
    if (bytes != null && bytes.length != before.size) {
      return const FileCheck(AttachmentState.syncing);
    }
    if (hash == expectedHash) return FileCheck(AttachmentState.ok, bytes: bytes);
    return FileCheck(AttachmentState.damaged, found: ContentIdentity(before.size, hash));
  } on StorageBusy catch (e) {
    // Evicted while it was read.
    return FileCheck(AttachmentState.syncing, notDownloaded: e.reason == StorageBusyReason.dataless);
  } on FileSystemException {
    return const FileCheck(AttachmentState.syncing);
  }
}

// The open file at [path], read through the routed read. A file that is not
// downloaded is a [StorageBusy] (`dataless`), anything else a
// [FileSystemException].
Future<RandomAccessFile> _openStored(String path) async {
  final r = await openStoredFile(path);
  if (r is StoredOpened<RandomAccessFile>) return r.value;
  throw _refusal((r as StoredRefused<RandomAccessFile>).result, path);
}

// The bytes of [path] as a stream, through the routed read; refusals as for
// [_openStored].
Future<Stream<List<int>>> _readStream(String path) async {
  final r = await openStoredRead(path);
  if (r is StoredOpened<Stream<List<int>>>) return r.value;
  throw _refusal((r as StoredRefused<Stream<List<int>>>).result, path);
}

FileSystemException _refusal(StoredRead r, String path) => switch (r) {
  StoredNotDownloaded() => StorageBusy(StorageBusyReason.dataless, [path]),
  StoredFailed(:final error) => error,
  _ => FileSystemException('The file is not there', path),
};

/// Whether [e] is a refusal because a file is not downloaded.
bool _isDataless(Object e) => e is StorageBusy && e.reason == StorageBusyReason.dataless;

/// What [setAsideDamaged] did: [name] is the new name when the damaged file
/// was set aside; otherwise null, and [leftAt] says which file name it is
/// under now (it may have moved part-way). When that is not its first name, the
/// file there may be another writer's: never told as the damaged copy.
typedef SetAside = ({String? name, String leftAt});

/// Keeps the damaged [file] aside, in its own folder, as [damagedCopyName]: it
/// is renamed with `moveExclusive`, which never replaces anything, and checked
/// there. Nothing is ever deleted. A taken aside name (the same damaged bytes
/// were kept before) leaves the damaged file where it is, and the caller does
/// not publish the good copy under its name. [found] is what the check read. A
/// file that changed between the check and the move is put back, not renamed.
Future<SetAside> setAsideDamaged(File file, ContentIdentity found, {CoordinationCheck? expect}) async {
  final sep = Platform.pathSeparator;
  final name = _baseName(file.path);
  final asideName = damagedCopyName(name, found.sha256);
  final aside = '${file.parent.path}$sep$asideName';
  var leftAt = name;
  try {
    attachmentBeforeSetAsideHook?.call(aside);
    // Unknown is a move too: the file has left its name, and what is at the
    // aside's name is checked below.
    final moved = await moveExclusive(file.path, aside, expect: expect);
    if (moved == MoveOutcome.moved || moved == MoveOutcome.unknown) {
      leftAt = asideName;
      attachmentAfterSetAsideHook?.call(aside);
      if (await ContentIdentity.ofFile(aside) == found) return (name: asideName, leftAt: asideName);
      // Something else was at the path when it was moved: not the file that
      // was checked. Put it back where it was if that is free. After a lost
      // answer it is another writer's file at the aside's name: it stays.
      if (moved == MoveOutcome.unknown) return (name: null, leftAt: leftAt);
      final back = await moveExclusive(aside, file.path, expect: expect);
      if (back == MoveOutcome.moved || back == MoveOutcome.unknown) leftAt = name;
      return (name: null, leftAt: leftAt);
    }
  } on FileSystemException catch (e) {
    debugPrint('Keeping the damaged ${file.path} aside failed: $e');
  }
  return (name: null, leftAt: leftAt);
}

/// The marker of a good copy kept beside a file that could not be replaced
/// (`<name>.kept-<n>`). Like [damagedMarker] it is not an attachment name.
const String keptMarker = '.kept-';

/// Called before this module creates a new file (a temporary file, the
/// exclusive publish of a kept copy or an attachment). A test makes it throw a
/// [FileSystemException] to simulate a folder that rejects new files.
@visibleForTesting
void Function(String path)? attachmentBeforeCreateHook;

/// Runs in [writeNewAttachmentFile] after a no-hard-link publish filled the
/// target and before it is checked by hash. For tests.
@visibleForTesting
Future<void> Function(String target)? attachmentAfterFillHook;

/// Writes [bytes] (whose SHA-256 is [hash]) to the new file [target], never
/// over anything: they go to a unique temporary file that is published with
/// [publishAttachment]. Returns true when this call created [target], false
/// when something was there already (it is left alone). Throws a
/// [FileSystemException] when the file could not be written. This call's own
/// temporary file is always removed. After the no-hard-link publish (which
/// copies and leaves the temporary file) the target is checked by hash; one
/// that does not hold [hash] is left alone (it may be another writer's file)
/// and counts as refused. [onStamp] gets the stamp of the file that holds the
/// bytes before it returns true: what is at [target] later is that file only
/// while it has this stamp.
Future<bool> writeNewAttachmentFile(
  File target,
  Uint8List bytes,
  String hash, {
  void Function(FileStamp? stamp)? onStamp,
}) async {
  final tmp = File('${target.path}.${DateTime.now().microsecondsSinceEpoch}-${_counter++}.tmp');
  try {
    attachmentBeforeCreateHook?.call(tmp.path);
    await tmp.writeAsBytes(bytes, flush: true);
    var stamp = fileStamp(tmp.path); // published, it is the same file
    final res = await _publishDetailed(tmp, target.path);
    if (!res.published) return false;
    if (res.copied) {
      await attachmentAfterFillHook?.call(target.path);
      stamp = fileStamp(target.path); // before the check, which is of this one
      // Whatever is there but not these bytes is not ours to delete (another
      // writer may have replaced it): it is left alone and counts as a
      // refused publish for the caller.
      final id = await ContentIdentity.ofFile(target.path);
      if (id.length != bytes.length || id.sha256 != hash) return false;
    }
    onStamp?.call(stamp);
    return true;
  } finally {
    try {
      if (await tmp.exists()) await tmp.delete();
    } on FileSystemException {
      // Only a leftover with this call's own name.
    }
  }
}

/// Writes [bytes] to a new file `<name>.kept-<n>` in [dir], never over
/// anything (see [writeNewAttachmentFile]). A kept copy that already holds
/// these bytes (a complete `<name>.kept-<n>`, never a `.tmp`) is returned
/// instead of writing another. Returns the name, or null if no copy could be
/// written.
Future<String?> keepGoodCopy(Directory dir, String name, Uint8List bytes) async {
  final sep = Platform.pathSeparator;
  final hash = contentHash(bytes);
  String? heldBack;
  try {
    if (await dir.exists()) {
      await for (final e in dir.list(followLinks: false)) {
        final n = _baseName(e.path);
        if (e is! File || !n.startsWith('$name$keptMarker') || n.endsWith('.tmp')) continue;
        final c = await checkAttachmentFile(e, hash, bytes.length);
        if (c.state == AttachmentState.ok) return n;
        if (c.notDownloaded) heldBack ??= e.path;
      }
    }
  } on StorageBusy catch (e) {
    debugPrint('The folder is busy; not looking for a kept copy of $name: $e');
  } on FileSystemException catch (e) {
    debugPrint('Looking for a kept copy of $name failed: $e');
  }
  // A kept copy that is not downloaded may hold these very bytes: no second one
  // is written. The caller asks for it and waits (a refusal, not "no copy").
  if (heldBack != null) throw StorageBusy(StorageBusyReason.dataless, [heldBack]);
  final keptName = '$name$keptMarker${DateTime.now().microsecondsSinceEpoch}-${_counter++}';
  try {
    if (await writeNewAttachmentFile(File('${dir.path}$sep$keptName'), bytes, hash)) return keptName;
  } on StorageBusy catch (e) {
    // No copy was kept: the caller reports that, and nothing is written another way.
    debugPrint('The folder is busy; not keeping a good copy of $name: $e');
  } on FileSystemException catch (e) {
    debugPrint('Keeping a good copy of $name failed: $e');
  }
  return null;
}

/// Puts a kept copy back when the attachment [fileName] is missing from [dir]
/// but a `<fileName>.damaged-…` or `<fileName>.kept-…` file now holds
/// [hash] at [size] bytes (for instance an in-place writer that was
/// mid-write when the file was set aside, and finished). The copy is moved
/// with [publishForAnswer], never over anything. Returns whether one was put
/// back.
Future<bool> restoreKeptCopy(
  Directory dir,
  String fileName,
  String hash,
  int size, {
  List<String>? notDownloaded,
}) async {
  final sep = Platform.pathSeparator;
  final target = '${dir.path}$sep$fileName';
  try {
    if (FileSystemEntity.typeSync(target, followLinks: false) != FileSystemEntityType.notFound) return false;
    if (!await dir.exists()) return false;
    await for (final e in dir.list(followLinks: false)) {
      final n = _baseName(e.path);
      if (e is! File || !n.startsWith('$fileName.')) continue;
      final rest = n.substring(fileName.length);
      if (!rest.startsWith(damagedMarker) && !rest.startsWith(keptMarker)) continue;
      if (rest.endsWith('.tmp')) continue;
      final c = await checkAttachmentFile(e, hash, size);
      if (c.notDownloaded) {
        notDownloaded?.add(e.path); // not used while it is not here
        continue;
      }
      // Unknown: something is at the name now, and the caller reads it.
      if (c.state == AttachmentState.ok && await publishForAnswer(e, target) != PublishAnswer.taken) {
        return FileSystemEntity.typeSync(target, followLinks: false) != FileSystemEntityType.notFound;
      }
    }
  } on StorageBusy catch (e) {
    debugPrint('The folder is busy; not looking for a kept copy of $fileName: $e');
  } on FileSystemException catch (e) {
    debugPrint('Looking for a kept copy of $fileName failed: $e');
  }
  return false;
}

final RegExp _hashName = RegExp(r'^([0-9a-f]{64})(\.[a-z0-9]+)?$');
String _baseName(String path) => path.split(RegExp(r'[\\/]')).last;

int _counter = 0;

/// Replaces the publish in tests (for instance to throw as a volume
/// without hard links does).
@visibleForTesting
Future<bool> Function(File tmp, String target)? attachmentPublishHook;

/// Runs in [copyAttachmentFile] after the copy was published at [target] and
/// before the target and the source are checked. For tests.
@visibleForTesting
Future<void> Function(File src, String target)? attachmentAfterPublishHook;

/// Runs after a target was found missing and before the copy is published. For
/// tests.
@visibleForTesting
Future<void> Function(String target)? attachmentBeforePublishHook;

const _chunk = 64 * 1024;

/// Whether [name], in an attachments folder, is a temp of landing kept files:
/// `.noted-land-<sha256>-<16 hex>.landing.tmp`, or the `<name>.landing.tmp` of
/// earlier versions. Such a file is no attachment, and the name says nothing
/// about who wrote it: it is left alone, never deleted for its name.
bool isLandingTempName(String name) => name.endsWith('.landing.tmp');

/// The name a file of an attachments folder is copied or landed under, or
/// null when it is not an attachment to take along. The writer's temporary
/// name is `<attachment name>.tmp`. `<hash>.tmp` is also a real attachment (a
/// file called report.tmp), so it keeps its own name, never renamed. Only
/// `<hash>.<ext>.tmp`, which no attachment is called, is an unfinished write:
/// when it holds its hash it lands as `<hash>.<ext>`. Any other `.tmp` is not
/// an attachment.
///
/// An unfinished write that is not downloaded is not read: it is left out, and
/// with [r] its path is added to [AttachmentCopy.notDownloaded].
Future<String?> attachmentNameToTake(File f, String raw, [AttachmentCopy? r]) async {
  // A file a compare-and-delete set aside and never finished with: not an
  // attachment to take along; the sweep puts it back (sweepAttachmentLeftovers).
  if (raw.endsWith(asideSuffix) || raw.endsWith(verifiedSuffix)) return null;
  if (!raw.endsWith('.tmp')) return raw;
  if (isLandingTempName(raw)) return null;
  final stripped = raw.substring(0, raw.length - '.tmp'.length);
  final m = _hashName.firstMatch(stripped);
  if (m != null && m.group(2) != null) {
    try {
      return await contentHashOfStream(await _readStream(f.path)) == m.group(1) ? stripped : null;
    } on StorageBusy catch (e) {
      if (!_isDataless(e)) rethrow;
      r?.notDownloaded.add(f.path);
      return null;
    }
  }
  return _hashName.firstMatch(raw) != null ? raw : null;
}

/// What [copyHeldSync] found at a path.
enum CopyHeld {
  /// A regular file with the expected identity.
  held,

  /// A cloud placeholder: not read, the caller asks for it.
  notDownloaded,

  /// Something else is there: another kind of entry, other length or content.
  changed,

  /// Missing, or it could not be read.
  unreadable,
}

/// Whether the copy at [path] holds [identity] right now: for a check that must
/// not await anything (a `stillRedundant` callback). It never throws and never
/// hydrates a placeholder. Order: the placeholder first (a stub's path may be
/// absent), then the entry (links are not followed), then the length (a changed
/// size is refused without hashing), then the hash.
CopyHeld copyHeldSync(
  String path,
  ContentIdentity identity, {
  required bool Function(String) isPlaceholder,
}) {
  try {
    if (isPlaceholder(path)) return CopyHeld.notDownloaded;
    final type = FileSystemEntity.typeSync(path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return CopyHeld.unreadable;
    if (type != FileSystemEntityType.file) return CopyHeld.changed;
    if (File(path).lengthSync() != identity.length) return CopyHeld.changed;
    try {
      return ContentIdentity.ofFileSync(path) == identity ? CopyHeld.held : CopyHeld.changed;
    } on StorageBusy catch (e) {
      return _isDataless(e) ? CopyHeld.notDownloaded : CopyHeld.unreadable;
    }
  } on Object {
    return CopyHeld.unreadable;
  }
}

bool _placeholderByState(String path) => placeholderState(path) == PlaceholderState.placeholder;

/// Runs just before the final check of a duplicate leftover's delete. For tests.
@visibleForTesting
Future<void> Function(String path)? attachmentLeftoverBeforeFinalCheckHook;

// `<name>.<micros>-<n>.tmp`: the unique temporary and set-aside names.
final RegExp _uniqueTmp = RegExp(r'^(.+)\.\d+-\d+\.tmp$');

/// Puts back what an interrupted write or removal left under a unique
/// temporary name in [dir]: a file that holds its hash goes back to its name
/// if that is free, and a duplicate of a file already there is dropped. Any
/// other leftover stays and is added to [AttachmentCopy.keptAside]. Files that
/// [deleteFileIfMatches] or [replaceIfUnchanged] set aside and never finished
/// with (a crash) are put back first, never over anything: [sweepAsideFiles]
/// does that, and PageStore.scan does not look inside attachments folders.
Future<void> sweepAttachmentLeftovers(
  Directory dir,
  AttachmentCopy r, {
  bool Function(String)? isPlaceholder,
  CoordinationCheck? expect,
}) async {
  final sep = Platform.pathSeparator;
  // The decision to sweep is the caller's (taken before its first await), or is
  // taken here before ours; it rides the aside sweep and the temporary-file pass (t2c).
  final check = expect ?? captureCoordinationCheck([dir.path]);
  if (await dir.exists()) {
    try {
      // What was put back is not a loss; what was kept under another name (a
      // newer file was in the way) or could not be moved is reported.
      for (final p in await sweepAsideFiles(dir, extension: '', expect: check)) {
        if (p.contains('-recovered-') || p.contains('-conflict-')) r.keptAside.add(p);
      }
      await for (final e in dir.list(followLinks: false)) {
        final n = _baseName(e.path);
        if (e is File && (n.endsWith(asideSuffix) || n.endsWith(verifiedSuffix))) r.keptAside.add(e.path);
      }
    } on StorageBusy catch (e) {
      debugPrint('The folder is busy; not sweeping ${dir.path}: $e');
    } on FileSystemException catch (e) {
      debugPrint('Sweeping ${dir.path} failed: $e');
    }
  }
  final found = <File>[];
  await for (final e in dir.list(followLinks: false)) {
    if (e is File && _uniqueTmp.hasMatch(_baseName(e.path))) found.add(e);
  }
  for (final f in found) {
    final base = _uniqueTmp.firstMatch(_baseName(f.path))!.group(1)!;
    final target = '${dir.path}$sep$base';
    try {
      final hm = _hashName.firstMatch(base);
      final complete = hm != null && await contentHashOfStream(await _readStream(f.path)) == hm.group(1);
      if (complete) {
        if (FileSystemEntity.typeSync(target, followLinks: false) == FileSystemEntityType.notFound) {
          // Only a stub stands at the target: it is taken, and not ours to read.
          if (hasStub(target)) {
            r.notDownloaded.add(target);
            continue;
          }
          final answer = await publishForAnswer(f, target, expect: check);
          if (answer == PublishAnswer.landed) continue;
          // Gone from here without an answer: it is at the target, or was.
          if (answer == PublishAnswer.unknown && !await f.exists()) {
            r.keptAside.add(target);
            continue;
          }
        }
        if (FileSystemEntity.typeSync(target, followLinks: false) == FileSystemEntityType.file &&
            await sameContent(f, File(target))) {
          // A duplicate of what is there: deleted only while it still holds
          // what the target holds.
          // The target is checked again, synchronously, right before the unlink.
          final id = await ContentIdentity.ofFile(target);
          final del = await deleteFileIfMatches(
            f.path,
            identity: id,
            expect: check,
            beforeFinalCheck: attachmentLeftoverBeforeFinalCheckHook,
            stillRedundant: () => copyHeldSync(target, id, isPlaceholder: isPlaceholder ?? _placeholderByState) == CopyHeld.held,
          );
          if (del.deleted || del.outcome == DeleteOutcome.absent) continue;
        }
      }
    } on StorageBusy catch (e) {
      if (_isDataless(e)) {
        // The leftover or its target is not downloaded: neither is read, and the
        // caller asks for it.
        r.notDownloaded.addAll(e.paths);
        continue;
      }
      // Left where it is, and reported below; no other way of putting it back.
      debugPrint('The folder is busy; leaving the leftover ${f.path}: $e');
    } on FileSystemException catch (e) {
      debugPrint('Checking the leftover ${f.path} failed: $e');
    }
    r.keptAside.add(f.path);
  }
}

Future<Uint8List> _readFully(RandomAccessFile f) async {
  final out = BytesBuilder(copy: false);
  var got = 0;
  while (got < _chunk) {
    final part = await f.read(_chunk - got);
    if (part.isEmpty) break;
    out.add(part);
    got += part.length;
  }
  return out.takeBytes();
}

/// Whether the two files hold the same bytes, compared in fixed-size chunks.
///
/// A file that is not downloaded is not read: this throws a [StorageBusy]
/// (`dataless`) naming it.
Future<bool> sameContent(File a, File b) async {
  final ra = await _openStored(a.path);
  try {
    final rb = await _openStored(b.path);
    try {
      if (await ra.length() != await rb.length()) return false;
      while (true) {
        final x = await _readFully(ra);
        final y = await _readFully(rb);
        if (x.isEmpty && y.isEmpty) return true;
        if (!listEquals(x, y)) return false;
      }
    } finally {
      await rb.close();
    }
  } finally {
    await ra.close();
  }
}

/// Where a put-back of a set-aside folder stands (see [putBackEnd]).
enum PutBackEnd {
  /// At least one file remains, and each has a same-named target with the same
  /// bytes: the put-back is finished, only duplicates stay.
  done,

  /// Every remaining file has a target that was read and differs (a damaged one
  /// only when the source was read and is damaged too): nothing the
  /// put-back can do changes that until a file changes.
  differing,

  /// Something is still owed or could not be told now: a target that is
  /// missing, not downloaded, still changing or unreadable, a source that is
  /// not downloaded, a leftover temporary or set-aside file, or a link. A retry
  /// may end it with no file changing.
  retry,

  /// No file remains.
  empty,
}

/// Counts the calls of [putBackEnd]. For tests.
@visibleForTesting
int putBackEndChecks = 0;

/// Compares what remains of the set-aside folder [from] with the folder [to] it
/// is put back into (the end state of a put-back that copied and kept its
/// sources, or met targets that already hold the same bytes). Files only are
/// compared, in the same relative place. A hash name is the same when the target
/// hashes to it ([checkAttachmentFile]); any other name when the bytes are equal
/// ([sameContent]). Any throw, and any file or target that is not downloaded
/// ([isPlaceholder] adds the caller's own test), answers [PutBackEnd.retry].
Future<PutBackEnd> putBackEnd(Directory from, Directory to, {bool Function(String path)? isPlaceholder}) async {
  putBackEndChecks++;
  final files = <File>[];
  try {
    for (final e in from.listSync(recursive: true, followLinks: false)) {
      final t = FileSystemEntity.typeSync(e.path, followLinks: false);
      if (t == FileSystemEntityType.file) {
        files.add(File(e.path));
      } else if (t == FileSystemEntityType.link) {
        return PutBackEnd.retry;
      }
    }
  } on FileSystemException {
    return PutBackEnd.retry;
  }
  if (files.isEmpty) return PutBackEnd.empty;
  var differing = false;
  for (final f in files) {
    final name = _baseName(f.path);
    if (name.endsWith(asideSuffix) || name.endsWith(verifiedSuffix) || _uniqueTmp.hasMatch(name)) return PutBackEnd.retry;
    final target = '${to.path}${f.path.substring(from.path.length)}';
    try {
      if (notDownloaded(f.path) || (isPlaceholder?.call(f.path) ?? false)) return PutBackEnd.retry;
      final type = FileSystemEntity.typeSync(target, followLinks: false);
      if (type == FileSystemEntityType.notFound) return PutBackEnd.retry;
      if (type != FileSystemEntityType.file) {
        differing = true; // a folder or link where the file belongs
        continue;
      }
      if (notDownloaded(target) || (isPlaceholder?.call(target) ?? false)) return PutBackEnd.retry;
      final hash = attachmentNameHash(name);
      if (hash != null) {
        final c = await checkAttachmentFile(File(target), hash, 0);
        if (c.state == AttachmentState.ok) continue;
        if (c.state == AttachmentState.damaged) {
          // A put-back repairs a damaged target when the source holds its hash, so this is a
          // verified difference only once the source was read and does not: a source that
          // can't be read now (locked, not downloadable), or one that is still changing, or a
          // refused move aside, is still owed.
          final s = await checkAttachmentFile(f, hash, 0);
          if (s.state == AttachmentState.damaged) {
            differing = true;
            continue;
          }
          return PutBackEnd.retry;
        }
        return PutBackEnd.retry; // still changing, or not readable now
      }
      if (await sameContent(f, File(target))) continue;
      differing = true;
    } on Object {
      return PutBackEnd.retry;
    }
  }
  return differing ? PutBackEnd.differing : PutBackEnd.done;
}

/// Copies the files of [from] into [to] (made if needed) without ever
/// replacing a file that is not provably a broken copy. Each file is streamed
/// to a unique temporary name in [to] and published with [publishExclusive];
/// where the volume can't do that (no hard links), the target is created
/// exclusively and filled instead. The target is then compared with the
/// source, in chunks. A file already at the target is trusted only if its
/// bytes equal the source's; if it is named by its content hash and does not
/// hold that hash (a partial or damaged copy) it is moved aside as
/// `<name>.damaged-<12 hex>` and the verified copy takes its name (see
/// [AttachmentCopy.damagedKept]); one that is still changing stays
/// ([AttachmentCopy.stillChanging]); anything else (different bytes, a link, a
/// folder) stays as it is and is reported in [AttachmentCopy.differing]. Names are taken as [attachmentNameToTake] says
/// (a `<hash>.tmp` attachment keeps its name; an unfinished `<hash>.<ext>.tmp`
/// lands as `<hash>.<ext>`). Leftover unique temporary names in the source are
/// put back or reported (see [AttachmentCopy.keptAside]).
///
/// With [sweepSource] false the leftovers in [from] are not put back or
/// reported: a source that is only read (a pull-only folder) is never written.
///
/// [sourceCheck] is the caller's own decision about the source folder, when [expect] (the
/// destination's) does not cover it: the source sweep rides it, never [expect] alone.
Future<void> copyAttachmentTree(
  Directory from,
  Directory to,
  AttachmentCopy r, {
  bool sweepSource = true,
  CoordinationCheck? expect,
  CoordinationCheck? sourceCheck,
}) async {
  // The sweep's decision, taken before the source's existence is awaited (t2c).
  // It covers the destination too, and rides every destination write below (t2c, round 2).
  final check = expect ?? captureCoordinationCheck([from.path, to.path]);
  // What a rollback of this copy rests on: the caller's decision, or the destination's alone (a
  // source released later does not stop removing what was made in an unaffected destination).
  r.check ??= expect ?? captureCoordinationCheck([to.path]);
  if (!await from.exists()) return;
  r.sourceExisted = true;
  if (sweepSource) await sweepAttachmentLeftovers(from, r, expect: sourceCheck ?? check);
  if (!await to.exists()) {
    await createFolderCoordinated(to, expect: check);
    r.created.add(to.path);
  }
  final sep = Platform.pathSeparator;
  await for (final e in from.list()) {
    final raw = _baseName(e.path);
    if (e is Directory) {
      await copyAttachmentTree(e, Directory('${to.path}$sep$raw'), r, sweepSource: sweepSource, expect: check, sourceCheck: sourceCheck);
      continue;
    }
    if (e is! File) continue;
    // A stub stands for a file that is not here: it is asked for, never copied
    // as a file.
    final stands = stubTargetName(raw);
    if (stands != null && stands != '.' && stands != '..' && !stands.contains(RegExp(r'[\\/]'))) {
      r.notDownloaded.add('${from.path}$sep$stands');
      continue;
    }
    final name = await attachmentNameToTake(e, raw, r);
    if (name == null) continue;
    await copyAttachmentFile(e, '${to.path}$sep$name', name, r, expect: check);
  }
}

/// Copies one file to [target], the per-file path of [copyAttachmentTree]: what
/// is at the target is checked (a damaged hash-named file is kept as
/// `.damaged-<12 hex>`), the copy is published exclusively and verified. The
/// outcome is in [r].
Future<void> copyAttachmentFile(
  File src,
  String target,
  String name,
  AttachmentCopy r, {
  bool settleOnce = false,
  CoordinationCheck? expect,
}) async {
  final type = FileSystemEntity.typeSync(target, followLinks: false);
  if (type != FileSystemEntityType.notFound) {
    await _settleExisting(src, target, name, type, r, settleOnce: settleOnce, expect: expect);
    return;
  }
  // Only a stub stands at the target: the file is there, not downloaded.
  if (hasStub(target)) {
    r.notDownloaded.add(target);
    return;
  }
  final tmp = File('$target.${DateTime.now().microsecondsSinceEpoch}-${_counter++}.tmp');
  try {
    try {
      await _streamCopy(src, tmp);
    } on StorageBusy catch (e) {
      // The source is not downloaded: nothing was copied, and the caller asks.
      if (!_isDataless(e)) rethrow;
      r.notDownloaded.add(src.path);
      return;
    }
    final written = await tmp.length();
    final writtenHash = await contentHashOfStream(tmp.openRead());
    if (attachmentBeforePublishHook != null) await attachmentBeforePublishHook!(target);
    if ((await _publishDetailed(tmp, target, expect: expect)).published) {
      final published = ContentIdentity(written, writtenHash);
      r.created.add(target);
      r.createdIdentity[target] = published;
      r.createdFrom[target] = src.path;
      await attachmentAfterPublishHook?.call(src, target);
      void notOurs() {
        r.created.remove(target);
        r.createdIdentity.remove(target);
        r.createdFrom.remove(target);
      }

      // What is at the target now: only the published bytes are ours.
      final ContentIdentity atTarget;
      try {
        atTarget = await ContentIdentity.ofFile(target);
      } on StorageBusy catch (e) {
        if (!_isDataless(e)) rethrow;
        // Evicted since it was copied: what was published stays in `created`, for
        // the caller's rollback, and is not counted as verified.
        r.notDownloaded.addAll(e.paths);
        return;
      }
      if (atTarget != published) {
        // Somebody replaced it: not ours to delete, and not trusted.
        notOurs();
        r.differing.add(target);
        throw FileSystemException('The copy of $name was replaced while it was copied; it is kept', target);
      }
      ContentIdentity? atSource;
      try {
        atSource = await ContentIdentity.ofFile(src.path);
      } on StorageBusy catch (e) {
        if (!_isDataless(e)) rethrow;
        r.notDownloaded.addAll(e.paths);
        return;
      } on FileSystemException {
        atSource = null; // unreadable: the copy is kept with it
      }
      if (atSource != published) {
        // The published bytes may be the only good copy: not deleted here, and
        // no rollback deletes them. The source is not touched.
        notOurs();
        r.sourceChanged.add(CopiedFile(src, File(target)));
        final hash = attachmentNameHash(name);
        if (hash != null && hash != writtenHash) r.differing.add(target); // not what its name says
        // The copy may hold the only good bytes (a kept file rewritten after the
        // publish): it is called removable only when it doesn't match its name.
        throw FileSystemException(
          'The original of "$name" changed while it was copied; both are kept'
          '${r.differing.contains(target) ? ' (the copy is damaged and can be deleted)' : ''}',
          src.path,
        );
      }
      r.verified.add(CopiedFile(src, File(target)));
      return;
    }
  } finally {
    try {
      if (await tmp.exists()) await tmp.delete();
    } on FileSystemException {
      // Only a leftover with this move's own name.
    }
  }
  // A file appeared at the target while this ran.
  await _settleExisting(
    src,
    target,
    name,
    FileSystemEntity.typeSync(target, followLinks: false),
    r,
    settleOnce: settleOnce,
    expect: expect,
  );
}

/// Writes the attachment [bytes], or what the file [from] holds, to a new
/// temporary file beside [target], and reads it back: it holds [hash], or this
/// throws a [FileSystemException] and leaves no file. No single step may take
/// longer than [stall] (a [TimeoutException]; the file goes once that step
/// ends), and [stop] ends it between two parts. After a failure [onOver] is
/// called once nothing of it runs any more. No folder lock is needed.
Future<File> writeAttachmentTemp(
  String target,
  String hash, {
  File? from,
  Uint8List? bytes,
  required Duration stall,
  required bool Function() stop,
  void Function()? onOver,
}) async {
  final tmp = File('$target.${DateTime.now().microsecondsSinceEpoch}-${_counter++}.tmp');
  Future<void> last = Future<void>.value(); // the step that may still run
  Future<T> step<T>(Future<T> f) {
    last = f.then<void>((_) {}, onError: (Object _) {});
    return f.timeout(stall);
  }

  RandomAccessFile? out;
  StreamIterator<List<int>>? parts;
  // The source, open and not read yet: nothing else would close it, also when
  // its opening answers only after this has given up.
  Stream<List<int>>? unread;
  try {
    final source = bytes != null ? Stream.value(bytes) : await step(_readStream(from!.path).then((s) => unread = s));
    attachmentBeforeCreateHook?.call(tmp.path);
    final o = await step(tmp.open(mode: FileMode.write).then((f) => out = f));
    unread = null;
    parts = StreamIterator(source);
    while (await step(parts.moveNext())) {
      if (stop()) throw FileSystemException('The copy was stopped', target);
      await step(o.writeFrom(parts.current));
    }
    await step(o.flush());
    await step(o.close());
    out = null;
    parts = StreamIterator(tmp.openRead().map((p) => p));
    final read = StreamController<List<int>>();
    final found = contentHashOfStream(read.stream);
    try {
      while (await step(parts.moveNext())) {
        read.add(parts.current);
      }
    } finally {
      unawaited(read.close());
    }
    if (await found != hash) throw FileSystemException('The file does not hold what its name says', from?.path ?? target);
    return tmp;
  } on Object {
    final p = parts;
    unawaited(last.then<void>((_) async {
      try {
        await p?.cancel();
        await unread?.listen(null).cancel(); // closes its file
        await out?.close();
      } on Object {
        // Closed already, or gone with its drive.
      }
      await dropAttachmentTemp(tmp);
      onOver?.call();
    }));
    rethrow;
  }
}

/// Removes [tmp], a file of [writeAttachmentTemp] that was not published.
Future<void> dropAttachmentTemp(File tmp) async {
  try {
    if (await tmp.exists()) await tmp.delete();
  } on FileSystemException {
    // Left: a later sweep of the folder finds it.
  }
}

/// Publishes [tmp], a file of [writeAttachmentTemp], as [target], never over
/// anything, and removes it. [wrong] is what a stable file at [target] was found
/// to hold instead of what its name says: that is kept aside first (see
/// [setAsideDamaged]), and [onKept] hears it at the end, also of a publish that
/// failed. To be run as one turn at the folder. Whether it landed.
Future<bool> publishAttachmentTemp(
  File tmp,
  String target, {
  ContentIdentity? wrong,
  required void Function(DamagedKept kept) onKept,
  required CoordinationCheck? expect,
}) async {
  DamagedKept? kept;
  try {
    if (attachmentBeforePublishHook != null) await attachmentBeforePublishHook!(target);
    if (wrong != null) {
      if (expect != null && !expect.holds()) return false;
      final base = _baseName(target);
      final res = await setAsideDamaged(File(target), wrong, expect: expect);
      final aside = res.name ?? (res.leftAt != base ? res.leftAt : null);
      if (aside == null) return false;
      kept = DamagedKept(
        folder: tmp.parent.path,
        name: base,
        aside: aside,
        incomplete: wrong.length < await tmp.length(),
        unsure: res.name == null,
      );
    }
    final landed = await publishAttachment(tmp, target, expect: expect);
    kept?.replaced = landed;
    return landed;
  } finally {
    if (kept != null) onKept(kept);
    await dropAttachmentTemp(tmp);
  }
}

/// Settles a file already at [target]. Nothing there is ever replaced: bytes
/// that fail the hash in their name are moved aside as `.damaged-<12 hex>`
/// (see [setAsideDamaged]) and the verified copy is published exclusively.
/// With [settleOnce] (the call after a set-aside, or after a publish was
/// refused) it never sets anything aside again.
Future<void> _settleExisting(
  File src,
  String target,
  String name,
  FileSystemEntityType type,
  AttachmentCopy r, {
  bool settleOnce = false,
  CoordinationCheck? expect,
}) async {
  if (type != FileSystemEntityType.file) {
    r.differing.add(target); // a link or a folder is never trusted
    return;
  }
  final t = File(target);
  try {
    if (await sameContent(src, t)) {
      r.verified.add(CopiedFile(src, t));
      return;
    }
  } on StorageBusy catch (e) {
    if (!_isDataless(e)) rethrow;
    // The source or the target is not downloaded: neither is read.
    r.notDownloaded.addAll(e.paths);
    return;
  } on FileSystemException {
    // An error reading the source is the move's own failure: it propagates.
    final RandomAccessFile probe;
    try {
      probe = await _openStored(src.path);
    } on StorageBusy catch (e) {
      if (!_isDataless(e)) rethrow;
      r.notDownloaded.addAll(e.paths);
      return;
    }
    try {
      await probe.read(1);
    } finally {
      await probe.close();
    }
    // The target could not be read: a file that is being written or is
    // locked. Left alone; the source stays.
    r.stillChanging.add(target);
    return;
  }
  final hash = attachmentNameHash(name);
  if (hash == null || settleOnce) {
    r.differing.add(target);
    return;
  }
  // Only when the source provably holds the hash in the name is the target
  // judged against it; otherwise both are kept.
  final String srcHash;
  try {
    srcHash = await contentHashOfStream(await _readStream(src.path));
  } on StorageBusy catch (e) {
    if (!_isDataless(e)) rethrow;
    r.notDownloaded.addAll(e.paths);
    return;
  }
  if (srcHash != hash) {
    r.differing.add(target);
    return;
  }
  // Size 0: a short file is not "syncing" for being short; only a change across
  // the read, or a read error, is.
  final check = await checkAttachmentFile(t, hash, 0);
  final found = check.found;
  if (check.notDownloaded) {
    r.notDownloaded.add(target);
    return;
  }
  if (check.state == AttachmentState.syncing) {
    r.stillChanging.add(target);
    return;
  }
  if (check.state != AttachmentState.damaged || found == null) {
    r.differing.add(target);
    return;
  }
  // Stable, and not the source's bytes: incomplete (shorter) or damaged. The
  // old bytes are kept under their own name; the good copy then takes the name.
  final incomplete = found.length < await src.length();
  final verifiedBefore = r.verified.length; // an earlier copy into this target must not count
  final res = await setAsideDamaged(t, found, expect: expect);
  final base = _baseName(target);
  final kept = res.name ?? (res.leftAt != base ? res.leftAt : null);
  final entry = kept == null
      ? null
      : DamagedKept(folder: t.parent.path, name: base, aside: kept, incomplete: incomplete, unsure: res.name == null);
  if (entry != null) r.damagedKept.add(entry);
  final now = FileSystemEntity.typeSync(target, followLinks: false);
  if (now == FileSystemEntityType.notFound) {
    await copyAttachmentFile(src, target, name, r, settleOnce: true, expect: expect);
  } else {
    // Nothing was set aside (the file changed and was put back, or the move was
    // refused), or something arrived since: one more look, never another set-aside.
    await _settleExisting(src, target, name, now, r, settleOnce: true, expect: expect);
  }
  // Only reached when nothing threw: the good copy counts as in place when the
  // target was verified.
  if (entry != null) entry.replaced = r.verified.skip(verifiedBefore).any((c) => c.target.path == target);
}

/// Writes [src] to [dst] chunk by chunk and flushes it to disk.
Future<void> _streamCopy(File src, File dst) async {
  final out = await dst.open(mode: FileMode.write);
  try {
    await for (final chunk in await _readStream(src.path)) {
      await out.writeFrom(chunk);
    }
    await out.flush();
  } finally {
    await out.close();
  }
}

/// Publishes [tmp] as [target], never over anything: a hard link (or the
/// platform's exclusive move), and where the volume has no hard links the
/// target is created exclusively and filled from [tmp], which is then left
/// where it is (the caller removes it). Returns false when something else is at
/// [target], also when [tmp] may have been there before it: the caller judges
/// the file there by its content, and never publishes again under another name.
Future<bool> publishAttachment(File tmp, String target, {CoordinationCheck? expect}) async =>
    (await _publishDetailed(tmp, target, expect: expect)).published;

typedef _Published = ({bool published, bool copied});

// [expect], the caller's coordination check (t2c): a no is a [StorageBusy] with
// nothing written, on every path below, the hook's included.
Future<_Published> _publishDetailed(File tmp, String target, {CoordinationCheck? expect}) async {
  attachmentBeforeCreateHook?.call(target);
  if (expect != null && !expect.holds()) {
    throw StorageBusy(StorageBusyReason.coordination, [target], 'The folder\'s coordination changed');
  }
  try {
    final hook = attachmentPublishHook;
    return (
      published: hook != null
          ? await hook(tmp, target)
          : switch (await publishForAnswer(tmp, target, expect: expect)) {
              PublishAnswer.landed => true,
              PublishAnswer.taken => false,
              PublishAnswer.unknown =>
                FileSystemEntity.typeSync(target, followLinks: false) == FileSystemEntityType.notFound
                    ? throw PublicationUnconfirmed(target)
                    : false,
            },
      copied: false,
    );
  } on PublicationUnconfirmed {
    // Nothing is seen there: a failure, and never filled in by the way below.
    throw FileSystemException('The file may have been written', target);
  } on StorageBusy {
    // The folder refused the call: nothing was written, and a refusal is not a
    // volume without hard links, so the create-and-fill below never runs on it
    // (C2).
    rethrow;
  } on FileSystemException {
    // A volume without hard links (exFAT/FAT, some SMB and FUSE mounts,
    // Android shared storage): create the target exclusively and fill it. It
    // is never replaced, and the caller compares it afterwards. On Windows the
    // publish does not depend on hard links, so a failure there (a refused
    // name, a locked file) is the caller's.
    if (Platform.isWindows && attachmentPublishHook == null) rethrow;
    return (published: await _createExclusive(tmp, target, expect: expect), copied: true);
  }
}

Future<bool> _createExclusive(File tmp, String target, {CoordinationCheck? expect}) async {
  final f = File(target);
  // The exclusive create and the fill are one coordinated write on the file's
  // folder (N4); the rollback is a primitive's own call, so it runs outside.
  final folder = CoordinatedWrite([CoordinationIntent(f.parent.path, CoordinationKind.write)]);
  var created = false;
  var written = 0;
  RandomAccessFile? out;
  try {
    return await coordinated<bool>(folder, () async {
      try {
        await f.create(exclusive: true);
      } on FileSystemException {
        if (FileSystemEntity.typeSync(target, followLinks: false) != FileSystemEntityType.notFound) {
          return false;
        }
        rethrow;
      }
      created = true;
      // Written through the file just created, appending after a check that it
      // is still empty, so anything somebody else puts there is never truncated.
      final o = out = await f.open(mode: FileMode.writeOnlyAppend);
      if (await o.length() != 0) {
        await o.close();
        out = null;
        return false; // not ours
      }
      await for (final chunk in tmp.openRead()) {
        // No further write once the registration this call rests on is gone: the
        // partial file stays where it is (t2c).
        if (expect != null && !expect.holds()) {
          throw StorageBusy(StorageBusyReason.coordination, [target], 'The folder\'s coordination changed');
        }
        await o.writeFrom(chunk);
        written += chunk.length;
      }
      await o.flush();
      return true;
    }, expect: expect);
  } on StorageBusy {
    // A refusal is never a failure to fall back from (C2). Nothing ran, so
    // there is nothing to roll back.
    rethrow;
  } catch (_) {
    await out?.close();
    out = null;
    if (created) {
      try {
        // Ours only while it still holds exactly the bytes written so far (their
        // size and hash), checked at the moment of deleting.
        final prefix = written == 0
            ? ContentIdentity(0, contentHash(Uint8List(0)))
            : ContentIdentity(written, await contentHashOfStream(tmp.openRead(0, written)));
        await deleteFileIfMatches(target, identity: prefix, expect: expect);
      } on StorageBusy {
        // Left for the caller's verification to reject.
      } on FileSystemException {
        // Left for the caller's verification to reject.
      }
    }
    rethrow;
  } finally {
    await out?.close();
  }
}

/// Runs in [removeCreatedDetailed] before each file of the rollback is looked at
/// (the awaits between two deletes). For tests.
@visibleForTesting
Future<void> Function(String path)? attachmentBeforeRemoveHook;

/// Why a rollback kept a copy.
enum RetainReason {
  /// The source no longer holds the copy's bytes.
  sourceChanged,

  /// The source is a placeholder (not downloaded): nothing was read.
  sourceNotDownloaded,

  /// The source is missing or could not be read.
  sourceUnreadable,

  /// The copy itself changed since it was published.
  targetChanged,

  /// The checked delete failed (an error, a busy folder): nothing is known.
  uncertain,

  /// The caller's own check refused (for instance another template copy or a
  /// binder that changed): kept, not looked at further.
  blocked,

  /// The coordination the copy ran under is gone (its folder was released, or
  /// registered again): nothing is removed.
  coordination,
}

/// A copy a rollback kept (see [removeCreated]).
class RetainedCopy {
  const RetainedCopy(this.path, this.source, this.reason);

  /// The copy's path.
  final String path;

  /// The source it was copied from, when known.
  final String? source;

  final RetainReason reason;

  /// The folder that holds the copy.
  String get folder {
    final i = path.lastIndexOf(RegExp(r'[\\/]'));
    return i < 0 ? '.' : path.substring(0, i);
  }
}

/// What a rollback did: [complete] when everything it made is gone.
class RemoveResult {
  const RemoveResult(this.complete, this.retained);

  final bool complete;
  final List<RetainedCopy> retained;
}

/// [removeCreatedDetailed] reduced to whether everything was removed. The
/// copies it kept are in [AttachmentCopy.retained].
Future<bool> removeCreated(AttachmentCopy? copy, {bool Function(String)? isPlaceholder, bool Function()? allow, CoordinationCheck? expect}) async =>
    (await removeCreatedDetailed(copy, isPlaceholder: isPlaceholder, allow: allow, expect: expect)).complete;

/// Removes what [copyAttachmentTree] recorded in `created`: the files, then
/// the folders it made (deepest first), each only if it is empty by then.
/// A file goes only while it still holds the content identity it was published
/// with ([AttachmentCopy.createdIdentity]) and only while its source still
/// holds those bytes ([AttachmentCopy.createdFrom]), both checked at the moment
/// of deleting; one that changed since, or whose source did, is kept (0124): the
/// copy may be the only good one. The source is never written. [isPlaceholder]
/// says whether a source is a cloud placeholder (default: the platform's state).
/// [allow] is the caller's own synchronous check, asked just before each unlink
/// with the source check; a false keeps the file ([RetainReason.blocked]).
/// [expect] is the caller's coordination check: it rides every unlink and folder
/// removal, and a no keeps what is left (t2c).
/// What was kept is in [RemoveResult.retained] and [AttachmentCopy.retained].
Future<RemoveResult> removeCreatedDetailed(
  AttachmentCopy? copy, {
  bool Function(String)? isPlaceholder,
  bool Function()? allow,
  CoordinationCheck? expect,
}) async {
  if (copy == null) return const RemoveResult(true, []);
  // No check of the caller's: the one the copy ran under, never a fresh one.
  expect ??= copy.check;
  var all = true;
  copy.retained.clear();
  for (final p in copy.created.reversed) {
    try {
      final type = FileSystemEntity.typeSync(p, followLinks: false);
      if (type == FileSystemEntityType.notFound) continue;
      if (type == FileSystemEntityType.file) {
        final identity = copy.createdIdentity[p];
        final src = copy.createdFrom[p];
        if (identity == null) {
          all = false;
          copy.retained.add(RetainedCopy(p, src, RetainReason.targetChanged));
          debugPrint('Keeping $p: what it held when it was published is not known');
          continue;
        }
        CopyHeld? last; // this file's own last look at its source
        var blocked = false;
        await attachmentBeforeRemoveHook?.call(p);
        final DeleteResult res;
        try {
          res = await deleteFileIfMatches(
            p,
            identity: identity,
            expect: expect,
            stillRedundant: () {
              if (allow != null && !allow()) {
                blocked = true;
                return false;
              }
              last = src == null
                  ? CopyHeld.unreadable
                  : copyHeldSync(src, identity, isPlaceholder: isPlaceholder ?? _placeholderByState);
              return last == CopyHeld.held;
            },
          );
        } on Object catch (e) {
          // Nothing is known about it now: kept, and reported.
          all = false;
          final refused = e is StorageBusy && e.reason == StorageBusyReason.coordination;
          copy.retained.add(RetainedCopy(p, src, refused ? RetainReason.coordination : RetainReason.uncertain));
          debugPrint('Removing $p failed: $e');
          continue;
        }
        if (!res.deleted && res.outcome != DeleteOutcome.absent) {
          all = false;
          // A file set aside and kept under another name (`changedKept`) is where it is now.
          copy.retained.add(
            RetainedCopy(res.keptPath ?? p, src, switch (last) {
              CopyHeld.changed => RetainReason.sourceChanged,
              CopyHeld.notDownloaded => RetainReason.sourceNotDownloaded,
              CopyHeld.unreadable => RetainReason.sourceUnreadable,
              _ when blocked => RetainReason.blocked,
              _ => RetainReason.targetChanged,
            }),
          );
          debugPrint('Keeping $p: it, or its source, changed after it was copied');
        } else {
          // The good copy is gone again: what was kept aside is all that is left there.
          for (final k in copy.damagedKept) {
            if (k.path == p) k.replaced = false;
          }
        }
      } else {
        await removeFolderCoordinated(Directory(p), expect: expect);
      }
    } on Object catch (e) {
      all = false;
      debugPrint('Removing $p failed: $e');
    }
  }
  return RemoveResult(all, List.unmodifiable(copy.retained));
}
