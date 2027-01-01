// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Open binder > parent (Open) > child > grandchild, the last two inheriting,
// and an oracle of the child's access that reads the parent's file itself
// (0109: a page above counts as Guarded unless its file reads now).

import 'dart:async';
import 'dart:io';

import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted/src/save_trouble.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/dataless.dart' show debugDatalessPaths, debugMarkDataless;

import 'notebook_folder.dart';
import 'raw_fields.dart';

/// The ways the parent's file can't be read.
enum Bad { gone, dataless, notText, notAPage, fieldTwice, readFails }

/// How the parent stands in the notebook.
enum Stand { listed, edited, preview }

/// Runs [afterScan] once a scan has read its files, before the notebook has
/// taken in what it read.
class _ScanStore extends PageStore {
  _ScanStore(super.directory, this.afterScan);
  final Future<void> Function(Directory folder) afterScan;

  @override
  Future<List<PageEntry>> scan({
    bool createFolder = true,
    bool sweep = true,
    bool stamps = false,
    void Function(String path)? afterFileRead,
    Map<String, String> registered = const {},
    CoordinationCheck? expect,
    bool Function()? stillAllowed,
  }) async {
    final read = await super.scan(createFolder: createFolder, sweep: sweep, stamps: stamps, afterFileRead: afterFileRead, registered: registered, expect: expect, stillAllowed: stillAllowed);
    await afterScan(directory);
    return read;
  }
}

/// Runs what [landing] gives once a folder job is over and the folder is free,
/// before its caller has the result.
class _LandingLocks extends FolderLocks {
  _LandingLocks(this.landing);
  final Future<void>? Function(Directory folder) landing;

  @override
  Future<T> run<T>(Directory folder, Future<T> Function() job) async {
    final result = await super.run(folder, job);
    await landing(folder);
    return result;
  }
}

class ParentWorld {
  late Directory root;
  late Notebook nb;
  late String binder, other, binderId, parent, child, grandchild;
  late String openText, guardedText;

  /// A replay of a kept edit stops, so a page with one is shown as a preview.
  bool stop = true;

  /// A read of the parent's file fails.
  bool held = false;

  /// The user chose Open for the parent on screen and it is not saved yet.
  bool unsavedOpen = false;
  bool _choosing = false;

  /// The file was changed and the notebook has not looked at it since.
  bool _unseen = false;

  /// What each callback saw that the rule doesn't allow.
  final List<String> loose = [];
  String step = 'setup';
  bool _watching = false;
  bool _wasOpen = false;

  /// The binder is read-only on this device, from the next restart.
  bool pullOnly = false;

  /// Runs between the next scan of the binder's folder and its result.
  Future<void> Function()? afterScanOnce;

  /// Runs once the next scan of the binder's folder is over and the folder is
  /// free, before the notebook lists what it read.
  Future<void> Function()? beforeListOnce;
  Future<void> Function()? _beforeList;

  /// Runs at the points of the notebook's sync hook, after the look.
  Future<void> Function(String point, String path)? onPoint;

  Directory get recovery => Directory('${root.path}/rec');

  /// Where a test moves the binder's folder to, so that it is gone: not beside
  /// its old place, where a folder check finds it under its new name.
  String awayFolder() {
    final gone = Directory('${root.path}/gone')..createSync();
    return '${gone.path}${Platform.pathSeparator}B';
  }

  Future<void> start() async {
    root = await Directory.systemTemp.createTemp('noted_parent');
    await Directory('${root.path}/pages').create();
    nb = make();
    await nb.load();
    Future<String> add(String name) async {
      final b = await nb.addBinder((await Directory('${root.path}/$name').create()).path);
      await nb.setBinderAiAccess(b.path, AiAccess.open);
      return b.path;
    }

    binder = await add('B');
    other = await add('C');
    binderId = nb.binders.firstWhere((b) => b.path == binder).binder!.id;
    parent = await nb.createPage(binderPath: binder);
    child = await nb.createPage(parentId: parent);
    grandchild = await nb.createPage(parentId: child);
    await nb.setAiAccess(parent, AiAccess.open);
    await nb.open(grandchild);
    await nb.flush();
    openText = file.readAsStringSync();
    final p = readPage(openText);
    guardedText = writePage(p.withMeta(p.meta.withAiAccess(AiAccess.guarded)));
    _wasOpen = true;
    _watching = true;
  }

  Future<void> stopAll() async {
    _watching = false;
    debugDatalessPaths = null;
    nb.dispose();
    await deleteTestFolder(root);
  }

  Notebook make() {
    final n = Notebook(
      PageStore(Directory('${root.path}/pages')),
      buildModules(),
      saveDelay: const Duration(hours: 1),
      bindersFile: File('${root.path}/app/binders.json'),
      recoveryDirectory: recovery,
      cacheDirectory: Directory('${root.path}/cache'),
      folderCheckInterval: Duration.zero,
      busyReadWindow: Duration.zero,
      readOnlyRoots: [if (pullOnly) binder],
      folderLocks: _LandingLocks((folder) {
        final f = _beforeList;
        if (f == null || folder.path != binder) return null;
        _beforeList = null;
        return f();
      }),
      storeFactory: (d) => _ScanStore(d, (folder) async {
        final f = afterScanOnce;
        if (f == null && beforeListOnce == null || folder.path != binder) return;
        _beforeList = beforeListOnce;
        beforeListOnce = null;
        if (f == null) return;
        afterScanOnce = null;
        await f();
      }),
    );
    n.syncHook = (point, path) async {
      if (identical(n, _nb)) look('hook $point');
      await onPoint?.call(point, path);
      if (stop && point == 'recover-reread') throw const FileSystemException('the replay stops');
      if (held && point == 'check-read' && path.endsWith('$parent.canvas')) throw const FileSystemException('held');
    };
    n.addListener(() => identical(n, _nb) ? look('listener') : null);
    n.onPageContent = (_, _) => identical(n, _nb) ? look('content') : null;
    return n;
  }

  Notebook? get _nb {
    try {
      return nb;
    } on Error {
      return null;
    }
  }

  /// The parent's file, wherever it is now, or was last.
  File get file {
    for (final d in [binder, other]) {
      final f = File('$d${Platform.pathSeparator}$parent.canvas');
      if (f.existsSync()) return _file = f;
    }
    return _file;
  }

  late File _file;

  /// The parent's file reads now, and what it says.
  PageMeta? get _onDisk {
    try {
      if (held || (debugDatalessPaths?.isNotEmpty ?? false)) return null;
      final p = readPage(decodePageBytes(file.readAsBytesSync()));
      return p.id == parent ? p.meta : null;
    } on Object {
      return null;
    }
  }

  static bool _opens(PageMeta m) => m.aiAccess == null || m.aiAccess == AiAccess.open;

  /// What the rule allows the child now, by the parent's file.
  bool get mayBeOpen {
    final m = _onDisk;
    if (m != null && _opens(m)) return true;
    // While the choice is being made, the header on screen tells if it was taken.
    final chosen = unsavedOpen || _choosing && nb.current?.page.meta.aiAccess == AiAccess.open;
    return (m != null || _unseen) && chosen && nb.currentId == parent && nb.trouble.kind != TroubleKind.preview;
  }

  bool get _isOpen =>
      nb.aiAccessFor(child).value == AiAccess.open ||
      nb.aiAccessFor(grandchild).value == AiAccess.open ||
      nb.aiReadablePages(AiCodeTarget.binder(binderId)).any((id) => id == child || id == grandchild);

  /// In a callback: the child, once Guarded, is Open again only when the
  /// file allows it. (Before a check reads a changed file nothing is known of
  /// it, so staying Open is no fault here; [settled] judges the end.)
  void look(String where) {
    if (!_watching) return;
    final now = _isOpen;
    if (now && !_wasOpen && !mayBeOpen) loose.add('$step: opened in $where');
    _wasOpen = now;
  }

  /// Runs [what] as the step [name]. [checked]: the notebook has looked at the
  /// parent's file by the end of it, so what it says counts.
  Future<void> run(String name, Future<void> Function() what, {bool checked = true}) async {
    step = name;
    await what();
    // The files of a binder that is gone are not looked at (and AI reads none).
    final at = file.parent.path;
    checked = checked && nb.binders.any((b) => b.path == at && (b.available || b.readOnly));
    if (checked) _unseen = false;
    if (_onDisk case final m? when _opens(m)) unsavedOpen = false;
    look('the end');
    if (checked && _isOpen && !mayBeOpen) loose.add('$name: open at the end');
  }

  bool get childOpen => nb.aiAccessFor(child).value == AiAccess.open && nb.aiAccessFor(grandchild).value == AiAccess.open;

  Future<void> check() => nb.checkFile(file.path);

  /// The user chooses [a] for the parent.
  Future<void> choose(AiAccess a) async {
    _choosing = true;
    try {
      await nb.setAiAccess(parent, a);
      unsavedOpen = a == AiAccess.open && nb.current?.page.meta.aiAccess == a;
    } finally {
      _choosing = false;
    }
  }

  /// Puts the parent's file in state [b].
  Future<void> spoil(Bad b) async {
    readable();
    _unseen = true;
    final f = file;
    switch (b) {
      case Bad.gone:
        if (f.existsSync()) f.deleteSync();
      case Bad.dataless:
        debugMarkDataless(f.path);
      case Bad.notText:
        f.writeAsBytesSync([0xC3, 0x28, 0xFF]);
      case Bad.notAPage:
        f.writeAsStringSync('not a page');
      case Bad.fieldTwice:
        f.writeAsStringSync(openText);
        addPageField(f, '"nodes":[]');
      case Bad.readFails:
        held = true;
        f.writeAsStringSync('$openText\n');
    }
  }

  /// The binder's own file.
  File get binderFile => File('$binder${Platform.pathSeparator}$binderFileName');
  String? _binderText;
  bool get binderSpoiled => _binderText != null;

  /// The binder's file is damaged, or [another] binder's takes its place.
  void spoilBinder({required bool another}) {
    final f = binderFile;
    if (_binderText == null && !f.existsSync()) return; // its folder is away
    _binderText ??= f.readAsStringSync();
    f.writeAsStringSync(another ? Binder.create(title: 'Another', color: binderPalette.first).write() : 'not a binder');
  }

  void removeBinderFile() {
    if (!binderFile.existsSync()) return;
    _binderText ??= binderFile.readAsStringSync();
    binderFile.deleteSync();
  }

  void returnBinder() {
    if (_binderText case final text?) binderFile.writeAsStringSync(text);
    _binderText = null;
  }

  void readable() {
    held = false;
    debugDatalessPaths = null;
  }

  /// A readable version of the file.
  Future<void> put(AiAccess a) async {
    final f = file;
    readable();
    _unseen = true;
    f.writeAsStringSync(a == AiAccess.open ? openText : guardedText);
  }

  Future<void> restart() async {
    _watching = false;
    nb.dispose();
    nb = make();
    await nb.load();
    unsavedOpen = false;
    _wasOpen = _isOpen;
    _watching = true;
  }

  /// The app starts with an edit of the parent kept: [says] its AI access,
  /// made over [over]; the file holds [disk].
  Future<void> keepEdit({AiAccess says = AiAccess.open, AiAccess over = AiAccess.open, AiAccess disk = AiAccess.open}) async {
    _watching = false;
    nb.dispose();
    await put(disk);
    final baseText = over == AiAccess.open ? openText : guardedText;
    final base = readPage(baseText);
    await RecoveryStore(recovery).write(
      folder: file.parent.path,
      page: base.withMeta(base.meta.withTitle('Kept').withAiAccess(says)),
      baseText: baseText,
      time: DateTime.now(),
    );
    nb = make();
    await nb.load();
    _wasOpen = _isOpen;
    _watching = true;
  }

  Future<void> stand(Stand s) async {
    switch (s) {
      case Stand.listed:
        await nb.open(grandchild);
      case Stand.edited:
        await nb.open(parent);
      case Stand.preview:
        await keepEdit();
        await nb.open(parent);
        if (nb.trouble.kind != TroubleKind.preview) throw StateError('not a preview');
    }
  }
}
