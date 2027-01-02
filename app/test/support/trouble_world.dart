// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

import 'package:noted/main.dart' show buildModules;
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/recovery_lock.dart';
import 'package:noted/src/recovery_store.dart' show RecoveryStore;
import 'package:noted_core/noted_core.dart';

import 'busy_retry.dart';
import 'ended_app.dart';
import 'notebook_folder.dart';
import 'real_io.dart';

/// A page store whose publishes can be made to fail or to hang, as a locked
/// file or a dead drive would (R-1 v5 tests).
class FailStore extends PageStore {
  FailStore(super.directory);

  /// Thrown by every compare-and-swap save while set.
  Object? failWith;

  /// Every compare-and-swap save waits for this first, while set.
  Completer<void>? stall;

  /// Only the page with this id stalls (null: every page).
  String? stallId;

  /// Thrown by every [readText] while set, as a file held by sync would.
  Object? readFailWith;

  int attempts = 0;

  /// Runs at the start of a save (before it stalls or fails).
  void Function()? onAttempt;

  @override
  Future<String> readText(String pageId) async {
    final f = readFailWith;
    if (f != null) throw f;
    return super.readText(pageId);
  }

  @override
  Future<ReplaceResult> saveIfUnchanged(
    NotedPage page,
    String? expectedText, {
    void Function()? beforeMoveAside,
    void Function()? afterRead,
    void Function()? beforePublish,
    void Function()? beforeRestore, void Function(FileStamp?)? onPublishStamp,
    Future<void> Function(String path)? beforeAsideDelete,
    Future<void> Function(String path)? beforeFinalCheck,
    Future<void> Function(String path)? afterFinalRead,
    bool Function()? stillAllowed,
    bool Function()? stillRedundant,
    CoordinationCheck? expect,
  }) async {
    attempts++;
    onAttempt?.call();
    final s = stall;
    if (s != null && (stallId == null || stallId == page.id)) await s.future;
    final f = failWith;
    if (f != null) throw f;
    return super.saveIfUnchanged(
      page,
      expectedText,
      beforeMoveAside: beforeMoveAside,
      afterRead: afterRead,
      beforePublish: beforePublish,
      beforeRestore: beforeRestore,
      onPublishStamp: onPublishStamp,
      beforeAsideDelete: beforeAsideDelete,
      beforeFinalCheck: beforeFinalCheck,
      afterFinalRead: afterFinalRead,
      stillAllowed: stillAllowed,
      stillRedundant: stillRedundant,
      expect: expect,
    );
  }
}

/// "Access is denied." as Windows reports it.
FileSystemException accessDenied([String path = '']) => FileSystemException(
  'Cannot write',
  path,
  const OSError('Access is denied.', 5),
);

/// Whether the jobs on the recovery folder of [rec] end by themselves now. One can wait for a
/// test clock that stands still until this returns (on Windows, the next try at a file that is
/// held), so it is not waited for without end: false, and the caller lets the clock go on.
Future<bool> recoveryEnds(RecoveryStore rec) async {
  var ended = false;
  unawaited(rec.transaction((tx) async {}).then<void>((_) => ended = true, onError: (Object _) => ended = true));
  for (var n = 0; !ended && n < 100; n++) {
    await realIoPause(4);
  }
  return ended;
}

/// Folders and notebooks for a test, cleaned up after it.
class TroubleWorld {
  late Directory root;
  late Directory pages;
  late Directory other;
  late Directory rec;
  late File settings;
  final List<Notebook> opened = [];
  final Map<String, FailStore> stores = {};

  Future<void> init() async {
    root = await Directory.systemTemp.createTemp('noted_r1v5');
    pages = await Directory('${root.path}/pages').create();
    other = await Directory('${root.path}/other').create();
    rec = Directory('${root.path}/app/recovery');
    settings = File('${root.path}/app/binders.json');
  }

  final List<RecoveryLock> _locks = [];

  /// A recovery lock on [file] that [dispose] lets go of before the folder is
  /// deleted (an open lock file can't be).
  RecoveryLock lock(File file) {
    final l = RecoveryLock(file);
    _locks.add(l);
    return l;
  }

  FailStore storeFor(Directory d) =>
      stores.putIfAbsent(d.path, () => FailStore(d));

  /// Hears each notebook before it loads.
  void Function(Notebook nb)? onMake;

  Notebook make({
    RecoveryLock? lock,
    Duration saveDelay = const Duration(hours: 1),
    Duration longestSaveWait = const Duration(seconds: 5),
    Duration leaveLimit = const Duration(milliseconds: 400),
    Duration busyWindow = const Duration(milliseconds: 600),
    Duration backoffFirst = const Duration(hours: 1),
    Duration backoffMax = const Duration(hours: 1),
    Directory? recovery,
    Future<String?> Function()? pick,
    AppSettings? appSettings,
    Duration? settingsRetryFirst,
    List<String> readOnlyRoots = const [],
  }) {
    final nb = Notebook(
      storeFor(pages),
      buildModules(),
      saveDelay: saveDelay,
      longestSaveWait: longestSaveWait,
      bindersFile: settings,
      recoveryDirectory: recovery ?? rec,
      folderCheckInterval: Duration.zero,
      storeFactory: storeFor,
      recoveryLock: lock,
      pickFolder: pick,
      leaveSaveLimit: leaveLimit,
      busyReadWindow: busyWindow,
      backoffFirst: backoffFirst,
      backoffMax: backoffMax,
      settings: appSettings,
      readOnlyRoots: readOnlyRoots,
      settingsRetryFirst: settingsRetryFirst ?? const Duration(hours: 1),
    );
    opened.add(nb);
    onMake?.call(nb);
    return nb;
  }

  /// A page in the default folder, saved, open, with one new box pending.
  Future<String> editedPage(Notebook nb) async {
    await nb.load();
    final id = nb.currentId!;
    await nb.flush();
    nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
    return id;
  }

  File pageFile(String id, [Directory? dir]) =>
      File('${(dir ?? pages).path}/$id.canvas');

  /// The entries recovery holds. One that is set aside for a moment, while a mark is
  /// written into it, is there under its other name, as the next start would find it.
  List<File> recFiles() {
    if (!rec.existsSync()) return const [];
    List<File> look() => [for (final f in rec.listSync()) if (f is File) f]..sort((a, b) => a.path.compareTo(b.path));
    String names(List<File> l) => [for (final f in l) f.path].join('\n');
    // Listed twice, the same: an entry on its way from one name to the other can be missed.
    var files = look();
    for (var again = look(); names(again) != names(files); again = look()) {
      files = again;
    }
    final byEntry = <String, File>{
      for (final f in files)
        ?_entryAside.firstMatch(f.path)?.group(1): f,
      for (final f in files)
        if (f.path.endsWith('.entry')) f.path: f,
    };
    return byEntry.values.toList();
  }

  static final _entryAside = RegExp(r'^(.*\.entry)\.[^.]+\.cas-(?:old|verified)$');

  /// What the entries in [recFiles] hold, all at one moment: when one goes before it is
  /// read, they are listed again, as it may be back under its other name.
  List<String> keptTexts() {
    for (var tries = 0; ; tries++) {
      final texts = [for (final f in recFiles()) textIfThere(f)];
      if (!texts.contains(null)) return [for (final t in texts) t!];
      if (tries == 1000) throw StateError('the recovery folder does not stand still');
    }
  }

  /// Quitting without a last save: nothing more is written.
  void crash(Notebook nb) {
    nb.dispose();
    opened.remove(nb);
  }

  /// The files as they are now, but for the locks.
  Map<String, List<int>> diskNow() => {
    for (final f in root.listSync(recursive: true).whereType<File>())
      if (!f.path.endsWith('.lock')) f.path: ?_bytesOf(f),
  };

  // Null for one that went since it was listed.
  static List<int>? _bytesOf(File f) {
    try {
      return f.readAsBytesSync();
    } on PathNotFoundException {
      return null;
    }
  }

  /// Noted is killed: the next start finds [disk], the files at that moment ([diskNow];
  /// now, without it). This process lives on, so what [nb] still runs ends first, and
  /// what it did to the files is undone: later, it would go on in the files of the next start.
  Future<void> kill(Notebook nb, {Map<String, List<int>>? disk}) async {
    final files = disk ?? diskNow();
    crash(nb);
    await putDiskBack(files, [root], nb: nb);
  }

  Future<void> dispose() async {
    for (final nb in opened) {
      nb.dispose();
    }
    for (final s in stores.values) {
      s.failWith = null;
      final st = s.stall;
      if (st != null && !st.isCompleted) st.complete();
    }
    await Future<void>.delayed(const Duration(milliseconds: 30));
    for (final l in _locks) {
      l.releaseForTest();
    }
    await deleteTestFolder(root);
  }
}

/// Waits until [done] holds, for up to [within]. It may read a file that is being
/// replaced ([Polled]).
Future<void> until(
  bool Function() done, {
  Duration within = const Duration(seconds: 10),
  String? what,
}) async {
  final end = DateTime.now().add(within);
  final asked = Polled(done);
  while (!asked.holds()) {
    if (DateTime.now().isAfter(end)) {
      throw StateError('timed out waiting for ${what ?? 'a condition'}${asked.lastError}');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

/// No try to save the kept changes of page [id] runs, and none comes by itself: a
/// Discard that meets one refuses because of it, whatever else is wrong.
Future<void> quiet(Notebook nb, String id) async {
  var idle = 0;
  await until(() {
    // A try that was running schedules the next one as it ends.
    if (nb.backoffScheduledForTest || nb.isBusy(id) || nb.inFlightForTest != null) idle = 0;
    nb.cancelBackoffForTest();
    return ++idle > 20;
  }, what: 'the tries to end', within: const Duration(minutes: 1));
}

/// The text of the only note box of [page], or the number of boxes.
int boxCount(NotedPage page) => page.nodes.whereType<BoxRecord>().length;

/// Presses Discard kept changes while the write keeps failing: a press while a
/// retry holds the page is refused before the question, and pressed again.
Future<void> discardBetweenRetries(Notebook nb, {void Function()? beforeEach}) async {
  final end = DateTime.now().add(const Duration(seconds: 10) * realIoScale);
  for (;;) {
    beforeEach?.call();
    try {
      return await nb.discardKept();
    } on NotebookException catch (e) {
      if (!e.message.startsWith('Noted is still trying') || DateTime.now().isAfter(end)) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }
}
