// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// An older page file that sync puts back (0315) after Noted wrote the page for
// the steward, the binder inbox or the tracker: what was written stays.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_core/noted_core.dart';

import 'support/versions_world.dart';

const _minute = Duration(minutes: 1);

void main() {
  late VersionsDevice d;
  late String b;

  setUp(() async {
    d = VersionsDevice(versionsFolder());
    final data = Directory('${d.home.path}/ai')..createSync();
    final access = d.access = AiAccessService(dataFolder: data);
    addTearDown(access.dispose);
    await d.start();
    b = (await d.nb.createBinder(name: 'Work')).path;
    await d.nb.setBinderAiAccess(b, AiAccess.open);
    await d.newPage(binder: b);
    await d.save('NOTE');
  });

  File file() => d.fileIn(Directory(b));
  String text() => file().readAsStringSync();

  Future<Map<String, Object?>> tool(String code, String op, Map<String, Object?> args) async {
    final r = await d.nb.handleAiLink(AiLinkSteward(code: code, session: 's', app: 'Test', stewardOp: op, args: args));
    expect(r, isA<AiLinkStewardDone>(), reason: r is AiLinkError ? r.message : '$r');
    return (r as AiLinkStewardDone).result;
  }

  // The texts that the boxes of the page's file show.
  List<String> shown() => [
    for (final n in readPage(text()).nodes)
      if (n is BoxRecord) n.snapshotText,
  ];

  // [write] adds a box with [written] to the closed page, and then a file from
  // before it and before the last text of the note comes back.
  Future<void> staysOver(Future<void> Function() write, String written) async {
    final before = text();
    await d.save('NEWER');
    await d.leave();
    await write();
    await d.settle();
    expect(shown(), containsAll(['NEWER', written]), reason: 'control');
    await d.arrives(before, at: file());
    expect(shown(), isNot(contains(written)), reason: 'control');
    await d.pass(_minute);
    expect(shown(), containsAll(['NEWER', written]));
    expect(d.texts(Directory(b)), ['NEWER', 'NOTE']);
  }

  test("the steward's box", () async {
    final code = await d.nb.connectBinderSteward(b, 'Mine');
    await staysOver(() => tool(code, 'create_box', {'page_id': d.page, 'content': 'STEWARD'}), 'STEWARD');
  });

  test("the inbox's entry, filed to the page", () async {
    const entry = '## 2026-12-15T09:00:00Z · Someone\n\nENTRY\n';
    File('$b${Platform.pathSeparator}Inbox.md').writeAsStringSync('$inboxHeaderLine\n\n$entry');
    await d.nb.refreshInbox(b);
    final hash = inboxEntryHash(utf8.encode(entry));
    await staysOver(() => d.nb.inboxFileToPage(b, hash, d.page), 'ENTRY');
  });

  test("the tracker's approved proposal", () async {
    const codec = FlowCodec();
    final code = await d.nb.connectBinderSteward(b, 'Mine');
    final box =
        (await tool(code, 'create_flow_box', {
              'page_id': d.page,
              'ops': [
                {'op': 'addItem', 'id': 'x', 'title': 'x'},
              ],
            }))['box']!
            as String;
    final made = codec.decode((d.nb.current!.page.node(box)! as BoxRecord).data!.decode(), 1);
    FlowItem item(String id, String title, String order, String kind) =>
        FlowItem({'id': id, 'title': title, 'status': 'todo', 'order': order, 'kind': kind});
    final tracker = FlowData(
      top: {
        'view': 'roadmap',
        'layout': 'auto',
        'tracker': {'v': 1},
        'settings': (codec.encode(made)! as Map)['settings'],
      },
      statuses: flowTrackerStatuses(),
      items: [item('inbox', 'Inbox', 'a', 'inbox'), item('triage', 'Triage', 'b', 'triage')],
    );
    expect(d.nb.current!.replaceBoxData({box: codec.decode(tracker.toJson(), 1)}), 1);
    await d.saved();
    final id =
        (await tool(code, 'edit_flow_box', {
              'page_id': d.page,
              'box_id': box,
              'ops': [
                {
                  'op': 'propose',
                  'reason': 'Because',
                  'ops': [
                    {'op': 'addItem', 'title': 'IDEA', 'type': 'feature', 'priority': 'p2', 'parent': 'inbox'},
                  ],
                },
              ],
            }))['proposal']!
            as String;
    await d.nb.refreshTrackerProposals(b);
    final filed = Binder.parse(File('$b${Platform.pathSeparator}$binderFileName').readAsStringSync()).trackerProposals;
    // Approved on the open page, which is then closed.
    final before = text();
    await d.nb.approveTrackerProposalOnPage(
      d.page,
      box,
      id,
      shown: NotebookTracker.trackerOpsSignature(filed.single),
      commitDraft: (_) => null,
    );
    await d.saved();
    void approved() {
      final now = readPage(text()).node(box)! as BoxRecord;
      final items = codec.decode(now.data!.decode(), 1).items;
      expect(items.where((i) => i.title == 'IDEA'), hasLength(1));
      expect(now.conflicts.length, lessThanOrEqualTo(1), reason: 'the one before is recorded, once');
    }

    expect(before, isNot(contains('IDEA')), reason: 'control');
    approved();
    await d.arrives(before, at: file());
    await d.saved();
    approved();
    await d.leave();
    await d.arrives(before, at: file());
    expect(text(), before, reason: 'control');
    await d.pass(_minute);
    approved();
  });
}
