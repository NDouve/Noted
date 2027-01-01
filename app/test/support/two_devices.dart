// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:noted/main.dart' show buildModules;
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/binder_folder_name.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'real_io.dart';

// Two devices that use one binder, and the sync client between their folders.
//
// Nothing is shared but what the client carries, one step at a time: a file, a
// folder's name, or a folder. The notebooks run without watchers; [Device.look]
// asks for what a watcher and the folder checks would have asked for, so a test
// says when each device sees what arrived.

final String _sep = Platform.pathSeparator;

/// How the folders of the two devices are joined.
enum Join {
  /// A client that knows files by path (Syncthing, a WebDAV client): a renamed
  /// folder is new files at one name and deleted files at the other.
  paths,

  /// A client that knows folders by id (OneDrive, Google Drive): a rename is one
  /// step, and of two renames of one folder one wins.
  ids,

  /// No client: both devices open the same folder, on a network share.
  share,
}

/// In which order a client by path carries what waits.
enum Order { newFirst, deletesFirst, binderFileLast, mixed }

String _last(String path) => path.split(RegExp(r'[\\/]')).lastWhere((s) => s.isNotEmpty);

bool _same(List<int>? x, List<int>? y) => x == null || y == null ? x == null && y == null : listEquals(x, y);

// What a client never carries: Noted's own temporary and set-aside files.
bool _carried(String name) => !name.contains('.cas-') && !name.endsWith('.tmp') && !name.endsWith('.noted-tmp') && !name.startsWith('.');

/// A folder in the cloud, for [Join.ids].
class _CloudFolder {
  _CloudFolder(this.name);
  String name;
  final Map<String, List<int>> files = {};
}

/// What a device's client last agreed on for a folder, for [Join.ids].
class _Bound {
  _Bound(this.name, this.identity);
  String name;
  String identity;
  final Map<String, List<int>> base = {};
}

/// One device: its settings, its recovery folder, its binder folder and a notebook.
class Device {
  Device(this.world, this.name, this.root) : home = Directory('${world.root.path}$_sep$name-home');

  final TwoDevices world;
  final String name;

  /// The folder the client keeps in step: the default binder folder, or not
  /// with [TwoDevices.shelf].
  final Directory root;
  final Directory home;
  late AppSettings settings;
  late Notebook nb;
  bool running = false;

  // For [Join.paths], by path from [root]; for [Join.ids], by the folder's id.
  final Map<String, List<int>> _base = {};
  final Map<int, _Bound> _bound = {};

  // The files of the listed folders at the last look.
  Map<String, (int, DateTime)> _seen = {};

  /// The user took the binder out of the sidebar here.
  bool removed = false;

  Directory get elsewhere => Directory('${home.path}${_sep}Elsewhere');

  Future<void> start() async {
    settings = AppSettings(File('${home.path}${_sep}app${_sep}settings.json'))
      ..defaultBinderFolder = world.shelf ? '${home.path}${_sep}Default' : root.path;
    nb = Notebook(
      PageStore(Directory('${home.path}${_sep}pages')),
      buildModules(),
      saveDelay: Duration.zero,
      bindersFile: File('${home.path}${_sep}app${_sep}binders.json'),
      recoveryDirectory: Directory('${home.path}${_sep}recovery'),
      settings: settings,
      deviceName: 'DESKTOP-$name',
      folderCheckInterval: Duration.zero,
    );
    running = true;
    await nb.load();
    await idle();
    _seen = _files();
  }

  Future<void> stop() async {
    if (!running) return;
    await idle();
    await nb.flush();
    nb.dispose();
    settings.dispose();
    running = false;
  }

  bool get _busy => nb.inFlightForTest != null || nb.renamingForTest;

  /// Until nothing runs in the notebook. A text it could neither save nor keep
  /// stays unsaved for good: then this ends after [limit].
  Future<void> idle({Duration limit = const Duration(seconds: 10)}) async {
    final end = DateTime.now().add(limit * realIoScale);
    for (var quiet = 0; quiet < 2;) {
      await nb.flush();
      await nb.discoveryIdle;
      quiet = _busy ? 0 : quiet + 1;
      if (quiet == 0 && DateTime.now().isAfter(end)) {
        world.problems.add('unsettled: $name: ${nb.inFlightForTest}');
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
  }

  // The page and binder files in the folders the watcher would watch.
  Map<String, (int, DateTime)> _files() {
    final out = <String, (int, DateTime)>{};
    for (final b in nb.binders) {
      final dir = Directory(b.path);
      if (!dir.existsSync()) continue;
      for (final f in dir.listSync().whereType<File>()) {
        final s = f.statSync();
        out[f.path] = (s.size, s.modified);
      }
    }
    return out;
  }

  /// What this device made itself since [before] is no news to its watchers.
  void made(Map<String, (int, DateTime)> before) {
    for (final e in _files().entries) {
      if (!before.containsKey(e.key)) _seen.putIfAbsent(e.key, () => e.value);
    }
  }

  /// What the watchers and the timer do with what changed since the last look.
  Future<void> look({bool foldersFirst = false}) async {
    Future<void> folders() async {
      await nb.checkFolders();
      await nb.discoverBinders();
      await idle();
    }

    if (foldersFirst) await folders();
    final now = _files();
    final copies = <String>{};
    for (final path in {..._seen.keys, ...now.keys}) {
      if (_seen[path] == now[path]) continue;
      final file = _last(path);
      if (file == binderFileName) {
        await nb.checkBinderFile(path);
      } else if (file.startsWith('noted-binder')) {
        copies.add(File(path).parent.path);
      } else if (file.endsWith(PageStore.extension)) {
        await nb.watcherLookForTest(path);
      }
    }
    for (final dir in copies) {
      await nb.refreshBinderCopies(dir);
    }
    await idle();
    await folders();
    _seen = _files();
  }

  /// The listed binder with [id], or null.
  BinderSection? binder(String id) => nb.binders.where((b) => nb.binderIdForTest(b.path) == id).firstOrNull;

  String? get standalonePage => nb.tree.roots.where((p) => nb.binderOfPage(p.id) == null).firstOrNull?.id;

  /// Leaves the open page, so that nothing of a binder is open.
  Future<void> leave() async {
    if (standalonePage case final page?) {
      await nb.open(page);
    } else {
      await nb.createPage();
    }
    await idle();
  }

  /// The binders and pages shown, by binder id. A binder that can't be used says why.
  List<String> shown() {
    final out = <String>[];
    void pages(String? path) {
      void walk(PageTree tree, PageMeta n, String indent) {
        out.add('$indent${n.id} ${n.title}');
        for (final c in tree.childrenOf(n.id)) {
          walk(tree, c, '$indent  ');
        }
      }

      final tree = path == null ? nb.tree : nb.binders.firstWhere((b) => b.path == path).tree;
      for (final n in tree.roots) {
        walk(tree, n, '    ');
      }
    }

    for (final b in nb.binders) {
      out.add('${nb.binderIdForTest(b.path)} ${_last(b.path)} ${b.missing ? '' : '"${b.title}" '}${b.status.name}${b.missing ? ' missing' : ''}${b.other == null ? '' : ' other'}');
      if (b.available) pages(b.path);
    }
    pages(null);
    return out;
  }
}

/// A text someone typed, and where it belongs.
class Typed {
  Typed(this.text, this.binder, this.page);
  final String text;
  final String binder, page;

  /// The user deleted the page or the folder it was in.
  bool deleted = false;
}

class TwoDevices {
  TwoDevices(this.root, this.join, {this.seed = 0, this.order = Order.newFirst, this.firstRenameWins = false, this.shelf = false}) : rng = Random(seed) {
    a = Device(this, 'A', Directory('${root.path}${_sep}A'));
    b = Device(this, 'B', join == Join.share ? a.root : Directory('${root.path}${_sep}B'));
  }

  final Directory root;
  final Join join;
  final Order order;

  /// Of two renames of one folder ([Join.ids]), whether the first to reach the
  /// cloud wins, or the last.
  final bool firstRenameWins;

  /// The folder in step isn't the default binder folder on either device: each
  /// lists the binder because its user opened it.
  final bool shelf;
  final int seed;
  final Random rng;
  late final Device a, b;
  List<Device> get devices => [a, b];

  final List<String> trace = [];
  final List<String> problems = [];
  final List<Typed> typed = [];
  int _count = 0;

  // The cloud: by path, or by folder id.
  final Map<String, List<int>> _cloud = {};
  final Map<int, _CloudFolder> _folders = {};
  int _nextFolder = 1;

  /// The binder both devices list, and its pages.
  late final String binderId;
  final List<String> pages = [];

  /// The page a user moved out of the binder: it belongs in both places after an edit elsewhere.
  String? movedPage;

  /// The user deleted the binder's folder, or took it out of the synced folder: a page changed
  /// elsewhere meanwhile comes back alone, as such a client does it.
  bool folderGone = false;

  // Page ids are random: by the order they were made in, a seed gives the same run.
  final List<String> _made = [];
  String _stable(String name) {
    for (final (i, id) in _made.indexed) {
      if (name.contains(id)) return name.replaceAll(id, 'p${1000 + i}');
    }
    return name;
  }

  /// The binder's folder began with a name the user gave it, which isn't its title:
  /// only the command changes it.
  bool namedByHand = false;

  /// How many times the command renamed the folder.
  int commandsRun = 0;

  /// Both devices running, with one binder of two pages that both list. Its folder has
  /// a name Noted gave it, or with [byHand] one the user did.
  Future<void> start({bool byHand = false}) async {
    namedByHand = byHand;
    final folder = byHand ? 'Shelf seven' : 'New binder';
    for (final d in devices) {
      d.root.createSync(recursive: true);
      d.elsewhere.createSync(recursive: true);
    }
    await a.start();
    final here = '${a.root.path}$_sep$folder';
    if (shelf || byHand) Directory(here).createSync();
    if (byHand) File('$here$_sep$binderFileName').writeAsStringSync(Binder.create(id: 'aaaaaaaaaaaaaaaa', title: 'Orchard', color: 'blue').write());
    final made = shelf || byHand ? await a.nb.addBinder(here) : await a.nb.createBinder(name: folder);
    binderId = made.binder!.id;
    for (var i = 0; i < 2; i++) {
      pages.add(await a.nb.createPage(binderPath: made.path));
      await a.nb.rename(pages.last, 'Page $i');
      await _type(a, pages.last, binderId);
    }
    await a.leave();
    await syncAll();
    await b.start();
    if (shelf) await b.nb.addBinder('${b.root.path}$_sep$folder');
    await b.look();
    await a.look();
    await syncAll();
    if (b.binder(binderId)?.available != true) throw StateError('B does not list the binder');
    trace.clear();
  }

  Future<void> dispose() async {
    for (final d in devices) {
      await d.stop();
    }
  }

  // What the user does ---------------------------------------------------------

  static Map<String, Object?> _doc(String text) => {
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

  // Types into the page [page] of [binder]: a new box, and with [over] also into the
  // first box that is there.
  Future<bool> _type(Device d, String page, String binder, {bool over = false}) async {
    if (!_made.contains(page)) _made.add(page);
    await d.nb.open(page);
    final c = d.nb.current;
    if (c == null || c.page.id != page || c.readOnly) return false;
    final codec = c.modules.codecs.codecFor('noted.note')!;
    final text = 'typed${d.name}${++_count}.';
    final box = commitBox(createBox(codec, Bounds(10, 60.0 * _count, 200, 40)), codec, codec.decode(_doc(text), 1));
    c.insertBox(box);
    typed.add(Typed(text, binder, page));
    if (over && c.page.nodes.first is BoxRecord) {
      final first = 'over${d.name}$_count.';
      final was = c.page.nodes.first.toRaw();
      if (c.editBox(c.page.nodes.first.id, codec.decode(_doc(first), 1)) != null) {
        // What it replaces is gone because the user typed over it.
        typed
          ..removeWhere((t) => t.page == page && was.toString().contains(t.text))
          ..add(Typed(first, binder, page));
      }
    }
    await d.idle();
    return true;
  }

  // The user deletes what is on [d]'s disk at [path]: what is typed there goes.
  void _deletes(String path) {
    final text = [
      if (FileSystemEntity.isDirectorySync(path))
        for (final f in Directory(path).listSync(recursive: true).whereType<File>()) f.readAsStringSync()
      else if (File(path).existsSync())
        File(path).readAsStringSync(),
    ].join();
    for (final t in typed) {
      if (text.contains(t.text)) t.deleted = true;
    }
  }

  /// The user of [d] does [what] to the binder. A title is "Work" with [same], else the
  /// device's own. What can't be done now (the binder isn't there) is noted in the
  /// trace and skipped; the command refused while the folder is there is a problem.
  Future<void> act(Device d, String what, {bool same = false}) async {
    final section = d.binder(binderId);
    final before = d._files();
    final title = same ? 'Work' : 'Work of ${d.name}';
    trace.add('${d.name}: $what${what.startsWith('title') || what == 'command' || what == 'outside' ? ' "$title"' : ''}');
    void skip(Object why) => trace.add('${d.name}:   not done: $why');
    if (section == null) return skip('the binder is not listed');
    final path = section.path;
    if (!section.available && what != 'remove') return skip('the binder is not available');
    final there = Directory(path).existsSync();
    final page = pages[identical(d, a) ? 0 : pages.length - 1];
    try {
      switch (what) {
        case 'title':
          await d.nb.updateBinder(path, title: title);
        case 'command':
          final named = !folderNameFits(_last(path), section.title);
          await d.nb.updateBinder(path, title: title);
          await d.idle();
          final now = d.binder(binderId)!.path;
          // A folder the user named keeps its name until the command, and follows after it.
          if (namedByHand && named && there && now != path) problems.add('command: ${d.name} renamed "${_last(path)}" before the command');
          if (folderNameFits(_last(now), title)) {
            skip('the folder has the title');
          } else {
            await d.nb.renameBinderFolderToTitle(now);
            await d.idle();
            commandsRun++;
            final to = d.binder(binderId)?.path;
            if (to == null || !folderNameFits(_last(to), title) || !Directory(to).existsSync() || Directory(now).existsSync()) {
              problems.add('command: ${d.name} left the binder in "${to == null ? null : _last(to)}", not "$title"');
            }
          }
        case 'outside':
          final to = '${d.root.path}$_sep$title';
          if (Directory(to).existsSync()) return skip('the name is taken');
          Directory(path).renameSync(to);
        case 'moveAway':
          Directory(path).renameSync('${d.elsewhere.path}$_sep${_last(path)}');
          folderGone = true;
        case 'remove':
          await d.nb.removeBinder(path);
          d.removed = true;
        case 'deleteFolder':
          _deletes(path);
          Directory(path).deleteSync(recursive: true);
          folderGone = true;
        case 'edit' || 'editOpen' || 'editSame' || 'editSameOpen':
          if (!await _type(d, what.startsWith('editSame') ? pages.first : page, binderId, over: what.startsWith('editSame'))) skip('read-only');
          if (!what.endsWith('Open')) await d.leave();
        case 'movePage':
          final target = d.standalonePage;
          await d.nb.move(pages.first, parentId: target);
          movedPage = pages.first;
        case 'deletePage':
          _deletes('${d.nb.folderOfPage(pages.first) ?? path}$_sep${pages.first}${PageStore.extension}');
          await d.nb.delete(pages.first);
          await d.nb.discardPendingDelete();
        case 'newPage':
          final made = await d.nb.createPage(binderPath: path);
          await d.nb.rename(made, 'New on ${d.name}');
          await _type(d, made, binderId);
          await d.leave();
        case 'newBinder':
          final made = await d.nb.createBinder();
          final id = made.binder!.id;
          await d.nb.updateBinder(made.path, title: 'Work');
          await d.idle();
          await _type(d, await d.nb.createPage(binderPath: d.binder(id)!.path), id);
          await d.leave();
        default:
          throw ArgumentError(what);
      }
    } on NotebookException catch (e) {
      skip(e.message);
      if (what == 'command' && there) problems.add('refused: ${d.name}: ${e.message}');
    } on FileSystemException catch (e) {
      skip(e.message);
    }
    await d.idle();
    d.made(before);
  }

  /// [count] things the users do, drawn from [ops], with syncing, looks and starts between.
  Future<void> walk(int count, List<String> ops) async {
    for (var i = 0; i < count; i++) {
      final d = devices[rng.nextInt(2)];
      await act(d, ops[rng.nextInt(ops.length)], same: rng.nextInt(3) == 0);
      switch (rng.nextInt(5)) {
        case 0:
          await syncAll();
        case 1 || 2:
          await _partly(1 + rng.nextInt(4));
        case 3:
          await _restart(devices[rng.nextInt(2)]);
      }
    }
  }

  Future<void> _restart(Device d) async {
    trace.add('start ${d.name} again');
    await d.stop();
    await d.start();
  }

  // Some steps of the client, with a look after some of them.
  Future<void> _partly(int times) async {
    for (var i = 0; i < times; i++) {
      final d = devices[rng.nextInt(2)];
      for (var k = 1 + rng.nextInt(3); k > 0; k--) {
        step(d);
      }
      if (rng.nextBool()) await _look(d);
    }
  }

  // The client -----------------------------------------------------------------

  // The files the client carries under [dir], by path from it.
  static Map<String, List<int>> _read(Directory dir) => {
    if (dir.existsSync())
      for (final f in dir.listSync(recursive: true, followLinks: false).whereType<File>())
        if (_carried(_last(f.path))) f.path.substring(dir.path.length + 1).replaceAll(_sep, '/'): f.readAsBytesSync(),
  };

  // The name a client gives the second version of [file].
  String _copyName(Device d, String file) {
    final dot = file.lastIndexOf('.');
    final stem = file.substring(0, dot), ext = file.substring(dot);
    final k = ++_count;
    return switch (rng.nextInt(join == Join.ids ? 2 : 3)) {
      0 => '$stem-DESKTOP-${d.name}$k$ext',
      1 => '$stem ($k)$ext',
      _ => '$stem (conflicted copy 2026-02-01 ${k.toString().padLeft(6, '0')})$ext',
    };
  }

  // Carries the file [n] either way between [dir] and [cloud], which last agreed
  // on [base]. A delete loses to a change.
  void _carry(Device d, Directory dir, Map<String, List<int>> cloud, Map<String, List<int>> base, String n) {
    File at(String name) => File('${dir.path}$_sep${name.replaceAll('/', _sep)}');
    void put(String name, List<int> bytes) => at(name)
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(bytes);
    final mine = at(n).existsSync() ? at(n).readAsBytesSync() : null;
    final theirs = cloud[n], was = base[n];
    void agree(List<int>? bytes) => bytes == null ? base.remove(n) : base[n] = bytes;
    if (_same(mine, theirs)) return agree(mine);
    if (_same(mine, was) || mine == null) {
      if (mine == null && _same(theirs, was)) {
        cloud.remove(n);
        return agree(null);
      }
      if (theirs == null) {
        at(n).deleteSync();
        // The client takes the folder with the last file it held.
        for (var p = at(n).parent; p.path.length > d.root.path.length && p.listSync().isEmpty; p = p.parent) {
          if (cloud.keys.any((k) => at(k).path.startsWith('${p.path}$_sep'))) break;
          p.deleteSync();
        }
      } else {
        put(n, theirs);
      }
      return agree(theirs);
    }
    if (_same(theirs, was) || theirs == null) {
      cloud[n] = mine;
      return agree(mine);
    }
    // Both changed: the cloud's stays at the name, this device's becomes a copy.
    final copy = _copyName(d, n);
    put(copy, mine);
    cloud[copy] = mine;
    base[copy] = mine;
    put(n, theirs);
    agree(theirs);
  }

  List<String> _waiting(Map<String, List<int>> local, Map<String, List<int>> cloud, Map<String, List<int>> base) => [
    for (final n in {...local.keys, ...cloud.keys, ...base.keys})
      if (!_same(local[n], cloud[n]) || !_same(local[n], base[n])) n,
  ]..sort((x, y) => _stable(x).compareTo(_stable(y)));

  String _pick(List<String> waiting, Map<String, List<int>> local, Map<String, List<int>> cloud) {
    if (order == Order.mixed) return waiting[rng.nextInt(waiting.length)];
    bool deletes(String n) => local[n] == null || cloud[n] == null && _isGone(n);
    int rank(String n) => switch (order) {
      Order.newFirst => deletes(n) ? 1 : 0,
      Order.deletesFirst => deletes(n) ? 0 : 1,
      _ => n.endsWith(binderFileName) ? 1 : 0,
    };
    return waiting.reduce((x, y) => rank(y) < rank(x) ? y : x);
  }

  bool _isGone(String n) => devices.any((d) => d._base.containsKey(n));

  static String _identity(String path) {
    final s = fileStamp(path)!;
    return '${s.volume}/${s.fileId}';
  }

  /// Carries one thing for [d]. False when there was nothing to carry.
  bool step(Device d) => switch (join) {
    Join.share => false,
    Join.paths => _stepPaths(d),
    Join.ids => _stepIds(d),
  };

  bool _stepPaths(Device d) {
    final local = _read(d.root);
    final waiting = _waiting(local, _cloud, d._base);
    if (waiting.isEmpty) return false;
    final n = _pick(waiting, local, _cloud);
    trace.add('sync ${d.name}: $n ${local[n] == null ? '-' : 'here'}/${_cloud[n] == null ? '-' : 'cloud'}');
    _carry(d, d.root, _cloud, d._base, n);
    return true;
  }

  bool _stepIds(Device d) {
    bool did(String what) {
      trace.add('sync ${d.name}: $what');
      return true;
    }

    final here = {for (final e in d.root.listSync().whereType<Directory>()) _identity(e.path): e.path};
    final known = {for (final e in d._bound.entries) e.value.identity: e.key};
    // A name in the root that nothing has.
    String free(String name, bool Function(String) taken) {
      if (!taken(name)) return name;
      for (var i = 1; ; i++) {
        if (!taken('$name ($i)')) return '$name ($i)';
      }
    }

    bool inCloud(String name) => _folders.values.any((f) => f.name.toLowerCase() == name.toLowerCase());
    // Folders that are new, renamed or gone here.
    for (final e in here.entries) {
      final id = known[e.key], name = _last(e.value);
      if (id == null) {
        // The same name in the cloud is the same folder.
        final there = _folders.entries.where((f) => f.value.name == name && !d._bound.containsKey(f.key)).firstOrNull?.key;
        final now = there ?? _nextFolder++;
        if (there == null) _folders[now] = _CloudFolder(free(name, inCloud));
        d._bound[now] = _Bound(name, e.key);
        return did('folder "$name" ${there == null ? 'sent' : 'joined'}');
      }
      final bound = d._bound[id]!, cloud = _folders[id];
      if (cloud == null || name == bound.name && cloud.name == bound.name) continue;
      if (name != bound.name && (cloud.name == bound.name || !firstRenameWins)) {
        cloud.name = '';
        cloud.name = free(name, inCloud);
        bound.name = name;
        return did('folder renamed "$name" sent${cloud.name == name ? '' : ' as "${cloud.name}"'}');
      }
      if (name == cloud.name) {
        bound.name = name;
        return did('folder "$name" agreed');
      }
      final to = '${d.root.path}$_sep${cloud.name}';
      if (Directory(to).existsSync()) {
        // Taken here by a folder that isn't known in the cloud by that name.
        final other = '${d.root.path}$_sep${free(cloud.name, (n) => Directory('${d.root.path}$_sep$n').existsSync())}';
        Directory(e.value).renameSync(other);
        cloud.name = bound.name = _last(other);
        return did('folder "$name" becomes "${bound.name}", its name is taken');
      }
      Directory(e.value).renameSync(to);
      bound.name = cloud.name;
      return did('folder "$name" becomes "${cloud.name}"');
    }
    for (final e in d._bound.entries.toList()) {
      final cloud = _folders[e.key];
      if (!here.containsKey(e.value.identity)) {
        // Deleted here: what changed in the cloud since stays.
        d._bound.remove(e.key);
        if (cloud == null) return did('folder "${e.value.name}" gone on both');
        cloud.files.removeWhere((n, bytes) => _same(bytes, e.value.base[n]));
        if (cloud.files.isEmpty) _folders.remove(e.key);
        return did('folder "${e.value.name}" deleted${cloud.files.isEmpty ? '' : ', but for ${cloud.files.keys}'}');
      }
      if (cloud == null) {
        // Deleted in the cloud: what changed here since stays, as a new folder.
        final dir = Directory(here[e.value.identity]!);
        _read(dir).forEach((n, bytes) {
          if (_same(bytes, e.value.base[n])) File('${dir.path}$_sep${n.replaceAll('/', _sep)}').deleteSync();
        });
        d._bound.remove(e.key);
        if (_read(dir).isEmpty) dir.deleteSync(recursive: true);
        return did('folder "${e.value.name}" taken away');
      }
    }
    for (final e in _folders.entries) {
      if (d._bound.containsKey(e.key)) continue;
      final dir = Directory('${d.root.path}$_sep${e.value.name}')..createSync();
      d._bound[e.key] = _Bound(e.value.name, _identity(dir.path));
      return did('folder "${e.value.name}" arrives');
    }
    for (final e in d._bound.entries) {
      final dir = Directory(here[e.value.identity]!);
      final local = _read(dir), cloud = _folders[e.key]!.files;
      final waiting = _waiting(local, cloud, e.value.base);
      if (waiting.isEmpty) continue;
      final n = _pick(waiting, local, cloud);
      final bound = e.value;
      _carry(d, dir, cloud, bound.base, n);
      return did('${bound.name}/$n');
    }
    return false;
  }

  Future<void> syncAll() async {
    for (var moved = true, i = 0; moved && i < 500; i++) {
      moved = step(a);
      moved = step(b) || moved;
    }
  }

  // The end --------------------------------------------------------------------

  // All that could change on a disk or in the cloud, by path.
  Map<String, String> _world() => {
    for (final d in devices)
      for (final f in [
        if (d.root.existsSync()) ...d.root.listSync(recursive: true),
        ...d.elsewhere.listSync(recursive: true),
        if (Directory('${d.home.path}${_sep}pages').existsSync()) ...Directory('${d.home.path}${_sep}pages').listSync(recursive: true),
        if (Directory('${d.home.path}${_sep}recovery').existsSync()) ...Directory('${d.home.path}${_sep}recovery').listSync(recursive: true),
      ])
        f.path: f is File ? String.fromCharCodes(f.readAsBytesSync()) : 'folder',
  };

  static List<String> _changed(Map<String, String> x, Map<String, String> y) => [
    for (final k in {...x.keys, ...y.keys})
      if (x[k] != y[k]) '${x[k] == null ? '+' : y[k] == null ? '-' : '~'}$k',
  ];

  /// Syncs and looks until nothing changes, with small steps at first: a device may
  /// look after any of them.
  Future<void> settle({int partial = 0}) async {
    await _partly(partial);
    var before = _world();
    var last = const <String>[];
    for (var i = 0; i < 12; i++) {
      await syncAll();
      for (final d in devices) {
        await _look(d);
      }
      await syncAll();
      final now = _world();
      last = _changed(before, now);
      if (last.isEmpty) return;
      before = now;
    }
    problems.add('loops: $last');
  }

  Future<void> _look(Device d) async {
    trace.add('look ${d.name}');
    await d.look(foldersFirst: rng.nextBool());
  }

  /// Everything is left, synced and looked at; then what the notebooks show and what is
  /// on the disks is checked, and each notebook is started again. The problems
  /// found, each with a word for its kind first.
  Future<List<String>> finish() async {
    await settle();
    for (final d in devices) {
      await d.leave();
      await d.nb.discardPendingDelete();
      await d.idle();
    }
    await settle();
    trace.add('settled');
    _checkFiles();
    _checkShown();
    // A start shows the same and changes no file.
    final before = _world();
    for (final d in devices) {
      final live = d.shown();
      await d.stop();
      await d.start();
      await d.look();
      final fresh = d.shown();
      if (live.join('\n') != fresh.join('\n')) problems.add('restart: ${d.name} showed\n${live.join('\n')}\nand after a start\n${fresh.join('\n')}');
    }
    await syncAll();
    final changed = _changed(before, _world());
    if (changed.isNotEmpty) problems.add('restart: changed $changed');
    return problems;
  }

  void _checkFiles() {
    for (final t in typed) {
      if (t.deleted) continue;
      final at = <String>{}, wrong = <String>{};
      for (final d in devices) {
        for (final top in [d.root, d.elsewhere, Directory('${d.home.path}${_sep}pages'), Directory('${d.home.path}${_sep}recovery')]) {
          if (!top.existsSync()) continue;
          for (final f in top.listSync(recursive: true).whereType<File>()) {
            if (!String.fromCharCodes(f.readAsBytesSync()).contains(t.text)) continue;
            at.add(f.path);
            if (top.path != d.root.path && top.path != d.elsewhere.path) continue;
            if (t.page == movedPage) continue;
            if (_binderAt(f.parent) case final id? when id != t.binder) wrong.add(f.path);
          }
        }
      }
      if (at.isEmpty) problems.add('lost: ${t.text} of page ${t.page}');
      if (wrong.isNotEmpty) problems.add('wrong binder: ${t.text} is in $wrong');
      if (at.isEmpty || t.page == movedPage || at.any((p) => devices.any((d) => p.startsWith('${d.elsewhere.path}$_sep')))) continue;
      // Each device that has the binder shows it.
      for (final d in devices) {
        final s = d.binder(t.binder);
        if (s == null || !s.available) continue;
        final folder = d.nb.binderOfPage(t.page);
        final shown = folder == null ? null : File('$folder$_sep${t.page}${PageStore.extension}');
        if (folder != s.path || !shown!.existsSync() || !shown.readAsStringSync().contains(t.text)) {
          problems.add('hidden: ${d.name} doesn\'t show ${t.text}, which is in ${at.map((p) => p.substring(root.path.length + 1)).toList()}');
        }
      }
    }
    for (final d in join == Join.share ? [a] : devices) {
      final byId = <String, List<String>>{};
      for (final dir in d.root.listSync().whereType<Directory>()) {
        final id = _binderAt(dir);
        if (id == null) {
          if (folderGone && dir.listSync().isNotEmpty) continue;
          problems.add('half folder: ${d.name}/${_last(dir.path)} ${dir.listSync().map((e) => _last(e.path)).toList()}');
        } else {
          (byId[id] ??= []).add(_last(dir.path));
        }
      }
      byId.forEach((id, names) {
        if (names.length > 1) problems.add('twice: ${d.name} has binder $id in $names');
      });
    }
  }

  static String? _binderAt(Directory dir) {
    final f = File('${dir.path}$_sep$binderFileName');
    try {
      return f.existsSync() ? Binder.parse(f.readAsStringSync()).id : null;
    } on BinderFormatException {
      return null;
    }
  }

  void _checkShown() {
    for (final d in devices) {
      if (d.removed && d.binder(binderId) != null) problems.add('back: ${d.name} lists the binder that was removed there');
    }
    List<String> of(Device d) => [
      for (final b in d.nb.binders)
        if (b.available && (d.nb.binderIdForTest(b.path) != binderId || !devices.any((x) => x.removed)))
          '${d.nb.binderIdForTest(b.path)} ${_last(b.path)} "${b.title}"',
    ]..sort();
    final x = of(a), y = of(b);
    if (x.join('|') != y.join('|')) {
      String all(Device d) => [for (final b in d.nb.binders) '${_last(b.path)} ${b.status.name} (${b.reason})'].join(', ');
      problems.add('apart: A lists ${all(a)}; B lists ${all(b)}');
    }
  }

  /// What happened, for a failure.
  String report() => [...trace, '--', ...problems].join('\n');
}
