// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_core/src/storage/exclusive_publish.dart' show folderIdentity;
import 'package:noted_mcp/noted_mcp.dart';

import 'closed_test.dart' show codeOf, token;
import 'fixture.dart';
import 'local_bench.dart';

// A change made with the name a grant gave is made in the folder the user chose,
// and not in another that has taken its place, with the same pages, since the
// first check (Codex verification R-15). One test for each file the closed
// writer publishes.
void main() {
  late LocalBench b;
  setUp(() => b = LocalBench());

  const write = {'box_id': 'aiT', 'mode': 'append', 'content': 'grebe'};
  const changed = (text: localGrantsChangedText, error: true);

  void writer() {
    b.codes(
      more: [codeOf(idWriterA, AiCodeTarget.box('aiT', page: aiPage), role: 'writer')],
      boxes: {
        'aiT': {'closedWrites': true, 'writerPermission': 'append'},
      },
    );
    b.names({b.trips: idTrips, 'Helper': idWriterA});
    b.choose([b.grant('Trips')]);
  }

  Map<String, String> files() => {
    for (final f in Directory(b.folder('Trips')).listSync().whereType<File>()) f.uri.pathSegments.last: f.readAsStringSync(),
  };

  group('while Noted is closed, another folder is put in its place', () {
    test('write_box: before the hold', () async {
      writer();
      final before = files();
      b.beforeHold = (_) => b.replaceFolder('Trips');
      expect(await b.call('write_box', write), changed);
      expect(files(), before);
      expect(b.log.last.result, 'busy');
    });

    test('write_box: after the last check', () async {
      writer();
      final before = files();
      b.beforeReplace = (_) => b.replaceFolder('Trips');
      expect(await b.call('write_box', write), changed);
      expect(files(), before);
    });

    test('write_box: before its second try', () async {
      writer();
      final tries = <int>[];
      b.beforeReplace = (n) {
        tries.add(n);
        final f = File('${b.folder('Trips')}/$aiPage.canvas');
        if (n == 0) f.writeAsStringSync('${f.readAsStringSync()}\n');
      };
      b.beforeHold = (n) {
        if (n == 1) b.replaceFolder('Trips');
      };
      expect(await b.call('write_box', write), changed);
      expect(tries, [0, 1]);
      expect(b.fileOf('Trips', aiPage), isNot(contains('grebe')));
    });

    test('write_box with a code the call brought: the folder is not asked about, as without grants', () async {
      writer();
      b.beforeReplace = (_) => b.replaceFolder('Trips');
      expect((await b.call('write_box', {...write, 'code_alias': 'Helper'})).error, isFalse);
      expect(b.fileOf('Trips', aiPage), contains('grebe'));
    });

    for (final (tool, args) in [
      ('create_page', const {'title': 'x'}),
      ('create_box', const {'page_id': Ids.binderPage, 'content': 'grebe'}),
      ('rename_page', const {'page_id': Ids.binderPage, 'title': 'grebe'}),
    ]) {
      test('a steward\'s $tool', () async {
        b.steward('Trips', Ids.binderPage, idSteward);
        b.names({'Steward': idSteward});
        b.choose([b.grant('Trips')]);
        final before = files();
        b.beforeReplace = (_) => b.replaceFolder('Trips');
        expect(await b.call(tool, args), changed);
        expect(files(), before);
      });
    }

    // The folder is replaced once the page's temporary file is there, as the
    // commit is given: nothing was made at the page's path, so the commit is
    // taken back and the answer is the plain one (RA-2).
    test('create_page: as it is about to be published', () async {
      b.steward('Trips', Ids.binderPage, idSteward);
      final pages = files().length;
      var replaced = 0;
      final access = ClosedAccess(
        b.data,
        app: 'Test App',
        grantsStand: (folder) {
          if (replaced == 0 && files().keys.any((n) => n.endsWith('.tmp'))) {
            replaced++;
            b.replaceFolder('Trips');
          }
          return true;
        },
      );
      final r = await access.steward(token(idSteward), 'create_page', const {'title': 'x'});
      expect(replaced, 1);
      expect((r.response as AiLinkError).code, AiLinkCode.busy);
      expect((r.response as AiLinkError).message, AiLinkCode.busy.defaultMessage);
      expect(files().keys.where((n) => !n.endsWith('.tmp')), hasLength(pages), reason: 'no page was made');
    });

    // Not even a temporary file for a moment: the folder tells of each it gets.
    for (final (tool, args) in [
      ('write_box', write),
      ('create_page', const {'title': 'x'}),
      ('rename_page', const {'page_id': Ids.binderPage, 'title': 'grebe'}),
    ]) {
      test('$tool: no file is made in the other folder', () async {
        if (tool == 'write_box') {
          writer();
        } else {
          b.steward('Trips', Ids.binderPage, idSteward);
          b.names({'Steward': idSteward});
          b.choose([b.grant('Trips')]);
        }
        final made = <String>[];
        StreamSubscription<FileSystemEvent>? told;
        b.beforeReplace = (_) {
          b.replaceFolder('Trips');
          told = Directory(b.folder('Trips')).watch(events: FileSystemEvent.create).listen((e) => made.add(e.path));
        };
        expect(await b.call(tool, args), changed);
        // The folder is heard: a file of the test's own.
        File('${b.folder('Trips')}/heard').writeAsStringSync('');
        for (var i = 0; i < 100 && made.isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        await told!.cancel();
        expect([for (final m in made) m.split(RegExp(r'[\\/]')).last], ['heard']);
      });
    }

    group('rollover_box', () {
      const args = {'page_id': Ids.binderPage, 'box_id': 'logbox', 'reason': 'x', 'archive_page': aiPage};

      setUp(() {
        b.steward('Trips', Ids.binderPage, idSteward);
        b.names({'Steward': idSteward});
        b.choose([b.grant('Trips')]);
        final f = File('${b.folder('Trips')}/${Ids.binderPage}.canvas');
        final data = {
          ...simpleNote('the first entry'),
          'settings': {
            'v': 1,
            'owner': {'kind': 'steward', 'code': idSteward},
            'rollover': {'mode': 'steward'},
          },
        };
        f.writeAsStringSync(
          writePage(readPage(f.readAsStringSync()).insertNode(box('logbox', 'noted.note', data, const Bounds(0, 400, 300, 100)))),
        );
      });

      test('it goes through while the folder stays', () async {
        final r = await b.call('rollover_box', args);
        expect(r.error, isFalse, reason: r.text);
        expect(b.fileOf('Trips', aiPage), contains('the first entry'));
        expect(b.fileOf('Trips', Ids.binderPage), isNot(contains('the first entry')));
      });

      test('before the archive copy: nothing is written', () async {
        final before = files();
        b.beforeHold = (_) => b.replaceFolder('Trips');
        expect(await b.call('rollover_box', args), changed);
        expect(files(), before);
      });

      test('each of its writers asks about the folder', () async {
        final said = <bool?>[];
        b.rolloverWriter = (step, w) {
          if (step == 'live-writer') b.replaceFolder('Trips');
          if (step == 'copied' || step == 'live-writer') said.add(w.isGranted?.call(b.folder('Trips')));
        };
        expect(await b.call('rollover_box', args), (text: localGrantsChangedCopyText, error: true));
        expect(said, [true, false]);
      });

      test('before the live box is cleared: nothing is removed, and the copy is not looked up in the other folder', () async {
        final live = b.fileOf('Trips', Ids.binderPage);
        b.rolloverStep = (step) {
          if (step == 'live-writer') b.replaceFolder('Trips');
        };
        expect(await b.call('rollover_box', args), (text: localGrantsChangedCopyText, error: true));
        expect(b.fileOf('Trips', Ids.binderPage), live);
        expect(b.fileOf('Trips', aiPage), contains('the first entry'));
      });
    });
  });

  test('over the link the folder goes with the revision, for a name the grants gave only', () async {
    writer();
    final f = await b.run(
      (r) => switch (r) {
        AiLinkWriteBox() => const AiLinkResponse.written(box: 'aiT').encode(),
        AiLinkProposeMerge() => const AiLinkResponse.proposed(request: 'r1').encode(),
        _ => const AiLinkStewardDone({'box': 'n10', 'page': Ids.binderPage}).encode(),
      },
    );
    expect((await b.call('write_box', write)).error, isFalse);
    b.choose([b.grant('Trips', fallback: LocalGrantFallback.readOnly)]);
    expect((await b.call('write_box', {...write, 'code_alias': 'Helper', 'project_key': phrase})).error, isFalse);
    b.choose([b.grant('Trips')]);
    b.names({'Mine': idTrips});
    expect((await b.call('propose_merge', {'request_id': 'r1', 'content': 'x'})).error, isFalse);
    b.steward('Trips', Ids.binderPage, idSteward);
    b.names({'Steward': idSteward});
    await b.call('edit_box', {'page_id': Ids.binderPage, 'box_id': 'n10', 'mode': 'append', 'content': 'x', 'label': 'digest'});
    final identity = folderIdentity(b.folder('Trips'));
    expect(identity, isNotNull);
    expect([for (final r in f.requests) (r.op, r.grantsFolder)], [
      ('write_box', identity),
      ('write_box', null),
      ('propose_merge', identity),
      ('steward', identity),
      ('steward', identity),
    ]);
  });
}
