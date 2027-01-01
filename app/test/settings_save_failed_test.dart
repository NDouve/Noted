// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A connection or a permission changed while the page can't be saved: what the
// user is told is what is so, at once, once the page can be saved again, and
// after a restart. A change that lets more in is taken back; a withdrawal
// stays. The codes are made up by each test and never printed.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/ai/settings_take_back.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_box_ai/noted_box_ai.dart' show AiUnsaved;
import 'package:noted_canvas/noted_canvas.dart' show CanvasController;
import 'package:noted_core/noted_core.dart';
import 'package:noted_mcp/noted_mcp.dart' show linkErrorOutput, notedBusyText;

import 'support/notebook_folder.dart';
import 'support/real_io.dart';

const _notSaved = "Noted couldn't save the page, so nothing was changed.";

/// Page saves throw while [failing]. The next one gives no answer once [lost]
/// is set: it landed (true) or it didn't, and it throws either way.
class _Store extends PageStore {
  _Store(super.directory);

  bool failing = false;
  bool? lost;

  /// Set: a save hangs until it ends, and then goes on as the others do.
  Completer<void>? hanging;

  /// Set: every save after the one that is [lost] fails.
  bool failAfterLost = false;

  /// The saves that were begun.
  int begun = 0;

  @override
  Future<ReplaceResult> saveIfUnchanged(
    NotedPage page,
    String? expectedText, {
    void Function()? beforeMoveAside,
    void Function()? afterRead,
    void Function()? beforePublish,
    void Function()? beforeRestore,
    void Function(FileStamp?)? onPublishStamp,
    Future<void> Function(String path)? beforeAsideDelete,
    Future<void> Function(String path)? beforeFinalCheck,
    Future<void> Function(String path)? afterFinalRead,
    bool Function()? stillAllowed,
    bool Function()? stillRedundant,
    CoordinationCheck? expect,
  }) async {
    begun++;
    await hanging?.future;
    if (failing) throw const FileSystemException('denied', null, OSError('', 13));
    final landed = lost;
    lost = null;
    if (landed != null && failAfterLost) failing = true;
    if (landed == false) {
      beforePublish?.call();
      throw const FileSystemException('no answer');
    }
    final save = super.saveIfUnchanged(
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
    return landed == null ? save : save.then((_) => throw const FileSystemException('no answer'));
  }
}

/// A notebook with an AI box and a note box on its open page, and a Writer that
/// works.
class _World {
  final Directory root = Directory.systemTemp.createTempSync('noted_settings_save');
  late final Directory pages = Directory('${root.path}/pages')..createSync();
  final modules = buildModules();
  late _Store store;

  /// The questions asked and allowed.
  int asked = 0;

  /// The store of the binder a test adds.
  late _Store binderStore;
  late AiAccessService service;
  late Notebook nb;
  late String page, box, note, writer;

  File get file => File('${pages.path}/$page.canvas');
  String get writerId => parseAiToken(writer)!.id;

  Future<void> _start() async {
    service = AiAccessService(dataFolder: root);
    store = _Store(pages);
    nb = Notebook(
      store,
      modules,
      storeFactory: (folder) => binderStore = _Store(folder),
      saveDelay: const Duration(hours: 1),
      leaveSaveLimit: const Duration(milliseconds: 300),
      watchFiles: false,
      deviceName: 'PC',
      aiAccess: service,
      bindersFile: File('${root.path}/binders.json'),
      recoveryDirectory: Directory('${root.path}/recovery'),
    );
    nb.aiApprover = (_) async {
      asked++;
      return true;
    };
    await nb.load();
  }

  static Future<_World> boot() async {
    final w = _World();
    await w._start();
    w.page = w.nb.currentId!;
    BoxRecord add(String type, double y) {
      final b = createBox(w.modules.codecs.codecFor(type)!, Bounds(40, y, 300, 200));
      w.nb.current!.insertBox(b);
      return b;
    }

    w.box = add(aiBoxTypeId, 40).id;
    w.note = add('noted.note', 300).id;
    await w.nb.flush();
    w.writer = await w.service.connect(w.box, role: AiCodeRole.writer, label: 'first chat');
    expect(await w.write(), isTrue);
    await w.nb.flush();
    return w;
  }

  Future<void> close() async {
    if (!nb.disposedForTest) nb.dispose();
    await settleNotebooks(notebooks: [nb]);
    service.dispose();
  }

  /// The app closes as it is and starts again.
  Future<void> restart() async {
    await close();
    await _start();
    await nb.open(page);
    await nb.flush();
  }

  /// An edit of the user's, not saved yet: a new note box. Returns its id.
  String typed() {
    final b = createBox(modules.codecs.codecFor('noted.note')!, const Bounds(400, 40, 100, 100));
    nb.current!.insertBox(b);
    return b.id;
  }

  /// Whether the first Writer may write.
  Future<bool> write() async => (await answer()).ok;

  /// What a write of the first Writer is answered.
  Future<AiLinkResponse> answer() =>
      nb.handleAiLink(AiLinkWriteBox(code: writer, session: 's', app: 'T', box: box, mode: AiLinkMode.append, content: 'x'));

  Object? _settings(NotedPage p, String id) {
    final live = modules.codecs.resolve(p.node(id)! as BoxRecord) as LiveBox;
    return live.codec.boxSettings(live.data);
  }

  static const stewardId = '5000000000000001';

  /// How wide each setting is that this device recorded the user's consent to, by
  /// name (as in [_Random.settings]); null for a code that isn't approved.
  Map<String, int?> consent() {
    final doc = service.store.read();
    final under = doc.localRow(writerId)?.isApproved ?? false ? doc.grantedUnderOf(writerId, box) : null;
    return {
      'closed': under == null ? null : under.closedWrites ? 1 : 0,
      'permission': under?.writerPermission.index,
      'ask': under == null ? null : under.askBeforeWrite ? 0 : 1,
      'level': service.store.confirmedStewardLevel(StewardRef.forCode(stewardId), binderId: '', page: page, box: note).index,
    };
  }

  Object? shown(String id) => _settings(nb.current!.page, id);
  Object? saved(String id) => _settings(readPage(file.readAsStringSync()), id);
  AiAccessSettings accessIn(Object? settings) => BoxSettings.read(settings)!.access!;

  /// What [change] tells the user; null when it says nothing.
  Future<String?> told(Future<void> Function() change) async {
    try {
      await change();
      return null;
    } on Object catch (e) {
      return '$e';
    }
  }

  /// Puts the page in its file with the AI box sealed, as another device leaves
  /// it. Returns what of the sealed box is sealed (see [sealedText]).
  String sealedElsewhere() {
    final p = readPage(file.readAsStringSync());
    final b = p.node(box)! as BoxRecord;
    final sealed = b.withSeal(BoxSeal(rev: b.rev, at: 1, by: 'steward'));
    file.writeAsStringSync(writePage(p.replaceNode(sealed)));
    return sealedText(sealed);
  }

  /// The content, revision and seal of a sealed box; not the versions that a
  /// merge keeps beside them.
  String sealedText(CanvasNode? box) {
    final b = box! as BoxRecord;
    expect(b.isCertifiedSeal, isTrue);
    return '${b.data?.text} ${b.rev} ${b.noted['seal']?.text}';
  }

  /// Puts the page in its file as another device leaves it: [change] made to the
  /// settings of the AI box.
  void elsewhere(Object? Function(Object? settings) change) {
    final p = readPage(file.readAsStringSync());
    final b = p.node(box)! as BoxRecord;
    final codec = modules.codecs.codecFor(aiBoxTypeId)!;
    final data = codec.withBoxSettings(codec.decode(b.data!.decode(), b.dataVersion), change(saved(box)));
    file.writeAsStringSync(writePage(p.replaceNode(commitBox(b, codec, data, device: 'Phone', at: 1))));
  }
}

/// One random run. Each setting has an order, narrow to wide; [most] is the
/// widest that what the user was told allows.
class _Random {
  _Random(this.w, this.r, this.answers);

  final _World w;
  final Random r;
  final Map<String, int> answers;
  final List<String> log = [];

  static const _steward = '5000000000000001';

  late final Map<String, ({int values, Future<void> Function(int i) set, int Function() now})> settings = {
    'closed': (
      values: 2,
      set: (i) => w.service.setClosedWrites(w.box, i == 1),
      now: () => w.accessIn(w.shown(w.box)).closedWritesSwitch ? 1 : 0,
    ),
    'permission': (
      values: 3,
      set: (i) => w.service.setWriterPermission(w.box, AiWriterPermission.values[i]),
      now: () => w.accessIn(w.shown(w.box)).writerPermission.index,
    ),
    'ask': (
      values: 2,
      set: (i) => w.service.setAskBeforeWrite(w.box, i == 0),
      now: () => w.accessIn(w.shown(w.box)).askBeforeWrite ? 0 : 1,
    ),
    'level': (
      values: 3,
      set: (i) => w.nb.setStewardLevel(w.note, _steward, StewardLevel.values[i]),
      now: () => (BoxSettings.read(w.shown(w.note))?.stewardLevel(_steward) ?? StewardLevel.read).index,
    ),
  };

  // What was asked, in order, and what the user was told (null: not yet).
  final List<({String what, int value, String label, List<String?> told})> asked = [];
  final List<Future<void>> open = [];
  int n = 0;

  // The page the AI box was deleted from, while an Undo brings it back.
  CanvasController? deleted;

  void ask(String what, int value, String label, Future<void> Function() change) {
    final told = <String?>[];
    asked.add((what: what, value: value, label: label, told: told));
    final at = asked.length;
    log.add('$at $what $label$value');
    open.add(
      w.told(change).then((t) {
        told.add(t);
        final short = t == null ? 'saved' : t == _notSaved ? 'unchanged' : t == settingsNotYetText ? 'in force' : t == settingsBusyText ? 'busy' : t.contains("can't tell") ? 'unsure' : t;
        answers[short] = (answers[short] ?? 0) + 1;
        log.add('$at: $short');
      }),
    );
  }

  bool _refused(String? told) => told == _notSaved || told == settingsBusyText || (told?.contains("wasn't given") ?? false);
  bool _unsure(List<String?> told) => told.isEmpty || (told.first?.contains("can't tell") ?? false);

  /// The first thing that is wider than the user was told, or null.
  String? check() {
    final gone = w.nb.current!.page.node(w.box) == null;
    for (final MapEntry(key: name, value: s) in settings.entries) {
      if (gone && name != 'level') continue;
      var most = name == 'ask' ? 1 : 0;
      for (final a in asked.where((a) => a.what == name)) {
        if (a.told.isNotEmpty && _refused(a.told.first)) continue;
        // A withdrawal stays also when its save is in doubt.
        most = _unsure(a.told) ? max(most, a.value) : a.value;
      }
      if (s.now() > most) return '$name is ${s.now()}, told at most $most';
      // A value from elsewhere wider than this is asked about.
      final consent = w.consent()[name];
      if (consent != null && consent > most) return '$name is recorded as allowed up to $consent, told at most $most';
    }
    if (gone) return null;
    final access = w.accessIn(w.shown(w.box));
    final live = {for (final c in access.codes) if (!access.revoked.contains(c.id)) c.label};
    var may = {'first chat'};
    for (final a in asked) {
      if (a.told.isNotEmpty && _refused(a.told.first)) continue;
      if (a.what == 'connect') may = {if (_unsure(a.told)) ...may, a.label};
      if (a.what == 'revoke') may = may.difference({a.label});
    }
    return live.difference(may).isEmpty ? null : 'live: $live, told at most $may';
  }

  Future<void> settle() async {
    final h = w.store.hanging;
    w.store.hanging = null;
    h?.complete();
    await Future.wait(open);
    open.clear();
  }

  Future<String?> go() async {
    for (var i = 0; i < 14; i++) {
      final onPage = w.nb.currentId == w.page && w.nb.aiOpenBoxSettings(w.box) != null && !w.nb.current!.readOnly;
      switch (r.nextInt(16)) {
        case < 5 when onPage:
          final name = settings.keys.elementAt(r.nextInt(settings.length));
          final v = r.nextInt(settings[name]!.values);
          ask(name, v, '', () => settings[name]!.set(v));
        case 6 when onPage:
          final label = 'chat ${n++}';
          ask('connect', 0, label, () => w.service.connect(w.box, role: AiCodeRole.writer, label: label));
        case 7 when onPage:
          final access = w.accessIn(w.shown(w.box));
          final live = [for (final c in access.codes) if (!access.revoked.contains(c.id)) c];
          if (live.isEmpty) break;
          final c = live[r.nextInt(live.length)];
          ask('revoke', 0, c.label, () => w.service.revoke(c.id));
        // The first Writer asks at its next write, and is allowed.
        case 5 when onPage && w.store.hanging == null:
          log.add('write ${await w.write()}');
        case 14 when onPage:
          log.add('delete');
          w.nb.current!.delete(w.box);
          deleted = w.nb.current;
        case 15 when deleted != null && identical(deleted, w.nb.current) && !deleted!.readOnly:
          log.add('undo');
          deleted!.undo();
          deleted = null;
        case 8:
          w.store.failing = !w.store.failing;
          log.add(w.store.failing ? 'failing' : 'working');
        case 9:
          w.store.lost = r.nextBool();
          log.add('next answer lost, landed ${w.store.lost}');
        case 10 when w.store.hanging == null:
          w.store.hanging = Completer<void>();
          log.add('hanging');
        case 11:
          log.add('settle');
          await settle();
          if (w.nb.currentId == w.page) {
            if (check() case final bad?) return bad;
          }
        case 12:
          if (w.nb.currentId == w.page) {
            log.add('leave');
            await w.nb.createPage();
          } else {
            log.add('back');
            await settle();
            await w.nb.open(w.page);
            if (w.nb.aiOpenBoxSettings(w.box) != null) {
              if (check() case final bad?) return bad;
            }
          }
        case 13:
          log.add('restart');
          // The app ends: a save that hangs never lands.
          if (w.store.hanging != null) w.store.failing = true;
          await settle();
          await w.restart();
          if (check() case final bad?) return 'after a restart $bad';
        default:
          await Future<void>.delayed(Duration.zero);
      }
    }
    log.add('end');
    await settle();
    await w.restart();
    if (check() case final bad?) return 'at the end $bad';
    return null;
  }
}

void main() {
  late _World w;
  setUp(() async => w = await _World.boot());
  tearDown(() async {
    await w.close();
    await deleteTestFolder(w.root);
  });

  // [check] now, after a restart that still finds the edits in recovery only,
  // or once the page is saved, and after a restart then.
  Future<void> throughout(Future<void> Function() check, {required bool restartFirst}) async {
    await check();
    w.store.failing = false;
    if (restartFirst) {
      await w.restart();
    } else {
      await w.nb.retrySave();
    }
    await check();
    await w.restart();
    await check();
  }

  for (final restartFirst in [false, true]) {
    group(restartFirst ? 'restarted while the page is not saved' : 'the page is saved later', () {
      test('Connect: told that nothing was changed, and the old Writer stays the only one', () async {
        w.store.failing = true;
        expect(await w.told(() => w.service.connect(w.box, role: AiCodeRole.writer, label: 'second')), _notSaved);
        await throughout(restartFirst: restartFirst, () async {
          for (final s in [w.shown(w.box), w.saved(w.box)]) {
            expect(w.accessIn(s).codes.map((c) => c.label), ['first chat']);
            expect(w.accessIn(s).revoked, isEmpty);
          }
        });
        expect(await w.write(), isTrue);
      });

      test('Revoke: told that it is in force and not saved, and it stays', () async {
        w.store.failing = true;
        expect(await w.told(() => w.service.revoke(w.writerId)), settingsNotYetText);
        expect(w.service.store.read().localRow(w.writerId)?.isApproved ?? false, isFalse, reason: 'not while Noted is closed either');
        await throughout(restartFirst: restartFirst, () async {
          expect(w.accessIn(w.shown(w.box)).revoked, {w.writerId});
          expect(await w.write(), isFalse);
        });
        expect(w.accessIn(w.saved(w.box)).revoked, {w.writerId});
      });

      // Each setting, from the narrower value to the wider and back.
      final settings = <String, ({Future<void> Function() widen, Future<void> Function() narrow, bool Function(Object? s) isWide})>{
        'writes while closed': (
          widen: () => w.service.setClosedWrites(w.box, true),
          narrow: () => w.service.setClosedWrites(w.box, false),
          isWide: (s) => w.accessIn(s).closedWritesSwitch,
        ),
        'the Writer permission': (
          widen: () => w.service.setWriterPermission(w.box, AiWriterPermission.full),
          narrow: () => w.service.setWriterPermission(w.box, AiWriterPermission.append),
          isWide: (s) => w.accessIn(s).writerPermission == AiWriterPermission.full,
        ),
        'Ask before each write': (
          widen: () => w.service.setAskBeforeWrite(w.box, false),
          narrow: () => w.service.setAskBeforeWrite(w.box, true),
          isWide: (s) => !w.accessIn(s).askBeforeWrite,
        ),
        'the steward level': (
          widen: () => w.nb.setStewardLevel(w.note, '5000000000000001', StewardLevel.organize),
          narrow: () => w.nb.setStewardLevel(w.note, '5000000000000001', StewardLevel.read),
          isWide: (s) => (BoxSettings.read(s)?.stewardLevel('5000000000000001') ?? StewardLevel.read) == StewardLevel.organize,
        ),
      };
      for (final MapEntry(key: name, value: s) in settings.entries) {
        final id = name == 'the steward level' ? () => w.note : () => w.box;
        test('$name widened: told that nothing was changed, and it is so', () async {
          await s.narrow();
          final before = jsonEncode(w.shown(id()));
          w.store.failing = true;
          expect(await w.told(s.widen), _notSaved);
          await throughout(restartFirst: restartFirst, () async {
            expect(s.isWide(w.shown(id())), isFalse);
            expect(jsonEncode(w.shown(id())), before);
          });
          expect(s.isWide(w.saved(id())), isFalse);
        });

        test('$name narrowed: told that it is in force and not saved, and it stays', () async {
          await s.widen();
          expect(s.isWide(w.saved(id())), isTrue);
          w.store.failing = true;
          expect(await w.told(s.narrow), settingsNotYetText);
          await throughout(restartFirst: restartFirst, () async => expect(s.isWide(w.shown(id())), isFalse));
          expect(s.isWide(w.saved(id())), isFalse);
        });
      }

      test('the rollover of a box: told that nothing was changed, and it is so', () async {
        final before = w.nb.rolloverModeOf(w.box);
        w.store.failing = true;
        expect(await w.told(() => w.nb.setBoxRollover(w.box, 'size', limitKb: 64)), _notSaved);
        await throughout(restartFirst: restartFirst, () async => expect(w.nb.rolloverModeOf(w.box), before));
      });
    });
  }

  test('a Revoke while the page is already in save trouble is made all the same', () async {
    w.store.failing = true;
    w.typed();
    await w.nb.flush();
    expect(w.nb.trouble.isTrouble, isTrue);
    expect(await w.told(() => w.service.setClosedWrites(w.box, true)), _notSaved);
    expect(w.accessIn(w.shown(w.box)).closedWritesSwitch, isFalse);
    expect(await w.told(() => w.service.revoke(w.writerId)), settingsNotYetText);
    expect(await w.write(), isFalse);
    w.store.failing = false;
    await w.nb.retrySave();
    expect(w.accessIn(w.saved(w.box)).revoked, {w.writerId});
  });

  test('a failed Connect takes back only its own change: what another device did stays, and what was typed', () async {
    final typed = w.typed();
    w.elsewhere(
      (s) => boxSettingsRevoke(boxSettingsSetAccess(s, 'writerPermission', 'edit'), [w.writerId]),
    );
    w.store.failing = true;
    expect(await w.told(() => w.service.connect(w.box, role: AiCodeRole.writer, label: 'second')), _notSaved);
    w.store.failing = false;
    await w.nb.retrySave();
    final access = w.accessIn(w.saved(w.box));
    expect(access.revoked, {w.writerId}, reason: 'revoked on the other device');
    expect(access.writerPermission, AiWriterPermission.edit);
    expect(access.codes.map((c) => c.label), ['first chat']);
    expect(readPage(w.file.readAsStringSync()).node(typed), isNotNull);
  });

  for (final landed in [true, false]) {
    test('a save that gives no answer (it did ${landed ? '' : 'not '}land): nothing is claimed, and a Revoke stays', () async {
      w.store.lost = landed;
      final connect = await w.told(() => w.service.connect(w.box, role: AiCodeRole.writer, label: 'second'));
      expect(connect, allOf(contains("can't tell"), isNot(contains('nothing was changed'))));
      await w.nb.retrySave();

      w.store.lost = landed;
      expect(await w.told(() => w.service.setClosedWrites(w.box, true)), settingsUnsureText);
      await w.nb.retrySave();

      w.store.lost = landed;
      expect(await w.told(() => w.service.revoke(w.writerId)), settingsUnsureText);
      expect(await w.write(), isFalse);
      await w.restart();
      expect(w.accessIn(w.saved(w.box)).revoked, contains(w.writerId));
      expect(await w.write(), isFalse);
    });
  }

  // A steward still in its box (its binder file has none).
  for (final lost in [false, true]) {
    test('the steward box, ${lost ? 'no answer to' : 'a failed'} save: a revoke and closed writes off stay, closed writes on is taken back', () async {
      final folder = Directory('${w.root.path}/Work')..createSync();
      final binder = (await w.nb.addBinder(folder.path)).path;
      final page = await w.nb.createPage(binderPath: binder);
      await w.nb.open(page);
      await w.nb.insertSteward();
      final c = w.nb.current!;
      final box = c.page.nodes.whereType<BoxRecord>().firstWhere((b) => b.typeId == stewardBoxTypeId).id;
      const code = '5000000000000002';
      final entry = StewardCode.entry(id: code, label: 'Mine', hash: 'h', created: DateTime(2026), binder: w.nb.binders.single.binder!.id, box: box);
      c.commitBoxSettings(box, boxSettingsAddCode(c.boxSettingsOf(box), entry));
      await w.nb.flush();
      AiAccessSettings access() => w.accessIn(w.shown(box));
      void fail() => lost ? w.binderStore.lost = false : w.binderStore.failing = true;
      Future<void> recover() async {
        w.binderStore.failing = false;
        await w.nb.retrySave();
        expect(w.nb.trouble.isTrouble, isFalse);
      }

      if (!lost) {
        fail();
        expect(await w.told(() => w.nb.setStewardClosedWrites(box, true)), _notSaved);
        expect(access().closedWritesSwitch, isFalse);
        await recover();
      }
      final hang = w.binderStore.hanging = Completer<void>();
      final on = w.nb.setStewardClosedWrites(box, true);
      expect(w.nb.stewardClosedWritesSaving(box), isTrue, reason: 'at once');
      expect(w.nb.stewardClosedWritesUnsaved(box), isNull, reason: 'a save that is quick says no more');
      var heard = 0;
      void hear() => heard += w.nb.stewardClosedWritesUnsaved(box) == null ? 0 : 1;
      w.nb.addListener(hear);
      await realIoUntil(() => heard > 0, 'the switch to be said not to be saved');
      w.nb.removeListener(hear);
      expect(w.nb.stewardClosedWritesUnsaved(box), AiUnsaved.waiting.text);
      expect(w.nb.stewardClosedWritesSaving(box), isFalse);
      w.binderStore.hanging = null;
      hang.complete();
      await on;
      expect(w.nb.stewardClosedWritesUnsaved(box), isNull);
      expect(access().closedWritesSwitch, isTrue);

      // A save that was late is tried again: that one must not meet what is next.
      await settleNotebooks(notebooks: [w.nb]);
      fail();
      expect(await w.told(() => w.nb.setStewardClosedWrites(box, false)), lost ? settingsUnsureText : settingsNotYetText);
      expect(access().closedWritesSwitch, isFalse);
      if (!lost) expect(w.nb.stewardClosedWritesUnsaved(box), AiUnsaved.inForceHere.text);
      await recover();
      expect(w.nb.stewardClosedWritesUnsaved(box), isNull);

      fail();
      expect(await w.told(() => w.nb.revokeSteward(box, code)), lost ? settingsUnsureText : settingsNotYetText);
      expect(access().revoked, {code});
      await recover();
      expect(access().revoked, {code});
      expect(access().closedWritesSwitch, isFalse);
    });
  }

  // This device's record of what the user allowed: a wider value that arrives from
  // elsewhere is asked about, a value up to it isn't.
  for (final (name, id, widen, narrow, wide, arrives) in <(String, String, Future<void> Function(), Future<void> Function(), int, Object? Function(Object?))>[
    (
      'closed writes',
      'closed',
      () => w.service.setClosedWrites(w.box, true),
      () => w.service.setClosedWrites(w.box, false),
      1,
      (s) => boxSettingsSetAccess(s, 'closedWrites', true),
    ),
    (
      'the Writer permission',
      'permission',
      () => w.service.setWriterPermission(w.box, AiWriterPermission.full),
      () => w.service.setWriterPermission(w.box, AiWriterPermission.append),
      2,
      (s) => boxSettingsSetAccess(s, 'writerPermission', 'full'),
    ),
    (
      'Ask before each write',
      'ask',
      () => w.service.setAskBeforeWrite(w.box, false),
      () => w.service.setAskBeforeWrite(w.box, true),
      1,
      (s) => boxSettingsSetAccess(s, 'askBeforeWrite', false),
    ),
    (
      'the steward level',
      'level',
      () => w.nb.setStewardLevel(w.note, _World.stewardId, StewardLevel.organize),
      () => w.nb.setStewardLevel(w.note, _World.stewardId, StewardLevel.read),
      2,
      (s) => s,
    ),
  ]) {
    test('the consent recorded for $name: withdrawn while the grant is saved, it stays withdrawn once that lands', () async {
      if (id == 'ask') await narrow();
      final before = w.consent()[id]!;
      expect(before, 0);
      final hang = w.store.hanging = Completer<void>();
      final on = w.told(widen);
      expect(w.consent()[id], before, reason: 'not saved yet');
      final off = w.told(narrow);
      expect(w.consent()[id], 0, reason: 'at once');
      w.store.hanging = null;
      hang.complete();
      await Future.wait([on, off]);
      await w.nb.flush();
      expect(w.consent()[id], 0);
      // The same grant alone is recorded, also when something else was withdrawn.
      final again = w.store.hanging = Completer<void>();
      final alone = w.told(widen);
      final other = w.told(id == 'level' ? () => w.nb.setStewardLevel(w.box, _World.stewardId, StewardLevel.read) : () => w.service.setAskBeforeWrite(w.box, id != 'ask'));
      w.store.hanging = null;
      again.complete();
      await Future.wait([alone, other]);
      if (id != 'ask') expect(w.consent()[id], wide);
      // Withdrawn on a page that can't be saved: at once too.
      if (id == 'ask') await w.told(widen);
      w.store.failing = true;
      await w.told(narrow);
      expect(w.consent()[id], 0);
      w.store.failing = false;
      await w.nb.retrySave();
      if (id == 'level') return;
      // The wide value arrives from another device: asked before the write.
      final asked = <bool>[];
      w.nb.aiApprover = (r) async {
        asked.add(r.settingsChanged);
        return false;
      };
      final page = w.page;
      await w.nb.createPage();
      w.elsewhere(arrives);
      await w.nb.open(page);
      // The kept edits of the save that failed are only shown until they have landed.
      await realIoUntil(() => w.nb.current?.readOnly == false, 'the page to be editable');
      expect(await w.write(), isFalse);
      expect(asked, [true]);
    });
  }

  test('a write allowed while a grant is saved: the grant is not recorded unless it is saved', () async {
    for (final fail in [true, false]) {
      // More is allowed from elsewhere, so the write is asked about; the grant is made meanwhile.
      final page = w.page;
      await w.nb.createPage();
      w.elsewhere((s) => boxSettingsSetAccess(s, 'writerPermission', fail ? 'edit' : 'full'));
      await w.nb.open(page);
      final hang = Completer<void>();
      late Future<String?> on;
      var asked = 0;
      w.nb.aiApprover = (_) async {
        asked++;
        w.store.hanging = hang;
        on = w.told(() => w.service.setClosedWrites(w.box, true));
        return true;
      };
      final write = w.write();
      await realIoUntil(() => w.consent()['permission'] == (fail ? 1 : 2), 'the answer to be recorded');
      expect(asked, 1);
      expect(w.consent()['closed'], 0);
      w.store.failing = fail;
      w.store.hanging = null;
      hang.complete();
      await on;
      await write;
      expect(w.consent()['closed'], fail ? 0 : 1);
      w.store.failing = false;
      await w.nb.retrySave();
    }
  });

  for (final (name, widen) in <(String, Future<void> Function())>[
    ('closed writes', () => w.service.setClosedWrites(w.box, true)),
    ('the Writer permission', () => w.service.setWriterPermission(w.box, AiWriterPermission.full)),
    ('Ask before each write', () => w.service.setAskBeforeWrite(w.box, false)),
  ]) {
    for (final fail in [true, false]) {
      test('a write while $name, widened, waits for a save that ${fail ? 'fails' : 'lands'}: refused with the reason and not asked, then as set', () async {
        final ask = name.startsWith('Ask');
        if (ask) await w.service.setAskBeforeWrite(w.box, true);
        final before = w.asked;
        final hang = w.store.hanging = Completer<void>();
        final on = w.told(widen);
        final r = await w.answer();
        expect(r, isA<AiLinkError>().having((e) => (e.code, e.message), 'refusal', (AiLinkCode.busy, notedBusyText)));
        expect(linkErrorOutput(r as AiLinkError).text, notedBusyText, reason: 'as the server tells it');
        expect(w.asked, before);
        w.store.failing = fail;
        w.store.hanging = null;
        hang.complete();
        expect(await on, fail ? _notSaved : isNull);
        w.store.failing = false;
        await w.nb.retrySave();
        expect(await w.write(), isTrue);
        expect(w.asked, ask && fail ? before + 1 : before);
      });
    }
  }

  test('closed writes of a steward in its box, turned on while the question about its code is open: Allow does not record them unless they are saved', () async {
    final folder = Directory('${w.root.path}/Work')..createSync();
    final binder = (await w.nb.addBinder(folder.path)).path;
    await w.nb.setBinderAiAccess(binder, AiAccess.open);
    final page = await w.nb.createPage(binderPath: binder);
    await w.nb.open(page);
    await w.nb.insertSteward();
    final c = w.nb.current!;
    final box = c.page.nodes.whereType<BoxRecord>().firstWhere((b) => b.typeId == stewardBoxTypeId).id;
    final made = newAiToken();
    final entry = StewardCode.entry(id: made.id, label: 'Mine', hash: made.hash, created: DateTime(2026), binder: w.nb.binders.single.binder!.id, box: box);
    c.commitBoxSettings(box, boxSettingsAddCode(c.boxSettingsOf(box), entry));
    await w.nb.flush();
    final hang = Completer<void>();
    late Future<String?> on;
    w.nb.aiApprover = (_) async {
      w.binderStore.hanging = hang;
      on = w.told(() => w.nb.setStewardClosedWrites(box, true));
      return true;
    };
    final r = await w.nb.handleAiLink(AiLinkSteward(code: made.token, session: 's', app: 'T', stewardOp: 'steward_info', args: const {}));
    expect(r.ok, isTrue, reason: '$r');
    expect(w.accessIn(w.shown(box)).closedWritesSwitch, isTrue, reason: 'waiting for its save');
    bool allowed() => w.service.store.read().stewardApproval(made.id)!.grantedClosedWrites;
    expect(allowed(), isFalse);
    w.binderStore.failing = true;
    w.binderStore.hanging = null;
    hang.complete();
    expect(await on, _notSaved);
    expect(allowed(), isFalse);
    w.binderStore.failing = false;
    await w.nb.retrySave();
    await w.nb.setStewardClosedWrites(box, true);
    expect(allowed(), isTrue);
  });

  // Changes asked for while the save of another has not returned.
  group('while a grant is being saved', () {
    late Completer<void> hang;
    setUp(() => w.store.hanging = hang = Completer<void>());
    void end({required bool fail}) {
      w.store.failing = fail;
      w.store.hanging = null;
      hang.complete();
    }

    test('two wider permissions, neither saved: the first value stays, also after a restart', () async {
      final edit = w.told(() => w.service.setWriterPermission(w.box, AiWriterPermission.edit));
      final full = w.told(() => w.service.setWriterPermission(w.box, AiWriterPermission.full));
      expect(await full, settingsBusyText);
      end(fail: true);
      expect(await edit, _notSaved);
      await throughout(restartFirst: true, () async {
        expect(w.accessIn(w.shown(w.box)).writerPermission, AiWriterPermission.append);
      });
      expect(w.accessIn(w.saved(w.box)).writerPermission, AiWriterPermission.append);
    });

    test('two Connects: the second is not made, and the first is the only Writer', () async {
      final both = [for (final l in ['a', 'b']) w.told(() => w.service.connect(w.box, role: AiCodeRole.writer, label: l))];
      end(fail: false);
      expect(await Future.wait(both), [null, settingsBusyText]);
      final access = w.accessIn(w.saved(w.box));
      expect([for (final c in access.codes) if (!access.revoked.contains(c.id)) c.label], ['a']);
    });

    for (final fail in [true, false]) {
      test('what the dialogs say is not saved, until it ${fail ? 'fails' : 'lands'}, is what is not in force', () async {
        final connect = w.told(() => w.service.connect(w.box, role: AiCodeRole.writer, label: 'second'));
        final waits = w.accessIn(w.shown(w.box)).codes.last.id;
        expect(w.service.unsaved(w.box).codes, {waits}, reason: 'at once');
        expect(await w.write(), isFalse, reason: 'the present Writer is refused meanwhile');
        end(fail: fail);
        expect(await connect, fail ? _notSaved : isNull);
        expect(w.service.unsaved(w.box).codes, isEmpty);
        w.store.failing = false;
        await w.nb.retrySave();
        expect(await w.write(), fail, reason: 'and stays the Writer if it fails');
        w.store.failing = fail;

        final next = w.store.hanging = Completer<void>();
        var told = 0;
        void tell() => told++;
        w.service.addListener(tell);
        final full = w.told(() => w.service.setWriterPermission(w.box, AiWriterPermission.full));
        expect(w.service.unsaved(w.box).permission, AiUnsaved.saving, reason: 'at once');
        expect(told, greaterThan(0), reason: 'an open dialog shows it');
        w.service.removeListener(tell);
        await realIoUntil(() => w.service.waiting(w.box) != null, 'the change to be said to be late');
        expect(w.service.unsaved(w.box).permission, AiUnsaved.waiting);
        final ask = w.told(() => w.service.setAskBeforeWrite(w.box, true));
        expect(await ask, settingsNotYetText);
        final now = w.service.unsaved(w.box);
        expect((now.permission, now.ask, now.closed), (AiUnsaved.waiting, AiUnsaved.inForceHere, null));
        w.store.hanging = null;
        next.complete();
        expect(await full, fail ? _notSaved : isNull);
        final after = w.service.unsaved(w.box);
        expect((after.permission, after.ask), (null, fail ? AiUnsaved.inForceHere : null));
        w.store.failing = false;
        var heard = 0;
        void hear() => heard++;
        w.service.addListener(hear);
        await w.nb.retrySave();
        await w.nb.flush();
        final last = w.service.unsaved(w.box);
        expect((last.permission, last.ask, last.closed), (null, null, null));
        if (fail) expect(heard, greaterThan(0), reason: 'an open dialog shows it');
        w.service.removeListener(hear);
      });
    }

    for (final fail in [true, false]) {
      test('the old Writer revoked during a Connect that is ${fail ? 'not ' : ''}saved: it stays revoked', () async {
        final connect = w.told(() => w.service.connect(w.box, role: AiCodeRole.writer, label: 'second'));
        final revoke = w.told(() => w.service.revoke(w.writerId));
        end(fail: fail);
        expect(await connect, fail ? _notSaved : isNull);
        expect(await revoke, fail ? settingsNotYetText : isNull);
        await throughout(restartFirst: fail, () async {
          final access = w.accessIn(w.shown(w.box));
          expect(access.revoked, {w.writerId});
          expect(access.codes, hasLength(fail ? 1 : 2));
          expect(await w.write(), isFalse);
        });
      });
    }

    test('writes while closed off, and a Revoke: in force at once and told so while the save hangs, over the grant that waits', () async {
      final on = w.told(() => w.service.setClosedWrites(w.box, true));
      final full = w.told(() => w.service.setWriterPermission(w.box, AiWriterPermission.full));
      final off = w.told(() => w.service.setClosedWrites(w.box, false));
      final narrow = w.told(() => w.service.setWriterPermission(w.box, AiWriterPermission.append));
      final revoke = w.told(() => w.service.revoke(w.writerId));
      expect(w.accessIn(w.shown(w.box)).closedWritesSwitch, isFalse);
      expect(w.accessIn(w.shown(w.box)).revoked, {w.writerId});
      expect(w.service.store.read().localRow(w.writerId)?.isApproved ?? false, isFalse);
      expect(await Future.wait([off, narrow, revoke]), everyElement(settingsNotYetText), reason: 'the save still hangs');
      end(fail: false);
      expect(await on, isNull);
      expect(await full, settingsBusyText);
      await w.nb.flush();
      final access = w.accessIn(w.saved(w.box));
      expect(access.closedWritesSwitch, isFalse);
      expect(access.writerPermission, AiWriterPermission.append);
      expect(access.revoked, {w.writerId});
    });

    for (final (name, set, value) in <(String, Future<void> Function(int) , int Function(Object?))>[
      (
        'the Writer permission',
        (i) => w.service.setWriterPermission(w.box, AiWriterPermission.values[i]),
        (s) => w.accessIn(s).writerPermission.index,
      ),
      (
        'the steward level',
        (i) => w.nb.setStewardLevel(w.note, '5000000000000001', StewardLevel.values[i]),
        (s) => (BoxSettings.read(s)?.stewardLevel('5000000000000001') ?? StewardLevel.read).index,
      ),
    ]) {
      for (final fail in [true, false]) {
        test('$name, a middle value asked for while the widest is ${fail ? 'not ' : ''}saved', () async {
          Object? shown() => w.shown(name.contains('level') ? w.note : w.box);
          final widest = w.told(() => set(2));
          final middle = w.told(() => set(1));
          expect(value(shown()), 0, reason: 'the widest is not in force any more');
          end(fail: fail);
          final (choice, wider, now) = name.contains('level') ? ('Write', 'Organize', 'Read') : ('Edit', 'Full', 'Append only');
          expect(
            [await widest, await middle],
            [fail ? _notSaved : null, "$wider wasn't given, and neither was $choice: $now is in force. Choose $choice again once the last change is saved."],
          );
          expect(value(shown()), 0);
        });
      }
    }

    for (final hangs in [true, false]) {
      test('the page left while the save ${hangs ? 'hangs' : 'fails'}: the grant is taken back in what is kept', () async {
        final connect = w.told(() => w.service.connect(w.box, role: AiCodeRole.writer, label: 'second'));
        final level = w.told(() => w.nb.setStewardLevel(w.note, '5000000000000001', StewardLevel.organize));
        if (hangs) {
          await w.nb.createPage();
          end(fail: true);
        } else {
          final left = w.nb.createPage();
          end(fail: true);
          await left;
        }
        expect(w.nb.currentId, isNot(w.page));
        // The save that hung may still have landed.
        expect([await connect, await level], everyElement(hangs ? contains("can't tell") : _notSaved));
        w.store.failing = false;
        await w.restart();
        for (final s in [w.shown(w.box), w.saved(w.box)]) {
          expect(w.accessIn(s).codes, hasLength(1));
          expect(w.accessIn(s).revoked, isEmpty);
        }
        expect(BoxSettings.read(w.shown(w.note))?.stewardLevel('5000000000000001') ?? StewardLevel.read, StewardLevel.read);
        expect(await w.write(), isTrue);
      });
    }

    // A save that was begun holds the page as it was then.
    Future<void> saving(int begun) => realIoUntil(() => w.store.begun >= begun, 'a save to begin');

    for (final fail in [true, false]) {
      test('its save hangs, and then ${fail ? 'fails' : 'lands'}: said after a while, until it is over', () async {
        final notices = <String>[];
        final sub = w.nb.attachmentNotices.listen(notices.add);
        addTearDown(sub.cancel);
        var heard = 0;
        void hear() => heard++;
        w.service.addListener(hear);
        final connect = w.told(() => w.service.connect(w.box, role: AiCodeRole.writer, label: 'second'));
        final level = w.told(() => w.nb.setStewardLevel(w.note, '5000000000000001', StewardLevel.organize));
        final told = <String?>[];
        unawaited(connect.then(told.add));
        unawaited(level.then(told.add));
        expect(w.service.waiting(w.box), isNull, reason: 'a save that is quick says nothing');
        await realIoUntil(() => w.service.waiting(w.box) != null && notices.isNotEmpty, 'the change to be said to be late');
        expect(w.service.waiting(w.box), settingsLateText);
        expect(w.service.waiting(w.note), settingsLateText);
        expect(notices, [settingsLateText], reason: 'the level has no dialog that says it');
        expect(heard, greaterThan(0));
        expect(told, isEmpty);
        heard = 0;
        end(fail: fail);
        expect([await connect, await level], everyElement(fail ? _notSaved : isNull));
        expect(w.service.waiting(w.box), isNull);
        expect(heard, greaterThan(0));
        w.service.removeListener(hear);
      });
    }

    for (final withdrawn in [false, true]) {
      test('the box deleted while a grant is not saved${withdrawn ? ', after a Revoke' : ''}, then Undo: it comes back without the grant', () async {
        final before = w.store.begun;
        final connect = w.told(() => w.service.connect(w.box, role: AiCodeRole.writer, label: 'second'));
        await saving(before + 1);
        if (withdrawn) unawaited(w.told(() => w.service.revoke(w.writerId)));
        w.nb.current!.delete(w.box);
        end(fail: true);
        expect(await connect, _notSaved);
        w.nb.current!.undo();
        expect(w.nb.current!.page.node(w.box), isNotNull, reason: 'one step: the take-back is none');
        w.nb.current!.redo();
        expect(w.nb.current!.page.node(w.box), isNull);
        w.nb.current!.undo();
        await w.nb.flush();
        await throughout(restartFirst: true, () async {
          final access = w.accessIn(w.shown(w.box));
          expect(access.codes, hasLength(1));
          expect(access.revoked, withdrawn ? {w.writerId} : isEmpty);
        });
        expect(await w.write(), !withdrawn);
      });
    }

    for (final fails in [true, false]) {
      test('the box deleted while a save of a grant gives no answer, and the next ${fails ? 'fails' : 'lands'}: Undo brings no grant back', () async {
        final before = w.store.begun;
        final on = w.told(() => w.service.setClosedWrites(w.box, true));
        await saving(before + 1);
        w.nb.current!.delete(w.box);
        w.store
          ..lost = true
          ..failAfterLost = fails;
        end(fail: false);
        // The file may hold the grant only as long as the page without the box isn't saved.
        expect(await on, fails ? settingsUnsureText : _notSaved);
        expect(readPage(w.file.readAsStringSync()).node(w.box), fails ? isNotNull : isNull);
        w.nb.current!.undo();
        expect(w.accessIn(w.shown(w.box)).closedWritesSwitch, isFalse);
      });
    }

    // The box as the page or the file holds it, without decoding it.
    String content(CanvasNode? box) => (box! as BoxRecord).data!.text;
    NotedPage inFile() => readPage(w.file.readAsStringSync());
    Future<void> disallow({bool off = true}) => w.nb.setBoxType(w.page, aiBoxTypeId, off ? false : null);

    for (final since in ['nothing', 'a Revoke', 'an edit']) {
      test('AI boxes disallowed while a grant is not saved, after $since: the box goes back to what it was before the grant', () async {
        final c = w.nb.current!;
        final first = content(c.page.node(w.box));
        final before = w.store.begun;
        final connect = w.told(() => w.service.connect(w.box, role: AiCodeRole.writer, label: 'second'));
        await saving(before + 1);
        if (since == 'a Revoke') unawaited(w.told(() => w.service.revoke(w.writerId)));
        if (since == 'an edit') {
          final live = w.modules.codecs.resolve(c.page.node(w.box)! as BoxRecord) as LiveBox;
          c.commit(w.box, live.codec.decode(jsonDecode(content(c.page.node(w.box)).replaceFirst('"insert":"x"', '"insert":"typed since"')), live.codec.dataVersion));
          expect(content(c.page.node(w.box)), contains('typed since'));
        }
        await disallow();
        end(fail: true);
        expect(await connect, _notSaved);
        if (since == 'nothing') expect(content(c.page.node(w.box)), first);
        w.store.failing = false;
        await w.nb.retrySave();
        expect(content(inFile().node(w.box)), content(c.page.node(w.box)));
        await w.restart();
        await disallow(off: false);
        for (final s in [w.shown(w.box), w.saved(w.box)]) {
          final access = w.accessIn(s);
          expect(access.codes.map((c) => c.label), ['first chat']);
          expect(access.revoked, since == 'a Revoke' ? {w.writerId} : isEmpty);
        }
        if (since == 'an edit') expect(content(w.nb.current!.page.node(w.box)), contains('typed since'));
        expect(await w.write(), since != 'a Revoke');
      });
    }

    for (final hangs in [true, false]) {
      test('AI boxes disallowed while a grant is not saved, and the page left while the save ${hangs ? 'hangs' : 'fails'}: the settings are kept, without the grant', () async {
        final first = content(w.nb.current!.page.node(w.box));
        final connect = w.told(() => w.service.connect(w.box, role: AiCodeRole.writer, label: 'second'));
        await disallow();
        if (hangs) {
          await w.nb.createPage();
          end(fail: true);
        } else {
          final left = w.nb.createPage();
          end(fail: true);
          await left;
        }
        expect(w.nb.currentId, isNot(w.page));
        expect(await connect, hangs ? contains("can't tell") : _notSaved);
        w.store.failing = false;
        await w.restart();
        expect(content(w.nb.current!.page.node(w.box)), first);
        expect(content(inFile().node(w.box)), first);
        await disallow(off: false);
        expect(await w.write(), isTrue);
      });
    }

    test('AI boxes disallowed while the page is being left: the settings are kept, without the grant', () async {
      end(fail: false);
      final folder = Directory('${w.root.path}/Work')..createSync();
      final binder = (await w.nb.addBinder(folder.path)).path;
      w.page = await w.nb.createPage(binderPath: binder);
      await w.nb.open(w.page);
      final box = createBox(w.modules.codecs.codecFor(aiBoxTypeId)!, const Bounds(40, 40, 300, 200));
      final c = w.nb.current!..insertBox(box);
      w.box = box.id;
      w.writer = await w.service.connect(w.box, role: AiCodeRole.writer, label: 'first chat');
      expect(await w.write(), isTrue);
      await w.nb.flush();
      final first = content(c.page.node(w.box));
      w.binderStore.hanging = hang = Completer<void>();
      final connect = w.told(() => w.service.connect(w.box, role: AiCodeRole.writer, label: 'second'));
      final left = w.nb.createPage();
      await realIoUntil(() => c.readOnly, 'the page to be left');
      final off = w.nb.setBinderBoxType(binder, aiBoxTypeId, false);
      expect((c.disallowedTypes.single, identical(w.nb.current, c)), (aiBoxTypeId, true));
      w.binderStore
        ..failing = true
        ..hanging = null;
      hang.complete();
      await left;
      await off;
      expect(await connect, _notSaved);
      w.binderStore.failing = false;
      await w.restart();
      expect(content(w.nb.current!.page.node(w.box)), first);
      await w.nb.setBinderBoxType(binder, aiBoxTypeId, null);
      expect(await w.write(), isTrue);
    });

    test('AI boxes disallowed while a grant is being saved, which lands: it stays', () async {
      final before = w.store.begun;
      final on = w.told(() => w.service.setClosedWrites(w.box, true));
      await saving(before + 1);
      await disallow();
      end(fail: false);
      expect(await on, isNull);
      await w.nb.flush();
      await disallow(off: false);
      expect(w.accessIn(w.shown(w.box)).closedWritesSwitch, isTrue);
    });

    for (final deletedFirst in [true, false]) {
      for (final withdrawn in [false, true]) {
        test('the box deleted ${deletedFirst ? 'before' : 'after'} AI boxes are disallowed, while a grant is not saved${withdrawn ? ', after a Revoke' : ''}: Undo brings back what was there before the grant', () async {
          final c = w.nb.current!;
          final first = content(c.page.node(w.box));
          final before = w.store.begun;
          final connect = w.told(() => w.service.connect(w.box, role: AiCodeRole.writer, label: 'second'));
          await saving(before + 1);
          if (withdrawn) unawaited(w.told(() => w.service.revoke(w.writerId)));
          if (deletedFirst) c.delete(w.box);
          await disallow();
          if (!deletedFirst) c.delete(w.box);
          expect(c.page.node(w.box), isNull);
          end(fail: true);
          expect(await connect, _notSaved);
          c.undo();
          if (!withdrawn) expect(content(c.page.node(w.box)), first);
          c.redo();
          c.undo();
          w.store.failing = false;
          await w.nb.retrySave();
          await w.restart();
          await disallow(off: false);
          final access = w.accessIn(w.shown(w.box));
          expect(access.codes.map((c) => c.label), ['first chat']);
          expect(access.revoked, withdrawn ? {w.writerId} : isEmpty);
          expect(await w.write(), !withdrawn);
        });
      }
    }

    for (final inFile in [true, false]) {
      test('the box deleted ${inFile ? 'while' : 'before'} the save of a grant ${inFile ? 'lands' : 'begins'}: a code only if the file held it', () async {
        final before = w.store.begun;
        final connect = w.told(() => w.service.connect(w.box, role: AiCodeRole.writer, label: 'second'));
        if (inFile) await saving(before + 1);
        w.nb.current!.delete(w.box);
        end(fail: false);
        expect(await connect, inFile ? isNull : _notSaved);
        w.nb.current!.undo();
        expect(w.accessIn(w.shown(w.box)).codes, hasLength(inFile ? 2 : 1));
      });
    }

    test('the box deleted once a grant is not saved, and the page is saved then: Undo brings no grant back', () async {
      final before = w.store.begun;
      final on = w.told(() => w.service.connect(w.box, role: AiCodeRole.writer, label: 'second'));
      await saving(before + 1);
      w.nb.current!.delete(w.box);
      final next = w.nb.flush();
      w.store.hanging = null;
      hang.completeError(const FileSystemException('denied', null, OSError('', 13)));
      expect(await on, _notSaved);
      await next;
      w.nb.current!.undo();
      expect(w.accessIn(w.shown(w.box)).codes, hasLength(1));
    });

    test('the box sealed elsewhere while a grant is taken back: it is not written into it', () async {
      final before = w.store.begun;
      final on = w.told(() => w.service.setClosedWrites(w.box, true));
      await saving(before + 1);
      final sealed = w.sealedElsewhere();
      end(fail: true);
      expect(await on, _notSaved);
      expect(w.sealedText(w.nb.current!.page.node(w.box)), sealed);
      w.store.failing = false;
      await w.nb.retrySave();
      expect(w.sealedText(readPage(w.file.readAsStringSync()).node(w.box)), sealed);
      await w.restart();
      expect(w.sealedText(w.nb.current!.page.node(w.box)), sealed);
    });

    test('the page left with a grant waiting on a box sealed since: it is left as sealed, and the other grant is taken back', () async {
      // The page that is gone to: made before, as the write of a new one would hang too.
      w.store.hanging = null;
      final other = await w.nb.createPage();
      await w.nb.open(w.page);
      w.store.hanging = hang;
      final before = w.store.begun;
      final typed = w.typed();
      final next = w.nb.flush();
      final on = w.told(() => w.service.setClosedWrites(w.box, true));
      final level = w.told(() => w.nb.setStewardLevel(w.note, '5000000000000001', StewardLevel.organize));
      await saving(before + 1);
      final sealed = w.sealedElsewhere();
      // The save of the edit fails; the grants' takes the sealed box in and hangs.
      final hang2 = Completer<void>();
      w.store
        ..failing = true
        ..hanging = hang2;
      hang.complete();
      await realIoUntil(() => (w.nb.current!.page.node(w.box)! as BoxRecord).isSealed, 'the sealed box to be taken in');
      await w.nb.open(other);
      expect(w.nb.currentId, other);
      w.store
        ..failing = false
        ..hanging = null;
      hang2.completeError(const FileSystemException('denied', null, OSError('', 13)));
      await next;
      // Not in the box any more, or not to be taken out of it: nothing is claimed.
      expect(await on, settingsUnsureText);
      expect(await level, contains("can't tell"));
      await w.restart();
      for (final p in [w.nb.current!.page, readPage(w.file.readAsStringSync())]) {
        expect(w.sealedText(p.node(w.box)), sealed);
        expect(p.node(typed), isNotNull);
      }
      expect(BoxSettings.read(w.shown(w.note))?.stewardLevel('5000000000000001') ?? StewardLevel.read, StewardLevel.read);
    });

    test('an exit while the save fails: nothing is claimed, and the grant is not there at the next start', () async {
      final on = w.told(() => w.service.setClosedWrites(w.box, true));
      final exit = w.nb.prepareToExit();
      end(fail: true);
      expect(await exit, isTrue);
      expect(await on, settingsUnsureText);
      w.store.failing = false;
      await w.restart();
      expect(w.accessIn(w.shown(w.box)).closedWritesSwitch, isFalse);
    });

    test('the page left while the save hangs, which lands later: the user is told, or nothing is claimed', () async {
      final on = w.told(() => w.service.setClosedWrites(w.box, true));
      await w.nb.createPage();
      end(fail: false);
      final told = await on;
      await w.restart();
      if (told == _notSaved) expect(w.accessIn(w.shown(w.box)).closedWritesSwitch, isFalse);
    });

    test('the page left and closed without its edits: nothing is claimed', () async {
      w.nb.recoveryStoreForTest!.hook = (point) async => throw const FileSystemException('full');
      w.nb.questioner = (_, _) async => true;
      final on = w.told(() => w.service.setClosedWrites(w.box, true));
      final left = w.nb.createPage();
      end(fail: true);
      await left;
      expect(await on, settingsUnsureText);
    });
  });

  test('recovery that holds a grant and can not be written again without it: nothing is claimed', () async {
    var writes = 0;
    w.nb.recoveryStoreForTest!.hook = (point) async {
      if (point == 'write' && ++writes > 1) throw const FileSystemException('full');
    };
    w.store.failing = true;
    expect(await w.told(() => w.service.setClosedWrites(w.box, true)), settingsUnsureText);
    expect(writes, greaterThan(1));
    expect(w.accessIn(w.shown(w.box)).closedWritesSwitch, isFalse, reason: 'taken back here all the same');
  });

  test('random changes and saves: access is never wider than the user was last told', () async {
    const seeds = int.fromEnvironment('SETTINGS_SEEDS', defaultValue: 25);
    const only = int.fromEnvironment('SETTINGS_SEED', defaultValue: -1);
    final wrong = <String>[];
    final answers = <String, int>{};
    for (var seed = only < 0 ? 0 : only; seed < (only < 0 ? seeds : only + 1); seed++) {
      await w.close();
      await deleteTestFolder(w.root);
      w = await _World.boot();
      final run = _Random(w, Random(seed), answers);
      final bad = await run.go();
      if (bad != null) wrong.add('seed $seed: $bad\n    ${run.log.join('; ')}');
    }
    printOnFailure('$answers');
    if (seeds >= 300) debugPrint('$answers');
    expect(wrong.take(5).join('\n'), isEmpty, reason: '${wrong.length} seeds');
  }, timeout: const Timeout(Duration(minutes: 9)));

  group('settingsTakenBack', () {
    Object? back(Object? before, Object? after, {Object? now, Object? fileBefore, Object? fileNow}) => settingsTakenBack(
      current: now ?? after,
      before: before,
      after: after,
      fileBefore: fileBefore ?? before,
      fileNow: fileNow ?? fileBefore ?? before,
    );
    Map<String, Object?> access(Map<String, Object?> a) => {'v': 1, 'access': a};

    test('settings the change made go again', () {
      expect(back(null, access({'closedWrites': true})), isNull);
      expect(back(null, access({'closedWrites': true}), now: {...access({'closedWrites': true}), 'x': 1}), {'v': 1, 'x': 1});
    });

    test('a list gets back what was taken out, and keeps what came from elsewhere', () {
      expect(
        back(access({'revoked': ['a']}), access({'revoked': ['a', 'b']}), now: access({'revoked': ['a', 'b', 'c']})),
        access({'revoked': ['a', 'c']}),
      );
      expect(back(access({'l': ['a', 'b']}), access({'l': ['b']})), access({'l': ['b', 'a']}));
    });

    test('the same change made elsewhere stays, and so does another value', () {
      final on = access({'closedWrites': true}), off = access({});
      expect(back(off, on, fileNow: on), on);
      expect(back(off, on), off);
      expect(back(access({'p': 'append'}), access({'p': 'full'}), now: access({'p': 'edit'})), access({'p': 'edit'}));
      expect(back(access({'revoked': <Object?>[]}), access({'revoked': ['a']}), fileNow: access({'revoked': ['a']})), access({'revoked': ['a']}));
    });
  });
}
