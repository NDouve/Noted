// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Sharing a binder as a `.zip` (design t6 §3): the binder set is listed by
// metadata, Noted's own files are copied each in a short gated job on the
// binder folder's lock, attachments are read outside it, and one metadata-only
// job checks that the listing and every stamp are what was captured, for up to
// three rounds. The zip is built in the app's temp folder; nothing is written
// to or removed from the binder folder.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'package:noted_core/noted_core.dart';

import '../attachment_copy.dart' show isLandingTempName, removeFolderCoordinated;
import '../held_titles.dart' show pageIdIn;
import '../notebook.dart';
import 'binder_set.dart';
import 'zip_extract.dart' show createNewFile;
import 'zip_check.dart' show BinderZipException, binderBytesWithoutProposals, checkBinderKeys, checkEntryName, checkNameTwins, checkNameUtf8, zipRefused;
import 'zip_writer.dart';

/// "Some of this binder's files are still downloading…" (Apple) or "Make
/// these files available on this device first." (elsewhere).
String get binderZipDownloadingMessage => appleMode()
    ? "Some of this binder's files are still downloading. Save it again once they're here."
    : 'Make these files available on this device first.';

/// A test seam: the placeholder state of a path, used on every platform when
/// set (production checks it on Windows only, with [placeholderState]).
@visibleForTesting
PlaceholderState Function(String path)? debugZipPlaceholderState;

/// A test seam: names (below the top folder) checked as if the binder held
/// them, for the ones the test's file system can't hold (case twins on
/// Windows, a file that is also a folder, names Windows refuses).
@visibleForTesting
List<String> Function()? debugZipExtraEntries;

const String binderZipTooLargeMessage = 'This binder is too large to save as a .zip.';
const String binderZipUnsavedMessage = "Some edits in this binder aren't saved yet. Nothing was saved.";
const String binderZipUnreadableMessage = "A folder of this binder can't be read. Nothing was saved.";
const String binderZipKeptChangingMessage = 'This binder kept changing. Try again.';

/// The file [name] can't be told from the page a typed title waits for.
String binderZipUnknownPageMessage(String name) =>
    '"$name" can\'t be read, and may be the page a title you typed waits for. '
    "Wait until it's complete, or move it out of the binder's folder, then try again. Nothing was saved.";

/// A zip a share made, in the app's temp folder, with the identity it was
/// written with.
final class BinderZipMade {
  const BinderZipMade(this.path, this.identity, this.workDir, {this.ownsDir = true, this.leftOut = const []});

  /// The binder-file copies left out of the zip because they can't be read
  /// as a binder (a proposal in one could not be taken out), by name.
  final List<String> leftOut;

  final String path;
  final ContentIdentity identity;
  final Directory workDir;

  /// Whether the share made [workDir] (and removes it once empty).
  final bool ownsDir;

  /// Removes the zip through `deleteFileIfMatches(identity:)`, then its
  /// folder if it is empty.
  Future<void> remove() async {
    try {
      await deleteFileIfMatches(path, identity: identity);
    } on StorageBusy {
      // Kept; the OS clears its temp folder.
    } on FileSystemException {
      // Kept; the OS clears its temp folder.
    }
    if (ownsDir) await _removeEmpty(workDir);
  }
}

Future<void> _removeEmpty(Directory d) async {
  try {
    if (d.existsSync() && d.listSync().isEmpty) await removeFolderCoordinated(d);
  } on StorageBusy {
    // Left for the OS.
  } on FileSystemException {
    // Left for the OS.
  }
}

// What the listing found: each file of the binder set by its path below the
// binder folder, with its stamp.
final class _Listing {
  _Listing(this.files, this.notDownloaded, this.unreadable, this.twice);

  // Keys that two listed paths made (the zip would hold the name twice).
  final List<String> twice;

  final Map<String, ({List<String> rel, String path, FileStamp stamp})> files;
  final List<String> notDownloaded;

  // Folders of the set whose listing failed (t1-walk): refused, never asked for.
  final List<String> unreadable;
}

final class _Captured {
  _Captured(this.rel, this.stamp, this.record);

  final List<String> rel;
  final FileStamp stamp;
  final ZipRecord record;
}

// One copy of one of Noted's own files into the app's temp folder.
typedef _Copy = ({ZipAddState state, FileStamp? stamp, ContentIdentity? identity, String? error});

Future<_Copy> _copyOwn(String src, String dst, int fileLimit) async {
  final before = zipStampOf(src);
  if (before == null) return (state: ZipAddState.missing, stamp: null, identity: null, error: null);
  if (before.size > fileLimit) return (state: ZipAddState.tooLarge, stamp: null, identity: null, error: null);
  final Stream<List<int>> stream;
  switch (await openStoredRead(src)) {
    case StoredOpened(:final value):
      stream = value;
    case StoredRefused(result: StoredMissing()):
      return (state: ZipAddState.missing, stamp: null, identity: null, error: null);
    case StoredRefused(result: StoredNotDownloaded()):
      return (state: ZipAddState.notDownloaded, stamp: null, identity: null, error: null);
    case StoredRefused(result: StoredFailed(:final error)):
      return (state: ZipAddState.failed, stamp: null, identity: null, error: error.message);
    case StoredRefused():
      return (state: ZipAddState.failed, stamp: null, identity: null, error: null);
  }
  File(dst).createSync(exclusive: true);
  final raf = File(dst).openSync(mode: FileMode.append);
  final chunks = StreamController<List<int>>(sync: true);
  final hash = contentHashOfStream(chunks.stream);
  var length = 0;
  try {
    await for (final c in stream) {
      raf.writeFromSync(c);
      chunks.add(c);
      length += c.length;
    }
    raf.flushSync();
  } on FileSystemException catch (e) {
    // What reached the copy: each chunk is hashed only after its write, so
    // the identity is of the bytes written so far, and the copy is removed
    // against it.
    unawaited(chunks.close());
    raf.closeSync();
    final written = ContentIdentity(length, await hash);
    return (state: ZipAddState.failed, stamp: null, identity: written, error: e.message);
  }
  raf.closeSync();
  unawaited(chunks.close());
  final identity = ContentIdentity(length, await hash);
  final after = zipStampOf(src);
  return (state: after == before ? ZipAddState.added : ZipAddState.changed, stamp: before, identity: identity, error: null);
}

/// One share of the binder at [binderPath] into a zip in the app's temp
/// folder, with its files under the top folder [topName].
class BinderZipShare {
  BinderZipShare(
    this.notebook,
    this.binderPath, {
    required this.topName,
    String? zipName,
    this.rounds = 3,
    this.workDir,
    this.beforeOwnRead,
    this.afterCapture,
    this.beforePageCheck,
    this.readPause,
    this.archiveLimit = BinderZipLimits.archiveBytes,
  }) : zipName = zipName ?? '$topName.zip';

  final Notebook notebook;
  final String binderPath;
  final String topName;

  /// The name the notice of a failed share gives (the target's name).
  final String zipName;
  final int rounds;

  /// The largest zip, all of it (1 GiB); lower in tests.
  final int archiveLimit;

  /// Where the zip is built; null makes a fresh folder in the app's temp
  /// folder.
  final Directory? workDir;

  /// Test seams: inside the read job of each of Noted's own files, before it
  /// is copied; after each round's capture, before its check; inside the read job
  /// that looks which page a file is; a pause while an attachment is held open.
  final Future<void> Function(List<String> rel)? beforeOwnRead;
  final Future<void> Function(int round)? afterCapture;
  final Future<void> Function(String name)? beforePageCheck;
  final ZipReadPause? readPause;

  final String _sep = Platform.pathSeparator;
  final Map<String, _Captured> _captured = {};
  final List<CreatedLocal> _locals = [];
  // The copies of the binder file left out, with the stamp each had.
  final Map<String, FileStamp> _leftOut = {};
  late Directory _work;
  late String _zip;

  // The identity of [_zip] as this share last wrote it, recorded in the
  // isolate that wrote it; null until this share has created it. Every removal
  // of the zip checks against this, never against what is there then.
  ContentIdentity? _zipIdentity;
  int _end = 0;
  bool _dead = false;
  int _deadBytes = 0;
  int _copies = 0;

  /// The rounds the last [run] took (for tests).
  int roundsTaken = 0;

  /// Builds the zip. Throws a [BinderZipException] with the notice when it
  /// can't; nothing it made is left then.
  Future<BinderZipMade> run() async {
    assert(Notebook.binderZipJobKind == null, 'a share started inside a binder .zip job');
    try {
      return await _run();
    } on BinderZipException {
      rethrow;
    } on FileSystemException catch (e) {
      // StorageBusy too: a failed share always says so.
      debugPrint('Saving $zipName failed: $e');
      throw BinderZipException("Couldn't save $zipName. Nothing was saved.");
    }
  }

  Future<BinderZipMade> _run() async {
    _work = workDir ?? await Directory.systemTemp.createTemp('noted-binder-zip-');
    _zip = '${_work.path}${_sep}binder.zip';
    try {
      File(_zip).createSync(exclusive: true);
      _zipIdentity = ContentIdentity.ofBytes(const []);
      if (notebook.binderHasUnsavedEdits(binderPath)) throw const BinderZipException(binderZipUnsavedMessage);
      var listing = _listOrRefuse(_list());
      var toRead = listing.files.keys.toList();
      for (var round = 1; ; round++) {
        roundsTaken = round;
        await _capture(listing, toRead);
        await afterCapture?.call(round);
        final _Listing now;
        try {
          now = await notebook.binderZipJob(binderPath, () async {
            // Edits not on disk (a failed save) refuse it here too; memory only.
            return notebook.binderHasUnsavedEdits(binderPath) ? null : _list();
          }, metadataOnly: true) ?? (throw const BinderZipException(binderZipUnsavedMessage));
        } on NotebookException catch (e) {
          throw BinderZipException(e.message);
        }
        _listOrRefuse(now);
        final changed = <String>[];
        for (final e in now.files.entries) {
          final c = _captured[e.key];
          if (c == null && _leftOut[e.key] == e.value.stamp) continue;
          if (c == null || c.stamp != e.value.stamp) changed.add(e.key);
        }
        final removed = [for (final k in _captured.keys) if (!now.files.containsKey(k)) k];
        if (changed.isEmpty && removed.isEmpty) {
          changed.addAll(await _checkWaitingPages(now));
          if (changed.isEmpty) break;
        }
        if (round >= rounds) throw const BinderZipException(binderZipKeptChangingMessage);
        for (final k in [...removed, ...changed]) {
          final gone = _captured.remove(k);
          if (gone != null) {
            _dead = true;
            _deadBytes += gone.record.end - gone.record.offset;
          }
        }
        listing = now;
        toRead = changed;
      }
      return await _assemble();
    } on Object {
      await _discard();
      rethrow;
    }
  }

  // Refuses while a page file in [l] is one a title waits for, which was thought gone, by what
  // is in it (never by its name), or can't be told not to be. Each file Noted doesn't know as
  // it is now is read in a job of its own. The keys of those that changed since [l].
  Future<List<String>> _checkWaitingPages(_Listing l) async {
    final pages = notebook.titlesWaitFor(binderPath);
    final changed = <String>[];
    if (pages.isEmpty) return changed;
    for (final MapEntry(key: k, value: f) in l.files.entries) {
      if (f.rel.length != 1 || binderSetTop(f.rel.single, folder: false) != BinderSetTop.page) continue;
      var id = notebook.pageReadAs(f.path, f.stamp);
      if (id == null) {
        try {
          id = await notebook.binderZipJob(binderPath, () async {
            await beforePageCheck?.call(f.rel.single);
            final id = await pageIdIn(f.path);
            if (zipStampOf(f.path) != f.stamp) changed.add(k);
            return id;
          }, metadataOnly: false);
        } on NotebookException catch (e) {
          throw BinderZipException(e.message);
        }
      }
      if (changed.lastOrNull == k) continue;
      if (id == null) throw BinderZipException(binderZipUnknownPageMessage(f.rel.single));
      if (pages.contains(id)) throw const BinderZipException(binderZipUnsavedMessage);
    }
    return changed;
  }

  _Listing _listOrRefuse(_Listing l) {
    if (l.notDownloaded.isNotEmpty) {
      for (final p in l.notDownloaded) {
        askSafely(p, notebook.askDownload);
      }
      throw BinderZipException(binderZipDownloadingMessage);
    }
    if (l.unreadable.isNotEmpty) throw const BinderZipException(binderZipUnreadableMessage);
    if (l.files.length > BinderZipLimits.entries) throw const BinderZipException(binderZipTooLargeMessage);
    var total = 0;
    for (final f in l.files.values) {
      if (f.stamp.size > BinderZipLimits.fileBytes) throw const BinderZipException(binderZipTooLargeMessage);
      total += f.stamp.size;
    }
    if (total > BinderZipLimits.totalBytes) throw const BinderZipException(binderZipTooLargeMessage);
    _checkNames(l);
    return l;
  }

  // The open's own per-name checks over every entry this zip would hold, so a
  // name the open refuses is refused here, with the same notice, before
  // anything is read or written.
  void _checkNames(_Listing l) {
    // The open's order: every name's UTF-8 first, then each name by itself,
    // then twins, so the first refusal is the same one.
    final names = [for (final k in [...l.files.keys, ...l.twice, ...?debugZipExtraEntries?.call()]) '$topName/$k'];
    for (final n in names) {
      checkNameUtf8(n);
    }
    final entries = <(String, List<String>, bool)>[];
    for (final n in names) {
      final (:parts, :dir) = checkEntryName(n);
      entries.add((n, parts, dir));
    }
    checkNameTwins(entries);
  }

  // The binder file's copy: no top-level key twice (the open's check).
  void _checkBinderKeys(String copy) {
    final String body;
    try {
      final text = utf8.decode(File(copy).readAsBytesSync());
      body = text.isNotEmpty && text.codeUnitAt(0) == 0xFEFF ? text.substring(1) : text;
      Binder.parse(text);
    } on FormatException {
      throw zipRefused("its binder file can't be read");
    } on BinderFormatException {
      throw zipRefused("its binder file can't be read");
    }
    checkBinderKeys(body);
  }

  // The binder set by name and metadata only (A1, A2): `folderWalk` over the
  // binder folder, whose failed listings count as not downloaded; on Windows
  // each file and folder's placeholder state too. What is outside the set is
  // left alone.
  _Listing _list() {
    final root = binderPath;
    final walk = folderWalk(root);
    final missing = <String>[];
    final unreadable = <String>[];
    List<String> relOf(String path) {
      final rest = path.length > root.length ? path.substring(root.length + 1) : '';
      return rest.isEmpty ? const [] : rest.split(RegExp(r'[\\/]'));
    }

    // A landing temp in an attachments folder is neither shared nor waited for.
    // For a file or a stub: a folder may be named so and hold attachments.
    bool landingTemp(List<String> rel) =>
        rel.length > 1 &&
        binderSetTop(rel.first, folder: true) == BinderSetTop.assets &&
        isLandingTempName(stubTargetName(rel.last) ?? rel.last);

    for (final p in walk.notDownloaded) {
      final rel = relOf(p);
      if (!walk.folders.contains(p) && landingTemp(rel)) continue;
      if (rel.isEmpty || folderInBinderSet(rel) || inBinderSet(rel) || inBinderSet([...rel.take(rel.length - 1), stubTargetName(rel.last) ?? rel.last])) {
        (walk.unreadable.contains(p) ? unreadable : missing).add(p);
      }
    }
    final files = <String, ({List<String> rel, String path, FileStamp stamp})>{};
    final folders = <String>{root};
    final twice = <String>[];
    for (final p in walk.files) {
      final rel = relOf(p);
      if (!inBinderSet(rel) || landingTemp(rel)) continue;
      final stamp = zipStampOf(p);
      if (stamp == null) continue; // gone since the walk: the check sees it
      final key = rel.join('/');
      // Two paths with one key (a name with a backslash on Linux or macOS
      // next to a real subfolder): the zip would hold the name twice.
      if (files.containsKey(key)) twice.add(key);
      files[key] = (rel: rel, path: p, stamp: stamp);
      for (var i = 1; i < rel.length; i++) {
        folders.add('$root$_sep${rel.take(i).join(_sep)}');
      }
    }
    final state = debugZipPlaceholderState ?? (Platform.isWindows ? placeholderState : null);
    if (state != null) {
      for (final p in [...folders, for (final f in files.values) f.path]) {
        if (state(p) != PlaceholderState.notPlaceholder) missing.add(p);
      }
    }
    return _Listing(files, missing, unreadable, twice);
  }

  // One round's capture of [keys] (in [listing]): Noted's own files each in a
  // read job, copied locally, then zipped; attachments zipped from where they
  // are, outside the lock.
  Future<void> _capture(_Listing listing, List<String> keys) async {
    final own = <String>[];
    final attachments = <ZipSource>[];
    for (final k in keys) {
      final f = listing.files[k]!;
      if (isNotedOwnFile(f.rel)) {
        own.add(k);
      } else {
        attachments.add(ZipSource('$topName/$k', f.path, deflate: _deflates(k)));
      }
    }
    final copied = <ZipSource>[];
    final stamps = <String, FileStamp>{};
    for (final k in own) {
      final f = listing.files[k]!;
      final c = await _copyOwnLocked(f.rel, f.path);
      switch (c.state) {
        case ZipAddState.added:
          stamps[k] = c.stamp!;
          if (c.local == null) {
            _leftOut[k] = c.stamp!;
          } else {
            _leftOut.remove(k);
            copied.add(ZipSource('$topName/$k', c.local!, deflate: _deflates(k)));
          }
        case ZipAddState.missing || ZipAddState.changed:
          break; // the check sees it and the next round reads it again
        case ZipAddState.notDownloaded:
          askSafely(f.path, notebook.askDownload);
          throw BinderZipException(binderZipDownloadingMessage);
        case ZipAddState.tooLarge:
          throw const BinderZipException(binderZipTooLargeMessage);
        case ZipAddState.failed:
          throw BinderZipException("Couldn't read $k. Nothing was saved.");
      }
    }
    // The zip is hashed once, after the round's last append.
    await _append(copied, stamps, hash: attachments.isEmpty);
    await _removeLocals();
    await _append(attachments, null, hash: true);
  }

  static bool _deflates(String k) => k.endsWith(PageStore.extension) || k.endsWith('.json');

  Future<({ZipAddState state, FileStamp? stamp, String? local})> _copyOwnLocked(List<String> rel, String src) async {
    for (var attempt = 0; attempt < 3; attempt++) {
      final dst = '${_work.path}$_sep${_copies++}.copy';
      final _Copy c;
      try {
        c = await notebook.binderZipJob(binderPath, () async {
          await beforeOwnRead?.call(rel);
          // Nothing not downloaded is read, and nothing is asked for in here.
          if (notDownloaded(src)) {
            return (state: ZipAddState.notDownloaded, stamp: null, identity: null, error: null);
          }
          return _copyOwnInIsolate(src, dst);
        }, metadataOnly: false);
      } on NotebookException catch (e) {
        throw BinderZipException(e.message);
      }
      final id = c.identity;
      if (id != null) _locals.add(CreatedLocal(dst, id));
      if (c.state == ZipAddState.changed) continue;
      if (c.state == ZipAddState.added && rel.length == 1 && rel.single == binderFileName) _checkBinderKeys(dst);
      if (c.state == ZipAddState.added && rel.length == 1 && (rel.single == binderFileName || isBinderFileCopyName(rel.single))) {
        final kept = await _withoutProposals(dst, id!);
        return (state: c.state, stamp: c.stamp, local: kept);
      }
      return (state: c.state, stamp: c.stamp, local: c.state == ZipAddState.added ? dst : null);
    }
    return (state: ZipAddState.changed, stamp: null, local: null);
  }

  // The local copy [dst] of the binder file or one of its copies, written again
  // without its `trackerProposals` (a new local, the old one removed against
  // its identity): its path, or null when the copy can't be read as a binder
  // and is left out. Everything else in it keeps its bytes.
  Future<String?> _withoutProposals(String dst, ContentIdentity old) async {
    final read = readStoredSync(dst);
    if (read is! StoredBytes) throw const BinderZipException("Couldn't read a copy of the binder file. Nothing was saved.");
    final bytes = read.bytes;
    final out = binderBytesWithoutProposals(bytes);
    if (out != null && identical(out, bytes)) return dst;
    final next = out == null ? null : '${_work.path}$_sep${_copies++}.copy';
    if (next != null) {
      createNewFile(next, out!, (id) {
        _locals.removeWhere((l) => l.path == next);
        _locals.add(CreatedLocal(next, id));
      });
    }
    _locals.removeWhere((l) => l.path == dst);
    try {
      await deleteFileIfMatches(dst, identity: old);
    } on StorageBusy {
      _locals.add(CreatedLocal(dst, old));
    } on FileSystemException {
      _locals.add(CreatedLocal(dst, old));
    }
    return next;
  }

  // A round's appends: only the last records the zip's identity ([hash]); an
  // earlier one leaves the recorded identity stale until then, so a failure in
  // between keeps the temp zip rather than removing it unchecked.
  Future<void> _append(List<ZipSource> sources, Map<String, FileStamp>? stamps, {required bool hash}) async {
    if (sources.isEmpty) return;
    final zip = _zip;
    final at = _end;
    final pause = readPause;
    final top = topName;
    final r = await appendZipEntriesInIsolate(
      zip,
      at,
      sources,
      fileLimit: BinderZipLimits.fileBytes,
      // Dead bytes (entries read again, or gone) go at the compaction: they
      // don't count here. The finished zip is checked exactly.
      archiveLimit: archiveLimit + _deadBytes,
      centralBytes: [for (final c in _captured.values) zipCentralBytes(c.record.name)].fold(0, (a, b) => a + b),
      pause: pause,
      hash: hash,
    );
    _end = r.end;
    final id = r.identity;
    if (id != null) _zipIdentity = id;
    if (r.overArchive) throw const BinderZipException(binderZipTooLargeMessage);
    for (final a in r.added) {
      final k = a.source.name.substring(top.length + 1);
      switch (a.state) {
        case ZipAddState.added:
          // An own file's stamp is its source's, taken in its read job.
          _captured[k] = _Captured(k.split('/'), stamps?[k] ?? a.stamp!, a.record!);
        case ZipAddState.missing || ZipAddState.changed:
          break;
        case ZipAddState.notDownloaded:
          throw BinderZipException(binderZipDownloadingMessage);
        case ZipAddState.tooLarge:
          throw const BinderZipException(binderZipTooLargeMessage);
        case ZipAddState.failed:
          throw BinderZipException("Couldn't read $k. Nothing was saved.");
      }
    }
  }

  Future<void> _removeLocals() async {
    for (final l in _locals) {
      try {
        await deleteFileIfMatches(l.path, identity: l.identity);
      } on StorageBusy {
        // Kept in the temp folder.
      } on FileSystemException {
        // Kept in the temp folder.
      }
    }
    _locals.clear();
  }

  // The zip's central directory; dead entries (read again, or gone) are
  // compacted away first.
  Future<BinderZipMade> _assemble() async {
    var zip = _zip;
    var records = [for (final c in _captured.values) c.record]..sort((a, b) => a.offset.compareTo(b.offset));
    var end = _end;
    if (_dead) {
      final from = zip;
      final to = '${_work.path}${_sep}binder-1.zip';
      final live = records;
      final old = _zipIdentity!;
      final c = await compactZipInIsolate(from, to, live);
      records = c.records;
      zip = _zip = to;
      _zipIdentity = c.identity;
      await _removeOwn(from, old);
      end = records.isEmpty ? 0 : records.last.end;
    }
    final at = end;
    final list = records;
    final path = zip;
    final identity = _zipIdentity = await finishZipInIsolate(path, at, list);
    // The finished archive, central directory and end record included.
    if (identity.length > archiveLimit) throw const BinderZipException(binderZipTooLargeMessage);
    return BinderZipMade(zip, identity, _work, ownsDir: workDir == null, leftOut: [for (final k in _leftOut.keys) k]);
  }

  // Removes a zip this share built and no longer needs, against the identity
  // recorded when it was last written.
  static Future<void> _removeOwn(String path, ContentIdentity identity) async {
    try {
      await deleteFileIfMatches(path, identity: identity);
    } on StorageBusy {
      // Kept in the temp folder.
    } on FileSystemException {
      // Kept in the temp folder.
    }
  }

  Future<void> _discard() async {
    await _removeLocals();
    final id = _zipIdentity;
    if (id != null) await _removeOwn(_zip, id);
    if (workDir == null) await _removeEmpty(_work);
  }
}

/// A file a share made in the app's temp folder, with the identity it was
/// written with.
final class CreatedLocal {
  const CreatedLocal(this.path, this.identity);

  final String path;
  final ContentIdentity identity;
}

Future<_Copy> _copyOwnInIsolate(String src, String dst) =>
    Isolate.run(() => _copyOwn(src, dst, BinderZipLimits.fileBytes));
