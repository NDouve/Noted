// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A device of the versions model that is a real Notebook on folders of its own,
// in a process whose files and clock the test holds (versions_process.dart).
// People act through the calls the canvas and the conflict dialog make.

import 'dart:convert';
import 'dart:io';

import 'package:noted/main.dart' show buildModules;
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/recovery_lock.dart';
import 'package:noted_box_code/noted_box_code.dart' show CodeData, CodeEdit;
import 'package:noted_box_encrypted/noted_box_encrypted.dart' show EncryptedBoxData, EncryptedCodec;
// ignore: implementation_imports
import 'package:noted_box_encrypted/src/seal.dart' show openBody;
// ignore: implementation_imports
import 'package:noted_box_note/src/note_page_undo.dart' show NoteDocumentEdit, plainNotePageUndo;
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import '../../../packages/boxes/encrypted/test/support.dart' show sealBodyFor, sealedData;
import 'versions_device.dart';
import 'versions_page.dart';
import 'versions_process.dart';
import 'versions_steps.dart';
import 'versions_world.dart';

// What the holder of one key can do.
typedef _Key = ({
  EncryptedBoxData data,
  EncryptedBoxData Function(EncryptedBoxData data, String text) seal,
  String? Function(EncryptedBoxData data) open,
});

/// The keys of the encrypted boxes of the runs, as the user who made them has.
final class VersionsKeys {
  VersionsKeys._(this._made);

  final List<_Key> _made;
  late final Map<String, _Key> _byId = {for (final k in _made) k.data.kid: k};

  /// Makes [count] sets of keys, taken in turn by the boxes of a run.
  static Future<VersionsKeys> make({int count = 24}) async => VersionsKeys._([
    for (var i = 0; i < count; i++)
      if (await sealedData() case (final data, final key))
        (
          data: data,
          seal: (d, text) => d.withBody(sealBodyFor(key, d, text)),
          open: (d) => d.body == null ? null : jsonEncode(openBody(key, d.body!, d.kid)),
        ),
  ]);

  /// The data of encrypted box number [n] of a run, holding [text].
  EncryptedBoxData sealed(int n, String text) {
    final k = _made[n % _made.length];
    return k.seal(k.data, text);
  }

  EncryptedBoxData again(EncryptedBoxData data, String text) => _byId[data.kid]!.seal(data, text);

  /// The clear text of stored [data]: the note inside.
  String? open(Map<String, Object?> data) {
    final d = EncryptedBoxData.read(data);
    return _byId[d.kid]?.open(d);
  }
}

/// [text], the text of a file in the folder [root], with that folder's path left
/// out; [withRoot] puts one in. JSON writes a path with its backslashes doubled.
String withoutRoot(String text, String root) {
  final quoted = _quoted(root);
  final out = quoted == root ? text : text.replaceAll(quoted, '<root in JSON>');
  return out.replaceAll(root, '<root>');
}

String withRoot(String text, String root) =>
    text.replaceAll('<root in JSON>', _quoted(root)).replaceAll('<root>', root);

String _quoted(String path) {
  final json = jsonEncode(path);
  return json.substring(1, json.length - 1);
}

String _path(List<String> parts) => parts.join(Platform.pathSeparator);

Map<String, Object?> _paragraph(String text) => {
  'type': 'paragraph',
  'data': {
    'delta': [
      if (text.isNotEmpty) {'insert': text},
    ],
  },
};

Map<String, Object?> _note(Iterable<String> paragraphs) => {
  'document': {
    'type': 'page',
    'children': [for (final p in paragraphs) _paragraph(p)],
  },
};

/// The devices of a run in new folders, as [MakeDevices].
final class NotebookDevices {
  NotebookDevices(this.keys);

  final VersionsKeys keys;

  // The files of a device that has the home page and, with a binder, that; by
  // whether there is a binder. The folder's own path is left out ([withoutRoot]).
  final Map<bool, Map<String, String>> _empty = {};

  Future<List<VersionsDevice>> make(Plan plan, Map<String, List<StartBox>> pages) async {
    final root = await Directory.systemTemp.createTemp('noted_versions');
    final clock = HeldClock(DateTime.now());
    final empty = _empty[plan.hasBinder] ??= await _makeEmpty(hasBinder: plan.hasBinder);
    var sealed = 0;
    final texts = {
      for (final e in pages.entries)
        e.key: writePage(_page(pageOfPath(e.key), 'Shared', [for (final b in e.value) startBox(b, () => sealed++)])),
    };
    final devices = <VersionsDevice>[];
    for (var i = 0; i < plan.devices; i++) {
      final dir = Directory(_path([root.path, 'ABC'[i]]));
      for (final MapEntry(key: path, value: text) in empty.entries) {
        File(_path([dir.path, path]))
          ..parent.createSync(recursive: true)
          ..writeAsStringSync(withRoot(text, dir.path));
      }
      final d = NotebookDevice(
        'ABC'[i],
        dir,
        clock,
        keys,
        () => sealed++,
        ahead: Duration(seconds: i < plan.clocks.length ? plan.clocks[i] : 0),
      );
      texts.forEach(d.put);
      devices.add(d);
    }
    return devices;
  }

  Future<Map<String, String>> _makeEmpty({required bool hasBinder}) async {
    final dir = await Directory.systemTemp.createTemp('noted_versions_empty');
    final d = NotebookDevice('A', dir, HeldClock(DateTime.now()), keys, () => 0)
      ..put('p/$homePage.canvas', writePage(_page(homePage, 'Home', const [])));
    await d.start();
    if (hasBinder) await d.makeBinder();
    await d.stop();
    final out = {
      for (final f in dir.listSync(recursive: true).whereType<File>())
        if (!f.path.endsWith('.lock'))
          f.path.substring(dir.path.length + 1): withoutRoot(f.readAsStringSync(), dir.path),
    };
    await d.end();
    return out;
  }

  static NotedPage _page(String id, String title, List<BoxRecord> boxes) {
    var p = NotedPage.create(PageMeta.create(id: id, title: title, order: id == homePage ? 0 : 1));
    for (final b in boxes) {
      p = p.insertNode(b);
    }
    return p;
  }

  /// The box [b] describes, as Noted makes one.
  BoxRecord startBox(StartBox b, int Function() nextSealed) {
    final kind = switch (b.type) {
      'code' => BoxKind.code,
      'encrypted' => BoxKind.encrypted,
      _ => BoxKind.note,
    };
    // One below the other, so none lands on another.
    BoxRecord make(List<String> words) =>
        newBox(b.id, kind, words, keys, nextSealed, y: 40 + 200.0 * int.parse(b.id.substring(15)));
    final box = make(b.words);
    if (b.other.isNotEmpty) return box.withConflicts([BoxConflict.other(node: make(b.other).toRaw(), at: 1)]);
    if (!b.isSealed) return box;
    return buildArchiveCopy(
      live: box,
      newBoxId: b.id,
      bounds: box.bounds,
      rolloverId: newId(),
      after: null,
      from: null,
      to: 1,
      reason: 'full',
      sourcePage: firstPage,
      rev: newId(),
    )!.box;
  }

  static BoxRecord newBox(
    String id,
    BoxKind kind,
    List<String> words,
    VersionsKeys keys,
    int Function() nextSealed, {
    required double y,
    String? device,
    int? at,
  }) {
    final codecs = buildModules().codecs;
    final (type, data) = switch (kind) {
      BoxKind.note => ('noted.note', _note(words) as Object),
      BoxKind.code => ('noted.code', {'language': 'plain', 'text': words.join('\n')}),
      BoxKind.encrypted => (
        'noted.encrypted',
        const EncryptedCodec().encode(keys.sealed(nextSealed(), words.join(' ')))!,
      ),
    };
    final codec = codecs.codecFor(type)!;
    return BoxRecord.create(
      id: id,
      typeId: type,
      dataVersion: codec.dataVersion,
      bounds: Bounds(40, y, 360, 120),
      data: RawJson.encode(data),
      snapshotText: codec.snapshotText(codec.decode(data, codec.dataVersion)),
      rev: newId(),
      device: device,
      at: at,
    );
  }
}

final class NotebookDevice implements VersionsDevice {
  NotebookDevice(this.name, this.root, this._clock, this._keys, this._nextSealed, {this.ahead = Duration.zero}) {
    _pages.createSync(recursive: true);
  }

  @override
  final String name;
  final Directory root;
  final HeldClock _clock;

  /// How far this device's clock is ahead: for what Noted asks the time of, and
  /// for the times of the page files it writes. What it asks the machine itself
  /// (`DateTime.now()`) stays right: the times of versions it records in a merge of
  /// its own, of AI and steward boxes, and in the recovery folder.
  final Duration ahead;
  DateTime get _now => _clock.now.add(ahead);
  final VersionsKeys _keys;
  final int Function() _nextSealed;

  Directory get _pages => Directory(_path([root.path, 'pages']));
  Directory get _binders => Directory(_path([root.path, 'binders']));
  Directory get _recovery => Directory(_path([root.path, _crashes == 0 ? 'recovery' : 'recovery$_crashes']));
  late String? _binder = _binders.existsSync() ? _binders.listSync().whereType<Directory>().firstOrNull?.path : null;

  VersionsProcess? _process;
  Notebook? _notebook;
  RecoveryLock? _lock;
  final List<String> _errors = [];
  bool _isBlocked = false;
  int _crashes = 0;

  /// What Noted logged, for looking into one run.
  final List<String> prints = [];

  VersionsProcess get _p => _process!;
  Notebook get notebook => _notebook!;
  CanvasController get _c => notebook.current!;

  @override
  bool get isRunning => _notebook != null;

  @override
  set isBlocked(bool value) => _isBlocked = value;

  Notebook _make(VersionsProcess p) => p.sync(() {
    final lock = _lock = RecoveryLock(File(_path([root.path, 'recovery.lock'])))..tryOnce();
    return Notebook(
        PageStore(_pages),
        buildModules(),
        bindersFile: File(_path([root.path, 'binders.json'])),
        recoveryDirectory: _recovery,
        recoveryLock: lock,
        settings: AppSettings(File(_path([root.path, 'settings.json'])))..defaultBinderFolder = _binders.path,
        deviceName: 'PC$name',
      )
      ..now = (() => _now)
      ..questioner = (question, title) async {
        _errors.add('Noted asked "${question.name}" of "$title"');
        return true;
      };
  });

  /// Whether nothing can be written in the recovery folder.
  bool isRecoveryBlocked = false;

  /// Whether a write in the page folders never gets an answer, until Noted ends.
  bool isHung = false;

  VersionsProcess _newProcess() => VersionsProcess(_clock)
    ..timeOfWrite = ((path) => _isInPages(path) ? _now : null)
    ..hangsWrite = ((path) => isHung && _isInPages(path))
    ..refusesWrite = (path) =>
        _isBlocked && _isInPages(path) || isRecoveryBlocked && path.startsWith(_path([root.path, 'recovery']));

  bool _isInPages(String path) => path.startsWith(_pages.path) || (_binder != null && path.startsWith(_binder!));

  @override
  Future<void> start() async {
    final p = _process = _newProcess();
    final nb = _notebook = _make(p);
    await p.run(nb.load);
    await quiet();
  }

  Future<void> makeBinder() async {
    final b = await _p.run(() => notebook.createBinder(name: 'Shared'));
    _binder = b!.path;
    await quiet();
  }

  @override
  Future<void> stop() async {
    final nb = notebook;
    final go = await _p.run(nb.prepareToExit);
    if (go != true) _errors.add('quitting was refused');
    await _gone();
  }

  /// Starts [job], which may never end, and waits for nothing.
  void begin(Future<void> Function() job) => _p.sync(() => job().ignore());

  // The process ended: nothing of it does anything more.
  Future<void> _gone() async {
    final p = _p;
    final nb = notebook;
    await p.drain();
    p.end();
    p.sync(nb.dispose);
    await p.drain();
    _collect();
    _lock?.releaseForTest();
    Notebook.liveForTest.remove(nb);
    _notebook = null;
    _process = null;
  }

  @override
  Future<void> crash(During during, int operations, {required bool doesLast}) async {
    final nb = notebook;
    void beginAndDie(Future<void> Function() job) {
      _p.sync(() => job().ignore());
      _p.dieAfter(operations, doesLast: doesLast);
    }

    switch (during) {
      case During.nothing:
        break;
      case During.save:
        beginAndDie(nb.flush);
      case During.leave:
        // The save fails, so leaving keeps the edits in recovery.
        final was = _p.refusesWrite!;
        _p.refusesWrite = (path) => _isInPages(path) || was(path);
        beginAndDie(() => nb.open(homePage));
      case During.arrival:
        beginAndDie(() => nb.filesChanged([for (final p in paths) _abs(p)]));
      case During.start:
        await _gone();
        final p = _process = _newProcess()..dieAfter(operations * 4, doesLast: doesLast);
        final again = _notebook = _make(p);
        p.sync(() => again.load().ignore());
        await p.settle(() => again.inFlightForTest);
    }
    if (during == During.save || during == During.leave || during == During.arrival) {
      await _p.settle(() => nb.inFlightForTest);
    }
    await _gone();
    _asAnotherProcess();
  }

  // What Noted keeps for a whole process outlives a crash that happens inside
  // one test: whose turn it is at the recovery folder (by its path), and since
  // when a save that was cut short is this process's own (by the time in its
  // name). So the next one finds the recovery folder under another name, and
  // those saves a day older.
  void _asAnotherProcess() {
    final old = _recovery;
    _crashes++;
    if (old.existsSync()) old.renameSync(_recovery.path);
    for (final dir in [_pages.path, ?_binder]) {
      for (final f in Directory(dir).listSync().whereType<File>()) {
        final m = RegExp(r'^(.+\.canvas\.)(\d{16})(-\d.*\.tmp.*)$').firstMatch(f.uri.pathSegments.last);
        if (m == null) continue;
        final micros = int.parse(m[2]!);
        if (micros < _began) continue;
        f.renameSync(_path([dir, '${m[1]}${micros - const Duration(days: 1).inMicroseconds}${m[3]}']));
      }
    }
  }

  static final int _began = DateTime.now().subtract(const Duration(hours: 12)).microsecondsSinceEpoch;

  void _collect() {
    final p = _process;
    if (p == null) return;
    for (final e in p.uncaught) {
      _errors.add('uncaught: $e');
    }
    p.uncaught.clear();
    prints.addAll(p.prints);
    p.prints.clear();
  }

  @override
  List<String> takeErrors() {
    _collect();
    final out = [..._errors];
    _errors.clear();
    return out;
  }

  // The screen ----------------------------------------------------------------

  @override
  String? get openPage => _notebook?.currentId;

  @override
  String? screen() {
    final c = _notebook?.current;
    return c == null || c.page.id == homePage ? null : writePage(c.page);
  }

  @override
  Future<void> open(String page) async => _p.run(() => notebook.open(page));

  BoxRecord? _box(String id) => switch (_notebook?.current?.page.node(id)) {
    final BoxRecord b => b,
    _ => null,
  };

  // Changes the paragraphs or lines of box [id], as one editing session that ends:
  // [change] is given how much of the word is there, in [commits] parts.
  bool _edit(String id, String word, int commits, List<String> Function(List<String> lines, String word) change) {
    final box = _box(id);
    if (box == null) return false;
    final parts = [for (var i = 1; i <= commits; i++) word.substring(0, (word.length * i / commits).ceil())];
    return _p.sync(() {
      switch (box.typeId) {
        case 'noted.note':
          final data = box.data!.decode()! as Map<String, Object?>;
          final codec = _c.modules.codecs.codecFor(box.typeId)!;
          for (final part in parts) {
            final next = {...data, 'document': _note(change(_paragraphs(data), part))['document']};
            if (_c.commit(id, codec.decode(next, box.dataVersion)) == null) return false;
          }
          return _c.recordContentStep(id, NoteDocumentEdit(plainNotePageUndo, box.data!));
        case 'noted.code':
          final data = _c.modules.codecs.codecFor(box.typeId)!.decode(box.data!.decode(), 1)! as CodeData;
          CodeData next(String part) =>
              CodeData(language: data.language, text: change(data.text.split('\n'), part).join('\n'), extra: data.extra);
          if (parts.length == 1) return _c.editBox(id, next(word), undo: CodeEdit(data)) != null;
          for (final part in parts) {
            if (_c.commit(id, next(part)) == null) return false;
          }
          return _c.recordContentStep(id, CodeEdit(data));
        case 'noted.encrypted':
          final data = EncryptedBoxData.read(box.data!.decode());
          // The words are the note; an encrypted box keeps no page undo.
          final words = wordsIn(_keys.open(data.json) ?? '');
          for (final part in parts) {
            if (_c.commit(id, _keys.again(data, change(words, part).join(' '))) == null) return false;
          }
          return true;
      }
      return false;
    });
  }

  static List<String> _paragraphs(Map<String, Object?> data) {
    final children = (data['document']! as Map<String, Object?>)['children']! as List<Object?>;
    return [
      for (final c in children)
        [
          for (final d in ((c! as Map<String, Object?>)['data'] as Map<String, Object?>?)?['delta'] as List<Object?>? ?? const [])
            (d! as Map<String, Object?>)['insert'],
        ].join(),
    ];
  }

  @override
  bool typeAtEnd(String box, String word, int how, {int commits = 1}) => _edit(box, word, commits, (lines, word) {
    if (lines.length == 1 && lines.first.isEmpty) return [word];
    if (how.isEven || lines.isEmpty) return [...lines, word];
    return [...lines.take(lines.length - 1), '${lines.last} $word'];
  });

  @override
  bool typeOver(String box, String word, int how, {int commits = 1}) => _edit(box, word, commits, (lines, word) {
    if (how % 3 == 0 || lines.isEmpty) return [word];
    return [...lines]..[how % lines.length] = word;
  });

  // A box with text typed in it, stamped as Noted stamps typing.
  BoxRecord _newBox(String id, BoxKind kind, List<String> words, {required double y}) =>
      NotebookDevices.newBox(id, kind, words, _keys, _nextSealed, y: y, device: 'PC$name', at: _now.millisecondsSinceEpoch);

  @override
  bool insert(String box, BoxKind kind, String word) => _p.sync(() {
    final c = notebook.current;
    if (c == null || c.readOnly) return false;
    final bottom = c.page.nodes.map((n) => n.bounds?.bottom ?? 0).fold(0.0, (a, b) => a > b ? a : b);
    c.insertBox(_newBox(box, kind, [word], y: bottom + 20));
    return c.page.node(box) != null;
  });

  @override
  bool delete(String box) => _p.sync(() {
    if (_box(box) == null || !_c.canDelete(box)) return false;
    _c.delete(box);
    return _c.page.node(box) == null;
  });

  @override
  bool move(String box, int how) => _p.sync(() {
    final b = _box(box);
    if (b == null || _c.readOnly) return false;
    final to = how.isEven
        ? Bounds(b.bounds.x + 8.0 * (how + 1), b.bounds.y + 4, b.bounds.width, b.bounds.height)
        : Bounds(b.bounds.x, b.bounds.y, b.bounds.width + 8.0 * how, b.bounds.height + 8);
    _c
      ..beginGesture(box)
      ..updateGesture(box, to, setsHeight: how.isOdd)
      ..endGesture(box);
    return true;
  });

  // There is no command that encrypts a note: a person makes an encrypted box,
  // puts the words in it and deletes the note.
  @override
  bool encrypt(String box, String newBox) => _p.sync(() {
    final b = _box(box);
    if (b == null || _c.readOnly || b.typeId != 'noted.note' || b.isSealed || b.isConflicted) return false;
    final words = wordsInside(b.data!.decode());
    if (words.isEmpty) return false;
    final made = _newBox(newBox, BoxKind.encrypted, words, y: b.bounds.y);
    _c
      ..insertBox(made)
      ..delete(box);
    return true;
  });

  // What Noted does for a steward's `rollover_box` on the page itself: a sealed
  // copy of the note's words goes on the page and exactly those leave the note,
  // taken in as the published file is.
  @override
  bool seal(String box, String newBox) => _p.sync(() {
    final b = _box(box);
    if (b == null || _c.readOnly || b.typeId != 'noted.note' || b.isSealed || b.isConflicted) return false;
    if (wordsInside(b.data!.decode()).isEmpty) return false;
    final after = RolloverSettings.ofBox(b).lastId;
    final id = newId();
    final bottom = _c.page.nodes.map((n) => n.bounds?.bottom ?? 0).fold(0.0, (x, y) => x > y ? x : y);
    final copy = buildArchiveCopy(
      live: b,
      newBoxId: newBox,
      bounds: Bounds(40, bottom + 24, b.bounds.width, b.bounds.height),
      rolloverId: id,
      after: after,
      from: RolloverSettings.ofBox(b).lastAt,
      to: _now.millisecondsSinceEpoch,
      reason: 'full',
      sourcePage: _c.page.id,
      rev: newId(),
      device: 'PC$name',
    )!;
    final cleared = clearRolledBlocks(
      b,
      copy.blocks,
      rolloverId: id,
      after: after,
      at: _now.millisecondsSinceEpoch,
      mode: RolloverMode.steward,
      newRev: newId(),
      device: 'PC$name',
    ).box;
    if (cleared == null) return false;
    _c.applyExternal(_c.page.replaceNode(cleared).insertNode(copy.box));
    return true;
  });

  // Undo and Redo say nothing; the page tells whether something was done.
  bool _press(void Function() button) => _p.sync(() {
    final was = _c.page;
    button();
    return !identical(was, _c.page);
  });

  @override
  bool undo() => _press(_c.undo);

  @override
  bool redo() => _press(_c.redo);

  // The conflict dialog -------------------------------------------------------

  // The dialog's choices are PageIssuesDialog's (`_body`): what it leaves out
  // or disables isn't offered here.
  @override
  Question? questionOf(String box) {
    final b = _box(box);
    if (b == null || _c.readOnly) return null;
    final issue = _c.issues().where((i) => i.boxId == box && i.conflict != null).firstOrNull;
    if (issue == null || !conflictsAllReadable(b)) return null;
    final conflict = issue.conflict!;
    final other = conflict.node == null ? null : readNode(conflict.node!, fallbackId: box);
    return (
      version: b.conflicts.indexOf(conflict),
      choices: [
        if (issue.kind == PageIssueKind.deleteConflict) ...[
          if (deleteBoxAllowed(b, conflict: conflict)) Choice.deleteIt,
          Choice.keepBox,
        ] else ...[
          Choice.keepThis,
          if (issue.otherPlaceable) ...[
            Choice.placeBoth,
            if (keepOtherRefusal(b, conflict) == null) Choice.keepOther,
          ],
          if (issue.kind == PageIssueKind.conflict &&
              other is BoxRecord &&
              other.typeId == b.typeId &&
              (b.typeId == 'noted.note' || b.typeId == 'noted.code') &&
              !b.isSealed)
            Choice.merge,
        ],
      ],
    );
  }

  @override
  bool settle(String box, Choice choice, String word) => _p.sync(() {
    final q = questionOf(box);
    final was = _c.page;
    final conflict = _box(box)!.conflicts[q!.version];
    switch (choice) {
      case Choice.keepThis || Choice.keepBox:
        _c.resolveKeepMine(box, conflict: conflict);
      case Choice.keepOther:
        _c.resolveKeepTheirs(box, conflict: conflict);
      case Choice.placeBoth:
        _c.resolveKeepBoth(box, conflict: conflict);
      case Choice.deleteIt:
        _c.resolveDelete(box, conflict: conflict);
      case Choice.merge:
        // An AI's merge the person accepted: the words of both and one of its own.
        final mine = _box(box)!;
        final other = readNode(conflict.node!, fallbackId: box) as BoxRecord;
        final words = {...wordsInside(mine.data!.decode()), ...wordsInside(other.data!.decode()), word};
        final codec = _c.modules.codecs.codecFor(mine.typeId)!;
        final raw = mine.typeId == 'noted.note' ? _note(words) : {'language': 'plain', 'text': words.join('\n')};
        _c.resolveWithData(
          box,
          codec.decode(raw, codec.dataVersion),
          source: MergeSource.of(mine, other),
          conflict: conflict,
        );
    }
    return !identical(was, _c.page);
  });

  @override
  Future<bool> rename(String page, String title) async {
    try {
      await _p.run(() => notebook.rename(page, title));
      return true;
    } on NotebookException {
      return false; // as for a move
    } on FileSystemException {
      if (!_isBlocked) rethrow;
      return false; // the folder can't be written, and Noted says so
    }
  }

  @override
  String withOutsideText(String text, String box, String word) {
    final page = jsonDecode(text) as Map<String, Object?>;
    (page['nodes']! as List<Object?>).add({'id': box, 'type': 'text', 'text': word, 'x': 700, 'y': 40, 'width': 200, 'height': 60});
    return jsonEncode(page);
  }

  @override
  Future<bool> moveAcross(String page) async {
    if (_binder == null) return false;
    final from = notebook.binderOfPage(page);
    try {
      return await _p.run(() => notebook.moveToLocation(page, binderPath: from == null ? _binder : null)) ?? false;
    } on NotebookException {
      return false; // Noted says why it doesn't move the page, and leaves it
    }
  }

  // Time ----------------------------------------------------------------------

  @override
  Future<String?> quiet() async {
    if (_notebook == null) return null;
    // Whatever Noted still has to do must be in `inFlightForTest`, the timers of part
    // B's repairs too: else a device counts as idle while a repair is due, and a loss
    // is reported that the repair would have put right.
    if (!_isBlocked && !isHung) return _p.settle(() => notebook.inFlightForTest);
    // What can't be saved is tried again for as long as it takes.
    await _p.pass(const Duration(seconds: 10));
    return null;
  }

  @override
  Future<void> pass(Duration time) => _p.pass(time);

  // The folders ---------------------------------------------------------------

  String _abs(String path) =>
      _path([path.startsWith('p/') ? _pages.path : _binder!, path.substring(2)]);

  @override
  List<String> get paths => [
    for (final (key, dir) in [('p', _pages.path), if (_binder case final b?) ('b', b)])
      for (final f in Directory(dir).listSync().whereType<File>())
        if (f.uri.pathSegments.last case final n when n.endsWith('.canvas') && RegExp('^[0-9a-f]{16}').hasMatch(n))
          '$key/$n',
  ]..sort();

  @override
  String? read(String path) {
    if (path.startsWith('b/') && _binder == null) return null;
    final f = File(_abs(path));
    return f.existsSync() ? f.readAsStringSync() : null;
  }

  @override
  DateTime? timeOf(String path) => File(_abs(path)).lastModifiedSync();

  @override
  void put(String path, String? text, {DateTime? time}) {
    final f = File(_abs(path));
    if (text == null) {
      if (f.existsSync()) f.deleteSync();
      return;
    }
    // As a sync client does: beside it, then in its place.
    File(_path([root.path, 'incoming.tmp']))
      ..writeAsStringSync(text)
      ..setLastModifiedSync(time ?? _now)
      ..renameSync(f.path);
  }

  @override
  Future<void> arrived(List<String> paths) async =>
      _p.run(() => notebook.filesChanged([for (final p in paths) _abs(p)]));

  @override
  Future<List<String>> kept() async {
    if (_notebook == null) return const [];
    final list = await _p.run(notebook.pendingRecovery);
    return [
      for (final e in list!.entries)
        if (notebook.isKeptEdit(e)) writePage(e.page),
      for (final u in notebook.unfinishedSaves)
        if (File(u.path) case final f when f.existsSync()) f.readAsStringSync(),
    ];
  }

  @override
  List<String> get listed {
    final nb = _notebook;
    final all = {
      for (final u in [...?nb?.unreadable, for (final b in nb?.binders ?? const <BinderSection>[]) ...b.unreadable]) u.path,
    };
    return [for (final p in paths) if (all.contains(_abs(p))) p];
  }

  // Noted says nothing of them on the page, and can't open them.
  @override
  Map<String, String> get shownThere => const {};

  @override
  Future<void> end() async {
    if (isRunning) await _gone();
    if (root.existsSync()) root.deleteSync(recursive: true);
    final all = root.parent;
    if (all.path.contains('noted_versions') && all.listSync().isEmpty) all.deleteSync();
  }
}
