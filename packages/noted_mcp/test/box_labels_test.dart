// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_mcp/noted_mcp.dart';

import 'ai_test.dart' show FakeNoted;
import 'closed_test.dart' show codeOf, idWriter, token, writeStore;
import 'fixture.dart';

// Box labels and sealed boxes (task 6) in the server: read_page and read_box
// show them from saved data, a sealed box refuses every content and label
// write (AI and steward, closed and through the app), codes and levels in a
// sealed box grant nothing, and a steward labels a box at Organize.

const _steward = '3600000000000001';
const _key = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ';

void main() {
  late Directory root;
  late Directory data;
  late String trips;
  late String binderId;

  setUp(() {
    root = Directory.systemTemp.createTempSync('noted_mcp_labels');
    data = writeFixture(root);
    trips = '${root.path}/Trips';
    binderId = Binder.parse(File('$trips/$binderFileName').readAsStringSync())
        .id;
  });
  tearDown(() => root.deleteSync(recursive: true));

  NotedToolbox toolbox({
    Future<void> Function(int attempt)? beforeRead,
    Future<void> Function(int attempt)? beforeHold,
  }) => NotedToolbox(
    data,
    session: 's',
    app: 'Test App',
    greetingTimeout: const Duration(milliseconds: 500),
    responseTimeout: const Duration(seconds: 5),
    beforeClosedRead: beforeRead,
    beforeClosedHold: beforeHold,
  );

  String aiOpenPath() => '${data.path}/pages/${Ids.aiOpen}.canvas';
  String tripsPath(String id) => '$trips/$id.canvas';

  // Changes box [id] in the page file at [path] with [change].
  void edit(String path, String id, BoxRecord Function(BoxRecord box) change) {
    final page = readPage(File(path).readAsStringSync());
    final box = page.node(id)! as BoxRecord;
    File(path).writeAsStringSync(writePage(page.replaceNode(change(box))));
  }

  BoxRecord sealed(BoxRecord box, {String? reason, BoxSealSource? source}) =>
      box.withSeal(
        BoxSeal(
          rev: box.rev,
          at: 1,
          by: 'steward',
          from: 0,
          to: 86400000,
          reason: reason,
          source: source,
        ),
      );

  // The steward box and the inbox on the binder's Open page, the code approved
  // with closed writes.
  void installSteward() {
    final code = StewardCode.entry(
      id: _steward,
      label: 'Steward',
      hash: aiKeyHash(_key),
      created: DateTime.utc(2026, 1, 1),
      binder: binderId,
      box: 'stw',
    );
    final steward = BoxRecord.create(
      id: 'stw',
      typeId: stewardBoxTypeId,
      dataVersion: 1,
      bounds: const Bounds(0, 200, 300, 100),
      data: RawJson.encode(
        StewardBoxData.empty().withClosedWrites(true).withCode(code).json,
      ),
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
    final page = readPage(File(tripsPath(Ids.binderPage)).readAsStringSync());
    File(
      tripsPath(Ids.binderPage),
    ).writeAsStringSync(writePage(page.insertNode(steward).insertNode(inbox)));
    File('${data.path}/ai-access.json').writeAsStringSync(
      jsonEncode({
        'format': 1,
        'codes': <Object?>[],
        'stewardApprovals': [
          {
            'code': _steward,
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

  Future<ToolOutput> steward(
    String op,
    Map<String, Object?> args, {
    NotedToolbox? via,
  }) => (via ?? toolbox()).steward(op, code: token(_steward), args: args);

  Map<String, Object?> json(ToolOutput o) =>
      jsonDecode(o.text) as Map<String, Object?>;

  // A note box the steward made (owned, at Organize) on the binder's
  // Privileged page.
  Future<String> ownedNote() async {
    final out = await steward('create_box', {
      'page_id': Ids.binderPriv,
      'content': '# Plan',
    });
    expect(out.isError, isFalse, reason: out.text);
    return json(out)['box']! as String;
  }

  group('read_page and read_box', () {
    test('show the label, the seal, its dates and an escaped reason; the source title only when its page is readable', () async {
      edit(
        aiOpenPath(),
        'aiA',
        (b) => sealed(
          b.withLabel(BoxLabel.digest),
          reason: 'Rolled **over** <b>now</b>',
          source: const BoxSealSource(
            page: Ids.public,
            box: 'live1',
            title: 'Live # notes',
          ),
        ),
      );
      edit(
        aiOpenPath(),
        'aiB',
        (b) => sealed(
          b,
          source: const BoxSealSource(
            page: Ids.hidden,
            box: 'live2',
            title: 'Secret title',
          ),
        ),
      );
      final page = await toolbox().readPage(Ids.aiOpen);
      expect(page.isError, isFalse, reason: page.text);
      expect(page.text, contains('box `aiA` · label: digest · sealed: true'));
      expect(page.text, contains('from: 1970-01-01T00:00:00.000Z'));
      expect(page.text, contains('to: 1970-01-02T00:00:00.000Z'));
      expect(
        page.text,
        contains(r'reason: Rolled \*\*over\*\* \<b\>now\</b\>'),
      );
      expect(page.text, isNot(contains('<b>')));
      expect(
        page.text,
        contains(
          'source: page `${Ids.public}` box `live1` title: Live \\# notes',
        ),
      );
      // The Guarded source page: its ids only.
      expect(page.text, contains('source: page `${Ids.hidden}` box `live2`'));
      expect(page.text, isNot(contains('Secret title')));
      final box = await toolbox().readBox('aiA', pageId: Ids.aiOpen);
      expect(box.text, contains('label: digest · sealed: true'));
    });

    test('a box written after sealing says so; a copy whose seal names another box shows only its label', () async {
      // Sealed at another rev: written after sealing (by an older app).
      edit(
        aiOpenPath(),
        'aiA',
        (b) => b
            .withLabel(BoxLabel.snapshot)
            .withSeal(BoxSeal(rev: 'r-old', at: 1, by: 'steward')),
      );
      // Sealed under another id, then given this one (a merge's withId).
      edit(
        aiOpenPath(),
        'aiB',
        (b) =>
            sealed(b.withLabel(BoxLabel.source).withId('someoneElse'))
                .withId('aiB'),
      );
      final page = (await toolbox().readPage(Ids.aiOpen)).text;
      expect(
        page,
        contains(
          'box `aiA` · label: snapshot · sealed: true (changed after sealing)',
        ),
      );
      // Not sealed here: its meta line is the label and the content revision.
      expect(page, contains(RegExp(r'box `aiB` · label: source · revision: [0-9a-f]{16}\n')));
    });

    test(
      'an encrypted box, or one that records an encrypted version, shows its id and the placeholder only',
      () async {
        final p = readPage(File(aiOpenPath()).readAsStringSync());
        final enc = BoxRecord.create(
          id: 'enc1',
          typeId: 'noted.encrypted',
          dataVersion: 1,
          bounds: const Bounds(0, 900, 100, 40),
          data: RawJson.encode({'cipher': 'xyz'}),
          snapshotText: '',
          rev: 'r',
        );
        final headers = {
          'its own type': enc,
          for (final key in ['encrypted', 'cipher'])
            for (final depth in [1, 2])
              '$key at depth $depth': withMarkedVersion(box('enc1', 'noted.note', simpleNote('xyz'), const Bounds(0, 900, 100, 40)), key, depth: depth),
        };
        for (final MapEntry(key: what, value: b) in headers.entries) {
          final sealed = b
              .withLabel(BoxLabel.source)
              .withSeal(
                BoxSeal(
                  rev: 'r-old',
                  at: 1,
                  by: 'steward',
                  from: 1000,
                  to: 2000,
                  reason: 'why it was sealed',
                  source: BoxSealSource(page: Ids.aiOpen, box: 'aiA', title: 'Where from'),
                ),
              );
          File(aiOpenPath()).writeAsStringSync(writePage(p.insertNode(sealed)));
          const shown = '**encrypted** · box `enc1`\n\n[encrypted box]';
          expect((await toolbox().readBox('enc1', pageId: Ids.aiOpen)).text, shown, reason: what);
          final page = (await toolbox().readPage(Ids.aiOpen)).text;
          expect(page, contains(shown), reason: what);
          for (final hidden in ['xyz', 'label: source', 'why it was sealed', 'Where from', '1970-']) {
            expect(page, isNot(contains(hidden)), reason: what);
          }
        }
      },
    );
  });

  group('AI writes while Noted is closed', () {
    test(
      'a sealed AI box refuses write_box with the seal text; nothing changes',
      () async {
        writeStore(
          data,
          [
            codeOf(
              idWriter,
              AiCodeTarget.box('aiA', page: Ids.aiOpen),
              role: 'writer',
            ),
          ],
          {
            'aiA': {'closedWrites': true, 'writerPermission': 'full'},
          },
        );
        edit(aiOpenPath(), 'aiA', sealed);
        final before = File(aiOpenPath()).readAsStringSync();
        final out = await toolbox().writeBox(
          boxId: 'aiA',
          code: token(idWriter),
          mode: 'append',
          content: 'x',
        );
        expect(out.isError, isTrue);
        expect(out.text, contains(sealedBoxText));
        expect(File(aiOpenPath()).readAsStringSync(), before);
      },
    );

    test('a box sealed after the first check is refused on the exact bytes about to be replaced', () async {
      writeStore(
        data,
        [
          codeOf(
            idWriter,
            AiCodeTarget.box('aiA', page: Ids.aiOpen),
            role: 'writer',
          ),
        ],
        {
          'aiA': {'closedWrites': true, 'writerPermission': 'full'},
        },
      );
      String? before;
      final t = toolbox(
        beforeRead: (_) async {
          edit(aiOpenPath(), 'aiA', sealed);
          before = File(aiOpenPath()).readAsStringSync();
        },
      );
      final out = await t.writeBox(
        boxId: 'aiA',
        code: token(idWriter),
        mode: 'append',
        content: 'x',
      );
      expect(out.isError, isTrue);
      expect(out.text, contains(sealedBoxText));
      expect(File(aiOpenPath()).readAsStringSync(), before);
    });

    test('a code listed in a sealed box\'s settings grants nothing: no write, no read', () async {
      // Codes in the document, approved on this machine: they work until the
      // box is sealed.
      const writerId = '3600000000000009';
      const readerId = '360000000000000a';
      Map<String, Object?> entry(String id, AiCodeRole role) =>
          BoxSettingsCode.entry(
            id: id,
            role: role,
            label: 'Doc chat',
            hash: aiKeyHash(_key),
            created: DateTime.utc(2026, 1, 1),
            box: 'aiA',
            page: Ids.aiOpen,
          );
      edit(aiOpenPath(), 'aiA', (b) {
        final d = (b.data!.decode()! as Map).cast<String, Object?>();
        final next = {
          ...d,
          'settings': {
            'v': 1,
            'access': {
              'codes': [
                entry(writerId, AiCodeRole.writer),
                entry(readerId, AiCodeRole.reader),
              ],
              'closedWrites': true,
            },
          },
        };
        return b.withContent(
          data: RawJson.encode(next),
          dataVersion: b.dataVersion,
          snapshotText: b.snapshotText,
          newRev: 'r-settings',
        );
      });
      Map<String, Object?> row(String id) => {
        'id': id,
        'local': true,
        'approved': '2026-01-02T00:00:00.000Z',
        'grantedUnder': const AiGrantedUnder(
          writerPermission: AiWriterPermission.append,
          closedWrites: true,
          askBeforeWrite: false,
        ).toJson(),
      };
      File('${data.path}/ai-access.json').writeAsStringSync(
        jsonEncode({
          'format': 1,
          'codes': [row(writerId), row(readerId)],
        }),
      );
      final ok = await toolbox().writeBox(
        boxId: 'aiA',
        code: token(writerId),
        mode: 'append',
        content: 'first',
      );
      expect(ok.isError, isFalse, reason: ok.text);
      expect(
        (await toolbox().readBox('aiA', code: token(readerId))).isError,
        isFalse,
      );

      edit(aiOpenPath(), 'aiA', sealed);
      final before = File(aiOpenPath()).readAsStringSync();
      final out = await toolbox().writeBox(
        boxId: 'aiA',
        code: token(writerId),
        mode: 'append',
        content: 'x',
      );
      expect(out.isError, isTrue);
      expect(File(aiOpenPath()).readAsStringSync(), before);
      final read = await toolbox().readBox('aiA', code: token(readerId));
      expect(read.isError, isTrue, reason: 'no read either');
    });
  });

  group('steward while Noted is closed', () {
    test('create_box and edit_box with a label need Organize: a new box is labelled, an owned box relabelled, a box the steward doesn\'t own refused', () async {
      installSteward();
      final out = await steward('create_box', {
        'page_id': Ids.binderPriv,
        'content': 'x',
        'label': 'digest',
      });
      expect(out.isError, isFalse, reason: out.text);
      final id = json(out)['box']! as String;
      BoxRecord boxOf(String id) =>
          readPage(File(tripsPath(Ids.binderPriv)).readAsStringSync()).node(id)!
              as BoxRecord;
      expect(boxOf(id).label, BoxLabel.digest);
      final rev = boxOf(id).rev;
      final relabel = await steward('edit_box', {
        'page_id': Ids.binderPriv,
        'box_id': id,
        'label': 'source',
      });
      expect(relabel.isError, isFalse, reason: relabel.text);
      expect(boxOf(id).label, BoxLabel.source);
      expect(boxOf(id).rev, rev, reason: 'a label is header only');
      final both = await steward('edit_box', {
        'page_id': Ids.binderPriv,
        'box_id': id,
        'content': 'more',
        'mode': 'append',
        'label': 'none',
      });
      expect(both.isError, isFalse, reason: both.text);
      expect(boxOf(id).label, isNull);
      expect(boxOf(id).snapshotText, contains('more'));
      // n11 is the user's: the steward holds no level in it.
      final before = File(tripsPath(Ids.binderPriv)).readAsStringSync();
      final theirs = await steward('edit_box', {
        'page_id': Ids.binderPriv,
        'box_id': 'n11',
        'label': 'digest',
      });
      expect(theirs.isError, isTrue);
      expect(File(tripsPath(Ids.binderPriv)).readAsStringSync(), before);
      final bad = await steward('edit_box', {
        'page_id': Ids.binderPriv,
        'box_id': id,
        'label': 'golden',
      });
      expect(bad.text, stewardLabelArgText);
    });

    test('a sealed box refuses edit_box text and label, and its levels grant nothing: no move, not listed', () async {
      installSteward();
      final id = await ownedNote();
      edit(tripsPath(Ids.binderPriv), id, sealed);
      final before = File(tripsPath(Ids.binderPriv)).readAsStringSync();
      final text = await steward('edit_box', {
        'page_id': Ids.binderPriv,
        'box_id': id,
        'content': 'x',
        'mode': 'append',
      });
      expect(text.text, sealedBoxText);
      final label = await steward('edit_box', {
        'page_id': Ids.binderPriv,
        'box_id': id,
        'label': 'digest',
      });
      expect(label.text, sealedBoxText);
      final move = await steward('move_box', {
        'page_id': Ids.binderPriv,
        'box_id': id,
        'x': 5,
        'y': 5,
      });
      expect(
        move.isError,
        isTrue,
        reason: 'the owner and levels in a sealed box are inert',
      );
      expect(File(tripsPath(Ids.binderPriv)).readAsStringSync(), before);
      final info = json(await steward('steward_info', {}));
      expect([
        for (final b in info['boxes']! as List) (b as Map)['box'],
      ], isNot(contains(id)));
    });

    test('a sealed flow box refuses edit_flow_box ops and a label', () async {
      installSteward();
      final made = await steward('create_box', {
        'page_id': Ids.binderPriv,
        'type': 'flow',
        'ops': <Object?>[],
      });
      expect(made.isError, isFalse, reason: made.text);
      final id = json(made)['box']! as String;
      final ops = [
        {'op': 'addItem', 'id': 'i1', 'title': 'One'},
      ];
      final ok = await steward('edit_box', {
        'page_id': Ids.binderPriv,
        'box_id': id,
        'ops': ops,
      });
      expect(
        ok.isError,
        isFalse,
        reason: 'writable before the seal: ${ok.text}',
      );
      edit(tripsPath(Ids.binderPriv), id, sealed);
      final before = File(tripsPath(Ids.binderPriv)).readAsStringSync();
      final more = [
        {'op': 'addItem', 'id': 'i2', 'title': 'Two'},
      ];
      final out = await steward('edit_box', {
        'page_id': Ids.binderPriv,
        'box_id': id,
        'ops': more,
      });
      expect(out.text, sealedBoxText);
      final labelled = await steward('edit_box', {
        'page_id': Ids.binderPriv,
        'box_id': id,
        'ops': more,
        'label': 'digest',
      });
      expect(labelled.text, sealedBoxText);
      expect(File(tripsPath(Ids.binderPriv)).readAsStringSync(), before);
    });

    test('a box sealed between the first check and the publish is refused on the bytes read', () async {
      installSteward();
      final id = await ownedNote();
      String? before;
      final t = toolbox(
        beforeRead: (_) async {
          edit(tripsPath(Ids.binderPriv), id, sealed);
          before = File(tripsPath(Ids.binderPriv)).readAsStringSync();
        },
      );
      final out = await steward('edit_box', {
        'page_id': Ids.binderPriv,
        'box_id': id,
        'content': 'x',
        'mode': 'append',
      }, via: t);
      expect(out.text, sealedBoxText);
      expect(File(tripsPath(Ids.binderPriv)).readAsStringSync(), before);
    });
  });

  group('steward while Noted runs', () {
    Future<FakeNoted> fake() async {
      final f = await FakeNoted.start(data, features: const [aiLinkFeatureAlias]);
      addTearDown(f.close);
      return f;
    }

    test(
      'create_box with a label: the create goes without it, then set_box_label',
      () async {
        final f = await fake();
        f.answer = (r) => (r as AiLinkSteward).stewardOp == 'create_box'
            ? AiLinkStewardDone({'page': Ids.binderPriv, 'box': 'b1'}).encode()
            : AiLinkStewardDone({
                'page': Ids.binderPriv,
                'box': 'b1',
                'label': 'digest',
              }).encode();
        final out = await steward('create_box', {
          'page_id': Ids.binderPriv,
          'content': 'x',
          'label': 'digest',
        });
        expect(out.isError, isFalse, reason: out.text);
        final sent = f.requests.cast<AiLinkSteward>();
        expect(sent.map((r) => r.stewardOp), ['create_box', 'set_box_label']);
        expect(sent.first.args.containsKey('label'), isFalse);
        expect(sent.last.args, {
          'page_id': Ids.binderPriv,
          'box_id': 'b1',
          'label': 'digest',
        });
      },
    );

    test('an older app refuses set_box_label: "Update Noted to set labels.", never dropped silently', () async {
      final f = await fake();
      f.answer = (r) => (r as AiLinkSteward).stewardOp == 'set_box_label'
          ? AiLinkResponse.error(
              AiLinkCode.badRequest,
              aiLinkStewardOpUnknownText,
            ).encode()
          : AiLinkStewardDone({'page': Ids.binderPriv, 'box': 'b1'}).encode();
      final only = await steward('edit_box', {
        'page_id': Ids.binderPriv,
        'box_id': 'b1',
        'label': 'digest',
      });
      expect(only.isError, isTrue);
      expect(only.text, stewardLabelsOlderText);
      expect(stewardLabelsOlderText, 'Update Noted to set labels.');
      final created = await steward('create_box', {
        'page_id': Ids.binderPriv,
        'content': 'x',
        'label': 'digest',
      });
      expect(created.isError, isTrue);
      expect(created.text, contains('"box": "b1"'));
      expect(created.text, endsWith(stewardLabelsOlderText));
    });

    // Reviewer 4: the label is checked before the content is sent.
    test('edit_box with content and a label: the label first; refused, no content is sent', () async {
      final f = await fake();
      var refuse = true;
      f.answer = (r) => (r as AiLinkSteward).stewardOp == 'set_box_label' && refuse
          ? AiLinkResponse.error(AiLinkCode.notPermitted, 'Needs Organize in this box.').encode()
          : AiLinkStewardDone({'page': Ids.binderPriv, 'box': 'b1'}).encode();
      final args = {'page_id': Ids.binderPriv, 'box_id': 'b1', 'content': 'new', 'label': 'digest'};
      final out = await steward('edit_box', args);
      expect(out.isError, isTrue);
      expect(out.text, 'Needs Organize in this box.');
      expect(f.requests.cast<AiLinkSteward>().map((r) => r.stewardOp), ['set_box_label']);
      // Allowed: the label, then the edit without it, and no second label.
      f.lines.clear();
      refuse = false;
      expect((await steward('edit_box', args)).isError, isFalse);
      final sent = f.requests.cast<AiLinkSteward>();
      expect(sent.map((r) => r.stewardOp), ['set_box_label', 'edit_box']);
      expect(sent.last.args.containsKey('label'), isFalse);
      // An older app: nothing written.
      f.lines.clear();
      f.answer = (r) => (r as AiLinkSteward).stewardOp == 'set_box_label'
          ? AiLinkResponse.error(AiLinkCode.badRequest, aiLinkStewardOpUnknownText).encode()
          : AiLinkStewardDone({'page': Ids.binderPriv, 'box': 'b1'}).encode();
      final older = await steward('edit_box', args);
      expect(older.text, stewardLabelsOlderText);
      expect(f.requests.cast<AiLinkSteward>().map((r) => r.stewardOp), ['set_box_label']);
    });

    test('the label lands, the edit is refused: "The label was set; the content wasn\'t written."', () async {
      final f = await fake();
      f.answer = (r) => (r as AiLinkSteward).stewardOp == 'set_box_label'
          ? AiLinkStewardDone({'page': Ids.binderPriv, 'box': 'b1', 'label': 'digest'}).encode()
          : AiLinkResponse.error(AiLinkCode.notPermitted, 'This box can\'t take that edit.').encode();
      final out = await steward('edit_box', {'page_id': Ids.binderPriv, 'box_id': 'b1', 'content': 'new', 'label': 'digest'});
      expect(out.isError, isTrue);
      expect(out.text, 'The label was set; the content wasn\'t written. This box can\'t take that edit.');
      expect(f.requests.cast<AiLinkSteward>().map((r) => r.stewardOp), ['set_box_label', 'edit_box']);
    });

    // R-5 (0305): an answer that can't say whether its write happened is never
    // reported as "wasn't written".
    final unsure = <String, String>{
      for (final (i, text) in [aiKeptText, aiReplaceUnsureText, aiEntryUnsureText, aiPublicationUnsureText].indexed)
        'save_failed with unsure text ${i + 1}': AiLinkResponse.error(AiLinkCode.saveFailed, text).encode(),
      'busy with the unconfirmed text': AiLinkResponse.error(AiLinkCode.busy, aiPublicationUnsureText).encode(),
      'save_failed in words this server does not know': AiLinkResponse.error(AiLinkCode.saveFailed, 'Words of an older app.').encode(),
      'save_failed without its own words': AiLinkResponse.error(AiLinkCode.saveFailed).encode(),
      'a code this server does not know': AiLinkError(AiLinkCode.unknown, 'Words of another app.', 'half_saved').encode(),
      'no usable answer': 'not an answer',
    };
    for (final MapEntry(key: what, value: answer) in unsure.entries) {
      test('R-5: the label lands, the append answers $what: the content may have been saved', () async {
        final f = await fake();
        f.answer = (r) => (r as AiLinkSteward).stewardOp == 'set_box_label'
            ? AiLinkStewardDone({'page': Ids.binderPriv, 'box': 'b1', 'label': 'digest'}).encode()
            : answer;
        final out = await steward('edit_box', {'page_id': Ids.binderPriv, 'box_id': 'b1', 'content': 'new', 'mode': 'append', 'label': 'digest'});
        expect(out.isError, isTrue);
        expect(out.text, 'The label was set. The content may have been saved. Read the box before retrying.');
        expect(f.requests.cast<AiLinkSteward>().map((r) => r.stewardOp), ['set_box_label', 'edit_box']);
      });

      test('R-5: the box is created, its label answers $what: the result is kept and the label may have been saved', () async {
        final f = await fake();
        f.answer = (r) => (r as AiLinkSteward).stewardOp == 'set_box_label' ? answer : AiLinkStewardDone({'page': Ids.binderPriv, 'box': 'b1'}).encode();
        final out = await steward('create_box', {'page_id': Ids.binderPriv, 'content': 'x', 'label': 'digest'});
        expect(out.isError, isTrue);
        expect(out.text, contains('"box": "b1"'));
        expect(out.text, endsWith('\nThe box was created. Its label may have been saved. Read the box before retrying.'));
        expect(f.requests.cast<AiLinkSteward>().map((r) => r.stewardOp), ['create_box', 'set_box_label']);
      });

      test('R-5: the label before an edit answers $what: only the content is known not to be written', () async {
        final f = await fake();
        f.answer = (_) => answer;
        final out = await steward('edit_box', {'page_id': Ids.binderPriv, 'box_id': 'b1', 'content': 'new', 'label': 'digest'});
        expect(out.isError, isTrue);
        expect(out.text, 'The label may have been saved. The content wasn\'t written. Read the box before retrying.');
        expect(f.requests.cast<AiLinkSteward>().map((r) => r.stewardOp), ['set_box_label']);
      });
    }

    // A replace goes before its label. What the app says of it is told; only an
    // answer that doesn't say what happened becomes "may have been saved".
    const unknown = 'The label wasn\'t set. The content may have been saved. Read the box before retrying.';
    String told(String why) => '$why The label wasn\'t set.';
    AiLinkResponse failed(String? why) => AiLinkResponse.error(AiLinkCode.saveFailed, why);
    final replaced = <String, (String, String)>{
      for (final text in [aiReplaceUnsureText, aiEntryUnsureText, aiPublicationUnsureText]) 'save_failed: $text': (failed(text).encode(), unknown),
      'save_failed without its own words': (failed(null).encode(), unknown),
      'busy: $aiPublicationUnsureText': (AiLinkResponse.error(AiLinkCode.busy, aiPublicationUnsureText).encode(), unknown),
      'a code this server does not know': (AiLinkError(AiLinkCode.unknown, 'Words of another app.', 'half_saved').encode(), unknown),
      'no usable answer': ('not an answer', unknown),
      for (final text in [
        "The page couldn't be saved, so nothing was replaced.",
        "Noted couldn't keep the old text, so nothing was replaced.",
        "The page has changes that couldn't be saved, so nothing was written.",
        "This page's file can't be read as a page, so it was left as it is.",
        'That folder was not found.',
        aiKeptText,
      ])
        'save_failed: $text': (failed(text).encode(), told(text)),
      for (final code in AiLinkCode.values)
        // Told above, or with its own words only; not_running is the client's.
        if (!const {AiLinkCode.saveFailed, AiLinkCode.unknown, AiLinkCode.badRequest, AiLinkCode.notRunning}.contains(code))
          '${code.wire} without its own words': (AiLinkResponse.error(code).encode(), told(linkErrorOutput(AiLinkError(code)).text)),
      for (final code in [AiLinkCode.busy, AiLinkCode.stale, AiLinkCode.locked, AiLinkCode.notPermitted, AiLinkCode.notWritable, AiLinkCode.noBox, AiLinkCode.badRequest])
        '${code.wire} in its own words': (AiLinkResponse.error(code, 'Why it was refused.').encode(), told('Why it was refused.')),
      'an op the app does not know': (
        AiLinkResponse.error(AiLinkCode.badRequest, aiLinkStewardOpUnknownText).encode(),
        told('Noted is older than its AI server and has no steward tools. Update Noted.'),
      ),
    };
    for (final MapEntry(key: what, value: (answer, text)) in replaced.entries) {
      test('a replace goes before its label and is answered $what', () async {
        final f = await fake();
        f.answer = (_) => answer;
        final out = await steward('edit_box', {'page_id': Ids.binderPriv, 'box_id': 'b1', 'content': 'new', 'mode': 'replace', 'label': 'digest'});
        expect(out, (text: text, isError: true));
        expect(f.requests.cast<AiLinkSteward>().map((r) => r.stewardOp), ['edit_box']);
      });
    }

    test('R-5: a definite refusal after the create still says there is no label', () async {
      final f = await fake();
      f.answer = (r) => (r as AiLinkSteward).stewardOp == 'set_box_label'
          ? AiLinkResponse.error(AiLinkCode.busy).encode()
          : AiLinkStewardDone({'page': Ids.binderPriv, 'box': 'b1'}).encode();
      final out = await steward('create_box', {'page_id': Ids.binderPriv, 'content': 'x', 'label': 'digest'});
      expect(out.text, contains('The box was created without its label. '));
    });

    // Codex run-diff round 2: Noted closed at the start, found running in
    // the closed path's fallback (before the hold): still the label first.
    test('Noted starting before the closed hold: the label still goes first; refused, no content is sent', () async {
      installSteward();
      final id = await ownedNote();
      FakeNoted? f;
      final via = toolbox(
        beforeHold: (_) async {
          if (f != null) return;
          f = await FakeNoted.start(data);
          addTearDown(f!.close);
          f!.answer = (r) => (r as AiLinkSteward).stewardOp == 'set_box_label'
              ? AiLinkResponse.error(AiLinkCode.notPermitted, 'Needs Organize in this box.').encode()
              : AiLinkStewardDone({'page': Ids.binderPriv, 'box': id}).encode();
        },
      );
      final out = await steward('edit_box', {'page_id': Ids.binderPriv, 'box_id': id, 'content': 'new', 'mode': 'append', 'label': 'digest'}, via: via);
      expect(f, isNotNull, reason: 'the closed path reached the hold: ${out.text}');
      expect(out.isError, isTrue, reason: out.text);
      expect(out.text, 'Needs Organize in this box.');
      expect(f!.requests.cast<AiLinkSteward>().map((r) => r.stewardOp), ['set_box_label']);
    });

    test("request_writer_code's label is the code's: sent as it is", () async {
      final f = await fake();
      f.answer = (_) => AiLinkStewardDone({'codes': <Object?>[]}).encode();
      final args = {
        'page_id': Ids.binderPriv,
        'box_id': 'ai1',
        'label': 'Research',
        'permission': 'edit',
        'alias': 'Research bot',
      };
      expect((await steward('request_writer_code', args)).isError, isFalse);
      final sent = f.requests.single as AiLinkSteward;
      expect(sent.stewardOp, 'request_writer_code');
      expect(sent.args, args);
    });
  });
}
