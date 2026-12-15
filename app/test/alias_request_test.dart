// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/ai/ai_link_authority.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/alias_helpers.dart';
import 'support/notebook_folder.dart';

// request_writer_code with aliases (0272): the code never crosses the link, the
// alias is saved before the answer, and a code whose alias can't be saved is
// revoked. Every store here is a scratch folder beside the test's data folder.

void main() {
  late Directory root;
  late Directory data;
  late Notebook nb;
  late AiAccessService service;
  late String binderPath;
  late String p1; // open page
  late String p2; // closed page
  var booted = false;
  final asked = <AiApprovalRequest>[];

  Future<void> boot({AiAliasStore Function(Directory dir)? store, bool noAliases = false}) async {
    root = await Directory.systemTemp.createTemp('noted_alias_request');
    data = await Directory('${root.path}/data').create();
    final dir = aliasFolderOf(data);
    service = AiAccessService(
      dataFolder: data,
      aliasStore: noAliases ? null : (store?.call(dir) ?? AiAliasStore(dir)),
    );
    nb = Notebook(
      PageStore(await Directory('${data.path}/pages').create()),
      buildModules(aiAccess: service),
      saveDelay: Duration.zero,
      bindersFile: File('${data.path}/binders.json'),
      aiAccess: service,
      recoveryDirectory: Directory('${root.path}/recovery'),
    );
    asked.clear();
    nb.aiApprover = (r) async {
      asked.add(r);
      return true;
    };
    await nb.load();
    final folder = await Directory('${root.path}/Work').create();
    binderPath = (await nb.addBinder(folder.path)).path;
    await nb.setBinderAiAccess(binderPath, AiAccess.open);
    p1 = await nb.createPage(binderPath: binderPath);
    p2 = await nb.createPage(binderPath: binderPath);
    await nb.open(p1);
    File('${data.path}/noted-running.lock').writeAsStringSync('');
    booted = true;
  }

  tearDown(() async {
    if (!booted) return;
    booted = false;
    await nb.flush();
    nb.dispose();
    service.dispose();
    await deleteTestFolder(root);
  });

  Future<AiLinkResponse> tool(
    String code,
    String op, [
    Map<String, Object?> args = const {},
  ]) => nb.handleAiLink(
    AiLinkSteward(
      code: code,
      session: 's',
      app: 'Test',
      stewardOp: op,
      args: args,
    ),
  );

  Future<String> connected() async {
    await nb.insertSteward();
    final box = nb.current!.page.nodes
        .whereType<BoxRecord>()
        .firstWhere((b) => b.typeId == stewardBoxTypeId)
        .id;
    final code = await nb.connectSteward(box, 'Mine');
    expect((await tool(code, 'steward_info')).ok, isTrue);
    asked.clear();
    return code;
  }

  Future<String> makeAi(String code, String page) async =>
      ((await tool(code, 'create_ai_box', {
            'page_id': page,
          })) as AiLinkStewardDone).result['box']!
          as String;

  Map<String, Object?> one(
    String page,
    String box,
    String? alias, {
    bool closed = false,
  }) => {
    'page_id': page,
    'box_id': box,
    'label': 'Research',
    'permission': 'append',
    'closed_writes': closed,
    'alias': ?alias,
  };

  Future<AiLinkResponse> ask(String code, Map<String, Object?> args) =>
      tool(code, 'request_writer_code', args);

  void expectRefused(AiLinkResponse r, AiLinkCode want, {String? text}) {
    expect(r, isA<AiLinkError>(), reason: '$r');
    expect((r as AiLinkError).code, want, reason: r.message);
    if (text != null) expect(r.message, contains(text));
    expect(asked, isEmpty, reason: 'no question was shown');
  }

  Map<String, Object?> entryOf(AiLinkResponse r) {
    expect(r, isA<AiLinkStewardDone>(), reason: '$r');
    return ((r as AiLinkStewardDone).result['codes']! as List).single
        as Map<String, Object?>;
  }

  Future<BoxSettings> settingsOf(String page, String box) async {
    await nb.flush();
    final b =
        readPage(File('$binderPath/$page.canvas').readAsStringSync()).node(box)!
            as BoxRecord;
    return BoxSettings.read(
      settingsOfData((b.data!.decode()! as Map).cast<String, Object?>()),
    )!;
  }

  group('request_writer_code with an alias', () {
    test('the answer holds the alias and no code; the store holds the code and the question shows the alias', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code, p1);
      final r = await ask(code, one(p1, box, '  Chat A '));
      final entry = entryOf(r);
      expect(entry['alias'], 'Chat A');
      expect(entry.containsKey('code'), isFalse);
      expect(
        jsonEncode((r as AiLinkStewardDone).result),
        isNot(contains('noted_')),
        reason: 'no key in the answer',
      );
      expect(asked.single.writerCodes!.single.alias, 'Chat A');
      final held = service.aliases!.read().named('Chat A')!;
      expect(parseAiToken(held.code), isNotNull);
      final w = await nb.handleAiLink(
        AiLinkWriteBox(
          code: held.code,
          session: 's2',
          app: 'Chat',
          box: box,
          mode: AiLinkMode.append,
          content: 'hi',
        ),
      );
      expect(w, isA<AiLinkWritten>(), reason: '$w');
    });

    test('a request without an alias, a bad one or a repeated one is bad_request before any question', () async {
      await boot();
      final code = await connected();
      final a = await makeAi(code, p1);
      final b = await makeAi(code, p1);
      expectRefused(
        await ask(code, one(p1, a, null)),
        AiLinkCode.badRequest,
        text: 'needs an "alias"',
      );
      expectRefused(
        await ask(code, one(p1, a, 'noted_x')),
        AiLinkCode.badRequest,
        text: 'alias',
      );
      expectRefused(
        await ask(code, {
          'boxes': [one(p1, a, 'Same'), one(p1, b, ' Same ')],
        }),
        AiLinkCode.badRequest,
        text: 'boxes[1]',
      );
      expectRefused(
        await ask(code, {
          'boxes': [one(p1, a, 'Same'), one(p1, b, 'Same')],
        }),
        AiLinkCode.badRequest,
        text: 'boxes[1]',
      );
      expect(service.aliases!.read().aliases, isEmpty);
    });

    test('a name held by a live code is refused before the question; the alias of the same box\'s Writer is renewed', () async {
      await boot();
      final code = await connected();
      final a = await makeAi(code, p1);
      final b = await makeAi(code, p2);
      final first = entryOf(await ask(code, one(p1, a, 'Mine')));
      expect(first['alias'], 'Mine');
      final old = service.aliases!.read().named('Mine')!;
      asked.clear();
      expectRefused(
        await ask(code, one(p2, b, 'Mine')),
        AiLinkCode.badRequest,
        text: 'already saved',
      );
      expect(
        service.aliases!.read().named('Mine')!.code,
        old.code,
        reason: 'untouched',
      );
      // The same box again: its Writer's alias is renewed under the same name.
      expect(entryOf(await ask(code, one(p1, a, 'Mine')))['alias'], 'Mine');
      final now = service.aliases!.read().named('Mine')!;
      expect(now.code, isNot(old.code));
      expect(service.aliases!.read().aliases, hasLength(1));
      final w = await nb.handleAiLink(
        AiLinkWriteBox(
          code: old.code,
          session: 's2',
          app: 'Chat',
          box: a,
          mode: AiLinkMode.append,
          content: 'x',
        ),
      );
      expect(
        w,
        isA<AiLinkError>(),
        reason: 'the retired Writer no longer works',
      );
    });

    test('with no folder for aliases the request is refused with a clear text and nothing is issued', () async {
      await boot(noAliases: true);
      final code = await connected();
      final box = await makeAi(code, p1);
      expectRefused(await ask(code, one(p1, box, 'Chat')), AiLinkCode.notWritable, text: "can't find the folder");
      expect((await settingsOf(p1, box)).access, isNull, reason: 'nothing issued');
    });

    test(
      'an unreadable or newer store asks no question and issues nothing',
      () async {
        await boot();
        final code = await connected();
        final box = await makeAi(code, p1);
        final dir = aliasFolderOf(data)..createSync(recursive: true);
        File('${dir.path}/$aiAliasFileName')
            .writeAsStringSync('{"format":99,"aliases":{}}');
        expectRefused(await ask(code, one(p1, box, 'Chat')), AiLinkCode.busy);
        expect(
          (await settingsOf(p1, box)).access,
          isNull,
          reason: 'nothing issued',
        );
      },
    );

    for (final (name, page) in [('an open page', 0), ('a closed page', 1)]) {
      test(
        'an alias that cannot be saved revokes the new code on $name and says so',
        () async {
          await boot(store: FailingSaveAliasStore.new);
          final code = await connected();
          final target = page == 0 ? p1 : p2;
          final box = await makeAi(code, target);
          final r = entryOf(await ask(code, one(target, box, 'Chat')));
          expect(r['refused'], isNotNull, reason: '$r');
          expect(r['message'], contains('revoked'));
          expect(r.containsKey('alias'), isFalse);
          final s = await settingsOf(target, box);
          expect(
            s.access!.revoked,
            hasLength(1),
            reason: 'the code is revoked in the page file',
          );
          expect(service.aliases!.read().aliases, isEmpty);
        },
      );
    }

    test('a name held by a Reader code of the same box is refused: only the box\'s Writer alias is renewed', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code, p1);
      final reader = await service.connect(box, role: AiCodeRole.reader, label: 'R');
      expect(service.aliases!.save('Rdr', reader), AiAliasSave.saved);
      expectRefused(await ask(code, one(p1, box, 'Rdr')), AiLinkCode.badRequest, text: 'already saved');
      expect(service.aliases!.read().named('Rdr')!.code, reader);
    });

    test('a name taken while the question is open: the code is revoked, the other code keeps the name', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code, p1);
      final other = AiAccessStore(File('${data.path}/other.json')).issue(target: const AiCodeTarget.box('zz', page: 'p9'), role: AiCodeRole.reader, label: 'O').code;
      nb.aiApprover = (r) async {
        asked.add(r);
        expect(service.aliases!.save('Late', other), AiAliasSave.saved);
        return true;
      };
      final entry = entryOf(await ask(code, one(p1, box, 'Late')));
      expect(entry['refused'], isNotNull, reason: '$entry');
      expect(entry['message'], contains('revoked'));
      expect(service.aliases!.read().named('Late')!.code, other, reason: 'not replaced');
      expect((await settingsOf(p1, box)).access!.revoked, hasLength(1));
    });

    test('a closed page: asking again with the same alias renews it', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code, p2);
      expect(entryOf(await ask(code, one(p2, box, 'Mine')))['alias'], 'Mine');
      final first = service.aliases!.read().named('Mine')!.code;
      expect(entryOf(await ask(code, one(p2, box, 'Mine')))['alias'], 'Mine');
      final now = service.aliases!.read();
      expect(now.aliases, hasLength(1));
      expect(now.named('Mine')!.code, isNot(first));
      expect(
        await nb.handleAiLink(AiLinkWriteBox(code: first, session: 's2', app: 'Chat', box: box, mode: AiLinkMode.append, content: 'x')),
        isA<AiLinkError>(),
        reason: 'the first code is retired',
      );
    });

    test('an entry Noted cannot read keeps its name: no question, nothing issued', () async {
      await boot();
      final code = await connected();
      final box = await makeAi(code, p1);
      final dir = aliasFolderOf(data)..createSync(recursive: true);
      File('${dir.path}/$aiAliasFileName').writeAsStringSync('{"format":1,"aliases":{"Odd":5}}');
      expectRefused(await ask(code, one(p1, box, 'Odd')), AiLinkCode.badRequest, text: 'already saved');
      expect((await settingsOf(p1, box)).access, isNull);
    });

    test('an alias that cannot be saved and a revoke that cannot land: the answer says a code nobody holds is left', () async {
      late String closedPage;
      await boot(store: (dir) => FailingSaveAliasStore(dir, onSave: () => File('$binderPath/$closedPage.canvas').deleteSync()));
      closedPage = p2;
      final code = await connected();
      final box = await makeAi(code, p2);
      final r = entryOf(await ask(code, one(p2, box, 'Chat')));
      expect(r['message'], contains('A code nobody holds is left'));
      expect(r['message'], isNot(contains('was revoked')));
    });
  });
}
