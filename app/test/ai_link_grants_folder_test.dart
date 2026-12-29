// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/ai/ai_link_authority.dart';
import 'package:noted_core/noted_core.dart';

import 'support/alias_helpers.dart';
import 'support/alias_world.dart';
import 'support/gate_store.dart';

// A change the server sent for a chosen folder is made only while the folder at
// that place is the one that was chosen (verification R-15). A copy that takes
// its place leaves the grants file as it was. One test for each kind of change.

void main() {
  late AliasWorld w;
  late LocalGrantStore grants;
  late String chosen;
  final gates = <GateStore>[];
  late Future<bool> Function(AiApprovalRequest) decide;

  String revision() => grants.read().grants!.revision;

  setUp(() async {
    gates.clear();
    w = await AliasWorld.boot(
      pages: (d) {
        final g = GateStore(d);
        gates.add(g);
        return g;
      },
    );
    grants = LocalGrantStore(w.aliasDir, restrict: (_) => true, restrictFolder: (_) => true);
    expect(grants.publish(const [], salt: newProjectSalt(), replaces: null), LocalGrantSave.saved);
    chosen = folderIdentity(w.binderPath)!;
    decide = (_) async => true;
    w.nb.aiApprover = (r) => decide(r);
  });
  tearDown(() => w.close());

  // Puts a copy in the place of the binder's folder.
  void swap() {
    final aside = Directory(w.binderPath).renameSync('${w.root.path}/Work aside');
    Directory(w.binderPath).createSync();
    for (final f in aside.listSync().whereType<File>()) {
      f.copySync('${w.binderPath}/${f.uri.pathSegments.last}');
    }
    expect(folderIdentity(w.binderPath), isNot(chosen));
  }

  // Swaps in the next save of a page, before the last check. Returns whether it
  // did.
  bool Function() swapInNextSave() {
    var ran = false;
    for (final g in gates) {
      g.beforeReplaceOnce = () async {
        if (ran) return;
        ran = true;
        swap();
      };
    }
    return () => ran;
  }

  void expectChanged(AiLinkResponse r) {
    expect(r, isA<AiLinkError>());
    expect(((r as AiLinkError).code, r.message), (AiLinkCode.busy, localGrantsChangedText));
  }

  Map<String, String> files() => {
    for (final f in Directory(w.binderPath).listSync().whereType<File>())
      if (f.path.endsWith('.canvas')) f.uri.pathSegments.last: f.readAsStringSync(),
  };

  group('write_box', () {
    late String code;

    setUp(() async {
      code = await w.service.issue(AiCodeTarget.box(w.box, page: w.p1), role: AiCodeRole.writer, label: 'Chat');
      await w.service.setWriterPermission(w.box, AiWriterPermission.full);
      w.service.store.setWriterPermission(w.box, AiWriterPermission.full);
    });

    Future<AiLinkResponse> write(String text, {AiLinkMode mode = AiLinkMode.append, String? expect}) => w.nb.handleAiLink(
      AiLinkWriteBox(
        code: code,
        session: 's',
        app: 'Chat',
        box: w.box,
        mode: mode,
        content: text,
        expectRevision: expect,
        grants: revision(),
        grantsFolder: chosen,
      ),
    );

    test('goes through while the folder stays, on an open and a closed page', () async {
      expect((await write('one kept')).ok, isTrue);
      await w.nb.open(w.p2);
      expect((await write('two kept')).ok, isTrue);
      expect(files()['${w.p1}.canvas'], allOf(contains('one kept'), contains('two kept')));
    });

    test('an open page: nothing is written or shown', () async {
      decide = (_) async {
        swap();
        return true;
      };
      expectChanged(await write('too late'));
      expect(writePage(w.nb.current!.page), isNot(contains('too late')));
      await w.nb.flush();
      expect(files()['${w.p1}.canvas'], isNot(contains('too late')));
    });

    test('an open page, replaced over the revision that was read: nothing is written or shown', () async {
      final first = await write('first') as AiLinkWritten;
      final swapped = swapInNextSave();
      expectChanged(await write('too late', mode: AiLinkMode.replace, expect: first.revision));
      expect(swapped(), isTrue);
      expect(writePage(w.nb.current!.page), isNot(contains('too late')));
      expect(files()['${w.p1}.canvas'], isNot(contains('too late')));
    });

    test('a closed page, during its save: nothing is written', () async {
      expect((await write('first')).ok, isTrue);
      await w.nb.open(w.p2);
      final swapped = swapInNextSave();
      expectChanged(await write('too late'));
      expect(swapped(), isTrue);
      expect(files()['${w.p1}.canvas'], isNot(contains('too late')));
    });

    test('a closed page, before the second try of its save: nothing is written', () async {
      expect((await write('first')).ok, isTrue);
      await w.nb.open(w.p2);
      final file = File('${w.binderPath}/${w.p1}.canvas');
      var tries = 0;
      for (final g in gates) {
        g.beforeReplaceOnce = () async {
          if (++tries > 1) return;
          file.writeAsStringSync('${file.readAsStringSync()}\n'); // the first try finds another file
          g.beforeReplaceOnce = () async {
            tries++;
            swap();
          };
        };
      }
      expectChanged(await write('too late'));
      expect(tries, 2);
      expect(files()['${w.p1}.canvas'], isNot(contains('too late')));
    });
  });

  test('propose_merge: the proposal is not taken, and the question stays open', () async {
    BoxRecord note(String text, int at) {
      final data = {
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
      return BoxRecord.create(
        id: 'n1',
        typeId: 'noted.note',
        dataVersion: 1,
        bounds: const Bounds(40, 200, 300, 100),
        data: RawJson.encode(data),
        snapshotText: text,
        rev: 'r-$at',
        device: 'PC-$at',
        at: at,
      );
    }

    w.nb.current!.insertBox(note('Mine', 1000).withConflict(BoxConflict.other(node: note('Theirs', 2000).toRaw(), at: 2000, device: 'PC-2000')));
    await w.nb.flush();
    final code = await w.service.issue(AiCodeTarget.page(w.p1), role: AiCodeRole.reader, label: 'Review');
    AiLinkMergeRequests list() => AiLinkMergeRequests(code: code, session: 's', app: 'Chat');
    await w.nb.handleAiLink(list()); // allowed, and in use
    var taken = false;
    final asked = w.nb.aiMerge!.ask(w.p1, 'n1').then((p) => taken = true);
    var items = <AiLinkMergeItem>[];
    for (var i = 0; i < 100 && items.isEmpty; i++) {
      await pumpEventQueue();
      items = ((await w.nb.handleAiLink(list())) as AiLinkMerges).items;
    }
    AiLinkProposeMerge propose() => AiLinkProposeMerge(
      code: code,
      session: 's',
      app: 'Chat',
      request: items.single.id,
      content: 'Merged',
      grants: revision(),
      grantsFolder: chosen,
    );
    swap();
    expectChanged(await w.nb.handleAiLink(propose()));
    await pumpEventQueue();
    expect(taken, isFalse);
    // The chosen folder is back: the same proposal is taken.
    Directory(w.binderPath).renameSync('${w.root.path}/copy');
    Directory('${w.root.path}/Work aside').renameSync(w.binderPath);
    expect((await w.nb.handleAiLink(propose())).ok, isTrue);
    await asked;
    expect(taken, isTrue);
  });

  group('a steward', () {
    late String code;

    Future<AiLinkResponse> tool(String op, Map<String, Object?> args) => w.nb.handleAiLink(
      AiLinkSteward(code: code, session: 's', app: 'Chat', stewardOp: op, args: args, grants: revision(), grantsFolder: chosen),
    );
    Future<String> aiBox(String page) async =>
        ((await tool('create_ai_box', {'page_id': page})) as AiLinkStewardDone).result['box']! as String;

    setUp(() async {
      await w.nb.insertSteward();
      final box = w.nb.current!.page.nodes.whereType<BoxRecord>().firstWhere((b) => b.typeId == stewardBoxTypeId).id;
      code = await w.nb.connectSteward(box, 'Mine');
      await w.nb.flush();
    });

    test('goes through while the folder stays', () async {
      expect((await tool('create_page', {'title': 'kept'})).ok, isTrue);
      expect((await tool('rename_page', {'page_id': w.p2, 'title': 'kept too'})).ok, isTrue);
      expect(files().values.join(), allOf(contains('"kept"'), contains('kept too')));
    });

    for (final (op, args) in <(String, Map<String, Object?> Function())>[
      ('create_ai_box', () => {'page_id': w.p2}),
      ('rename_page', () => {'page_id': w.p2, 'title': 'too late'}),
      ('move_page', () => {'page_id': w.p2, 'parent_id': w.p1}),
      ('request_delete', () => {'page_id': w.p2, 'reason': 'too late'}),
    ]) {
      test('$op of a closed page, during its save: nothing is written', () async {
        expect((await tool('rename_page', {'page_id': w.p2, 'title': 'first'})).ok, isTrue);
        if (op == 'request_delete') await w.nb.open(w.p2); // the inbox is on the steward's page
        await w.nb.flush();
        final before = files();
        final swapped = swapInNextSave();
        expectChanged(await tool(op, args()));
        expect(swapped(), isTrue);
        expect(files(), before);
      });
    }

    test('rename_page of the open page: nothing is written or shown', () async {
      await w.nb.open(w.p2);
      decide = (_) async {
        swap();
        return true;
      };
      expectChanged(await tool('rename_page', {'page_id': w.p2, 'title': 'too late'}));
      expect(w.nb.current!.page.meta.title, isNot('too late'));
    });

    for (final under in [false, true]) {
      test('create_page ${under ? 'under a page' : 'at the top'}: nothing is made', () async {
        final before = files().keys.toSet();
        decide = (_) async {
          swap();
          return true;
        };
        expectChanged(await tool('create_page', {'title': 'too late', if (under) 'parent_id': w.p2}));
        expect(files().keys.toSet(), before);
      });
    }

    test('request_writer_code: no code is made, and each box says why', () async {
      final ids = [await aiBox(w.p2), await aiBox(w.p2)];
      decide = (r) async {
        if (r.writerCodes != null) swap();
        return true;
      };
      final r = await tool('request_writer_code', {
        'boxes': [
          for (final id in ids)
            {'page_id': w.p2, 'box_id': id, 'label': 'Research', 'permission': 'append', 'closed_writes': false, 'alias': testAlias()},
        ],
      });
      final got = [for (final e in (r as AiLinkStewardDone).result['codes']! as List) (e as Map).cast<String, Object?>()];
      expect([for (final e in got) (e['refused'], e['message'])], List.filled(2, ('busy', localGrantsChangedText)));
      expect(w.service.aliases!.read().aliases, isEmpty);
    });

    group('rollover_box', () {
      late Map<String, Object?> args;

      setUp(() async {
        final r = await tool('create_box', {'page_id': w.p2, 'content': 'the first entry'});
        final id = (r as AiLinkStewardDone).result['box']! as String;
        await w.nb.open(w.p2);
        w.nb.current!.commitBoxSettings(
          id,
          boxSettingsWithRollover(w.nb.current!.boxSettingsOf(id), mode: RolloverMode.steward),
        );
        await w.nb.open(w.p1);
        args = {'page_id': w.p2, 'box_id': id, 'reason': 'x', 'archive_page': w.p1};
      });

      test('goes through while the folder stays', () async {
        expect((await tool('rollover_box', args)).ok, isTrue);
        expect(files()['${w.p1}.canvas'], contains('the first entry'));
        expect(files()['${w.p2}.canvas'], isNot(contains('the first entry')));
      });

      test('during the archive copy: nothing is written', () async {
        final before = files();
        final swapped = swapInNextSave();
        expectChanged(await tool('rollover_box', args));
        expect(swapped(), isTrue);
        expect(files(), before);
      });

      test('before the box is cleared: the box keeps its entries', () async {
        var saves = 0;
        for (final g in gates) {
          g.beforeReplaceOnce = () async {
            saves++;
            g.beforeReplaceOnce = () async {
              saves++;
              swap();
            };
          };
        }
        final r = await tool('rollover_box', args);
        expect(r.ok, isFalse);
        expect(saves, 2);
        // Codex 2026-12-29 R-11: not looked up in the folder put in the place.
        expect((r as AiLinkError).message, 'The box was not cleared. The archive copy could not be confirmed.');
        expect(files()['${w.p1}.canvas'], contains('the first entry'));
        expect(files()['${w.p2}.canvas'], contains('the first entry'));
      });
    });
  });
}
