// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// ignore_for_file: prefer_initializing_formals

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'attachment_copy.dart';
import 'device_storage.dart';
import 'working_copies.dart';

/// Asks the user for files (only images when [imagesOnly]).
typedef FilePicker = Future<List<IncomingFile>> Function({required bool imagesOnly});

/// Opens a file with the system's default app.
typedef FileOpener = Future<void> Function(File file);

// A damaged copy kept beside its file, and which of the two folders it is in.
typedef _Aside = ({String? name, bool recovery});

final RegExp _reservedDeviceName = RegExp(r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])(\..*)?$', caseSensitive: false);

// Path and reserved characters, control characters, and those that reorder or
// hide text.
final RegExp _unsafeInName = RegExp(r'[\\/:*?"<>|\x00-\x1f\x7f\u200b-\u200f\u202a-\u202e\u2066-\u2069]');

// Longer names could take a working copy's path past what other Windows apps
// open; the bytes are a file system's limit elsewhere.
const int _maxOpenName = 90, _maxOpenNameBytes = 200;

/// The name of the working copy a file is opened from: [name] with path,
/// reserved and control characters replaced, and shortened before its extension
/// when it is long. A name that would still be a dot name, a Windows device name
/// (CON, NUL, COM1, ... with or without an extension), or end in a dot or space
/// falls back to `file.<extension>`.
String safeOpenFileName(String name) {
  var safe = name.replaceAll(_unsafeInName, '_');
  if (safe.length > _maxOpenName || utf8.encode(safe).length > _maxOpenNameBytes) {
    final ext = normalizedExtension(name);
    final end = ext.isEmpty ? '' : '.$ext';
    // Without its own extension the shortened name could end in another one.
    var base = ext.isEmpty ? safe.replaceAll('.', '_') : safe.substring(0, safe.length - end.length);
    while (base.length + end.length > _maxOpenName || utf8.encode(base).length + end.length > _maxOpenNameBytes) {
      base = String.fromCharCodes(base.runes.take(base.runes.length - 1));
    }
    safe = '$base$end';
  }
  if (safe.isEmpty ||
      safe == '.' ||
      safe == '..' ||
      safe.endsWith('.') ||
      safe.endsWith(' ') ||
      _reservedDeviceName.hasMatch(safe)) {
    final ext = normalizedExtension(name);
    return ext.isEmpty ? 'file' : 'file.$ext';
  }
  return safe;
}

/// The name an earlier version (before working copies) opened a file from:
/// that version's rule exactly, so its files are found. Exports build their
/// names on it too (`safeExportFileName`), so it must not change. A new working
/// copy gets its name from [safeOpenFileName] instead.
String legacyOpenFileName(String name) {
  final safe = name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
  if (safe.isEmpty ||
      safe == '.' ||
      safe == '..' ||
      safe.endsWith('.') ||
      safe.endsWith(' ') ||
      _reservedDeviceName.hasMatch(safe)) {
    final ext = normalizedExtension(name);
    return ext.isEmpty ? 'file' : 'file.$ext';
  }
  return safe;
}

/// The notice shown when a file that is not downloaded yet is opened.
const String downloadingOpenNotice = "This file is still downloading. Open it again once it's here.";

/// The notice shown when no working copy could be made for another app.
const String openCopyFailedNotice =
    "This file can't be opened: a copy for the other app could not be saved on this device.";

/// The notice shown where files can't be handed to another app (yet).
const String openNotOnDeviceNotice = "Files can't be opened in another app on this device.";

/// The notice shown when the system could not open a working copy.
const String openLaunchFailedNotice = 'No app opened this file. The file in the page is unchanged.';

/// The notice shown when a file an earlier version opened may hold an edit.
String legacyOpenNotice(String name, String path) {
  // All of it, without characters that could reorder it.
  String shown(String s) => cleanNameForDisplay(s, maxLength: 1 << 20);
  return 'An earlier edit of "${shown(name)}" may be in "${shown(path)}". Noted left it there.';
}

/// The notice shown when a file too large to embed goes to the folder.
const String overLimitNotice =
    'Files over 5 MB are kept in the folder beside the page, not in the page file.';

/// The open page's images and files: its assets folder,
/// `<page id>.assets/` beside the page file, as an [AttachmentStore].
///
/// A file that can't be written there because the folder is away (0064) is
/// kept in [recoveryDirectory] instead, under `<page id>.assets/`, and read
/// from there until the notebook moves it into place with the recovered
/// page.
class PageAttachments extends ChangeNotifier
    implements PageFolderAttachmentStore, DownloadingAttachmentStore, WorkingCopyStore {
  PageAttachments({
    required this.pageFolder,
    required this.pageId,
    required AttachmentStorage Function() storage,
    required this.cacheDirectory,
    this.recoveryDirectory,
    this.onNotice,
    this.picker,
    this.opener,
    this.workingCopies,
    bool watch = true,
    this.readOnly = false,
    bool Function()? readOnlyNow,
    this.folderAway,
    this.mutate,
    this.requestDownload,
    this.findElsewhere,
    this.onStored,
    this.driveAnswers,
    this.driveSilent,
    this.onKept,
    DateTime Function()? clock,
  }) : _storage = storage,
       _watch = watch,
       _readOnlyNow = readOnlyNow,
       _clock = clock ?? DateTime.now {
    _startWatching();
    if (requestDownload != null) unawaited(_scan());
  }

  /// The page is in a pull-only location: reading writes nothing. A missing
  /// file isn't looked for among kept copies, a damaged one is shown as
  /// damaged and not set aside, and nothing is stored.
  final bool readOnly;

  // Whether the page's folder can't be written now, read at each use (a
  // binder folder can be held after the store is made); [readOnly] when not
  // given.
  final bool Function()? _readOnlyNow;

  bool get _ro => _readOnlyNow?.call() ?? readOnly;

  /// Whether the page's folder is away now, read at each look for a file: while it
  /// is, only the recovery folder is looked in, so a drive that doesn't answer is
  /// never asked. Null: never away. For a store that only reads.
  final bool Function()? folderAway;

  /// Runs one change of the assets folder (a single store helper call) as its
  /// own turn at the page's folder, where the notebook checks its binder file
  /// first. Null: the change runs directly.
  final Future<T> Function<T>(Future<T> Function() job)? mutate;

  // [job], a single helper call that changes [d], as its own [mutate] turn
  // when [d] is the assets folder; read-only is checked again inside it.
  Future<T> _mutateIn<T>(Directory d, Future<T> Function() job) async {
    final m = mutate;
    if (m == null || d.path != folder.path) return job();
    Object? jobError;
    try {
      return await m(() async {
        if (_ro) throw _Refused('This page is read-only', pageFolder.path);
        try {
          return await job();
        } on Object catch (e) {
          jobError = e;
          rethrow;
        }
      });
    } on _Refused {
      rethrow;
    } on Object catch (e) {
      if (identical(e, jobError)) rethrow;
      // Refused at the folder's turn (its binder file changed): nothing changed.
      // In its own words ("This folder now holds another binder…").
      throw _Refused(_messageOf(e) ?? 'This page is read-only', pageFolder.path);
    }
  }

  /// Looks for the file of this name, missing from [folder] or not whole there,
  /// where another file of the page may have it, and copies it into [folder].
  /// Whether it did.
  final Future<bool> Function(String fileName)? findElsewhere;

  /// Hears each file that was stored for a box, with its bytes: the page that
  /// names it is not saved yet. [atName] is the stamp of the file in the page's
  /// folder that was found or written with them under that name; null when they
  /// went beside what has it or to the recovery folder.
  final void Function(String fileName, Uint8List bytes, {required FileStamp? atName})? onStored;

  /// Asks whether the drive of [pageFolder] answers in time, before a call that blocks
  /// there (0316). After a no, whoever gave this calls [filesChanged] once it does.
  /// Null: not asked.
  final Future<bool> Function()? driveAnswers;

  /// Whether that drive is known not to answer now, for what can't wait for the question.
  final bool Function()? driveSilent;

  /// Hears that a file went to the recovery folder as the drive didn't answer: whoever
  /// gave this lands it once it does.
  final void Function()? onKept;

  // Whether the files in [d] may be looked at now.
  Future<bool> _reaches(Directory d) async => d.path != folder.path || (await driveAnswers?.call() ?? true);

  /// The folder that holds the page file.
  final Directory pageFolder;
  final String pageId;
  final AttachmentStorage Function() _storage;
  final bool _watch;

  @override
  final Directory cacheDirectory;

  /// The recovery store's folder (0070), or null for none.
  final Directory? recoveryDirectory;

  final void Function(String message)? onNotice;
  final FilePicker? picker;
  final FileOpener? opener;

  /// The copies other apps get (never a stored file). Null: files can't be
  /// opened.
  final WorkingCopies? workingCopies;

  // Files of an earlier version already reported while this page is open.
  final Set<String> _legacyReported = {};

  StreamSubscription<FileSystemEvent>? _watcher;
  bool _disposed = false;

  // Damaged files already reported while this page is open (by path), so a
  // damaged file whose aside name is taken is said once, not at every read.
  final Set<String> _damagedReported = {};

  // The damaged copy the last check that found a file moved aside, by the name
  // of that file.
  final Map<String, _Aside> _setAside = {};

  /// The assets folder.
  Directory get folder => Directory('${pageFolder.path}${Platform.pathSeparator}${assetsFolderName(pageId)}');

  /// Where files are kept while the folder can't be written.
  Directory? get recoveryFolder {
    final r = recoveryDirectory;
    return r == null ? null : Directory('${r.path}${Platform.pathSeparator}${assetsFolderName(pageId)}');
  }

  // Joins [fileName] onto [d]. Callers that take a name from a box check it
  // with [isAttachmentFileName] first; this refuses any other name, so none can
  // reach a path outside the folder.
  File _in(Directory d, String fileName) {
    if (!isAttachmentFileName(fileName)) throw ArgumentError.value(fileName, 'fileName', 'not an attachment name');
    return File('${d.path}${Platform.pathSeparator}$fileName');
  }

  @override
  AttachmentStorage get storage => _storage();

  @override
  Listenable get changes => this;

  /// Something changed in or around the assets folder (the notebook's
  /// folder watcher saw it): tell the boxes, and watch the folder if it has
  /// just appeared.
  void filesChanged() {
    if (_disposed) return;
    _startWatching();
    if (requestDownload != null) unawaited(_scan());
    notifyListeners();
  }

  // --- Files that are not downloaded (R5.5, 0190) ------------------------------

  /// Asks the system to download the file at a path (null: no platform to ask,
  /// as on Windows, where only a stub can be dataless).
  final DownloadAsk? requestDownload;
  final DateTime Function() _clock;

  /// How often a name that is still not here is asked for again.
  static const Duration askEvery = Duration(seconds: 30);

  // What the last scan (and the checks since) found not downloaded, by name in
  // the assets folder.
  final Map<String, _Download> _downloads = {};
  // Names whose files are known to be on this device (the last scan's listing,
  // and what single checks found since), so `download` makes no call for them.
  final Set<String> _seen = {};
  Future<void>? _scanning;
  bool _scanQueued = false;

  /// Lists the assets folder again and asks for what is not downloaded (a scan
  /// runs at construction and on each [filesChanged]; the notebook calls this at
  /// each change event of the open page). One runs at a time, with at most one
  /// queued behind it.
  void rescan() {
    if (_disposed) return;
    unawaited(_scan());
  }

  /// Completes when no scan is running or queued (tests).
  @visibleForTesting
  Future<void> get scanIdle async {
    while (_scanning != null) {
      await _scanning;
    }
  }

  Future<void> _scan() {
    if (requestDownload == null || _disposed) return Future<void>.value();
    if (_scanning != null) {
      _scanQueued = true;
      return _scanning!;
    }
    final done = () async {
      try {
        do {
          _scanQueued = false;
          await Future<void>.delayed(Duration.zero);
          if (_disposed) return;
          final answers = await _reaches(folder);
          if (_disposed) return;
          if (answers) _scanOnce(); // else what was known stays
        } while (_scanQueued && !_disposed);
      } finally {
        _scanning = null;
      }
    }();
    _scanning = done;
    return done;
  }

  // The names that stand for something in the assets folder: a hash name, a
  // kept or damaged copy, a temporary file.
  static bool _isOurName(String n) =>
      isAttachmentFileName(n) || n.contains(keptMarker) || isDamagedCopyName(n) || n.endsWith('.tmp');

  static final RegExp _sep = RegExp(r'[\\/]');

  void _scanOnce() {
    // Metadata only: the scan reads nothing. A folder that is not downloaded is
    // asked for and not entered.
    final walk = folderWalk(folder.path);
    final prefix = '${folder.path}${Platform.pathSeparator}';
    String rel(String p) => p.startsWith(prefix) ? p.substring(prefix.length).replaceAll(r'\', '/') : p;
    final stubTargets = <String>{
      for (final s in walk.stubs)
        '${s.substring(0, s.lastIndexOf(_sep))}${Platform.pathSeparator}'
            '${stubTargetName(s.substring(s.lastIndexOf(_sep) + 1))}',
    };
    final found = <String, String>{}; // name -> path to ask for
    for (final p in walk.notDownloaded) {
      final base = p.substring(p.lastIndexOf(_sep) + 1);
      if (stubTargets.contains(p) && !_isOurName(base)) continue; // N8
      if (isLandingTempName(base) && !walk.folders.contains(p)) continue;
      found[rel(p)] = p;
    }
    _seen
      ..clear()
      ..addAll([for (final p in walk.files) if (!isLandingTempName(p)) rel(p)]);
    var changed = false;
    // Each scan replaces what was known: a name that is gone is dropped.
    for (final k in _downloads.keys.toList()) {
      if (!found.containsKey(k)) {
        _downloads.remove(k);
        changed = true;
      }
    }
    final now = _clock();
    for (final e in found.entries) {
      var d = _downloads[e.key];
      if (d == null) {
        d = _downloads[e.key] = _Download();
        changed = true;
      }
      final asked = d.asked;
      if (asked == null || now.difference(asked) >= askEvery) _ask(e.key, e.value, d);
    }
    if (changed) notifyListeners();
  }

  // Asks for [path]; [d] is its entry. The answer decides the state: a message
  // is a refusal ("failed"), nothing is a request the system took.
  void _ask(String name, String path, _Download d) {
    final ask = requestDownload;
    if (ask == null) return;
    d.asked = _clock();
    unawaited(
      Future<String?>.sync(() => ask(path)).then<void>(
        (message) => _answered(name, d, message),
        onError: (Object e) => _answered(name, d, '$e'),
      ),
    );
  }

  void _answered(String name, _Download d, String? message) {
    if (_disposed || !identical(_downloads[name], d)) return;
    final failed = message != null;
    if (d.failed == failed && d.error == message) return;
    d.failed = failed;
    d.error = message;
    notifyListeners();
  }

  // A not-downloaded file met by a read or a check: recorded (and asked for) like
  // one the scan found.
  void _meet(String name, String path) {
    if (requestDownload == null || _disposed) return;
    _seen.remove(name);
    var d = _downloads[name];
    final fresh = d == null;
    d ??= _downloads[name] = _Download();
    final asked = d.asked;
    if (asked == null || _clock().difference(asked) >= askEvery) _ask(name, path, d);
    if (fresh) scheduleMicrotask(() => _disposed ? null : notifyListeners());
  }

  // [_meet] for a path in the assets folder (or the recovery folder).
  void _meetPath(String path) => _meet(path.substring(path.lastIndexOf(_sep) + 1), path);

  @override
  AttachmentDownload download(String fileName) {
    if (requestDownload == null || _disposed) return AttachmentDownload.onDevice;
    final d = _downloads[fileName];
    if (d != null) return d.failed ? AttachmentDownload.failed : AttachmentDownload.downloading;
    if (_seen.contains(fileName) || !isAttachmentFileName(fileName)) return AttachmentDownload.onDevice;
    // Not known now: asked again once the drive answers.
    if (driveSilent?.call() ?? false) return AttachmentDownload.onDevice;
    // Not seen by a scan: this one file is checked, and asked for in a microtask
    // (never a notification from here).
    final path = _in(folder, fileName).path;
    if (notDownloaded(path)) {
      final d2 = _downloads[fileName] = _Download();
      scheduleMicrotask(() {
        if (_disposed || !identical(_downloads[fileName], d2)) return;
        _ask(fileName, path, d2);
        notifyListeners();
      });
      return AttachmentDownload.downloading;
    }
    _seen.add(fileName);
    return AttachmentDownload.onDevice;
  }

  @override
  String? downloadError(String fileName) => _downloads[fileName]?.error;

  @override
  void retryDownload(String fileName) {
    if (requestDownload == null || _disposed) return;
    final d = _downloads[fileName];
    if (d == null) return;
    d.failed = false;
    d.error = null;
    _ask(fileName, _in(folder, fileName).path, d);
    notifyListeners();
  }

  bool _watchAsked = false;

  void _startWatching() {
    if (!_watch || _watcher != null || _disposed || _watchAsked) return;
    final ask = driveAnswers;
    if (ask == null) return _watchNow();
    _watchAsked = true;
    unawaited(
      ask().then((answers) {
        _watchAsked = false;
        if (answers) _watchNow();
      }),
    );
  }

  void _watchNow() {
    if (_watcher != null || _disposed) return;
    final f = folder;
    if (!f.existsSync()) return;
    try {
      _watcher = f.watch().listen(
        (_) => filesChanged(),
        onError: (Object e) => _stopWatching(),
        onDone: _stopWatching,
      );
    } on FileSystemException catch (e) {
      debugPrint('Watching ${f.path} failed: $e');
    }
  }

  void _stopWatching() {
    unawaited(_watcher?.cancel());
    _watcher = null;
  }

  @override
  Future<StoredAttachment> put(
    Uint8List bytes, {
    required String extension,
    AttachmentStorage? storage,
  }) => _put(bytes, extension, storage, allowRecovery: true);

  @override
  Future<StoredAttachment> putInPageFolder(
    Uint8List bytes, {
    required String extension,
    AttachmentStorage? storage,
  }) => _put(bytes, extension, storage, allowRecovery: false);

  Future<StoredAttachment> _put(
    Uint8List bytes,
    String extension,
    AttachmentStorage? storage, {
    required bool allowRecovery,
  }) async {
    // A page that was moved or deleted closed its store first: a late write
    // must not recreate the assets folder at the old place.
    if (_disposed) throw FileSystemException('The page is closed', pageFolder.path);
    if (_ro) throw FileSystemException('This page is read-only', pageFolder.path);
    final hash = contentHash(bytes);
    final name = attachmentFileName(hash, extension);
    final want = storage ?? this.storage;
    if (want == AttachmentStorage.embedded) {
      if (canEmbed(bytes)) {
        return StoredAttachment(hash: hash, fileName: name, embedded: bytes);
      }
      onNotice?.call(overLimitNotice);
    }
    await _write(name, hash, bytes, allowRecovery: allowRecovery);
    return StoredAttachment(hash: hash, fileName: name, overLimit: want == AttachmentStorage.embedded);
  }

  // Writes [name] (the file for [bytes], whose hash is [hash]) into the assets
  // folder, atomically and never over anything, or (with [allowRecovery]) into
  // the recovery folder if the page's folder is away or can't be written and
  // nothing is under [name] there. A file already under that name is trusted
  // only if it holds [hash]: a damaged one is kept aside (see
  // [setAsideDamaged]) and the good bytes are written under the name, so both
  // copies stay. When the existing file can't be replaced (it is shorter than
  // [bytes], still changing, a link, or could not be set aside), the good
  // bytes are kept beside it under `<name>.kept-<n>` and the user is told;
  // nothing is ever overwritten. When no copy could be stored, this throws:
  // it never returns for a copy it didn't make.
  Future<void> _write(String name, String hash, Uint8List bytes, {required bool allowRecovery}) async {
    Future<void> keepBeside(Directory d, String why, {bool tellIfNoCopy = false, bool once = false}) async {
      final kept = await _mutateIn(d, () => keepGoodCopy(d, name, bytes));
      // A damaged file that stays (its aside name is taken) is said once per
      // page open.
      final say = !once || _damagedReported.add(_in(d, name).path);
      if (kept == null) {
        // The caller reports the failure; a damaged file that stays is still
        // reported here, with where it is (0132).
        if (tellIfNoCopy && say) notify('A file in this page\'s folder $why, and a good copy could not be saved.');
        throw FileSystemException('A good copy of $name could not be saved: a file in the folder $why', d.path);
      }
      if (say) notify('A file in this page\'s folder $why. A good copy was kept as "$kept" beside it.');
    }

    // A target that is not downloaded (or only its stub) is neither read nor
    // replaced, and no `.kept-` copy or recovery copy stands in for it: the write
    // waits (a refusal, not "no copy"); the file is asked for.
    void refuseNotDownloaded(String path) {
      _meetPath(path);
      throw StorageBusy(StorageBusyReason.dataless, [path]);
    }

    // The stamp of the file at [name] in [d] that holds the good bytes, taken
    // before they were read there or published; null: they are not there.
    Future<FileStamp?> into(Directory d) async {
      final target = _in(d, name);
      if (notDownloaded(target.path)) refuseNotDownloaded(target.path);
      // Made in its own turn too: a held folder gets no assets folder.
      await _mutateIn(d, () => createFolderCoordinated(d));
      String? damagedKeptAs;
      final type = FileSystemEntity.typeSync(target.path, followLinks: false);
      if (type != FileSystemEntityType.notFound) {
        if (type != FileSystemEntityType.file) {
          await keepBeside(d, 'is not a plain file');
          return null;
        }
        final stamp = fileStamp(target.path);
        final c = await checkAttachmentFile(target, hash, bytes.length);
        if (c.state == AttachmentState.ok) return stamp;
        if (c.notDownloaded) refuseNotDownloaded(target.path);
        if (c.state == AttachmentState.syncing) {
          await keepBeside(d, 'is incomplete or still changing');
          return null;
        }
        final r = await _mutateIn(d, () => setAsideDamaged(target, c.found!));
        if (r.name == null) {
          await keepBeside(
            d,
            r.leftAt == name
                ? 'is damaged and could not be set aside (it is at "$name")'
                : 'is damaged and may have been kept as "${r.leftAt}", but the file there now may be another one',
            tellIfNoCopy: true,
            once: true,
          );
          return null;
        }
        damagedKeptAs = r.name;
      }
      // Published without replacing anything (a unique temporary name, so an
      // extensionless write can never clobber a real attachment called
      // `<hash>.tmp`).
      bool wrote;
      FileStamp? stamp;
      try {
        wrote = await _mutateIn(d, () => writeNewAttachmentFile(target, bytes, hash, onStamp: (s) => stamp = s));
      } on StorageBusy {
        if (damagedKeptAs != null) {
          notify('A damaged copy of a file in this page\'s folder was kept as "$damagedKeptAs".');
        }
        rethrow;
      } on FileSystemException {
        if (damagedKeptAs != null) {
          notify('A damaged copy of a file in this page\'s folder was kept as "$damagedKeptAs".');
        }
        rethrow;
      }
      if (wrote) {
        if (damagedKeptAs != null) {
          notify(
            'A damaged copy of a file was found in this page\'s folder. It was kept as "$damagedKeptAs" and the good copy was saved.',
          );
        }
        return stamp;
      }
      if (damagedKeptAs != null) {
        notify('A damaged copy of a file in this page\'s folder was kept as "$damagedKeptAs".');
      }
      // Something appeared at the name meanwhile: fine if it is the file. A stub
      // or a file that is not downloaded is not read, and no copy stands in for it.
      if (notDownloaded(target.path)) refuseNotDownloaded(target.path);
      final now = FileSystemEntity.typeSync(target.path, followLinks: false);
      if (now == FileSystemEntityType.notFound) {
        throw FileSystemException('The file could not be written', target.path);
      }
      if (now == FileSystemEntityType.file) {
        stamp = fileStamp(target.path);
        final again = await checkAttachmentFile(target, hash, bytes.length);
        if (again.state == AttachmentState.ok) return stamp;
        if (again.notDownloaded) refuseNotDownloaded(target.path);
      }
      await keepBeside(
        d,
        now == FileSystemEntityType.file ? 'is incomplete or still changing' : 'is not a plain file',
      );
      return null;
    }

    FileStamp? atName;
    final answers = await _reaches(folder);
    if (_disposed) throw FileSystemException('The page is closed', pageFolder.path);
    if (_ro) throw FileSystemException('This page is read-only', pageFolder.path);
    if (!answers) {
      // Kept until the drive answers (0316). What is under the name in the folder can't be
      // told, and needn't be: the landing overwrites nothing.
      final r = recoveryFolder;
      if (!allowRecovery || r == null) throw FileSystemException("The drive isn't responding", pageFolder.path);
      await into(r);
      onKept?.call();
      onStored?.call(name, bytes, atName: null);
      filesChanged();
      return;
    }
    try {
      if (!await pageFolder.exists()) {
        throw FileSystemException('The page folder is not available', pageFolder.path);
      }
      atName = await into(folder);
      _startWatching();
    } on StorageBusy catch (e) {
      // The folder's coordination refused: nothing was written, and a refusal
      // is not "the folder is away", so nothing goes to recovery either (C2).
      // A file that is not downloaded is asked for.
      if (e.reason == StorageBusyReason.dataless) e.paths.forEach(_meetPath);
      rethrow;
    } on FileSystemException catch (e) {
      final r = recoveryFolder;
      if (!allowRecovery || r == null) rethrow;
      // Anything under the name in the page's folder (a file that can't be
      // used, a link) means the recovery copy would later land over it: no
      // recovery copy then.
      if (FileSystemEntity.typeSync(_in(folder, name).path, followLinks: false) !=
          FileSystemEntityType.notFound) {
        rethrow;
      }
      debugPrint('Keeping $name for recovery: $e');
      await into(r);
    }
    onStored?.call(name, bytes, atName: atName);
    filesChanged();
  }

  /// Checks the folder file [fileName] against the hash in its name, in the
  /// page's folder and then the recovery folder. A damaged file is kept aside
  /// beside it (see [setAsideDamaged]); the caller tells the user, who knows
  /// the file by its own name. A missing file is looked for among the kept
  /// copies first (see [restoreKeptCopy]).
  ///
  /// When the page folder's file is not `ok` (incomplete, damaged, a link or a
  /// folder), the recovery folder is tried next; its copy is served only if it
  /// verifies, and otherwise the page folder's outcome is returned. A damaged
  /// file that was set aside on the way is reported in the `ok` result too
  /// (`keptAs`/`leftAt`), so the caller can tell the user. With
  /// [pageFolderOnly] the recovery folder is never looked at.
  Future<VerifiedAttachment> _check(
    String fileName,
    int size, {
    required bool keepBytes,
    bool pageFolderOnly = false,
  }) async {
    _checks++;
    try {
      final v = await _checkNow(fileName, size, keepBytes: keepBytes, pageFolderOnly: pageFolderOnly);
      final find = findElsewhere;
      if (find == null || v.state == AttachmentState.ok || _disposed || _ro || !isAttachmentFileName(fileName)) return v;
      if (!await _reaches(folder)) return v;
      if (notDownloaded(_in(folder, fileName).path) || !await find(fileName)) return v;
      filesChanged();
      final now = await _checkNow(fileName, size, keepBytes: keepBytes, pageFolderOnly: pageFolderOnly);
      return VerifiedAttachment(now.state, bytes: now.bytes, keptAs: now.keptAs ?? v.keptAs, leftAt: now.leftAt ?? v.leftAt);
    } finally {
      _checks--;
    }
  }

  /// How many checks of folder files are running now (tests wait for none
  /// before they delete the folder).
  @visibleForTesting
  int get pendingChecks => _checks;
  int _checks = 0;

  Future<VerifiedAttachment> _checkNow(
    String fileName,
    int size, {
    required bool keepBytes,
    bool pageFolderOnly = false,
  }) async {
    if (!isAttachmentFileName(fileName)) return const VerifiedAttachment(AttachmentState.syncing);
    // The name was checked above, so it is a hash name.
    final hash = attachmentNameHash(fileName)!;
    VerifiedAttachment? first;
    _Aside? aside;
    for (final d in _places(pageFolderOnly: pageFolderOnly)) {
      final f = _in(d, fileName);
      // Nor is one on a drive that doesn't answer absent: looked at again once it does.
      if (!await _reaches(d)) {
        first ??= const VerifiedAttachment(AttachmentState.syncing);
        continue;
      }
      // A file that is not downloaded (or only its `.<name>.icloud` stub) is
      // present, never read and never absent: still syncing, and asked for.
      if (notDownloaded(f.path)) {
        _meetPath(f.path);
        first ??= const VerifiedAttachment(AttachmentState.syncing);
        continue;
      }
      var type = FileSystemEntity.typeSync(f.path, followLinks: false);
      // While the folder can't be written a missing file shows as Still
      // syncing: its kept copy is not put back.
      if (!_ro && type == FileSystemEntityType.notFound && await _restoreIn(d, fileName, hash, size)) {
        type = FileSystemEntity.typeSync(f.path, followLinks: false);
        filesChanged();
      }
      if (type == FileSystemEntityType.notFound) continue;
      if (aside == null) _setAside.remove(fileName);
      VerifiedAttachment out;
      if (type != FileSystemEntityType.file) {
        // A link or a folder is never trusted (the same rule as in the writer).
        out = const VerifiedAttachment(AttachmentState.syncing);
      } else {
        final c = await checkAttachmentFile(f, hash, size, keepBytes: keepBytes);
        if (c.notDownloaded) _meetPath(f.path); // evicted between the gate and the read
        switch (c.state) {
          case AttachmentState.ok:
            return VerifiedAttachment(
              AttachmentState.ok,
              bytes: c.bytes,
              keptAs: first?.keptAs,
              leftAt: first?.leftAt,
            );
          case AttachmentState.syncing:
            out = const VerifiedAttachment(AttachmentState.syncing);
          case AttachmentState.damaged:
            if (_ro) {
              // Shown as damaged, not renamed: nothing is written here.
              out = const VerifiedAttachment(AttachmentState.damaged);
              break;
            }
            final SetAside r;
            try {
              r = await _mutateIn(d, () => setAsideDamaged(f, c.found!));
            } on _Refused {
              // Refused at its turn: shown as damaged, not renamed.
              out = const VerifiedAttachment(AttachmentState.damaged);
              break;
            }
            if (r.leftAt != fileName) {
              _setAside[fileName] = aside ??= (name: r.name, recovery: d.path != folder.path);
              filesChanged();
            }
            if (r.name == null && r.leftAt == fileName) {
              // The aside name is taken: the damaged file stays, and the verified
              // kept copy (a `.kept-<n>` beside it) is served, said once per open.
              final k = await _verifiedKept(d, fileName, hash, size, keepBytes);
              if (k != null) {
                // Recovery's copy used after a damaged file in the page's folder: that
                // one is reported, as below for a good recovery file. Moved aside, it
                // is new, and the file here is said at the next check.
                final met = first?.leftAt == null ? null : first;
                final say = (met != null && met.leftAt != fileName) || _damagedReported.add(f.path);
                return VerifiedAttachment(
                  AttachmentState.ok,
                  bytes: k.bytes,
                  keptAs: !say ? null : (met == null ? k.name : met.keptAs),
                  leftAt: !say ? null : (met == null ? fileName : met.leftAt),
                );
              }
            }
            out =VerifiedAttachment(AttachmentState.damaged, keptAs: r.name, leftAt: r.leftAt);
        }
      }
      first ??= out;
    }
    return first ?? const VerifiedAttachment(AttachmentState.syncing);
  }

  // Where a folder file is looked for, in order.
  List<Directory> _places({bool pageFolderOnly = false}) => [
    if (!(folderAway?.call() ?? false)) folder,
    if (!pageFolderOnly) ?recoveryFolder,
  ];

  // The `<fileName>.kept-<n>` copies in [d].
  Stream<File> _keptIn(Directory d, String fileName) async* {
    await for (final e in d.list(followLinks: false)) {
      final n = e.path.split(_sep).last;
      if (e is File && n.startsWith('$fileName$keptMarker') && !n.endsWith('.tmp')) yield e;
    }
  }

  // Every file that may hold [fileName]'s bytes, in the order [_checkNow] tries
  // them. Nothing is read, moved or repaired here.
  Stream<File> _candidates(String fileName) async* {
    for (final d in _places()) {
      final f = _in(d, fileName);
      final type = FileSystemEntity.typeSync(f.path, followLinks: false);
      // A stub stands for the file; the check says "not downloaded" before any read.
      if (type == FileSystemEntityType.file || (type == FileSystemEntityType.notFound && hasStub(f.path))) yield f;
      try {
        if (d.existsSync()) yield* _keptIn(d, fileName);
      } on FileSystemException catch (e) {
        debugPrint('Looking for a kept copy of $fileName failed: $e');
      }
    }
  }

  // A `<fileName>.kept-<n>` copy in [d] that holds [hash] at [size] bytes, with
  // its bytes when asked, or null.
  Future<({String name, Uint8List? bytes})?> _verifiedKept(
    Directory d,
    String fileName,
    String hash,
    int size,
    bool keepBytes,
  ) async {
    try {
      await for (final e in _keptIn(d, fileName)) {
        final c = await checkAttachmentFile(e, hash, size, keepBytes: keepBytes);
        if (c.state == AttachmentState.ok) return (name: e.path.split(_sep).last, bytes: c.bytes);
        if (c.notDownloaded) _meetPath(e.path); // asked for, and not used meanwhile
      }
    } on FileSystemException catch (e) {
      debugPrint('Looking for a kept copy of $fileName failed: $e');
    }
    return null;
  }

  // [restoreKeptCopy] as its own turn; a refusal restores nothing.
  Future<bool> _restoreIn(Directory d, String fileName, String hash, int size) async {
    final held = <String>[];
    try {
      return await _mutateIn(d, () => restoreKeptCopy(d, fileName, hash, size, notDownloaded: held));
    } on _Refused {
      return false;
    } finally {
      held.forEach(_meetPath);
    }
  }

  @override
  Future<VerifiedAttachment> readVerified(String fileName, {required int size}) =>
      _check(fileName, size, keepBytes: true);

  @override
  Future<VerifiedAttachment> verify(String fileName, {required int size}) =>
      _check(fileName, size, keepBytes: false);

  @override
  Future<VerifiedAttachment> verifyInPageFolder(String fileName, {required int size}) =>
      _check(fileName, size, keepBytes: false, pageFolderOnly: true);

  @override
  Future<Uint8List?> read(String fileName) async {
    if (!isAttachmentFileName(fileName)) return null;
    for (final d in _places()) {
      if (!await _reaches(d)) continue;
      final f = _in(d, fileName);
      // The routed read: a file that is not downloaded is never read (it would
      // download), and is asked for; a missing or locked file tries the next place.
      switch (await readStored(f.path)) {
        case StoredBytes(:final bytes):
          return bytes;
        case StoredNotDownloaded():
          _meetPath(f.path);
        case StoredMissing():
        case StoredFailed():
          break;
      }
    }
    return null;
  }

  @override
  bool exists(String fileName) =>
      isAttachmentFileName(fileName) &&
      // Not missing while its drive doesn't answer.
      ((driveSilent?.call() ?? false) || _places().any((d) => _in(d, fileName).existsSync() || hasStub(_in(d, fileName).path)));

  @override
  void notify(String message) => onNotice?.call(message);

  /// Opens a working copy that belongs to no box (its edits are not shown). The
  /// size is not known here; a short file has another hash, so it fails anyway.
  @override
  Future<void> open(String name, {String? fileName, Uint8List? bytes}) async {
    final hash = bytes != null ? contentHash(bytes) : attachmentNameHash(fileName ?? '');
    if (hash == null) return;
    await openCopy(CopySource(boxId: '', name: name, hash: hash, size: 0, fileName: fileName, bytes: bytes));
  }

  String _copyKey(CopySource s) => WorkingCopies.keyOf(pageId, s.boxId, s.hash);

  @override
  Future<void> openCopy(CopySource source) async {
    final bytes = source.bytes, fileName = source.fileName;
    if (bytes == null && (fileName == null || !isAttachmentFileName(fileName))) return;
    // The bytes and the file name must both be the attachment the box recorded.
    if ((bytes != null ? contentHash(bytes) : attachmentNameHash(fileName!)) != source.hash) {
      notify(_damagedOpenNotice);
      return;
    }
    final copies = workingCopies;
    if (copies == null && isMobilePlatform) {
      notify(openNotOnDeviceNotice);
      return;
    }
    if (copies != null && !await _reaches(folder)) {
      notify(_openLaterNotice);
      return;
    }
    if (copies == null || !copies.usable([pageFolder, ?recoveryDirectory])) {
      notify(openCopyFailedNotice);
      return;
    }
    final key = _copyKey(source);
    final File? file;
    try {
      file = await copies.turn(key, () => _workingCopy(copies, key, source));
    } on StorageBusy {
      notify(_openLaterNotice);
      return;
    } on FileSystemException catch (e) {
      debugPrint('Making a working copy failed: ${e.osError ?? e.message}');
      notify(openCopyFailedNotice);
      return;
    } on CopySourceChanged {
      notify(openCopyFailedNotice);
      return;
    }
    if (file == null) return;
    try {
      await opener?.call(file);
    } on Object catch (e) {
      // The copy stays: it may have been opened all the same.
      debugPrint('Opening a working copy failed: ${e.runtimeType}');
      notify(openLaunchFailedNotice);
    }
    final old = await copies.legacyEdit(legacyOpenFileName(source.name), source.hash);
    if (old != null && _legacyReported.add(old.path)) notify(legacyOpenNotice(source.name, old.path));
  }

  static const String _damagedOpenNotice =
      'This file can\'t be opened: its saved copy is incomplete or damaged.';
  static const String _openLaterNotice = 'This file can\'t be opened right now. Try again in a moment.';

  // The working copy to open for [s]: the one that still holds its bytes, or a
  // new one from the first stored file that verifies (an incomplete or damaged
  // one never shadows a good one). Null when no stored file does; the user was
  // told. Nothing stored is moved or deleted on the way (0132).
  Future<File?> _workingCopy(WorkingCopies copies, String key, CopySource s) async {
    final name = safeOpenFileName(s.name);
    Future<File> from(Stream<List<int>> bytes) async =>
        await copies.unchanged(key, name, s.hash) ?? await copies.create(key, name, s.hash, bytes);

    final bytes = s.bytes;
    if (bytes != null) return from(Stream.value(bytes));
    var sawDamaged = false;
    var sawSyncing = false;
    var sawNotDownloaded = false;
    var sawAny = false;
    String? damagedHash;
    await for (final f in _candidates(s.fileName!)) {
      sawAny = true;
      final c = await checkAttachmentFile(f, s.hash, s.size);
      if (c.state == AttachmentState.ok) {
        try {
          return await from(_bytesOf(f));
        } on CopySourceChanged {
          // It changed after the check: the next one is tried.
          sawSyncing = true;
          continue;
        }
      }
      if (c.notDownloaded) {
        sawNotDownloaded = true;
        _meetPath(f.path);
      }
      if (c.state == AttachmentState.damaged) {
        sawDamaged = true;
        damagedHash ??= c.found?.sha256;
      }
      if (c.state == AttachmentState.syncing) sawSyncing = true;
    }
    // Blame the saved copy only when a copy was read and did not match; a
    // locked, unreadable or changing file may be fine in a moment. A check just
    // before may have set the damaged one aside; this notice takes the place of
    // the one that said so, so it names it too.
    final aside = sawSyncing ? null : _setAside[s.fileName!] ?? await _damagedAside(s.fileName!, damagedHash);
    final kept = aside?.name;
    notify(
      sawNotDownloaded && requestDownload != null
          ? downloadingOpenNotice
          : !sawSyncing && (sawDamaged || (!sawAny && aside != null))
          ? kept == null
                ? _damagedOpenNotice
                : '$_damagedOpenNotice It was kept as "$kept" in ${aside!.recovery ? 'the recovery folder' : 'the page\'s folder'}.'
          : _openLaterNotice,
    );
    return null;
  }

  // A damaged copy of [fileName] set aside earlier, or null. It has a name only
  // when it holds the bytes with [hash]: any other may be of older damage.
  Future<_Aside?> _damagedAside(String fileName, String? hash) async {
    final same = hash == null ? null : damagedCopyName(fileName, hash);
    _Aside? other;
    for (final d in _places()) {
      final recovery = d.path != folder.path;
      try {
        if (!d.existsSync()) continue;
        await for (final e in d.list(followLinks: false)) {
          final n = e.path.split(_sep).last;
          if (e is! File || !n.startsWith('$fileName$damagedMarker')) continue;
          // Its name alone doesn't tell: another writer's file may have it.
          if (n == same && !notDownloaded(e.path) && (await ContentIdentity.ofFile(e.path)).sha256 == hash) return (name: n, recovery: recovery);
          other ??= (name: null, recovery: recovery);
        }
      } on FileSystemException catch (e) {
        debugPrint('Looking for a damaged copy failed: ${e.osError ?? e.message}');
      }
    }
    return other;
  }

  // The bytes of [f], opened only when the stream is listened to.
  static Stream<List<int>> _bytesOf(File f) async* {
    final opened = await openStoredRead(f.path);
    if (opened is! StoredOpened<Stream<List<int>>>) throw FileSystemException('The file can not be read', f.path);
    yield* opened.value;
  }

  @override
  Future<List<CopyEdit>> copies(CopySource source) async {
    final copies = workingCopies;
    if (copies == null || !await _reaches(folder) || !copies.usable([pageFolder, ?recoveryDirectory])) return const [];
    return copies.list(_copyKey(source), source.hash);
  }

  @override
  Future<IncomingFile> snapshot(CopySource source, CopyEdit edit) async {
    final copies = workingCopies;
    final hash = edit.hash, length = edit.length;
    if (copies == null || hash == null || length == null || !await _reaches(folder) || !copies.usable([pageFolder, ?recoveryDirectory])) {
      throw const FileSystemException('The copy can not be read');
    }
    final read = await copies.snapshot(_copyKey(source), edit.id, hash: hash, length: length);
    // A copy opened before the file was renamed keeps the name it had.
    final same = read.name == safeOpenFileName(source.name);
    return IncomingFile(same ? source.name : read.name, read.bytes);
  }

  @override
  Future<List<IncomingFile>> pick({required bool imagesOnly}) async =>
      await picker?.call(imagesOnly: imagesOnly) ?? const [];

  @override
  void dispose() {
    _disposed = true;
    _stopWatching();
    super.dispose();
  }
}

// A change of the assets folder refused because the folder can't be written
// now (read-only, or its binder file changed at its turn).
class _Refused extends FileSystemException {
  const _Refused(super.message, super.path);
}

// The plain message of a refusal (a notebook or file system exception), or
// null.
String? _messageOf(Object e) {
  if (e is FileSystemException) return e.message;
  try {
    final m = (e as dynamic).message;
    return m is String ? m : null;
  } on Object {
    return null;
  }
}

// What is known of one file that is not downloaded: when it was last asked for,
// and whether the system refused (with its message).
class _Download {
  DateTime? asked;
  bool failed = false;
  String? error;
}
