// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_mcp/noted_mcp.dart';

import 'closed_test.dart' show askLater, blockLog, readLog, token;
import 'fixture.dart';

// Box codes and Writer settings in the box's own record (0239): the server
// finds a code in the saved page, composes it with this machine's local row
// (approval and what it was approved under), and checks the record again on
// the exact bytes it is about to publish.

const _id = '3100000000000001';
const _approve = 'Approve this code in Noted first. Open Noted: it will ask you.';

Map<String, Object?> _code(String id, {String role = 'writer', String box = 'aiA', String page = Ids.aiOpen}) => {
  ...BoxSettingsCode.entry(
    id: id,
    role: role == 'writer' ? AiCodeRole.writer : AiCodeRole.reader,
    label: 'Doc chat',
    hash: aiKeyHash('abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ'),
    created: DateTime.utc(2026, 1, 1),
    box: box,
    page: page,
  ),
};

// The settings side of an AI box's codec, as the app gives it when a conflict
// is settled.
class _AiSettingsCodec extends BoxCodec<Map<String, Object?>> {
  const _AiSettingsCodec();

  @override
  String get typeId => aiBoxTypeId;
  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  Map<String, Object?> create() => {};
  @override
  Map<String, Object?> decode(Object? json, int storedVersion) => (json! as Map).cast<String, Object?>();
  @override
  Object? encode(Map<String, Object?> data) => data;
  @override
  String snapshotText(Map<String, Object?> data) => '';
  @override
  AiExposure aiExposure(Map<String, Object?> data) => const AiText('');
  @override
  bool get hasBoxSettings => true;
  @override
  Object? boxSettings(Map<String, Object?> data) => settingsOfData(data);
  @override
  Map<String, Object?>? withBoxSettings(Map<String, Object?> data, Object? settings) => dataWithSettings(data, settings);
}

void main() {
  late Directory root;
  late Directory data;

  setUp(() {
    root = Directory.systemTemp.createTempSync('noted_mcp_settings');
    data = writeFixture(root);
  });
  tearDown(() => root.deleteSync(recursive: true));

  String path() => '${data.path}/pages/${Ids.aiOpen}.canvas';

  NotedToolbox toolbox() => NotedToolbox(
    data,
    session: 's',
    app: 'Test App',
    greetingTimeout: const Duration(milliseconds: 500),
    responseTimeout: const Duration(seconds: 5),
  );

  Map<String, Object?> dataOf(BoxRecord b) => (b.data!.decode()! as Map).cast<String, Object?>();

  // Puts [settings] into box aiA's record on the fixture page.
  void setSettings(Object? settings, {List<BoxConflict> conflicts = const []}) {
    final page = readPage(File(path()).readAsStringSync());
    final box = page.node('aiA')! as BoxRecord;
    final next = {...dataOf(box), 'settings': ?settings};
    var record = box.withContent(
      data: RawJson.encode(next),
      dataVersion: box.dataVersion,
      snapshotText: box.snapshotText,
      newRev: 'r-settings',
    );
    if (conflicts.isNotEmpty) record = record.withConflicts(conflicts);
    File(path()).writeAsStringSync(writePage(page.replaceNode(record)));
  }

  // This machine's store: local-only rows for codes that live in a box.
  void writeRows(List<Map<String, Object?>> rows) {
    File('${data.path}/ai-access.json').writeAsStringSync(jsonEncode({'format': 1, 'codes': rows}));
  }

  Map<String, Object?> approvedRow({AiGrantedUnder grantedUnder = const AiGrantedUnder(writerPermission: AiWriterPermission.append, closedWrites: true, askBeforeWrite: false)}) => {
    'id': _id,
    'local': true,
    'approved': '2026-01-02T00:00:00.000Z',
    'grantedUnder': grantedUnder.toJson(),
  };

  Object? settingsWith({List<Map<String, Object?>>? codes, List<String> revoked = const [], bool closed = true, String permission = 'append'}) => {
    'v': 1,
    'access': {
      'codes': codes ?? [_code(_id)],
      if (revoked.isNotEmpty) 'revoked': revoked,
      if (closed) 'closedWrites': true,
      if (permission != 'append') 'writerPermission': permission,
    },
  };

  // The page text with box aiA's record cut out.
  String outside(String text) {
    final nodes = JsonSpanReader.objectEntrySpans(text).firstWhere((e) => e.$1 == 'nodes');
    final array = text.substring(nodes.$2, nodes.$3);
    for (final (s, e) in JsonSpanReader.arrayItemSpans(array)) {
      if (array.substring(s, e).contains('"id":"aiA"')) return text.replaceRange(nodes.$2 + s, nodes.$2 + e, '');
    }
    fail('aiA not in the file');
  }

  Future<ToolOutput> write() => toolbox().writeBox(boxId: 'aiA', code: token(_id), mode: 'append', content: 'From the doc code');

  test('a closed write with a code in the box record leaves the decoded settings and every other byte as they were', () async {
    setSettings(settingsWith());
    writeRows([approvedRow()]);
    final before = File(path()).readAsStringSync();
    final settingsBefore = dataOf(readPage(before).node('aiA')! as BoxRecord)['settings'];
    final out = await write();
    expect(out.isError, isFalse, reason: out.text);
    final after = File(path()).readAsStringSync();
    expect(outside(after), outside(before));
    final box = readPage(after).node('aiA')! as BoxRecord;
    expect(dataOf(box)['settings'], settingsBefore);
    expect(box.snapshotText, contains('From the doc code'));
    expect(readLog(data).single.result, 'ok');
  });

  test('a Reader code in the record reads the box, and never sees a hash', () async {
    setSettings(settingsWith(codes: [_code(_id, role: 'reader')], closed: false));
    writeRows([approvedRow()]);
    final out = await toolbox().readBox('aiA', code: token(_id));
    expect(out.isError, isFalse, reason: out.text);
    expect(out.text, contains('okapi from A'));
    expect(out.text, isNot(contains(aiKeyHash('abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ'))));
  });

  test('without an approval on this machine the write is pending_approval (approval never syncs)', () async {
    setSettings(settingsWith());
    writeRows([]);
    final before = File(path()).readAsStringSync();
    final out = await write();
    expect(out.isError, isTrue);
    expect(out.text, _approve);
    expect(readLog(data).single.result, aiMcpResultPendingApproval);
    expect(File(path()).readAsStringSync(), before);
  });

  group('a request for approval that cannot be recorded is busy:', () {
    test('never approved here', () async {
      setSettings(settingsWith());
      writeRows([]);
      blockLog(data);
      expect((await write()).text, startsWith(askLater));
    });

    test('loosened since the approval', () async {
      setSettings(settingsWith());
      writeRows([approvedRow(grantedUnder: AiGrantedUnder.narrowest)]);
      blockLog(data);
      expect((await write()).text, startsWith(askLater));
    });

    test('loosened, or the approval gone, while the write waited for its hold', () async {
      for (final rows in [
        [approvedRow(grantedUnder: AiGrantedUnder.narrowest)],
        <Map<String, Object?>>[],
      ]) {
        setSettings(settingsWith());
        writeRows([approvedRow()]);
        blockLog(data);
        final before = File(path()).readAsStringSync();
        final t = NotedToolbox(
          data,
          session: 's',
          app: 'Test App',
          greetingTimeout: const Duration(milliseconds: 500),
          responseTimeout: const Duration(seconds: 5),
          beforeClosedHold: (_) async => writeRows(rows),
        );
        final out = await t.writeBox(boxId: 'aiA', code: token(_id), mode: 'append', content: 'x');
        expect(out.text, startsWith(askLater));
        expect(File(path()).readAsStringSync(), before);
      }
    });
  });

  test('a loosening synced since the approval (closed writes turned on) is pending_approval', () async {
    setSettings(settingsWith());
    writeRows([approvedRow(grantedUnder: AiGrantedUnder.narrowest)]);
    final before = File(path()).readAsStringSync();
    final out = await write();
    expect(out.isError, isTrue);
    expect(out.text, _approve);
    expect(readLog(data).last.result, aiMcpResultPendingApproval);
    expect(File(path()).readAsStringSync(), before);
  });

  test('a tombstone in the record refuses the code', () async {
    setSettings(settingsWith(revoked: [_id]));
    writeRows([approvedRow()]);
    final before = File(path()).readAsStringSync();
    final out = await write();
    expect(out.isError, isTrue);
    expect(out.text, startsWith('The code or alias is not valid'));
    expect(File(path()).readAsStringSync(), before);
  });

  test('a tombstone in a version recorded in the box\'s conflicts refuses the code for reads too', () async {
    final page = readPage(File(path()).readAsStringSync());
    final box = page.node('aiA')! as BoxRecord;
    final other = box.withContent(
      data: RawJson.encode({...dataOf(box), 'settings': settingsWith(codes: [_code(_id, role: 'reader')], revoked: [_id])}),
      dataVersion: 1,
      snapshotText: box.snapshotText,
      newRev: 'r-other',
    );
    setSettings(settingsWith(codes: [_code(_id, role: 'reader')]), conflicts: [BoxConflict.other(node: other.toRaw(), at: 1)]);
    writeRows([approvedRow()]);
    final out = await toolbox().readBox('aiA', code: token(_id));
    expect(out.isError, isTrue);
    expect(out.text, startsWith('The code or alias is not valid'));
  });

  // Discovery 2026-12-26, r3-nested R-2: another box holds the version that
  // revokes the code, so settling doesn't ask about it.
  for (final (name, settle) in <(String, NotedPage Function(NotedPage p))>[
    ('Keep this version', (p) => keepMine(p, 'aiA', codec: const _AiSettingsCodec())),
    ('Keep the other version', (p) => keepOther(p, 'aiA', codec: const _AiSettingsCodec())),
    ('Place both', (p) => placeBoth(p, 'aiA', codec: const _AiSettingsCodec())),
    ('an accepted merge', (p) {
      final box = p.node('aiA')! as BoxRecord;
      return acceptMerged(p, 'aiA', const _AiSettingsCodec(), dataOf(box));
    }),
    ('Keep this version, the type off here', (p) => keepMine(p, 'aiA')),
  ]) {
    test('$name: a code revoked only in a version inside the settled one still can\'t write', () async {
      setSettings(settingsWith());
      writeRows([approvedRow()]);
      final page = readPage(File(path()).readAsStringSync());
      final box = page.node('aiA')! as BoxRecord;
      BoxRecord version(String rev, {List<String> revoked = const []}) => box.withContent(
        data: RawJson.encode({...dataOf(box), 'settings': settingsWith(revoked: revoked)}),
        dataVersion: box.dataVersion,
        snapshotText: box.snapshotText,
        newRev: rev,
      );
      final c = version('r-c', revoked: [_id]);
      final b = version('r-b').withConflicts([BoxConflict.other(node: c.toRaw(), at: 1)]);
      final conflicted = page
          .replaceNode(box.withConflicts([BoxConflict.other(node: b.toRaw(), at: 1)]))
          .insertNode(c.withId('sibling'));
      File(path()).writeAsStringSync(writePage(conflicted));
      expect((await write()).isError, isTrue, reason: 'the control: refused while it is recorded');

      File(path()).writeAsStringSync(writePage(settle(readPage(File(path()).readAsStringSync()))));
      final before = File(path()).readAsStringSync();
      final out = await write();
      expect(out.isError, isTrue, reason: out.text);
      expect(out.text, startsWith('The code or alias is not valid'));
      expect(File(path()).readAsStringSync(), before);
    });
  }

  // Puts the raw `conflicts` [field] on box aiA.
  void setRecords(String field) {
    final page = readPage(File(path()).readAsStringSync());
    final box = page.node('aiA')! as BoxRecord;
    final fields = box.fields.set('noted', box.noted.set('conflicts', RawJson.trusted(field)).toRaw());
    File(path()).writeAsStringSync(writePage(page.replaceNode(BoxRecord.tryRead(fields, fields.toRaw())!)));
  }

  String versionOf(String id) => (readPage(File(path()).readAsStringSync()).node(id)! as BoxRecord).withoutConflicts().toRaw().text;

  // Discovery 2026-12-22, R-4: a recorded version with a field twice may revoke
  // the code; this build can't tell.
  test('a recorded version with a field twice: a code in the record neither reads nor writes', () async {
    setSettings(settingsWith());
    writeRows([approvedRow()]);
    setRecords('[{"node":${versionOf('aiA')},"at":1,"at":1}]');
    final before = File(path()).readAsStringSync();
    final read = await toolbox().readBox('aiA', code: token(_id));
    expect(read.isError, isTrue);
    expect(read.text, startsWith('The code or alias is not valid'));
    final out = await write();
    expect(out.isError, isTrue);
    expect(out.text, startsWith('The code or alias is not valid'));
    expect(File(path()).readAsStringSync(), before);
  });

  // Verification 2026-12-23, R-1: both sides changed the box, so the merge
  // records the incoming version, with the entry it carries, one level deeper.
  for (final refused in [true, false]) {
    test('a three-way merge that records a version ${refused ? 'with a field twice in its own record: the code neither reads nor writes' : 'with a newer record: the code reads as before'}', () async {
      setSettings(settingsWith());
      writeRows([approvedRow()]);
      final base = readPage(File(path()).readAsStringSync());
      NotedPage changed(NotedPage p, String rev) {
        final b = p.node('aiA')! as BoxRecord;
        return p.replaceNode(b.withContent(data: RawJson.encode({...dataOf(b), 'side': rev}), dataVersion: b.dataVersion, snapshotText: b.snapshotText, newRev: rev));
      }

      setRecords(refused ? '[{"node":${versionOf('aiA')},"at":1,"at":1}]' : '[{"at":5,"variant":{"text":"only here"}}]');
      final theirs = changed(readPage(File(path()).readAsStringSync()), 'r-theirs');
      final merged = mergePage(base, changed(base, 'r-mine'), theirs, CodecRegistry(), theirsTime: 5).page;
      expect((merged.node('aiA')! as BoxRecord).conflicts.single.node, theirs.node('aiA')!.toRaw());
      File(path()).writeAsStringSync(writePage(merged));
      final before = File(path()).readAsStringSync();
      final read = await toolbox().readBox('aiA', code: token(_id));
      expect(read.isError, refused, reason: read.text);
      if (!refused) return;
      expect(read.text, startsWith('The code or alias is not valid'));
      final out = await write();
      expect(out.isError, isTrue);
      expect(out.text, startsWith('The code or alias is not valid'));
      expect(File(path()).readAsStringSync(), before);
    });
  }

  test('a recorded version of a newer format: a code in the record reads as before, and its write is refused (area 2 R-6)', () async {
    setSettings(settingsWith());
    writeRows([approvedRow()]);
    setRecords('[{"at":5,"variant":{"text":"only here"}}]');
    final before = File(path()).readAsStringSync();
    expect((await toolbox().readBox('aiA', code: token(_id))).isError, isFalse);
    final out = await write();
    expect(out.isError, isTrue);
    expect(out.text, linkErrorOutput(AiLinkError(AiLinkCode.conflict, unreadableVersionText)).text);
    expect(File(path()).readAsStringSync(), before);
  });

  test('a code whose record names another page or box is a copy and grants nothing', () async {
    setSettings(settingsWith(codes: [_code(_id, page: Ids.public)]));
    writeRows([approvedRow()]);
    var before = File(path()).readAsStringSync();
    expect((await write()).text, startsWith('The code or alias is not valid'));
    expect(File(path()).readAsStringSync(), before);
    setSettings(settingsWith(codes: [_code(_id, box: 'aiB')]));
    before = File(path()).readAsStringSync();
    expect((await write()).text, startsWith('The code or alias is not valid'));
    expect(File(path()).readAsStringSync(), before);
  });

  test('a settings object of version 2 grants nothing and the file is unchanged', () async {
    setSettings({
      'v': 2,
      'access': {
        'codes': [_code(_id)],
        'closedWrites': true,
      },
    });
    writeRows([approvedRow()]);
    final before = File(path()).readAsStringSync();
    expect((await write()).text, startsWith('The code or alias is not valid'));
    expect(File(path()).readAsStringSync(), before);
  });

  test('the Writer permission comes from the record', () async {
    setSettings(settingsWith());
    writeRows([approvedRow()]);
    final out = await toolbox().writeBox(boxId: 'aiA', code: token(_id), mode: 'replace', content: 'x');
    expect(out.isError, isTrue);
    expect(readLog(data).last.result, AiLinkCode.notPermitted.wire);
  });

  test('closed writes off in the record refuse with the closed-writes message', () async {
    setSettings(settingsWith(closed: false));
    writeRows([approvedRow()]);
    final out = await write();
    expect(out.isError, isTrue);
    expect(out.text, closedWritesOffText);
  });

  // A crash between the migration's commit and the move mark leaves the older
  // build's entry unmarked while the box's settings already hold the code. The
  // record governs it from then on: a legacy entry can only be more
  // restrictive (R-1).
  group('an unmarked older-build entry for a code the box record holds', () {
    Map<String, Object?> legacyEntry() => {
      'id': _id,
      'target': {'kind': 'box', 'id': 'aiA', 'page': Ids.aiOpen},
      'role': 'writer',
      'label': 'Doc chat',
      'hash': aiKeyHash('abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ'),
      'created': '2026-01-01T00:00:00.000Z',
      'approved': '2026-01-02T00:00:00.000Z',
    };

    void writeLegacy() {
      File('${data.path}/ai-access.json').writeAsStringSync(
        jsonEncode({
          'format': 1,
          'codes': [legacyEntry()],
          'boxes': {
            'aiA': {'closedWrites': true, 'writerPermission': 'full'},
          },
        }),
      );
    }

    Future<ToolOutput> replace() => toolbox().writeBox(boxId: 'aiA', code: token(_id), mode: 'replace', content: 'x');

    test('still writes while the record matches what it was granted under', () async {
      setSettings(settingsWith(permission: 'full'));
      writeLegacy();
      final out = await replace();
      expect(out.isError, isFalse, reason: out.text);
    });

    test('a tombstone synced into the record refuses it', () async {
      setSettings(settingsWith(revoked: [_id], permission: 'full'));
      writeLegacy();
      final before = File(path()).readAsStringSync();
      final out = await replace();
      expect(out.isError, isTrue);
      expect(out.text, startsWith('The code or alias is not valid'));
      expect(File(path()).readAsStringSync(), before);
    });

    test('a recorded version with a field twice refuses it, listed in the record or not', () async {
      for (final codes in [null, <Map<String, Object?>>[]]) {
        setSettings(settingsWith(codes: codes, permission: 'full'));
        setRecords('[{"node":${versionOf('aiA')},"at":1,"at":1}]');
        writeLegacy();
        final before = File(path()).readAsStringSync();
        final out = await replace();
        expect(out.isError, isTrue);
        expect(out.text, startsWith('The code or alias is not valid'));
        expect(File(path()).readAsStringSync(), before);
      }
    });

    test('closed writes turned off in the record refuse it', () async {
      setSettings(settingsWith(closed: false, permission: 'full'));
      writeLegacy();
      final before = File(path()).readAsStringSync();
      final out = await replace();
      expect(out.isError, isTrue);
      expect(out.text, closedWritesOffText);
      expect(File(path()).readAsStringSync(), before);
    });

    test('a lower Writer permission in the record refuses it', () async {
      setSettings(settingsWith());
      writeLegacy();
      final before = File(path()).readAsStringSync();
      final out = await replace();
      expect(out.isError, isTrue);
      expect(readLog(data).last.result, AiLinkCode.notPermitted.wire);
      expect(File(path()).readAsStringSync(), before);
    });

    test('a record looser than the entry asks for approval again', () async {
      setSettings(settingsWith(permission: 'full'));
      writeLegacy();
      File('${data.path}/ai-access.json').writeAsStringSync(
        jsonEncode({
          'format': 1,
          'codes': [legacyEntry()],
          'boxes': {
            'aiA': {'closedWrites': true},
          },
        }),
      );
      final out = await replace();
      expect(out.isError, isTrue);
      expect(out.text, _approve);
    });
  });

  // An older build's Reader code for box aiA, still live in this machine's
  // store, read while the box's settings tombstone it (revision 3.3, reads).
  group('closed read of an older build\'s box code honors the tombstones', () {
    Map<String, Object?> legacyReader({String? page = Ids.aiOpen}) => {
      'id': _id,
      'target': {'kind': 'box', 'id': 'aiA', 'page': ?page},
      'role': 'reader',
      'label': 'Old chat',
      'hash': aiKeyHash('abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ'),
      'created': '2026-01-01T00:00:00.000Z',
      'approved': '2026-01-02T00:00:00.000Z',
    };

    void store({String? page = Ids.aiOpen}) {
      File('${data.path}/ai-access.json').writeAsStringSync(jsonEncode({'format': 1, 'codes': [legacyReader(page: page)], 'boxes': <String, Object?>{}}));
    }

    test('a tombstone without a code entry refuses the read, whether the code names the page or not', () async {
      store();
      expect((await toolbox().readBox('aiA', code: token(_id))).isError, isFalse, reason: 'guard: it reads without the tombstone');
      setSettings({
        'v': 1,
        'access': {'codes': <Object?>[], 'revoked': [_id]},
      });
      expect((await toolbox().readBox('aiA', code: token(_id))).isError, isTrue, reason: 'naming the page');
      store(page: null);
      expect((await toolbox().readBox('aiA', code: token(_id))).isError, isTrue, reason: 'naming no page');
    });

    test('a recorded version with a field twice refuses the read, whether the code names the page or not', () async {
      setSettings({
        'v': 1,
        'access': {'codes': <Object?>[]},
      });
      setRecords('[{"node":${versionOf('aiA')},"at":1,"at":1}]');
      for (final page in [Ids.aiOpen, null]) {
        store(page: page);
        final out = await toolbox().readBox('aiA', code: token(_id));
        expect(out.isError, isTrue, reason: 'naming $page');
        expect(out.text, startsWith('The code or alias is not valid'));
      }
    });

    test('a sealed box keeps its tombstones: the revoked code still can\'t read it (task 6, R-2)', () async {
      store();
      setSettings({
        'v': 1,
        'access': {'codes': <Object?>[], 'revoked': [_id]},
      });
      final page = readPage(File(path()).readAsStringSync());
      final box = page.node('aiA')! as BoxRecord;
      File(path()).writeAsStringSync(writePage(page.replaceNode(box.withSeal(BoxSeal(rev: box.rev, at: 1, by: 'steward')))));
      expect((await toolbox().readBox('aiA', code: token(_id))).isError, isTrue, reason: 'naming the page');
      store(page: null);
      expect((await toolbox().readBox('aiA', code: token(_id))).isError, isTrue, reason: 'naming no page');
    });

    test('settings of an unknown version: not writable; the page the code names being unreadable: busy', () async {
      store();
      setSettings({'v': 9});
      final unknown = await toolbox().readBox('aiA', code: token(_id));
      expect(unknown.isError, isTrue);
      setSettings(null);
      File(path()).writeAsStringSync('{ not json');
      final unreadable = await toolbox().readBox('aiA', code: token(_id));
      expect(unreadable.isError, isTrue);
      expect(unreadable.text, isNot(equals(unknown.text)), reason: 'busy, not the same refusal');
    });

    test('a code naming no page, next to a page that cannot be read: still reads', () async {
      store(page: null);
      File('${data.path}/pages/ffffffffffffffff.canvas').writeAsStringSync('{ not json');
      final out = await toolbox().readBox('aiA', code: token(_id));
      expect(out.isError, isFalse, reason: out.text);
    });
  });

  // Verification 2026-12-30, R-8: a version recorded in the box's conflicts, at
  // any depth, that is marked encrypted may revoke a code, and is never decoded.
  // So the box's settings grant nothing.
  group('a recorded version marked encrypted', () {
    const reader = '3100000000000002';
    const badCode = 'The code or alias is not valid';
    final notWritable = linkErrorOutput(AiLinkError(AiLinkCode.notWritable)).text;

    Map<String, Object?> legacy(String role, {String? page = Ids.aiOpen}) => {
      'id': _id,
      'target': {'kind': 'box', 'id': 'aiA', 'page': ?page},
      'role': role,
      'label': 'Old chat',
      'hash': aiKeyHash('abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ'),
      'created': '2026-01-01T00:00:00.000Z',
      'approved': '2026-01-02T00:00:00.000Z',
    };

    void storeLegacy(String role, {String? page = Ids.aiOpen}) => File('${data.path}/ai-access.json').writeAsStringSync(
      jsonEncode({
        'format': 1,
        'codes': [legacy(role, page: page)],
        'boxes': {
          'aiA': {'closedWrites': true, 'writerPermission': 'full'},
        },
      }),
    );

    BoxRecord aiA() => readPage(File(path()).readAsStringSync()).node('aiA')! as BoxRecord;

    // [b] with the header [key], or as it is.
    BoxRecord marked(BoxRecord b, String? key) {
      if (key == null) return b;
      final fields = b.fields.set('noted', b.noted.set(key, RawJson.encode(true)).toRaw());
      return BoxRecord.tryRead(fields, fields.toRaw())!;
    }

    // Records in aiA a version of it with [key], inside [depth] - 1 others.
    void record(String? key, {int depth = 1}) {
      final page = readPage(File(path()).readAsStringSync());
      final box = page.node('aiA')! as BoxRecord;
      BoxRecord version(String rev) =>
          box.withContent(data: RawJson.encode({...dataOf(box), 'side': 'theirs'}), dataVersion: 1, snapshotText: box.snapshotText, newRev: rev);
      var v = marked(version('r-1'), key);
      for (var i = 2; i <= depth; i++) {
        v = version('r-$i').withConflicts([BoxConflict.other(node: v.toRaw(), at: 1)]);
      }
      File(path()).writeAsStringSync(writePage(page.replaceNode(box.withConflicts([BoxConflict.other(node: v.toRaw(), at: 1)]))));
    }

    Future<ToolOutput> read(String id) => toolbox().readBox('aiA', code: token(id));

    // The Writer appends with Noted closed; a sync brings the box as it was,
    // with [key] in its header and [revoked] in its settings; the merge records
    // it as a conflict.
    Future<void> syncOver({required String? key, List<String> revoked = const []}) async {
      final codes = [_code(_id), _code(reader, role: 'reader')];
      setSettings(settingsWith(codes: codes));
      writeRows([approvedRow(), {...approvedRow(), 'id': reader}]);
      final base = readPage(File(path()).readAsStringSync());
      expect((await write()).isError, isFalse);
      expect((await read(reader)).isError, isFalse, reason: 'live before the sync');
      final mine = readPage(File(path()).readAsStringSync());
      final was = base.node('aiA')! as BoxRecord;
      final theirs = base.replaceNode(
        marked(
          was.withContent(
            data: RawJson.encode({...dataOf(was), 'settings': settingsWith(codes: codes, revoked: revoked), 'side': 'theirs'}),
            dataVersion: 1,
            snapshotText: was.snapshotText,
            newRev: 'r-theirs',
          ),
          key,
        ),
      );
      final merged = mergePage(base, mine, theirs, CodecRegistry()..register(const _AiSettingsCodec()), theirsTime: 5).page;
      File(path()).writeAsStringSync(writePage(merged));
      expect(aiA().conflicts, hasLength(1));
      if (key != null) {
        expect(jsonEncode(dataOf(aiA())['settings']), isNot(contains('revoked')), reason: 'only the recorded version revokes');
      }
    }

    for (final key in ['encrypted', 'cipher']) {
      for (final (role, id) in [('Reader', reader), ('Writer', _id)]) {
        test('a merge leaves the revocation of a $role only in it ("$key"): the code neither reads nor writes', () async {
          await syncOver(key: key, revoked: [id]);
          final before = File(path()).readAsStringSync();
          final out = await read(id);
          expect(out.isError, isTrue, reason: out.text);
          expect(out.text, startsWith(badCode));
          final wrote = await toolbox().writeBox(boxId: 'aiA', code: token(id), mode: 'append', content: 'x');
          expect(wrote.isError, isTrue);
          expect(wrote.text, startsWith(badCode));
          expect(File(path()).readAsStringSync(), before);
        });
      }

      test('at any depth ("$key"): no code in the settings reads or writes', () async {
        for (final depth in [1, 2, 5]) {
          setSettings(settingsWith());
          writeRows([approvedRow()]);
          record(key, depth: depth);
          final before = File(path()).readAsStringSync();
          expect((await read(_id)).text, startsWith(badCode), reason: 'depth $depth');
          expect((await write()).text, startsWith(badCode), reason: 'depth $depth');
          expect(File(path()).readAsStringSync(), before);
        }
      });

      test('an older build\'s code neither reads nor writes, whether it names the page or not ("$key")', () async {
        for (final depth in [1, 2]) {
          // In the box's settings too (a crash before the move mark), or not.
          for (final codes in [null, <Map<String, Object?>>[]]) {
            setSettings(settingsWith(codes: codes, permission: 'full'));
            record(key, depth: depth);
            for (final page in [Ids.aiOpen, null]) {
              final before = File(path()).readAsStringSync();
              for (final role in ['reader', 'writer']) {
                storeLegacy(role, page: page);
                expect((await read(_id)).text, notWritable, reason: '$role, naming $page, depth $depth');
              }
              expect((await write()).isError, isTrue);
              expect(File(path()).readAsStringSync(), before);
            }
          }
        }
      });
    }

    test('the control: without the mark the same merge leaves the codes reading', () async {
      await syncOver(key: null);
      for (final id in [reader, _id]) {
        final out = await read(id);
        expect(out.isError, isFalse, reason: out.text);
        expect(out.text, contains('From the doc code'));
      }
    });

    test('the control: without the mark a revocation the same merge brings refuses', () async {
      await syncOver(key: null, revoked: [reader]);
      expect((await read(reader)).text, startsWith(badCode));
    });

    test('the control: without the mark, at any depth, a code in the settings and an older build\'s one read', () async {
      for (final depth in [1, 2, 5]) {
        setSettings(settingsWith());
        writeRows([approvedRow()]);
        record(null, depth: depth);
        expect((await read(_id)).isError, isFalse, reason: 'depth $depth');
        for (final page in [Ids.aiOpen, null]) {
          storeLegacy('reader', page: page);
          expect((await read(_id)).isError, isFalse, reason: 'naming $page, depth $depth');
        }
      }
    });

    for (final older in [false, true]) {
      final kind = older ? 'an older build\'s code' : 'a code in the settings';

      void open(String? key) {
        setSettings(settingsWith(permission: 'full'));
        older ? storeLegacy('writer') : writeRows([approvedRow(grantedUnder: const AiGrantedUnder(writerPermission: AiWriterPermission.full, closedWrites: true, askBeforeWrite: false))]);
        record(key);
      }

      test('the saved name of $kind fits no call, and nothing marked is decoded', () async {
        final decoded = <String>[];
        final access = ClosedAccess(
          data,
          quiet: true,
          decode: (r) {
            decoded.add(r.text);
            return r.decode();
          },
        );
        for (final key in [null, 'encrypted', 'cipher']) {
          open(key);
          decoded.clear();
          final fits = await access.probe(token(_id), 'write_box', await NotedLibrary.load(data));
          expect(fits, key == null ? isNotNull : isNull, reason: '$key');
          await access.grant(token(_id), AiLinkAction.readBox, target: 'aiA');
          expect(decoded.where((d) => d.contains('"side":"theirs"')), key == null ? isNotEmpty : isEmpty, reason: '$key');
        }
      });

      test('$kind lists, searches, reads and describes nothing', () async {
        for (final key in ['encrypted', 'cipher']) {
          open(key);
          final t = toolbox();
          for (final out in [
            await t.listPages(code: token(_id)),
            await t.search('okapi', code: token(_id)),
            await t.readPage(Ids.aiOpen, code: token(_id)),
            await t.describeCode(token(_id)),
          ]) {
            expect(out.isError, isTrue, reason: out.text);
            expect(out.text, isNot(contains('okapi')));
          }
        }
      });
    }

    test('a page code, which the box\'s settings don\'t decide, reads nothing of the box, and the rest of the page', () async {
      File('${data.path}/ai-access.json').writeAsStringSync(
        jsonEncode({
          'format': 1,
          'codes': [
            {...legacy('reader'), 'target': {'kind': 'page', 'id': Ids.aiOpen}},
          ],
        }),
      );
      final before = File(path()).readAsStringSync();
      for (final key in ['encrypted', 'cipher', null]) {
        for (final depth in [1, 2]) {
          File(path()).writeAsStringSync(before);
          setSettings(settingsWith());
          record(key, depth: depth);
          final where = '$key at depth $depth';
          // With the page's code, and the Open page without one.
          for (final code in [token(_id), null]) {
            final t = toolbox();
            final page = await t.readPage(Ids.aiOpen, code: code), box = await t.readBox('aiA', code: code), found = await t.search('okapi', code: code);
            for (final out in [await t.listPages(code: code), page, box, found]) {
              expect(out.isError, isFalse, reason: out.text);
              if (key != null) expect(out.text, isNot(contains('okapi from A')), reason: where);
            }
            expect(page.text, allOf(contains('okapi note'), contains('okapi from B')), reason: where);
            expect(found.text, allOf(contains('okapi note'), contains('okapi from B')), reason: where);
            if (key == null) {
              for (final out in [page, box, found]) {
                expect(out.text, contains('okapi from A'));
              }
              expect(box.text, contains('revision: '));
              continue;
            }
            expect(page.text, contains('**encrypted** · box `aiA`\n\n[encrypted box]\n'), reason: where);
            expect(box.text, '**encrypted** · box `aiA`\n\n[encrypted box]', reason: where);
          }
        }
      }
    });

    test('is in no merge request and has no revision, whichever version has the mark', () async {
      final before = File(path()).readAsStringSync();
      for (final key in [null, 'encrypted', 'cipher']) {
        for (final depth in [1, 2]) {
          File(path()).writeAsStringSync(before);
          setSettings(settingsWith());
          record(key, depth: depth);
          final tools = NotedTools(await NotedLibrary.load(data));
          expect(tools.conflictVersions(Ids.aiOpen, 'aiA'), key == null ? isNotNull : isNull, reason: '$key at depth $depth');
          expect(tools.contentRevision(aiA()), key == null ? isNotNull : isNull, reason: '$key at depth $depth');
        }
      }
    });
  });
}
