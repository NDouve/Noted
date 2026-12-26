// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A connection or a permission changed while the page can't be saved: what the
// user is told is what is so, at once, once the page can be saved again, and
// after a restart. A change that lets more in is taken back; a withdrawal
// stays. The codes are made up by each test and never printed.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/ai/settings_take_back.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';

const _notSaved = "Noted couldn't save the page, so nothing was changed.";

/// Page saves throw while [failing]. The next one gives no answer once [lost]
/// is set: it landed (true) or it didn't, and it throws either way.
class _Store extends PageStore {
  _Store(super.directory);

  bool failing = false;
  bool? lost;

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
  }) {
    if (failing) throw const FileSystemException('denied', null, OSError('', 13));
    final landed = lost;
    lost = null;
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
      watchFiles: false,
      deviceName: 'PC',
      aiAccess: service,
      bindersFile: File('${root.path}/binders.json'),
      recoveryDirectory: Directory('${root.path}/recovery'),
    );
    nb.aiApprover = (_) async => true;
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
  Future<bool> write() async {
    final r = await nb.handleAiLink(
      AiLinkWriteBox(code: writer, session: 's', app: 'T', box: box, mode: AiLinkMode.append, content: 'x'),
    );
    return r.ok;
  }

  Object? _settings(NotedPage p, String id) {
    final live = modules.codecs.resolve(p.node(id)! as BoxRecord) as LiveBox;
    return live.codec.boxSettings(live.data);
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
      await w.nb.setStewardClosedWrites(box, true);
      expect(access().closedWritesSwitch, isTrue);

      fail();
      expect(await w.told(() => w.nb.setStewardClosedWrites(box, false)), lost ? settingsUnsureText : settingsNotYetText);
      expect(access().closedWritesSwitch, isFalse);
      await recover();

      fail();
      expect(await w.told(() => w.nb.revokeSteward(box, code)), lost ? settingsUnsureText : settingsNotYetText);
      expect(access().revoked, {code});
      await recover();
      expect(access().revoked, {code});
      expect(access().closedWritesSwitch, isFalse);
    });
  }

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
