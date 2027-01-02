// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:dart_mcp/client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';

import 'closed_test.dart' show token;
import 'fixture.dart';
import 'local_bench.dart';

// Replacing text the steward didn't write, seen from the server: only a running
// Noted does it, over the revision the steward read. The server sends that
// revision, or says that Noted must be open.

const _page = Ids.binderPriv;
const _old = '0123456789abcdef';

void main() {
  late LocalBench b;

  setUp(() {
    b = LocalBench();
    b.steward('Trips', Ids.binderPage, idSteward);
  });

  File file() => File('${b.folder('Trips')}/$_page.canvas');
  Map<String, Object?> dataOf(String id) =>
      ((readPage(file().readAsStringSync()).node(id)! as BoxRecord).data!
                  .decode()!
              as Map)
          .cast<String, Object?>();

  // The user's own note on the Privileged page, with [steward] in its settings,
  // and the level confirmed on this machine.
  void put(String id, Map<String, Object?> steward, {String level = 'write'}) {
    final data = {
      ...simpleNote('typed by the user'),
      boxSettingsKey: {'v': boxSettingsVersion, 'steward': steward},
    };
    file().writeAsStringSync(
      writePage(
        readPage(file().readAsStringSync()).insertNode(
          box(id, 'noted.note', data, const Bounds(0, 300, 100, 40)),
        ),
      ),
    );
    final store = File('${b.data.path}/ai-access.json');
    final m = jsonDecode(store.readAsStringSync()) as Map<String, Object?>;
    ((m['stewardApprovals']! as List).single as Map)['levelsConfirmed'] = [
      {'page': _page, 'box': id, 'level': level},
    ];
    store.writeAsStringSync(jsonEncode(m));
  }

  Map<String, Object?> allowed([String level = 'write']) => {
    'access': {'stw': level},
    stewardReplaceOthersKey: {'stw': true},
  };

  Future<({String text, bool error})> edit(Map<String, Object?> args) =>
      b.call('edit_box', {
        'page_id': _page,
        'box_id': 'usr',
        'content': 'new',
        'mode': 'replace',
        'code': token(idSteward),
        ...args,
      });

  group('Noted closed', () {
    for (final (name, args) in [
      ('without a revision', const <String, Object?>{}),
      ('with an old one', const {stewardExpectRevisionKey: _old}),
    ]) {
      test(
        'the user\'s text, allowed, $name: Noted must be open, the file as it was',
        () async {
          put('usr', allowed());
          final before = file().readAsBytesSync();
          final out = await edit(args);
          expect(out.error, isTrue);
          expect(out.text, contains(stewardCorrectionClosedText));
          expect(file().readAsBytesSync(), before);
        },
      );
    }

    test('with the current revision too', () async {
      put('usr', allowed());
      final before = file().readAsBytesSync();
      final out = await edit({
        stewardExpectRevisionKey: boxContentRevision(dataOf('usr')),
      });
      expect(out.text, contains(stewardCorrectionClosedText));
      expect(file().readAsBytesSync(), before);
    });

    test(
      'where the user didn\'t allow it: the refusal of today, whatever is sent',
      () async {
        for (final steward in [
          {
            'access': {'stw': 'write'},
          },
          {
            'access': {'stw': 'write'},
            stewardReplaceOthersKey: {'other': true},
          },
          {
            'access': {'stw': 'write'},
            stewardReplaceOthersKey: {'stw': 'true'},
          },
        ]) {
          file().writeAsStringSync(
            writePage(readPage(file().readAsStringSync()).removeNode('usr')),
          );
          put('usr', steward);
          final before = file().readAsBytesSync();
          for (final args in [
            const <String, Object?>{},
            {stewardExpectRevisionKey: boxContentRevision(dataOf('usr'))},
          ]) {
            expect(
              (await edit(args)).text,
              contains(stewardReplaceChangedText),
            );
          }
          expect(file().readAsBytesSync(), before);
        }
      },
    );

    test('the steward\'s own last write: replaced as today, and with a revision only over that one', () async {
      final made = await b.call('create_box', {
        'page_id': _page,
        'content': 'Plan',
        'code': token(idSteward),
      });
      expect(made.error, isFalse, reason: made.text);
      final id = (jsonDecode(made.text) as Map)['box']! as String;
      expect((await edit({'box_id': id, 'content': 'Two'})).error, isFalse);
      final before = file().readAsBytesSync();
      final stale = await edit({'box_id': id, stewardExpectRevisionKey: _old});
      expect(stale.error, isTrue);
      expect(
        stale.text,
        contains('(now revision ${boxContentRevision(dataOf(id))})'),
      );
      expect(file().readAsBytesSync(), before);
      final ok = await edit({
        'box_id': id,
        'content': 'Three',
        stewardExpectRevisionKey: ' ${boxContentRevision(dataOf(id))} ',
      });
      expect(ok.error, isFalse, reason: ok.text);
      expect(file().readAsStringSync(), contains('Three'));
    });

    test(
      'steward_info says where it may, and shows the revision to send',
      () async {
        put('usr', allowed());
        Map<Object?, Object?> row(String text) =>
            ((jsonDecode(text) as Map)['boxes'] as List)
                .cast<Map<Object?, Object?>>()
                .singleWhere((r) => r['box'] == 'usr');
        final on = row(
          (await b.call('steward_info', {'code': token(idSteward)})).text,
        );
        expect(on['replace_others'], isTrue);
        expect(on['revision'], boxContentRevision(dataOf('usr')));
        file().writeAsStringSync(
          writePage(readPage(file().readAsStringSync()).removeNode('usr')),
        );
        put('usr', {
          'access': {'stw': 'write'},
        });
        expect(
          row((await b.call('steward_info', {'code': token(idSteward)})).text),
          isNot(contains('replace_others')),
        );
      },
    );
  });

  // R-2: another steward wrote it, and this one has Write.
  test("Noted closed: another steward's own text is not this one's", () async {
    final document = simpleNote('typed by the user')['document']! as Map;
    final mark = stewardDocumentHash(document.cast<String, Object?>());
    void owned(Map<String, Object?> steward) {
      put('usr', {...steward, 'text': mark});
      final p = readPage(file().readAsStringSync());
      final b = p.node('usr')! as BoxRecord;
      final data = dataOf('usr');
      final settings = {...data[boxSettingsKey]! as Map, 'owner': stewardOwnerOf('ffff0000ffff0000', 'gone')};
      file().writeAsStringSync(
        writePage(p.removeNode('usr').insertNode(box('usr', 'noted.note', {...data, boxSettingsKey: settings}, b.bounds))),
      );
    }

    owned({
      'access': {'stw': 'write'},
    });
    var before = file().readAsBytesSync();
    for (final args in [
      const <String, Object?>{},
      {stewardExpectRevisionKey: boxContentRevision(dataOf('usr'))},
    ]) {
      final out = await edit(args);
      expect(out.error, isTrue, reason: out.text);
      expect(out.text, contains(stewardReplaceChangedText));
    }
    expect(file().readAsBytesSync(), before);

    file().writeAsStringSync(writePage(readPage(file().readAsStringSync()).removeNode('usr')));
    owned(allowed());
    before = file().readAsBytesSync();
    expect((await edit({})).text, contains(stewardCorrectionClosedText));
    expect(file().readAsBytesSync(), before);
  });

  group('a replace with a label and no revision, with Noted running:', () {
    late List<AiLinkSteward> Function() sent;
    Future<void> answering(AiLinkResponse Function(String op) answer) async {
      final f = await b.run((r) => answer((r as AiLinkSteward).stewardOp).encode());
      sent = () => f.requests.cast<AiLinkSteward>();
    }

    const written = AiLinkStewardDone({'page': _page, 'box': 'usr'});

    test('refused, the label isn\'t sent either', () async {
      await answering((op) => op == 'edit_box' ? AiLinkResponse.error(AiLinkCode.stale, 'No revision was given.') : written);
      final out = await edit({'label': 'digest'});
      expect(out, (text: 'No revision was given. The label wasn\'t set.', error: true));
      expect([for (final r in sent()) r.stewardOp], ['edit_box']);
    });

    test('accepted, the label goes after it', () async {
      await answering((_) => written);
      expect((await edit({'label': 'digest'})).error, isFalse);
      expect([for (final r in sent()) r.stewardOp], ['edit_box', 'set_box_label']);
      expect(sent().first.args.containsKey('label'), isFalse);
      expect(sent().last.args, {'page_id': _page, 'box_id': 'usr', 'label': 'digest'});
    });

    test('and a label that fails is said beside what was written', () async {
      await answering((op) => op == 'edit_box' ? written : AiLinkResponse.error(AiLinkCode.notPermitted, 'Needs Organize in this box.'));
      final out = await edit({'label': 'digest'});
      expect(out.error, isTrue);
      expect(out.text, endsWith('\nThe box was written without its label. Needs Organize in this box.'));
    });

    test('an append keeps the label first', () async {
      await answering((_) => written);
      expect((await edit({'mode': 'append', 'label': 'digest'})).error, isFalse);
      expect([for (final r in sent()) r.stewardOp], ['set_box_label', 'edit_box']);
    });
  });

  // R-9 and R-10, each with Noted running and closed.
  for (final running in [true, false]) {
    group(running ? 'refused before the app is asked' : 'refused before the file is read', () {
      late List<String> Function() sent;
      late List<int> before;
      Future<void> start({List<String>? features}) async {
        put('usr', {
          'access': {'stw': 'organize'},
          stewardReplaceOthersKey: {'stw': true},
        }, level: 'organize');
        sent = () => const [];
        if (running) {
          final f = await b.run((r) => const AiLinkStewardDone({'box': 'usr'}).encode(), features: features ?? aiLinkFeatures);
          sent = () => [for (final r in f.requests) (r as AiLinkSteward).stewardOp];
        }
        before = file().readAsBytesSync();
      }

      void nothing(({String text, bool error}) out, String why) {
        expect(out.error, isTrue, reason: out.text);
        expect(out.text, contains(why));
        expect(sent(), isEmpty);
        expect(file().readAsBytesSync(), before);
      }

      test('a label together with a revision', () async {
        await start();
        for (final rev in [_old, boxContentRevision(dataOf('usr'))]) {
          nothing(await edit({'label': 'digest', stewardExpectRevisionKey: rev}), stewardLabelWithRevisionText);
        }
        nothing(await edit({'label': 'digest', 'mode': 'append', stewardExpectRevisionKey: _old}), stewardLabelWithRevisionText);
        final only = await b.call('edit_box', {
          'page_id': _page,
          'box_id': 'usr',
          'label': 'digest',
          stewardExpectRevisionKey: _old,
          'code': token(idSteward),
        });
        nothing(only, stewardLabelWithRevisionText);
      });

      if (running) {
        test('a label together with a revision, at an app without corrections', () async {
          await start(features: [...aiLinkFeatures]..remove(aiLinkFeatureCorrect));
          nothing(await edit({'label': 'digest', stewardExpectRevisionKey: _old}), stewardLabelWithRevisionText);
        });
      }

      test('a replace without content', () async {
        await start();
        final rev = boxContentRevision(dataOf('usr'));
        for (final more in [
          const <String, Object?>{},
          {stewardExpectRevisionKey: rev},
          const {'label': 'digest'},
        ]) {
          final out = await b.call('edit_box', {
            'page_id': _page,
            'box_id': 'usr',
            'mode': 'replace',
            'code': token(idSteward),
            ...more,
          });
          nothing(out, stewardReplaceNeedsContentText);
        }
      });

      test('an empty content is one', () async {
        await start();
        final out = await edit({'content': '', stewardExpectRevisionKey: boxContentRevision(dataOf('usr'))});
        if (running) {
          expect(out.error, isFalse, reason: out.text);
          expect(sent(), ['edit_box']);
        } else {
          expect(out.text, contains(stewardCorrectionClosedText));
        }
      });
    });
  }

  group('Noted running', () {
    test(
      'expect_revision goes with a note\'s replace, and with nothing else',
      () async {
        final f = await b.run(
          (r) => const AiLinkStewardDone({'box': 'usr'}).encode(),
          features: aiLinkFeatures,
        );
        Future<Object?> sent(Map<String, Object?> args) async {
          await edit({stewardExpectRevisionKey: ' $_old ', ...args});
          return (f.requests.last as AiLinkSteward)
              .args[stewardExpectRevisionKey];
        }

        expect(await sent({}), _old);
        expect(await sent({'mode': 'append'}), isNull);
        expect(
          await sent({
            'mode': 'ops',
            'ops': [
              {'op': 'direction', 'value': 'down'},
            ],
          }),
          isNull,
        );
      },
    );

    test('an app without corrections is sent nothing and the AI is told Noted is older', () async {
      final f = await b.run(
        (r) => const AiLinkStewardDone({'box': 'usr'}).encode(),
        features: [...aiLinkFeatures]..remove(aiLinkFeatureCorrect),
      );
      final out = await edit({stewardExpectRevisionKey: _old});
      expect(out.error, isTrue);
      expect(out.text, contains('older than this server'));
      expect(f.lines.where((l) => l.contains('edit_box')), isEmpty);
      expect(
        (await edit({})).error,
        isFalse,
        reason: 'a replace of its own text goes as before',
      );
    });
  });

  test('an expect_revision that is no revision is refused before anything is sent or read', () async {
    put('usr', allowed());
    final before = file().readAsBytesSync();
    for (final bad in [
      '',
      'abc',
      _old.toUpperCase(),
      '${_old}0',
      'g$_old'.substring(0, 16),
    ]) {
      final out = await edit({stewardExpectRevisionKey: bad});
      expect(out.error, isTrue);
      expect(
        out.text,
        contains('expect_revision must be a revision from a read'),
        reason: '"$bad"',
      );
    }
    expect(file().readAsBytesSync(), before);
  });

  test('no tool can switch the right on: every tool, with the key wherever it takes one', () async {
    put('usr', {
      'access': {'stw': 'organize'},
    }, level: 'organize');
    final tools = (await (await b.connect()).listTools(ListToolsRequest()))
        .tools;
    for (final t in tools) {
      expect(
        jsonEncode(t.inputSchema.properties),
        isNot(contains(stewardReplaceOthersKey)),
        reason: t.name,
      );
    }
    const right = {
      stewardReplaceOthersKey: {'stw': true},
    };
    const crafted = {
      stewardReplaceOthersKey: {'stw': true},
      'settings': {'v': 1, 'steward': right},
      'steward': right,
    };
    // everyTool compares its calls with the registered tools.
    final done = await b.everyTool(
      page: _page,
      box: 'usr',
      aiBox: 'aiT',
      auth: {'code': token(idSteward), ...crafted},
    );
    // Control: the calls that write did write.
    expect(
      done.entries
          .where((e) => e.key.startsWith('edit_box'))
          .single
          .value
          .error,
      isFalse,
    );
    expect(
      done.entries
          .where((e) => e.key.startsWith('create_box'))
          .single
          .value
          .error,
      isFalse,
    );
    for (final f in b.root.listSync(recursive: true).whereType<File>()) {
      expect(
        utf8.decode(f.readAsBytesSync(), allowMalformed: true),
        isNot(contains(stewardReplaceOthersKey)),
        reason: f.path,
      );
    }
  });
}
