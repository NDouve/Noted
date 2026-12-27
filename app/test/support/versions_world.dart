// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart' show buildModules;
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/kept_versions.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/recovery_lock.dart';
import 'package:noted_core/noted_core.dart';

import '../../../packages/boxes/encrypted/test/support.dart' show encryptedRecord, noteInner, sealedData;
import 'busy_retry.dart';
import 'notebook_folder.dart';
import 'real_io.dart';
import 'same_path.dart';

/// A clock that only [pass] moves, and the timers made by it.
class FakeTime {
  int ms = 100 * Duration.millisecondsPerDay;
  final List<FakeTimer> _timers = [];

  DateTime now() => DateTime.fromMillisecondsSinceEpoch(ms);

  Timer timer(Duration after, void Function() run) {
    final t = FakeTimer(ms + after.inMilliseconds, run);
    _timers.add(t);
    return t;
  }

  /// How long until the next timer ends, or null.
  Duration? get next {
    _timers.removeWhere((t) => !t.isActive);
    if (_timers.isEmpty) return null;
    return Duration(milliseconds: _timers.map((t) => t.at).reduce((a, b) => a < b ? a : b) - ms);
  }

  /// Lets [time] pass; [settle] runs after each timer that ends.
  Future<void> pass(Duration time, Future<void> Function() settle) async {
    final end = ms + time.inMilliseconds;
    while (true) {
      final wait = next;
      if (wait == null || ms + wait.inMilliseconds > end) break;
      if (wait > Duration.zero) ms += wait.inMilliseconds;
      _timers.firstWhere((t) => t.at <= ms).fire();
      await settle();
    }
    ms = end;
  }
}

class FakeTimer implements Timer {
  FakeTimer(this.at, this._run);
  final int at;
  final void Function() _run;

  @override
  bool isActive = true;
  @override
  int get tick => isActive ? 0 : 1;
  @override
  void cancel() => isActive = false;
  void fire() {
    isActive = false;
    _run();
  }
}

Map<String, Object?> noteOf(String text) => {
  'document': {
    'type': 'page',
    'children': [
      {
        'type': 'paragraph',
        'data': {
          'delta': [
            {'insert': text},
          ],
        },
      },
    ],
  },
};

final BoxCodec<Object?> _noteCodec = buildModules().codecs.codecFor('noted.note')!;

/// The page file [file] with [text] typed into its box [box], as another device
/// writes it.
String typedInto(String file, String box, String text) {
  final page = readPage(file);
  return writePage(
    page.replaceNode(commitBox(page.node(box)! as BoxRecord, _noteCodec, _noteCodec.decode(noteOf(text), 1))),
  );
}

/// The page file [file] with its box [box] encrypted, as another device writes it.
Future<String> encryptedIn(String file, String box) async {
  final (data, _) = await sealedData(inner: noteInner('hidden'));
  final page = readPage(file);
  final was = page.node(box)! as BoxRecord;
  final now = encryptedRecord(box, data, rev: 'encrypted');
  return writePage(
    page.replaceNode(
      readNode(
        RawJson.encode({
          ...jsonDecode(now.toRaw().text) as Map<String, Object?>,
          'noted': {...jsonDecode(now.noted.toRaw().text) as Map<String, Object?>, 'baseRev': was.rev},
        }),
        fallbackId: '',
      ),
    ),
  );
}

/// The text the box [id] shows in [page], then the recorded ones.
List<String> textsOf(NotedPage page, String id) {
  final box = page.node(id);
  if (box is! BoxRecord) return const ['(no box)'];
  return [
    box.snapshotText,
    for (final c in box.conflicts)
      if (c.node case final node?) (readNode(node, fallbackId: '') as BoxRecord).snapshotText else '(deleted)',
  ];
}

/// A device that keeps older versions: a notebook on the page folder [pages],
/// with recovery and `versions` in [home], and a page with one note box.
class VersionsDevice {
  VersionsDevice(
    this.top, {
    FakeTime? time,
    String name = 'device',
    Directory? pages,
    this.storeFactory = PageStore.new,
    this.saveDelay = const Duration(hours: 1),
    this.leaveLimit = const Duration(seconds: 5),
    this.backoff = const Duration(seconds: 2),
    this.copyRetire = const Duration(seconds: 30),
  }) : time = time ?? FakeTime(),
       home = Directory('${top.path}$_sep$name')..createSync(recursive: true),
       pages = pages ?? (Directory('${top.path}$_sep$name-pages')..createSync(recursive: true));

  static final String _sep = Platform.pathSeparator;

  final Directory top;
  final Directory home;
  final Directory pages;
  final FakeTime time;
  final PageStore Function(Directory) storeFactory;
  final Duration saveDelay;
  final Duration leaveLimit;
  Duration backoff;
  Duration copyRetire;
  List<String> readOnlyRoots = const [];
  RecoveryLock? lock;
  AiAccessService? access;
  late Notebook nb;
  late String page;
  late String box;
  final List<String> notices = [];

  Directory get versions => Directory('${home.path}${_sep}versions');
  Directory get recovery => Directory('${home.path}${_sep}recovery');
  File get file => fileIn(pages);
  File fileIn(Directory folder) => File('${folder.path}$_sep$page.canvas');

  /// Whether [path] is in [versions].
  bool isKept(String path) => pathKey(path).startsWith('${pathKey(versions.path)}/');

  Future<void> start() async {
    nb = Notebook(
      storeFactory(pages),
      buildModules(aiAccess: access),
      aiAccess: access,
      saveDelay: saveDelay,
      leaveSaveLimit: leaveLimit,
      backoffFirst: backoff,
      copyRetireAfter: copyRetire,
      backoffMax: backoff,
      bindersFile: File('${home.path}${_sep}binders.json'),
      recoveryDirectory: recovery,
      recoveryLock: lock,
      versionsDirectory: versionsDirectoryBeside(recovery),
      storeFactory: storeFactory,
      folderCheckInterval: Duration.zero,
      readOnlyRoots: readOnlyRoots,
    );
    nb.now = time.now;
    nb.aiApprover = (_) async => true;
    nb.versionsTimer = time.timer;
    nb.versionsClock = () => time.ms;
    nb.attachmentNotices.listen(notices.add);
    await nb.load();
    await settle();
  }

  /// A page with a note box, open.
  Future<void> newPage({String? binder}) async {
    page = await nb.createPage(binderPath: binder);
    await nb.open(page);
    box = nb.current!.createBoxAt(const Bounds(10, 10, 0, 0)).id;
  }

  /// Until nothing runs but the autosave's timer.
  Future<void> settle() async {
    for (var quiet = 0; quiet < 2;) {
      await untilTrue(() => _busy == null, 'the notebook');
      quiet = _busy == null ? quiet + 1 : 0;
      await realIoPause(1);
    }
  }

  String? get _busy {
    final parts = nb.inFlightForTest?.split('; ').where((p) => !p.contains('autosave timer'));
    return parts == null || parts.isEmpty ? null : parts.join('; ');
  }

  void type(String text) => nb.current!.commit(box, _noteCodec.decode(noteOf(text), 1));

  /// Types [text] and saves; the file.
  Future<String> save(String text) async {
    type(text);
    return saved();
  }

  Future<String> saved() async {
    await nb.flush();
    await settle();
    return File('${nb.folderOfPage(nb.currentId!)}$_sep$page.canvas').readAsStringSync();
  }

  /// Another page is open, so [page] is closed.
  Future<void> leave() async {
    final other = nb.tree.roots.where((p) => p.id != page).firstOrNull?.id;
    other == null ? await nb.createPage() : await nb.open(other);
    await settle();
  }

  Future<void> open() async {
    await nb.open(page);
    await settle();
  }

  /// A sync client puts [text] in the page's file.
  Future<void> arrives(String text, {File? at, bool seen = true}) async {
    final to = at ?? file;
    File('${to.parent.path}${_sep}t.tmp')
      ..writeAsStringSync(text)
      ..renameSync(to.path);
    if (seen) await nb.filesChanged([to.path]);
    await settle();
  }

  Future<void> pass(Duration d) => time.pass(d, settle);

  Future<void> check() async {
    await nb.checkFolders();
    await settle();
  }

  Future<void> quit() async {
    await settle();
    await nb.prepareToExit();
    nb.dispose();
    await settle();
  }

  Future<void> restart() async {
    await quit();
    await start();
  }

  List<String> texts([Directory? folder]) => textsOf(readPage(fileIn(folder ?? pages).readAsStringSync()), box);
  List<String> get shown => textsOf(nb.current!.page, box);

  /// Everything the store holds, its temporary files too.
  String get kept => !versions.existsSync()
      ? ''
      : [for (final f in versions.listSync().whereType<File>()) f.readAsStringSync()].join('\n');

  Future<void> close() async {
    nb.dispose();
    await settleNotebooks(notebooks: [nb]);
  }
}

/// A temporary folder that goes, once every notebook in it has settled.
Directory versionsFolder() {
  final top = Directory.systemTemp.createTempSync('noted_versions');
  addTearDown(() async {
    for (final n in notebooksIn(top)) {
      if (!n.disposedForTest) n.dispose();
    }
    await deleteTestFolder(top);
    if (top.existsSync()) await busyRetry(() => top.delete(recursive: true));
  });
  return top;
}

/// Until [done], in real time.
Future<void> untilTrue(bool Function() done, String what) => realIoUntil(done, what);
