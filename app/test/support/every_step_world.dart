// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Releases the root at every step of an operation, in a fresh world each time,
// and judges by the disk and by what the notebook shows (design
// lane-folder-access, test 4). The rules are in [_judge] and [_together]; what
// they let pass is in [_ownTemporary], [_ownRecord] and [Operation.places].

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/attachment_copy.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'busy_retry.dart';
import 'notebook_folder.dart';

/// Counts the calls from [World.start] on, and releases the root before the
/// body of call [at] is started, or right after it.
class StepCoordinator implements StorageCoordinator {
  StepCoordinator(this.world, this.at, {required this.before});

  final World world;
  final int? at;
  final bool before;
  var calls = 0;
  final trace = <String>[];

  @override
  Future<T> coordinate<T>(
    CoordinatedWrite write,
    Future<T> Function() body,
  ) async {
    final paths = [for (final i in write.intents) _slashed(i.path)];
    if (!world.started || world.ended) return body();
    final n = ++calls;
    final more = paths.length > 1 ? ' and ${paths.length - 1} more' : '';
    trace.add(
      '$n: ${write.intents.first.kind.name} ${world.rel(paths.first)}$more',
    );
    if (n == at && before) world.release();
    try {
      return await body();
    } finally {
      if (n == at && !before) world.release();
    }
  }
}

String _slashed(String path) => path.replaceAll(r'\', '/');

/// Everything under a folder: the bytes of each file and each folder, by path.
class Listing {
  Listing.of(Directory root) {
    final top = _slashed(root.path);
    for (final e in root.listSync(recursive: true, followLinks: false)) {
      final rel = _slashed(e.path).substring(top.length + 1);
      if (e is File) {
        files[rel] = e.readAsBytesSync();
      } else {
        folders.add(rel);
      }
    }
  }

  final files = <String, Uint8List>{};
  final folders = <String>{};

  bool holds(List<int> bytes) => files.values.any((b) => _same(b, bytes));
}

String _words(List<int> bytes) => utf8.decode(bytes, allowMalformed: true);

bool _same(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// The temporary files an operation makes and may remove after the release: a
/// page, template or attachment being written (`<name>.<16-digit time>-<n>.tmp`)
/// and a landing (`.noted-land-<sha256>-<16 hex>.landing.tmp`).
bool _ownTemporary(String rel) {
  final name = rel.split('/').last;
  return RegExp(r'^.+\.\d{16}-\d+\.tmp$').hasMatch(name) ||
      RegExp(r'^\.noted-land-[0-9a-f]{64}-.{16}\.landing\.tmp$').hasMatch(name);
}

/// A file a move or delete set aside and did not finish with. Its bytes must
/// still be somewhere.
bool _aside(String rel) =>
    rel.endsWith('.cas-old') || rel.endsWith('.cas-verified');

/// The app's own records, which are no part of the operation (the design leaves
/// them as they are): the recovery store's files, not the attachments kept
/// there, and the binder list.
bool _ownRecord(String rel) =>
    rel == 'app/recovery' ||
    (rel.startsWith('app/recovery/') && !rel.contains('.assets')) ||
    RegExp(r'^app/binders\.json(\..+)?$').hasMatch(rel);

/// A page of the start: its text holds [marker], which no other page has, and
/// [files] are its attachments by name.
class StartPage {
  StartPage(this.id, this.title, this.files, {this.parent});

  final String id;
  final String title;
  final Map<String, Uint8List> files;
  final String? parent;

  String get marker => 'words of $title';
}

/// One operation: how its world is made, how it runs, and what is done next.
class Operation {
  Operation(
    this.name, {
    required this.setUp,
    required this.run,
    required this.next,
    this.places = false,
    this.letGo = const {},
    this.mayWait = const {},
    this.shown,
    this.worked,
  });

  final String name;
  final Future<void> Function(World w) setUp;
  final Future<void> Function(World w) run;

  /// What the user or the app does next, once the root is registered again.
  final Future<void> Function(World w) next;

  /// A page may get another parent or order after the release: a move places its
  /// page with a save of its own (the design leaves it as it is).
  final bool places;

  /// Pages the operation is meant to end (the expiry of a delete let go).
  final Set<String> letGo;

  /// Pages that may stay in recovery: the file in their place can't be read, and it is
  /// never written over.
  final Set<String> mayWait;

  /// More to check when the operation has ended, released or not.
  final Future<void> Function(World w)? shown;

  /// Checks the run without a release: that it did its work, or rolled it back.
  final Future<void> Function(World w)? worked;
}

/// One world: a root with standalone pages, a second folder, and the app's own
/// folder, all under one registered root.
class World {
  World._(this.operation, this.root, int? at, {required bool before}) {
    steps = StepCoordinator(this, at, before: before);
  }

  static Future<World> make(
    Operation operation,
    int? at, {
    required bool before,
  }) async {
    final temp = await Directory.systemTemp.createTemp('noted_every_step');
    return World._(
      operation,
      Directory(_slashed(temp.resolveSymbolicLinksSync())),
      at,
      before: before,
    );
  }

  final Operation operation;
  final Directory root;
  late final StepCoordinator steps;
  final opened = <Notebook>[];
  final failures = <String>[];
  final pagesAtStart = <StartPage>[];
  final notices = <String>[];

  /// What [Operation.setUp] made for [Operation.run] and [Operation.next].
  Object? given;

  /// What the operation threw or gave, for [Operation.next].
  Object? error;
  Object? result;
  var started = false;
  var ended = false;
  Listing? atRelease;

  String get real => root.path;
  Directory get pages => Directory('$real/pages');
  Directory get extra => Directory('$real/Elsewhere');
  Directory get templates => Directory('$real/app/templates');
  Notebook get nb => opened.last;
  bool get released => atRelease != null;

  String rel(String path) => _slashed(path).replaceFirst('$real/', '');

  void failed(String what) => failures.add(what);

  void release() {
    if (released) return;
    atRelease = Listing.of(root);
    unregisterCoordinator(real);
  }

  void registerAgain() {
    unregisterCoordinator(real);
    registerCoordinator(real, steps);
  }

  /// Writes a page file, with [files] attachments named by their hash (and,
  /// with [named], one under a name of its own), into [folder].
  StartPage givePage(
    String id,
    String title, {
    Directory? folder,
    int files = 0,
    int order = 0,
    String? parent,
    Directory? assets,
    bool named = false,
  }) {
    final dir = (folder ?? pages)..createSync(recursive: true);
    final bytes = <String, Uint8List>{};
    for (var n = 1; n <= files; n++) {
      final b = Uint8List.fromList(utf8.encode('attachment $n of $title'));
      bytes[attachmentFileName(contentHash(b), 'bin')] = b;
    }
    if (named) {
      bytes['notes.txt'] = Uint8List.fromList(utf8.encode('notes of $title'));
    }
    final page = StartPage(id, title, bytes, parent: parent);
    File('${dir.path}/$id.canvas')
        .writeAsStringSync(textOf(page, order: order));
    if (files > 0) {
      final at = (assets ?? Directory('${dir.path}/$id.assets'))
        ..createSync(recursive: true);
      for (final e in bytes.entries) {
        File('${at.path}/${e.key}').writeAsBytesSync(e.value);
      }
    }
    pagesAtStart.add(page);
    return page;
  }

  String textOf(StartPage page, {int order = 0}) => writePage(
    NotedPage.create(
      PageMeta.create(
        id: page.id,
        title: page.title,
        order: order,
        parentId: page.parent,
      ),
    ).insertNode(box('box-${page.id}', page.marker)),
  );

  static BoxRecord box(String id, String words) => BoxRecord.create(
    id: id,
    typeId: 'test.other',
    dataVersion: 1,
    bounds: const Bounds(30, 30, 100, 40),
    data: RawJson.encode({'words': words}),
    snapshotText: words,
    rev: 'r-$id',
  );

  Future<Notebook> open({
    Future<String?> Function()? pick,
    Future<void> Function(String point, String path)? hook,
  }) async {
    final nb = Notebook(
      PageStore(pages),
      buildModules(),
      saveDelay: Duration.zero,
      bindersFile: File('$real/app/binders.json'),
      templatesDirectory: templates,
      pickFolder: pick,
      // A retry is an operation of its own: [Operation.next] makes it.
      backoffFirst: const Duration(minutes: 5),
      backoffMax: const Duration(minutes: 5),
    );
    nb.attachmentNotices.listen(notices.add);
    nb.syncHook = hook;
    opened.add(nb);
    await nb.load();
    return nb;
  }

  /// Folder checks, with a stray folder's quiet time over: what the app does on
  /// its own every few seconds.
  Future<void> checkFolders() async {
    await nb.recoverNowForTest();
    for (var i = 0; i < 3; i++) {
      await nb.checkFolders();
      await idle();
    }
  }

  /// Quits and opens the notebook again.
  Future<void> startAgain() async {
    await nb.flush();
    nb.dispose();
    await open();
    await checkFolders();
  }

  /// Waits until the notebook has nothing running, twice in a row.
  Future<void> idle() async {
    final end = DateTime.now().add(const Duration(seconds: 20));
    for (var quiet = 0; quiet < 3;) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
      final busy = inFlightOf(opened);
      quiet = busy == null ? quiet + 1 : 0;
      if (DateTime.now().isAfter(end)) fail('the notebook stayed busy: $busy');
    }
  }

  Future<void> close() async {
    clearHooks();
    for (final nb in opened) {
      if (nb.disposedForTest) continue;
      await nb.flush();
      nb.dispose();
    }
    await idle();
    debugResetCoordination();
    await busyRetry(() => root.delete(recursive: true));
  }

  void clearHooks() {
    attachmentBeforePublishHook = null;
    attachmentAfterPublishHook = null;
    Notebook.forceCopyMoveForTest = false;
    for (final nb in opened) {
      nb.syncHook = null;
      nb.templateStepHook = null;
      nb.templatePublishedHook = null;
    }
  }

  /// The folders of the pages, under any name a page's file may have.
  Iterable<Directory> get pageFolders => [
    pages,
    extra,
    for (final b in nb.binders) Directory(b.path),
  ].where((d) => d.existsSync());

  /// The page file in [dir] with the words of [page], under any name.
  File? fileOf(StartPage page, Directory dir) => dir
      .listSync()
      .whereType<File>()
      .where(
        (f) =>
            f.path.endsWith('.canvas') &&
            _words(f.readAsBytesSync()).contains(page.marker),
      )
      .firstOrNull;

  /// The files in [folder] and its subfolders with [id] in their path.
  List<String> filesNamed(Directory folder, String id) => [
    for (final path in Listing.of(folder).files.keys)
      if (path.contains(id)) '${rel(folder.path)}/$path',
  ];

  /// The folder page [id] is listed in, under the root; null when it is not listed.
  String? placeOf(String id) {
    final folder = nb.folderOfPage(id);
    return folder == null ? null : rel(folder);
  }

  /// The attachments of [page] that are not in [folder].
  List<String> missingIn(Directory folder, StartPage page) => [
    for (final f in page.files.entries)
      if (!File('${folder.path}/${f.key}').existsSync() ||
          !_same(File('${folder.path}/${f.key}').readAsBytesSync(), f.value))
        f.key,
  ];
}

/// Runs [body] and keeps what it gives or throws in [w].
Future<void> attempt(World w, Future<Object?> Function() body) async {
  try {
    w.result = await body();
  } on Object catch (e) {
    w.error = e;
  }
}

/// Runs [body]; what matters is what is on disk and shown afterwards.
Future<void> tryTo(Future<Object?> Function() body) async {
  try {
    await body();
  } on Object {
    // Judged by the disk.
  }
}

/// Runs [operation] with the root released at each of its steps, before and
/// after, and fails with every broken rule: operation, step and file.
Future<void> everyStep(Operation operation) async {
  Notebook.strayQuiet = Duration.zero;
  Notebook.pairRetryDelay = const Duration(milliseconds: 1);
  Notebook.scanSlowForTest = const Duration(days: 1);
  final clock = Stopwatch()..start();
  try {
    final failures = <String>[];
    final dry = await _runOnce(operation, null, before: true);
    failures.addAll(dry.failures);
    final counted = dry.steps.calls;
    expect(
      counted,
      greaterThan(0),
      reason: '${operation.name}: no coordinated step',
    );
    var points = 0, reached = 0;
    for (var n = 1; ; n++) {
      var any = false;
      for (final before in [true, false]) {
        final w = await _runOnce(operation, n, before: before);
        if (!w.released) continue;
        any = true;
        points++;
        failures.addAll(w.failures);
      }
      if (!any) break;
      reached = n;
    }
    printOnFailure(dry.steps.trace.join('\n'));
    // ignore: avoid_print
    print(
      '${operation.name}: $counted steps, $points release points, ${clock.elapsedMilliseconds} ms',
    );
    expect(
      reached,
      greaterThanOrEqualTo(counted),
      reason: '${operation.name}: steps not exercised',
    );
    if (failures.isNotEmpty) {
      fail('${failures.length} broken:\n${failures.join('\n')}');
    }
  } finally {
    Notebook.strayQuiet = const Duration(seconds: 30);
    Notebook.pairRetryDelay = const Duration(milliseconds: 500);
    Notebook.scanSlowForTest = const Duration(milliseconds: 30);
  }
}

Future<World> _runOnce(
  Operation operation,
  int? at, {
  required bool before,
}) async {
  final w = await World.make(operation, at, before: before);
  try {
    await w.pages.create();
    await w.extra.create();
    registerCoordinator(w.real, w.steps);
    await operation.setUp(w);
    if (w.opened.isNotEmpty) await w.idle();
    w.started = true;
    await operation.run(w);
    await w.idle();
    w.ended = true;
    w.clearHooks();
    final now = Listing.of(w.root);
    if (at == null) await operation.worked?.call(w);
    if (w.atRelease case final then?) _judge(w, then, now);
    _nothingLost(w, now);
    _shownWithFiles(w);
    await operation.shown?.call(w);
    if (at == null || w.released) {
      w.registerAgain();
      await operation.next(w);
      await w.idle();
      _together(w);
    }
  } on TestFailure catch (e) {
    w.failed('${e.message}');
  } finally {
    await w.close();
  }
  final step = at == null
      ? 'not released'
      : 'released ${before ? 'before' : 'after'} step $at';
  final call = at == null || at > w.steps.trace.length
      ? ''
      : ' (${w.steps.trace[at - 1]})';
  for (final (i, f) in w.failures.indexed) {
    w.failures[i] = '${operation.name}, $step$call: $f';
  }
  return w;
}

/// After the release nothing is gone, moved, changed or published.
void _judge(World w, Listing then, Listing now) {
  for (final MapEntry(key: path, value: bytes) in then.files.entries) {
    if (_ownTemporary(path) || _ownRecord(path)) continue;
    final left = now.files[path];
    if (left != null && _same(left, bytes)) continue;
    if (left != null && w.operation.places && _samePageElsewhere(bytes, left)) {
      continue;
    }
    if (_aside(path) && now.holds(bytes)) continue;
    w.failed(
      left == null
          ? 'after the release $path is gone'
          : 'after the release $path has other bytes',
    );
  }
  for (final path in then.folders) {
    if (!_ownRecord(path) && !now.folders.contains(path)) {
      w.failed('after the release the folder $path is gone');
    }
  }
  for (final path in now.files.keys) {
    if (then.files.containsKey(path) ||
        _ownTemporary(path) ||
        _aside(path) ||
        _ownRecord(path)) {
      continue;
    }
    w.failed('published after the release: $path');
  }
}

/// Whether two page files differ in the page's parent and order alone.
bool _samePageElsewhere(Uint8List a, Uint8List b) {
  String? placeless(Uint8List bytes) {
    try {
      final page = readPage(utf8.decode(bytes));
      return writePage(
        page.withMeta(page.meta.withPlacement(parentId: null, order: 0)),
      );
    } on Object {
      return null;
    }
  }

  final x = placeless(a);
  return x != null && x == placeless(b);
}

/// Every page and attachment of the start is somewhere.
void _nothingLost(World w, Listing now) {
  bool inFile(String words) =>
      now.files.values.any((b) => _words(b).contains(words));
  bool heldForUndo(StartPage p) {
    final d = switch ((w.error, w.result)) {
      (final PagesNotRestoredException e, _) => e.deleted,
      (_, final DeletedPages d) => d,
      _ => null,
    };
    return d != null &&
        w.nb.isPendingDelete(d) &&
        d.pages.any((x) => x.id == p.id && writePage(x).contains(p.marker));
  }

  for (final p in w.pagesAtStart) {
    if (w.operation.letGo.contains(p.id)) continue;
    if (!inFile(p.marker) && !heldForUndo(p)) {
      w.failed('the page ${p.title} is nowhere');
    }
    for (final f in p.files.entries) {
      if (!now.holds(f.value)) {
        w.failed('the attachment ${f.key} of ${p.title} is nowhere');
      }
    }
  }
}

/// No listed page is without its attachments, but where the app owes them: a
/// folder it names at exit, one in the folder of deleted pages or in recovery,
/// and the page's stray folder in another place. [_together] then checks that
/// they come back.
void _shownWithFiles(World w) {
  for (final p in w.pagesAtStart) {
    final folder = w.nb.folderOfPage(p.id);
    if (folder == null) continue;
    if (w.fileOf(p, Directory(folder)) == null) {
      w.failed(
        '${p.title} is listed in ${w.rel(folder)} but has no file there',
      );
    }
    final owed = [
      Directory('$folder/${p.id}.assets'),
      for (final o in w.nb.assetsOwedAtExit)
        if (o.path.contains(p.id)) Directory(o.path),
      Directory('${w.real}/app/recovery/${p.id}.assets'),
      for (final d in w.pageFolders) Directory('${d.path}/${p.id}.assets'),
      if (Directory('${w.real}/app/deleted-attachments') case final d
          when d.existsSync())
        for (final batch in d.listSync())
          Directory('${batch.path}/${p.id}.assets'),
    ];
    for (final name in p.files.keys) {
      if (!owed.any((d) => !w.missingIn(d, p).contains(name))) {
        w.failed(
          '${p.title} is listed in ${w.rel(folder)} without $name, which nothing owes',
        );
      }
    }
  }
}

/// Whether the recovery entry [f] is one of [p] and holds its words.
bool _keeps(File f, StartPage p) {
  final entry = jsonDecode(f.readAsStringSync()) as Map<String, Object?>;
  return entry['pageId'] == p.id &&
      readPage(entry['page']! as String).nodes.whereType<BoxRecord>().any(
        (b) => b.snapshotText == p.marker,
      );
}

/// Every page is listed, and its file and attachments are in one folder.
void _together(World w) {
  for (final p in w.pagesAtStart) {
    if (w.operation.letGo.contains(p.id)) continue;
    final folder = w.nb.folderOfPage(p.id);
    if (folder == null) {
      final entry = RegExp('recovery/${p.id}-[0-9a-f]+\\.entry\$');
      if (w.operation.mayWait.contains(p.id) &&
          Directory('${w.real}/app/recovery').listSync().whereType<File>().any(
            (f) => entry.hasMatch(f.path.replaceAll(r'\', '/')) && _keeps(f, p),
          )) {
        continue;
      }
      w.failed('registered again: ${p.title} is not listed');
      continue;
    }
    if (w.fileOf(p, Directory(folder)) == null) {
      w.failed('registered again: ${p.title} has no file in ${w.rel(folder)}');
    }
    for (final name in w.missingIn(Directory('$folder/${p.id}.assets'), p)) {
      w.failed(
        'registered again: ${p.title} in ${w.rel(folder)} is without $name',
      );
    }
  }
}

// The pages of [tree].
const keepId = 'aaaa000000000000';
const parentId = 'bbbb000000000000';
const childId = 'cccc000000000000';
const lastId = 'dddd000000000000';

const notNow = FileSystemException('not now');

// An open page that no operation touches, and a page with subpages, each with
// attachments.
Future<void> tree(World w, {bool two = false}) async {
  w.givePage(keepId, 'Keep', files: 1);
  w.givePage(parentId, 'Parent', files: 2, order: 1);
  w.givePage(childId, 'Child', files: 1, parent: parentId);
  if (two) w.givePage(lastId, 'Last', files: 1, order: 1, parent: parentId);
  final nb = await w.open();
  await nb.addStandaloneFolder(w.extra.path);
  expect(nb.currentId, keepId);
}

void expectAt(World w, Directory folder, Iterable<String> ids) {
  for (final p in w.pagesAtStart.where((p) => ids.contains(p.id))) {
    expect(w.placeOf(p.id), w.rel(folder.path), reason: p.title);
    expect(
      w.missingIn(Directory('${folder.path}/${p.id}.assets'), p),
      isEmpty,
      reason: p.title,
    );
  }
}

// Throws at the [n]th attachment about to be published.
void failAtAttachment(int n, [Exception error = notNow]) {
  var seen = 0;
  attachmentBeforePublishHook = (target) async {
    if (++seen == n) throw error;
  };
}
