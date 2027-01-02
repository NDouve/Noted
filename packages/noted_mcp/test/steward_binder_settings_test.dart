// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart' show CodecRegistry, mergePage;
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_mcp/noted_mcp.dart';

import 'closed_test.dart' show askLater, blockLog, token;
import 'fixture.dart';

// The steward in Binder settings with Noted closed (curator stage 1; design
// 2026-12-08-02 task 4, revision 3): the server reads the binder file's
// steward settings through the effective steward, honours the migrated box's
// restrictions (rule 3) and the copies' (rule 2), and refuses every code when
// an older build deleted the box (rule 4). It never writes the binder file.

const _id = '3300000000000001';
const _old = '3300000000000002';

void main() {
  late Directory root;
  late Directory data;
  late String trips;
  late String binderId;

  setUp(() {
    root = Directory.systemTemp.createTempSync('noted_mcp_steward_binder');
    data = writeFixture(root);
    trips = '${root.path}/Trips';
    binderId = Binder.parse(File('$trips/$binderFileName').readAsStringSync())
        .id;
  });
  tearDown(() => root.deleteSync(recursive: true));

  NotedToolbox toolbox() => NotedToolbox(
    data,
    session: 's',
    app: 'Test App',
    greetingTimeout: const Duration(milliseconds: 500),
    responseTimeout: const Duration(seconds: 5),
  );

  String pagePath(String id) => '$trips/$id.canvas';
  File binderFile() => File('$trips/$binderFileName');

  Map<String, Object?> code(String id) => StewardCode.entry(
    id: id,
    label: 'Steward $id',
    hash: aiKeyHash('abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ'),
    created: DateTime.utc(2026, 1, 1),
    binder: binderId,
    box: 'stw',
  );

  StewardBoxData boxData({
    bool closedWrites = true,
    List<String> revoked = const [],
  }) => StewardBoxData.empty()
      .withCode(code(_id))
      .withClosedWrites(closedWrites)
      .withRevoked(revoked);

  BoxRecord stewardBox(StewardBoxData d, {String rev = 'r-stw'}) =>
      BoxRecord.create(
        id: 'stw',
        typeId: stewardBoxTypeId,
        dataVersion: 1,
        bounds: const Bounds(0, 200, 300, 100),
        data: RawJson.encode(d.json),
        snapshotText: '',
        rev: rev,
      );

  // The box (with [conflict] recorded as another version, when given) and the
  // inbox on the binder's Open page.
  void installBox(StewardBoxData d, {StewardBoxData? conflict}) {
    var box = stewardBox(d);
    if (conflict != null) {
      box = box.withConflicts([
        BoxConflict.other(node: stewardBox(conflict, rev: 'r2').toRaw(), at: 1),
      ]);
    }
    final inbox = BoxRecord.create(
      id: 'inb',
      typeId: stewardInboxTypeId,
      dataVersion: 1,
      bounds: const Bounds(320, 200, 300, 100),
      data: RawJson.encode(StewardInboxData.empty().json),
      snapshotText: '',
      rev: 'r-inb',
    );
    final page = readPage(File(pagePath(Ids.binderPage)).readAsStringSync());
    File(pagePath(Ids.binderPage))
        .writeAsStringSync(writePage(page.insertNode(box).insertNode(inbox)));
  }

  void removeBox() {
    final page = readPage(File(pagePath(Ids.binderPage)).readAsStringSync());
    File(pagePath(Ids.binderPage))
        .writeAsStringSync(writePage(page.removeNode('stw')));
  }

  // The binder file with the box migrated into its steward member, as the app
  // writes it.
  void migrate(StewardBoxData d, {bool retired = false}) {
    final b = Binder.parse(binderFile().readAsStringSync());
    var s = StewardSettings.tryRead(
      stewardMigration(existing: null, boxId: 'stw', versions: [d]),
    )!;
    if (retired) s = s.withMigratedFrom(s.migratedFrom!.withRetired(true));
    binderFile().writeAsStringSync(b.withSteward(s.json).write());
  }

  void approve() {
    File('${data.path}/ai-access.json').writeAsStringSync(
      jsonEncode({
        'format': 1,
        'codes': <Object?>[],
        'stewardApprovals': [
          for (final id in [_id, _old])
            {
              'code': id,
              'binder': binderId,
              'box': 'stw',
              'approved': '2026-01-02T00:00:00.000Z',
              'grantedUnder': {'closedWrites': true},
            },
        ],
      }),
    );
  }

  Future<ToolOutput> call(
    String op, [
    Map<String, Object?> args = const {},
    String id = _id,
  ]) => toolbox().steward(op, code: token(id), args: args);

  Map<String, Object?> json(ToolOutput o) =>
      jsonDecode(o.text) as Map<String, Object?>;

  test('a migrated steward is read from the binder file: rules, closed writes, and a write lands; the binder file is never written', () async {
    final d = boxData();
    installBox(d);
    migrate(
      d.withRules({
        'document': {
          'type': 'page',
          'children': [
            {
              'type': 'paragraph',
              'data': {
                'delta': [
                  {'insert': 'Rules from Binder settings'},
                ],
              },
            },
          ],
        },
      }),
    );
    approve();
    final before = binderFile().readAsBytesSync();
    final info = await call('steward_info');
    expect(info.isError, isFalse, reason: info.text);
    expect(json(info)['rules'], contains('Rules from Binder settings'));
    expect(json(info)['stewardBox'], 'stw');
    final made = await call('create_page', {'title': 'Fresh'});
    expect(made.isError, isFalse, reason: made.text);
    expect(binderFile().readAsBytesSync(), before);
  });

  test('rule 3 (R-1): a revocation only in a conflict version of the box is refused, also by a fresh process', () async {
    final d = boxData();
    installBox(d, conflict: d.withRevoked([_id]));
    migrate(d);
    approve();
    expect((await call('steward_info')).isError, isTrue);
    expect((await call('list_binder')).isError, isTrue);
  });

  for (final migrated in [true, false]) {
    test('a revocation in a recorded version with a field twice: every tool refused (settings in the ${migrated ? 'binder file' : 'box'})', () async {
      final d = boxData();
      installBox(d);
      if (migrated) migrate(d);
      approve();
      expect((await call('list_binder')).isError, isFalse, reason: 'the control');
      final file = File(pagePath(Ids.binderPage));
      final page = readPage(file.readAsStringSync());
      final box = page.node('stw')! as BoxRecord;
      final entry = '{"node":${stewardBox(d.withRevoked([_id]), rev: 'r2').toRaw().text},"at":1,"at":1}';
      final fields = box.fields.set('noted', box.noted.set('conflicts', RawJson.trusted('[$entry]')).toRaw());
      file.writeAsStringSync(writePage(page.replaceNode(BoxRecord.tryRead(fields, fields.toRaw())!)));
      final r = await call('list_binder');
      expect(r.isError, isTrue, reason: r.text);
      expect((await call('steward_info')).text, contains(stewardVersionRefusedText));
      final w = await call('create_page', {'title': 'Fresh'});
      expect(w.isError, isTrue, reason: w.text);
    });
  }

  // Verification 2026-12-23, R-1.
  for (final migrated in [true, false]) {
    test('a three-way merge that records a version with a field twice in its own record: every tool refused (settings in the ${migrated ? 'binder file' : 'box'})', () async {
      final d = boxData();
      installBox(d);
      if (migrated) migrate(d);
      approve();
      final file = File(pagePath(Ids.binderPage));
      final base = readPage(file.readAsStringSync());
      final entry = '{"node":${stewardBox(d.withRevoked([_id]), rev: 'r2').toRaw().text},"at":1,"at":1}';
      final box = stewardBox(StewardBoxData({...d.json, 'side': 'theirs'}), rev: 'r-theirs');
      final fields = box.fields.set('noted', box.noted.set('conflicts', RawJson.trusted('[$entry]')).toRaw());
      final theirs = BoxRecord.tryRead(fields, fields.toRaw())!;
      final mine = base.replaceNode(stewardBox(StewardBoxData({...d.json, 'side': 'mine'}), rev: 'r-mine'));
      final merged = mergePage(base, mine, base.replaceNode(theirs), CodecRegistry(), theirsTime: 5).page;
      expect((merged.node('stw')! as BoxRecord).conflicts.single.node, theirs.toRaw());
      file.writeAsStringSync(writePage(merged));
      final r = await call('list_binder');
      expect(r.isError, isTrue, reason: r.text);
      expect((await call('steward_info')).text, contains(stewardVersionRefusedText));
    });
  }

  // Invariants 2026-12-23, R-2.
  for (final migrated in [true, false]) {
    for (final where in ['the box', 'a recorded version', 'a version inside a recorded one', 'a version inside a foreign one']) {
      for (final mark in ['encrypted', 'cipher']) {
        test('$where marked $mark, its data readable-looking: never decoded, every tool refused (settings in the ${migrated ? 'binder file' : 'box'})', () async {
          final d = boxData();
          installBox(d);
          if (migrated) migrate(d);
          approve();
          expect((await call('list_binder')).isError, isFalse, reason: 'the control');
          BoxRecord noted(BoxRecord b, String key, String value) {
            final fields = b.fields.set('noted', b.noted.set(key, RawJson.trusted(value)).toRaw());
            return BoxRecord.tryRead(fields, fields.toRaw())!;
          }

          String entry(BoxRecord b) => '[{"node":${b.toRaw().text},"at":1}]';
          final revoking = noted(stewardBox(d.withRevoked([_id]), rev: 'r2'), mark, 'true');
          final box = switch (where) {
            'the box' => noted(stewardBox(d), mark, 'true'),
            'a recorded version' => noted(stewardBox(d), 'conflicts', entry(revoking)),
            // Discovery 2026-12-26, r3-nested R-1: a node Noted doesn't own (no x).
            'a version inside a foreign one' => noted(
              stewardBox(d),
              'conflicts',
              '[{"node":${noted(stewardBox(d, rev: 'r3'), 'conflicts', entry(revoking)).fields.remove('x').toRaw().text},"at":1}]',
            ),
            _ => noted(stewardBox(d), 'conflicts', entry(noted(stewardBox(d, rev: 'r3'), 'conflicts', entry(revoking)))),
          };
          final file = File(pagePath(Ids.binderPage));
          file.writeAsStringSync(writePage(readPage(file.readAsStringSync()).replaceNode(box)));
          final before = file.readAsStringSync();

          final decoded = <String>[];
          Object? counting(RawJson r) {
            decoded.add(r.text);
            return r.decode();
          }

          final access = ClosedAccess(data, decode: counting);
          for (final op in ['steward_info', 'list_binder', 'read_inbox']) {
            final r = await access.stewardReadGranted(token(_id), op, const {});
            if (!migrated) {
              // The code is only in the box, which isn't read.
              expect((r as AiLinkError).code, AiLinkCode.badCode, reason: op);
            } else if (op == 'steward_info') {
              expect((r as AiLinkStewardDone).result, {'problem': stewardVersionRefusedText, 'boxes': const <Object?>[]});
            } else {
              expect((r as AiLinkError).code, AiLinkCode.busy, reason: op);
              expect(r.message, stewardVersionRefusedText);
            }
          }
          final looksReadable = [d, d.withRevoked([_id])].map((x) => RawJson.encode(x.json).text);
          expect(decoded.where(looksReadable.contains), isEmpty);
          expect((await call('create_page', {'title': 'Fresh'})).isError, isTrue);
          expect(file.readAsStringSync(), before);
        });
      }
    }
  }

  // Review 2026-12-26, run-diff R-1.
  test('rule 3: a revocation, or closed writes off, only in a version inside a recorded one counts', () async {
    final d = boxData();
    installBox(d);
    migrate(d);
    approve();
    expect((await call('list_binder')).isError, isFalse, reason: 'the control');
    void record(StewardBoxData inner) {
      final file = File(pagePath(Ids.binderPage));
      final other = stewardBox(d, rev: 'r2').withConflicts([
        BoxConflict.other(node: stewardBox(inner, rev: 'r3').toRaw(), at: 1),
      ]);
      final box = stewardBox(d).withConflicts([BoxConflict.other(node: other.toRaw(), at: 1)]);
      file.writeAsStringSync(writePage(readPage(file.readAsStringSync()).replaceNode(box)));
    }

    record(d.withClosedWrites(false));
    expect((await call('list_binder')).isError, isFalse);
    final off = await call('create_page', {'title': 'Fresh'});
    expect(off.isError, isTrue, reason: off.text);
    expect(off.text, contains("doesn't write while Noted is closed"));
    record(d.withRevoked([_id]));
    for (final (op, args) in [
      ('list_binder', const <String, Object?>{}),
      ('create_page', const <String, Object?>{'title': 'Fresh'}),
    ]) {
      final r = await call(op, args);
      expect(r.isError, isTrue, reason: '$op: ${r.text}');
    }
  });

  // Review 2026-12-25, steward R-1.
  for (final migrated in [true, false]) {
    test('a copy that blocks is not named, nor the code\'s label (settings in the ${migrated ? 'binder file' : 'box'})', () async {
      final d = boxData();
      installBox(d);
      if (migrated) migrate(d);
      approve();
      expect((await call('list_binder')).isError, isFalse, reason: 'the control');
      File('$trips/noted-binder-PHONE.json').writeAsStringSync('{"binderId":"$binderId", oops');
      for (final (op, args) in [
        ('steward_info', const <String, Object?>{}),
        ('list_binder', const <String, Object?>{}),
        ('create_page', const <String, Object?>{'title': 'X'}),
      ]) {
        final out = await call(op, args);
        expect(out.text, contains("A copy of the binder file can't be read."), reason: op);
        expect(out.text, isNot(anyOf(contains('PHONE'), contains('noted-binder'), contains('Steward $_id'))), reason: op);
      }
    });
  }

  test('rule 3 (R-1): closed writes off only in a conflict version refuses a closed write', () async {
    final d = boxData();
    installBox(d, conflict: d.withClosedWrites(false));
    migrate(d);
    approve();
    expect((await call('steward_info')).isError, isFalse);
    final w = await call('create_page', {'title': 'Fresh'});
    expect(w.isError, isTrue);
    expect(w.text, contains("doesn't write while Noted is closed"));
  });

  test(
    'rule 3: an older build\'s code in the box after migration is not used',
    () async {
      final d = boxData();
      migrate(d);
      installBox(
        d.withCode(
          StewardCode.entry(
            id: _old,
            label: 'Old',
            hash: aiKeyHash('abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ'),
            created: DateTime.utc(2026, 1, 1),
            binder: binderId,
            box: 'stw',
          ),
        ),
      );
      approve();
      expect((await call('steward_info', const {}, _old)).isError, isTrue);
      expect((await call('steward_info')).isError, isFalse);
    },
  );

  test('rule 2 (R-2): a binder file without steward and a copy with a migrated steward revoking K: K refused before any mirror', () async {
    final d = boxData();
    installBox(d);
    approve();
    expect(
      (await call('steward_info')).isError,
      isFalse,
      reason: 'the unmigrated box grants',
    );
    final copy = Binder.parse(binderFile().readAsStringSync()).withSteward(
      StewardSettings.tryRead(
        stewardMigration(
          existing: null,
          boxId: 'stw',
          versions: [
            d.withRevoked([_id]),
          ],
        ),
      )!.json,
    );
    File('$trips/noted-binder-LAPTOP.json').writeAsStringSync(copy.write());
    expect((await call('steward_info')).isError, isTrue);
  });

  test('rule 2: readable, then unavailable, then readable: every request refused while unavailable; another binderId does not count', () async {
    final d = boxData();
    installBox(d);
    migrate(d);
    approve();
    final copyPath = '$trips/noted-binder-PHONE.json';
    File(copyPath).writeAsStringSync(binderFile().readAsStringSync());
    expect((await call('steward_info')).isError, isFalse);
    // Evicted to a stub: unavailable. A fresh process started now refuses too.
    final bytes = File(copyPath).readAsBytesSync();
    File(copyPath).deleteSync();
    File('$trips/.noted-binder-PHONE.json.icloud').writeAsStringSync('stub');
    final blocked = await call('list_binder');
    expect(blocked.isError, isTrue);
    expect((await call('create_page', {'title': 'X'})).isError, isTrue);
    final info = await call('steward_info');
    expect(
      json(info)['problem'],
      contains("can't be read"),
      reason: 'steward_info says why',
    );
    File('$trips/.noted-binder-PHONE.json.icloud').deleteSync();
    File(copyPath).writeAsBytesSync(bytes);
    expect((await call('list_binder')).isError, isFalse);
    // An unparseable copy blocks; one whose bytes show another binderId doesn't.
    File(copyPath).writeAsStringSync('{"binderId":"$binderId", oops');
    expect((await call('list_binder')).isError, isTrue);
    File(copyPath).writeAsStringSync('{"binderId":"0000000000000fff", oops');
    expect((await call('list_binder')).isError, isFalse);
  });

  test(
    'rule 4: an older-build delete refuses every code; a retired box does not',
    () async {
      final d = boxData();
      installBox(d);
      migrate(d);
      approve();
      removeBox();
      expect((await call('steward_info')).isError, isTrue);
      migrate(d, retired: true);
      expect(
        (await call('steward_info')).isError,
        isFalse,
        reason: 'a verify after a retired delete passes',
      );
    },
  );

  // Another listed folder of the same binder (two folders, one binder id).
  String secondFolder(String binderText, {bool record = true}) {
    final dir = Directory('${root.path}/Trips2')..createSync();
    File('${dir.path}/$binderFileName').writeAsStringSync(binderText);
    final f = File('${data.path}/binders.json');
    final j = jsonDecode(f.readAsStringSync()) as Map<String, Object?>;
    j['binders'] = [...(j['binders']! as List), dir.path];
    if (record) j['binderIds'] = {dir.path: binderId};
    f.writeAsStringSync(jsonEncode(j));
    return dir.path;
  }

  test('review 5: a listed folder of this binder whose binder file can\'t be used blocks', () async {
    final d = boxData();
    installBox(d);
    migrate(d);
    approve();
    expect((await call('steward_info')).isError, isFalse);
    secondFolder('{"binderId":"$binderId", oops');
    expect((await call('list_binder')).isError, isTrue);
  });

  test('review 6: a code revoked in the binder file gets no steward_info while blocked', () async {
    final d = boxData();
    installBox(d);
    final b = Binder.parse(binderFile().readAsStringSync());
    final s = StewardSettings.tryRead(stewardMigration(existing: null, boxId: 'stw', versions: [d]))!;
    binderFile().writeAsStringSync(b.withSteward(s.withRevoked([_id]).json).write());
    approve();
    File('$trips/noted-binder-PHONE.json').writeAsStringSync('{"binderId":"$binderId", oops');
    final info = await call('steward_info');
    expect(info.isError, isTrue, reason: info.text);
  });

  test('review 9: settings only in a later folder of the binder say so', () async {
    final d = boxData();
    installBox(d);
    final b = Binder.parse(binderFile().readAsStringSync());
    final s = StewardSettings.tryRead(stewardMigration(existing: null, boxId: 'stw', versions: [d]))!;
    secondFolder(b.withSteward(s.json).write());
    approve();
    final info = await call('steward_info');
    expect(info.text, contains('another of its folders'));
  });

  test('review 2-C: a listed folder whose binder file can\'t be used and has no recorded id: its bytes decide', () async {
    final d = boxData();
    installBox(d);
    migrate(d);
    approve();
    final dir = secondFolder('{"binderId":"0000000000000fff", oops', record: false);
    expect((await call('list_binder')).isError, isFalse, reason: 'another binder\'s id does not count');
    File('$dir/$binderFileName').writeAsStringSync('{"binderId":"$binderId", oops');
    expect((await call('list_binder')).isError, isTrue);
    File('$dir/$binderFileName').writeAsStringSync('not json at all');
    expect((await call('list_binder')).isError, isTrue, reason: 'no id shown: blocks');
  });

  test('review 2-B: a page mid-replace is unreadable, not a page that lost the migrated box', () async {
    final d = boxData();
    installBox(d);
    migrate(d);
    approve();
    expect((await call('steward_info')).isError, isFalse);
    final f = File(pagePath(Ids.binderPage));
    f.renameSync('${f.path}.1-00000000-00000000.cas-verified');
    File('${f.path}.1-00000000-00000000.cas-verified').copySync('${f.path}.1-0.tmp');
    final info = await call('steward_info');
    expect(json(info)['problem'], contains("can't be read"), reason: info.text);
  });

  test('review 2-B: a listed page that vanishes before its read is unreadable', () async {
    final d = boxData();
    installBox(d);
    migrate(d);
    approve();
    final f = File(pagePath(Ids.binderPage));
    final away = '${root.path}/away.bin';
    NotedLibrary.filesListedHookForTest = (folder) async {
      if (f.existsSync()) f.renameSync(away);
    };
    addTearDown(() => NotedLibrary.filesListedHookForTest = null);
    final info = await call('steward_info');
    NotedLibrary.filesListedHookForTest = null;
    File(away).renameSync(f.path);
    expect(json(info)['problem'], contains("can't be read"), reason: info.text);
  });

  test('the box\'s page moved under another page since the library was read: its type is off, the box says nothing', () async {
    const above = 'd000000000000031';
    final d = boxData();
    installBox(d.withRevoked([_id]));
    migrate(d);
    approve();
    File(pagePath(above)).writeAsStringSync(
      writePage(
        NotedPage.create(
          PageMeta.create(id: above, title: 'Off', order: 9).withAiAccess(AiAccess.open).withBoxType(stewardBoxTypeId, false),
        ),
      ),
    );
    expect((await call('steward_info')).isError, isTrue, reason: 'the control: its revocation counts');
    final f = File(pagePath(Ids.binderPage));
    NotedLibrary.filesListedHookForTest = (folder) async {
      if (folder != trips) return;
      final p = readPage(f.readAsStringSync());
      f.writeAsStringSync(writePage(p.withMeta(p.meta.withPlacement(parentId: above, order: 1))));
    };
    addTearDown(() => NotedLibrary.filesListedHookForTest = null);
    final info = await call('steward_info');
    expect(readPage(f.readAsStringSync()).meta.parentId, above);
    expect(info.isError, isFalse, reason: info.text);
    expect(json(info)['stewardBox'], 'stw');
  });

  test('a page one listing showed and the last one does not is unreadable, never no page', () async {
    final d = boxData();
    installBox(d);
    migrate(d);
    approve();
    expect((await call('steward_info')).isError, isFalse, reason: 'the control');
    // Another page is mid-replace, so the folder is listed again. By the next
    // listing that replace has ended and the box's page has gone aside.
    final aside = File('${pagePath('00000000000000aa')}.1-00000000-00000000.cas-old');
    final page = File(pagePath(Ids.binderPage));
    final away = File('${root.path}/away.bin');
    NotedLibrary.listedHookForTest = (folder, tries) async {
      if (folder != trips || tries != 0 || !aside.existsSync()) return;
      aside.deleteSync();
      page.renameSync(away.path);
    };
    addTearDown(() => NotedLibrary.listedHookForTest = null);
    aside.writeAsStringSync('{}');
    final files = await NotedLibrary.stewardPageFiles(await LockIdentity.of(data), trips, (_) => true);
    away.renameSync(page.path);
    final gone = files.where((f) => f.path.endsWith('${Ids.binderPage}.canvas'));
    expect([for (final f in gone) f.readable], [false]);
    expect(gone.single.mayBe, nameIds(page.path));
    aside.writeAsStringSync('{}');
    final info = await call('steward_info');
    NotedLibrary.listedHookForTest = null;
    away.renameSync(page.path);
    expect(json(info)['problem'], contains("can't be read"), reason: info.text);
  });

  test('a page an earlier listing showed only as set aside is unreadable too', () async {
    installBox(boxData());
    approve();
    // The page is mid-replace at the first listing; by the next, the old file
    // is gone and the new one is not there.
    final page = File(pagePath(Ids.binderPage));
    final aside = File('${page.path}.1-00000000-00000000.cas-old');
    page.renameSync(aside.path);
    final away = File('${root.path}/away.bin');
    NotedLibrary.listedHookForTest = (folder, tries) async {
      if (folder == trips && tries == 0 && aside.existsSync()) aside.renameSync(away.path);
    };
    addTearDown(() => NotedLibrary.listedHookForTest = null);
    final files = await NotedLibrary.stewardPageFiles(await LockIdentity.of(data), trips, (_) => true);
    final gone = files.where((f) => f.path.endsWith('${Ids.binderPage}.canvas'));
    expect([for (final f in gone) f.readable], [false]);
    expect(gone.single.mayBe, nameIds(page.path));
  });

  test('review 3-E: a stray page temporary beside a deleted page is no page being replaced', () async {
    File('$trips/0123456789abcdef.canvas.1796798159844180-7.tmp').writeAsStringSync('{"partial');
    final files = await NotedLibrary.stewardPageFiles(await LockIdentity.of(data), trips, (_) => true);
    expect(files.where((f) => !f.readable), isEmpty);
  });

  test('a steward from the binder file, not approved here, is busy when the request cannot be recorded', () async {
    final d = boxData();
    installBox(d);
    migrate(d);
    File('${data.path}/ai-access.json').writeAsStringSync(jsonEncode({'format': 1, 'codes': <Object?>[]}));
    expect((await call('list_binder')).text, approveInNotedFirst);
    blockLog(data);
    expect((await call('list_binder')).text, startsWith(askLater));
  });

  test('review 3-G: an unrecorded folder whose binder file is only a cloud stub blocks', () async {
    final d = boxData();
    installBox(d);
    migrate(d);
    approve();
    final dir = secondFolder('{}', record: false);
    File('$dir/$binderFileName').deleteSync();
    File('$dir/.$binderFileName.icloud').writeAsStringSync('stub');
    expect((await call('list_binder')).isError, isTrue);
  });
}
