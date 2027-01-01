// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/ai/ai_link_authority.dart';
import 'package:noted_core/noted_core.dart';

import 'support/alias_helpers.dart';
import 'support/alias_world.dart';
import 'support/gate_store.dart';
import 'support/trouble_world.dart' show until;

// A change the server sent on the strength of this computer's grants is made
// only while they are at the revision it named (discovery R-3). One test for
// each place where the request waits.

void main() {
  late AliasWorld w;
  late LocalGrantStore grants;
  final gates = <GateStore>[];
  final asked = <AiApprovalRequest>[];
  late Future<bool> Function(AiApprovalRequest) decide;

  String revision() => grants.read().grants!.revision;
  void change() => expect(grants.removeAll(), LocalGrantSave.saved);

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
    asked.clear();
    decide = (_) async => true;
    w.nb.aiApprover = (r) {
      asked.add(r);
      return decide(r);
    };
  });
  tearDown(() => w.close());

  // Runs [then] in the next save of a page, before the last check.
  void inNextSave(Future<void> Function() then) {
    for (final g in gates) {
      g.beforeReplaceOnce = then;
    }
  }

  void expectChanged(AiLinkResponse r) {
    expect(r, isA<AiLinkError>());
    expect(((r as AiLinkError).code, r.message), (AiLinkCode.busy, localGrantsChangedText));
  }

  group('write_box', () {
    late String code;

    setUp(() async {
      code = await w.service.issue(AiCodeTarget.box(w.box, page: w.p1), role: AiCodeRole.writer, label: 'Chat');
      await w.service.setWriterPermission(w.box, AiWriterPermission.full);
    });

    Future<AiLinkResponse> write(String text, {String? on}) => w.nb.handleAiLink(
      AiLinkWriteBox(code: code, session: 's', app: 'Chat', box: w.box, mode: AiLinkMode.append, content: text, grants: on),
    );
    Future<String> file() async {
      await w.nb.flush();
      return File('${w.binderPath}/${w.p1}.canvas').readAsStringSync();
    }

    test('goes through while the grants stay, and without a revision whatever they do', () async {
      expect((await write('one kept', on: revision())).ok, isTrue);
      change();
      expect((await write('two kept')).ok, isTrue);
      expect(await file(), allOf(contains('one kept'), contains('two kept')));
    });

    test('changed while the code is allowed: nothing is written', () async {
      decide = (_) async {
        change();
        return true;
      };
      expectChanged(await write('too late', on: revision()));
      expect(asked, hasLength(1));
      expect(await file(), isNot(contains('too late')));
    });

    test('changed while the write is allowed: nothing is written', () async {
      expect((await write('first', on: revision())).ok, isTrue);
      w.service.store.setAskBeforeWrite(w.box, true);
      decide = (r) async {
        if (r.perWrite) change();
        return true;
      };
      expectChanged(await write('too late', on: revision()));
      expect(asked.last.perWrite, isTrue);
      expect(await file(), isNot(contains('too late')));
    });

    test('changed while it waits behind another write to the box: nothing is written', () async {
      expect((await write('first', on: revision())).ok, isTrue);
      await w.nb.open(w.p2); // the box's page is closed: its write is a save
      final held = Completer<void>();
      final gate = Completer<void>();
      var ran = false;
      inNextSave(() async {
        if (ran) return;
        ran = true;
        held.complete();
        await gate.future;
      });
      final ahead = write('ahead');
      await held.future;
      // Its use is noted just before it waits for its place.
      String uses() => w.service.store.file.readAsStringSync();
      final used = uses();
      final behind = write('too late', on: revision());
      await until(() => uses() != used, what: 'the second write to be let in');
      await pumpEventQueue();
      change();
      gate.complete();
      expect((await ahead).ok, isTrue);
      expectChanged(await behind);
      expect(await file(), isNot(contains('too late')));
    });

    test('changed during the save of a closed page: nothing is written', () async {
      expect((await write('first', on: revision())).ok, isTrue);
      await w.nb.open(w.p2);
      final on = revision();
      var ran = false;
      inNextSave(() async {
        if (ran) return;
        ran = true;
        change();
      });
      expectChanged(await write('too late', on: on));
      expect(ran, isTrue);
      expect(await file(), isNot(contains('too late')));
    });
  });

  test('propose_merge: changed while the code is allowed', () async {
    final code = await w.service.issue(AiCodeTarget.page(w.p1), role: AiCodeRole.reader, label: 'Review');
    AiLinkProposeMerge propose(String? on) =>
        AiLinkProposeMerge(code: code, session: 's', app: 'Chat', request: 'none', content: 'x', grants: on);
    decide = (_) async {
      change();
      return true;
    };
    expectChanged(await w.nb.handleAiLink(propose(revision())));
    expect(((await w.nb.handleAiLink(propose(revision()))) as AiLinkError).code, AiLinkCode.noRequest);
  });

  group('a steward', () {
    late String code;

    Future<AiLinkResponse> tool(String op, Map<String, Object?> args, {String? on}) =>
        w.nb.handleAiLink(AiLinkSteward(code: code, session: 's', app: 'Chat', stewardOp: op, args: args, grants: on));

    setUp(() async {
      await w.nb.insertSteward();
      final box = w.nb.current!.page.nodes.whereType<BoxRecord>().firstWhere((b) => b.typeId == stewardBoxTypeId).id;
      code = await w.nb.connectSteward(box, 'Mine');
    });

    Future<int> boxes() async {
      await w.nb.flush();
      return readPage(File('${w.binderPath}/${w.p2}.canvas').readAsStringSync()).nodes.length;
    }

    test('changed while the code is allowed: nothing is made', () async {
      final before = await boxes();
      decide = (_) async {
        change();
        return true;
      };
      expectChanged(await tool('create_ai_box', {'page_id': w.p2}, on: revision()));
      expect(await boxes(), before);
    });

    test('changed during the save: nothing is made', () async {
      expect((await tool('create_ai_box', {'page_id': w.p2}, on: revision())).ok, isTrue);
      final before = await boxes();
      final on = revision();
      var ran = false;
      inNextSave(() async {
        if (ran) return;
        ran = true;
        change();
      });
      expectChanged(await tool('create_ai_box', {'page_id': w.p2}, on: on));
      expect(ran, isTrue);
      expect(await boxes(), before);
    });

    Future<List<Map<String, Object?>>> writerCodes(int n) async {
      final ids = [
        for (var i = 0; i < n; i++) ((await tool('create_ai_box', {'page_id': w.p2})) as AiLinkStewardDone).result['box']! as String,
      ];
      return [
        for (final id in ids)
          {'page_id': w.p2, 'box_id': id, 'label': 'Research', 'permission': 'append', 'closed_writes': false, 'alias': testAlias()},
      ];
    }

    List<Map<String, Object?>> entries(AiLinkResponse r) => [
      for (final e in (r as AiLinkStewardDone).result['codes']! as List) (e as Map).cast<String, Object?>(),
    ];

    test('request_writer_code, changed while it is asked: no code is made, and each box says why', () async {
      final wanted = await writerCodes(2);
      decide = (r) async {
        if (r.writerCodes != null) change();
        return true;
      };
      final got = entries(await tool('request_writer_code', {'boxes': wanted}, on: revision()));
      expect([for (final e in got) (e['refused'], e['message'])], List.filled(2, ('busy', localGrantsChangedText)));
      expect(w.service.aliases!.read().aliases, isEmpty);
    });

    test('request_writer_code, changed during the first save: no code is made', () async {
      final wanted = await writerCodes(2);
      final on = revision();
      var ran = false;
      decide = (r) async {
        inNextSave(() async {
          if (ran) return;
          ran = true;
          change();
        });
        return true;
      };
      final got = entries(await tool('request_writer_code', {'boxes': wanted}, on: on));
      expect(ran, isTrue);
      expect([for (final e in got) (e['refused'], e['message'])], List.filled(2, ('busy', localGrantsChangedText)));
      expect(w.service.aliases!.read().aliases, isEmpty);
    });
  });
}
