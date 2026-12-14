// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_mcp/noted_mcp.dart';

import 'closed_test.dart' show token;
import 'fixture.dart';

// Tracker proposals on the server's side (design 2026-12-13-02, revision 2):
// `propose` is refused while Noted is closed and never writes the binder file;
// reading a flow box lists the proposals for it with their derived states,
// from the binder file and its counting copies; steward_info gives counts; a
// proposal for a box the reader may not read is neither shown nor counted, and
// proposal text goes through the link filter of the box text.

const _id = '3300000000000001';

void main() {
  late Directory root;
  late Directory data;
  late String trips;
  late String binderId;

  setUp(() {
    root = Directory.systemTemp.createTempSync('noted_mcp_tracker_proposals');
    data = writeFixture(root);
    trips = '${root.path}/Trips';
    binderId = Binder.parse(File('$trips/$binderFileName').readAsStringSync()).id;
  });
  tearDown(() => root.deleteSync(recursive: true));

  String pagePath(String id) => '$trips/$id.canvas';
  NotedPage pageOf(String id) => readPage(File(pagePath(id)).readAsStringSync());
  File binderFile() => File('$trips/$binderFileName');

  void install() {
    final code = StewardCode.entry(
      id: _id,
      label: 'Steward',
      hash: aiKeyHash('abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ'),
      created: DateTime.utc(2026, 1, 1),
      binder: binderId,
      box: 'stw',
    );
    final steward = BoxRecord.create(
      id: 'stw',
      typeId: stewardBoxTypeId,
      dataVersion: 1,
      bounds: const Bounds(0, 200, 300, 100),
      data: RawJson.encode(StewardBoxData.empty().withClosedWrites(true).withCode(code).json),
      snapshotText: '',
      rev: 'r-stw',
    );
    final inbox = BoxRecord.create(
      id: 'inb',
      typeId: stewardInboxTypeId,
      dataVersion: 1,
      bounds: const Bounds(320, 200, 300, 100),
      data: RawJson.encode(StewardInboxData.empty().json),
      snapshotText: '',
      rev: 'r-inb',
    );
    File(pagePath(Ids.binderPage)).writeAsStringSync(writePage(pageOf(Ids.binderPage).insertNode(steward).insertNode(inbox)));
    File('${data.path}/ai-access.json').writeAsStringSync(
      jsonEncode({
        'format': 1,
        'codes': <Object?>[],
        'stewardApprovals': [
          {
            'code': _id,
            'binder': binderId,
            'box': 'stw',
            'approved': '2026-01-02T00:00:00.000Z',
            'grantedUnder': {'closedWrites': true},
            'autoCommitConfirmed': <Object?>[],
            'levelsConfirmed': <Object?>[],
          },
        ],
      }),
    );
  }

  FlowItem item(String id, String title, String order, [Map<String, Object?> more = const {}]) =>
      FlowItem({'id': id, 'title': title, 'status': 'todo', 'order': order, ...more});

  FlowData tracker() => FlowData(
    top: {
      'view': 'roadmap',
      'layout': 'auto',
      'tracker': {'v': 1},
      'settings': {'v': boxSettingsVersion, 'owner': stewardOwnerOf(_id, 'stw')},
    },
    statuses: flowTrackerStatuses(),
    items: [
      item('inbox', 'Inbox', 'a', {'kind': 'inbox'}),
      item('triage', 'Triage', 'b', {'kind': 'triage'}),
      item('p1', 'M1', 'c', {'kind': 'phase', 'state': 'active', 'exit': 'Ship it'}),
      item('s1', 'Step', 'a', {'parent': 'p1', 'status': 'doing', 'type': 'feature', 'priority': 'p1'}),
    ],
  );

  void putTracker(String page, String id) {
    final d = tracker();
    final box = BoxRecord.create(
      id: id,
      typeId: flowTypeId,
      dataVersion: 1,
      bounds: const Bounds(0, 400, 700, 300),
      data: RawJson.encode(d.toJson()),
      snapshotText: flowSnapshot(d),
      rev: 'r-$id',
    );
    File(pagePath(page)).writeAsStringSync(writePage(pageOf(page).insertNode(box)));
  }

  TrackerProposal record(String id, String page, String box, String title, {String reason = 'Because', String? text}) => TrackerProposal.filed(
    id: id,
    page: page,
    box: box,
    by: const TrackerProposalBy(steward: 'stw', code: _id, label: 'Steward'),
    at: DateTime.now().millisecondsSinceEpoch,
    reason: reason,
    ops: [
      {'op': 'addItem', 'id': 'n$id', 'title': text ?? title, 'type': 'feature', 'priority': 'p2', 'parent': 'inbox'},
    ],
  );

  void store(List<TrackerProposal> records, {String? copy}) {
    final b = Binder.parse(binderFile().readAsStringSync()).withTrackerProposals([for (final r in records) TrackerProposalEntry.of(r)]);
    (copy == null ? binderFile() : File('$trips/$copy')).writeAsStringSync(b.write());
  }

  Future<NotedTools> tools() async => NotedTools(await NotedLibrary.load(data), granted: {Ids.binderPriv});

  Future<ToolOutput> call(String op, Map<String, Object?> args) =>
      NotedToolbox(data, session: 's', app: 'Test', greetingTimeout: const Duration(milliseconds: 500), responseTimeout: const Duration(seconds: 5))
          .steward(op, code: token(_id), args: args);

  test('propose while Noted is closed is refused with the inbox wording and never writes the binder file', () async {
    install();
    putTracker(Ids.binderPriv, 'trk');
    final before = binderFile().readAsStringSync();
    final out = await call('edit_box', {
      'page_id': Ids.binderPriv,
      'box_id': 'trk',
      'ops': [
        {
          'op': 'propose',
          'reason': 'Because',
          'ops': [
            {'op': 'addItem', 'title': 'Idea', 'type': 'feature', 'priority': 'p2', 'parent': 'inbox'},
          ],
        },
      ],
    });
    expect(out.isError, isTrue);
    expect(out.text, contains('Open Noted to file a proposal, or add an inbox entry (add_inbox_entry).'));
    expect(binderFile().readAsStringSync(), before);
    expect(Directory(trips).listSync().map((e) => e.path.split(RegExp(r'[\\/]')).last).where((n) => n.startsWith('noted-binder') && n != binderFileName), isEmpty);
  });

  test('reading the box lists the proposals for it with their derived state, from the file and a conflict copy', () async {
    install();
    putTracker(Ids.binderPriv, 'trk');
    store([record('prop0001', Ids.binderPriv, 'trk', 'In the file')]);
    // The copy holds the same record and another, and rejects the first.
    final other = record('prop0002', Ids.binderPriv, 'trk', 'Only in the copy');
    final rejected = record('prop0001', Ids.binderPriv, 'trk', 'In the file').rejectedAt(DateTime.now().millisecondsSinceEpoch);
    store([rejected, other], copy: 'noted-binder-conflict-1.json');
    // A temporary file is not a copy.
    store([record('prop0009', Ids.binderPriv, 'trk', 'In a temp')], copy: 'noted-binder.json.1-1.tmp');
    final read = (await tools()).readBox('trk', pageId: Ids.binderPriv);
    expect(read.isError, isFalse, reason: read.text);
    expect(read.text, contains('prop0002'));
    expect(read.text, contains('Only in the copy'));
    expect(read.text, contains('prop0001'));
    expect(RegExp('prop0001 · rejected').hasMatch(read.text), isTrue, reason: 'rejected beats open, by id');
    expect(read.text, isNot(contains('prop0009')));
    expect(RegExp('prop0001').allMatches(read.text).length, 1, reason: 'appears once');
  });

  test('an ordinary flow box lists a proposal that makes it a tracker, and says nothing of proposals without one', () async {
    install();
    final plain = FlowData.empty();
    final box = BoxRecord.create(
      id: 'plain',
      typeId: flowTypeId,
      dataVersion: 1,
      bounds: const Bounds(0, 400, 700, 300),
      data: RawJson.encode(plain.toJson()),
      snapshotText: flowSnapshot(plain),
      rev: 'r-plain',
    );
    File(pagePath(Ids.binderPriv)).writeAsStringSync(writePage(pageOf(Ids.binderPriv).insertNode(box)));
    final without = (await tools()).readBox('plain', pageId: Ids.binderPriv);
    expect(without.isError, isFalse, reason: without.text);
    expect(without.text, isNot(contains('Proposals')));
    store([
      TrackerProposal.filed(
        id: 'prop0007',
        page: Ids.binderPriv,
        box: 'plain',
        by: const TrackerProposalBy(steward: 'stw', code: _id, label: 'Steward'),
        at: DateTime.now().millisecondsSinceEpoch,
        reason: 'Make a tracker',
        ops: const [
          {'op': 'setTracker'},
        ],
      ),
    ]);
    final read = (await tools()).readBox('plain', pageId: Ids.binderPriv);
    expect(read.text, contains('Proposals (1):'));
    expect(read.text, contains('prop0007 · open'));
    expect(read.text, isNot(contains('Tracker (v')));
  });

  test('an out-of-date proposal says why; a decided one older than 30 days is not listed', () async {
    install();
    putTracker(Ids.binderPriv, 'trk');
    final stale = TrackerProposal.filed(
      id: 'stale001',
      page: Ids.binderPriv,
      box: 'trk',
      by: const TrackerProposalBy(steward: 'stw', code: _id, label: 'Steward'),
      at: 1,
      reason: 'Because',
      ops: [
        {
          'op': 'updateItem',
          'id': 's1',
          'fields': {'title': 'Renamed'},
          'expect': {'title': 'Another title'},
        },
      ],
    );
    final old = record('old00001', Ids.binderPriv, 'trk', 'Old').rejectedAt(DateTime.now().subtract(const Duration(days: 40)).millisecondsSinceEpoch);
    store([stale, old]);
    final text = (await tools()).readBox('trk', pageId: Ids.binderPriv).text;
    expect(text, contains('stale001 · out of date'));
    expect(text, isNot(contains('old00001')));
  });

  test('proposal text goes through the link filter of the box text', () async {
    install();
    putTracker(Ids.binderPriv, 'trk');
    store([record('link0001', Ids.binderPriv, 'trk', 'x', reason: 'See [the secret](noted:page/${Ids.hidden})', text: 'Read [it](noted:page/${Ids.hidden})')]);
    final text = (await tools()).readBox('trk', pageId: Ids.binderPriv).text;
    expect(text, contains('link0001'));
    expect(text, isNot(contains(Ids.hidden)), reason: 'the link to a page the reader can not see keeps only its text');
    expect(text, contains('See the secret'));
  });

  test('a proposal for a box on a page the reader may not read is neither shown nor counted', () async {
    install();
    putTracker(Ids.binderPriv, 'trk');
    putTracker(Ids.binderGuarded, 'hid');
    store([
      record('vis00001', Ids.binderPriv, 'trk', 'Visible'),
      record('hid00001', Ids.binderGuarded, 'hid', 'Hidden'),
    ]);
    final read = (await tools()).readBox('hid', pageId: Ids.binderGuarded);
    expect(read.isError, isTrue, reason: 'the page is not visible to this reader');
    expect(read.text, isNot(contains('hid00001')));
    final shown = (await tools()).readBox('trk', pageId: Ids.binderPriv).text;
    expect(shown, isNot(contains('hid00001')));
    final info = await ClosedAccess(data).stewardReadGranted(token(_id), 'steward_info', const {});
    final counts = ((info as AiLinkStewardDone).result['proposals']! as Map);
    expect(counts['open'], 1, reason: 'only the proposal for the reachable box');
  });

  test('steward_info gives no proposal counts when there are none', () async {
    install();
    putTracker(Ids.binderPriv, 'trk');
    final info = await ClosedAccess(data).stewardReadGranted(token(_id), 'steward_info', const {});
    expect((info as AiLinkStewardDone).result.containsKey('proposals'), isFalse);
  });
}
