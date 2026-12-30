// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';

import 'closed_test.dart' show codeOf, token;
import 'fixture.dart';
import 'local_bench.dart';

// A change that rests on the grants of this computer goes with their revision,
// and is not made once they are others (discovery R-3).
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
  }

  group('over the link', () {
    String? answer(AiLinkRequest r) => switch (r) {
      AiLinkWriteBox() => const AiLinkResponse.written(box: 'aiT').encode(),
      AiLinkProposeMerge() => const AiLinkResponse.proposed(request: 'r1').encode(),
      _ => const AiLinkStewardDone({'box': 'n1', 'page': Ids.binderPage}).encode(),
    };

    test('write_box: with the name the grants gave, and with a code of a bound binder; else not', () async {
      writer();
      final f = await b.run(answer);
      expect((await b.call('write_box', {...write, 'code_alias': 'Helper'})).error, isFalse);
      b.choose([b.grant('Trips')]);
      expect((await b.call('write_box', {...write, 'code_alias': 'Helper'})).error, isFalse);
      expect((await b.call('write_box', write)).error, isFalse);
      final chosen = b.revision;
      b.choose([b.grant('Trips', fallback: LocalGrantFallback.readOnly), b.grant('Taxes')]);
      expect((await b.call('write_box', {...write, 'code_alias': 'Helper', 'project_key': phrase})).error, isFalse);
      final bound = b.revision;
      // Another binder's binding says nothing about this one.
      b.choose([b.grant('Trips'), b.grant('Taxes', fallback: LocalGrantFallback.nothing)]);
      expect((await b.call('write_box', {...write, 'code_alias': 'Helper'})).error, isFalse);
      expect([for (final r in f.requests) r.grants], [null, null, chosen, bound, null]);
    });

    test('propose_merge', () async {
      b.names({b.trips: idTrips, 'Mine': idTrips});
      b.choose([b.grant('Trips')]);
      final f = await b.run(answer);
      expect((await b.call('propose_merge', {'request_id': 'r1', 'content': 'x'})).error, isFalse);
      expect(f.requests.single.grants, b.revision);
    });

    test('a steward tool, the label before an edit and after a create, and request_writer_code; a read not', () async {
      b.steward('Trips', Ids.binderPage, idSteward);
      b.names({'Steward': idSteward});
      b.choose([b.grant('Trips')]);
      final f = await b.run(answer);
      const at = {'page_id': Ids.binderPage, 'content': 'x', 'label': 'digest'};
      final made = await b.call('create_box', at);
      expect(made.error, isFalse, reason: made.text);
      expect((await b.call('edit_box', {...at, 'box_id': 'n10', 'mode': 'append'})).error, isFalse);
      await b.call('request_writer_code', {
        'page_id': aiPage,
        'box_id': 'aiT',
        'alias': 'x',
        'label': 'x',
        'permission': 'append',
        'closed_writes': false,
      });
      expect([for (final r in f.requests.cast<AiLinkSteward>()) (r.stewardOp, r.grants)], [
        ('create_box', b.revision),
        ('set_box_label', b.revision),
        ('set_box_label', b.revision),
        ('edit_box', b.revision),
        ('request_writer_code', b.revision),
      ]);
      await b.call('steward_info');
      expect(f.requests.last.grants, isNull);
    });

    test('an app that can\'t compare it is sent nothing', () async {
      writer();
      b.choose([b.grant('Trips')]);
      final f = await b.run(answer, features: const [aiLinkFeatureAlias]);
      expect(await b.call('write_box', write), (text: localGrantsNotSupportedText, error: true));
      expect(f.requests, isEmpty);
      expect((await b.call('write_box', {...write, 'code_alias': 'Helper'})).error, isFalse);
    });

    test('the app\'s refusal is told as it is', () async {
      writer();
      b.choose([b.grant('Trips')]);
      await b.run((_) => AiLinkResponse.error(AiLinkCode.busy, localGrantsChangedText).encode());
      expect(await b.call('write_box', write), changed);
    });
  });

  group('while Noted is closed', () {
    for (final (kind, args) in [
      ('the name the grants gave', write),
      ('a code of a bound binder', const {...write, 'code_alias': 'Helper', 'project_key': phrase}),
    ]) {
      LocalGrant grant() => b.grant('Trips', fallback: kind.contains('bound') ? LocalGrantFallback.readOnly : null);

      test('write_box with $kind: withdrawn before the hold, nothing is written', () async {
        writer();
        b.choose([grant()]);
        final before = b.fileOf('Trips', aiPage);
        b.beforeHold = (_) => b.choose([]);
        expect(await b.call('write_box', args), changed);
        expect(b.fileOf('Trips', aiPage), before);
        expect(b.log.last.result, 'busy');
      });

      test('write_box with $kind: withdrawn after the last check, nothing is written', () async {
        writer();
        b.choose([grant()]);
        final before = b.fileOf('Trips', aiPage);
        b.beforeReplace = (_) => b.choose([]);
        expect(await b.call('write_box', args), changed);
        expect(b.fileOf('Trips', aiPage), before);
      });
    }

    test('write_box: withdrawn before its second try, nothing is written', () async {
      writer();
      b.choose([b.grant('Trips')]);
      var tries = 0;
      b.beforeReplace = (n) {
        tries++;
        // The page changes under the first try.
        final f = File('${b.folder('Trips')}/$aiPage.canvas');
        if (n == 0) f.writeAsStringSync('${f.readAsStringSync()}\n');
      };
      b.beforeHold = (n) {
        if (n == 1) b.choose([]);
      };
      expect(await b.call('write_box', write), changed);
      expect(tries, 2);
      expect(b.fileOf('Trips', aiPage), isNot(contains('grebe')));
    });

    test('write_box with an entry_id: refused, and the entry lands when it is sent again', () async {
      writer();
      b.choose([b.grant('Trips')]);
      b.beforeReplace = (_) => b.choose([]);
      final args = {...write, 'entry_id': 'entry-0001'};
      expect(await b.call('write_box', args), changed);
      b.beforeReplace = null;
      b.choose([b.grant('Trips')]);
      final r = await b.call('write_box', args);
      expect(r.text, startsWith('Written'));
      expect('grebe'.allMatches(b.fileOf('Trips', aiPage)), isNotEmpty);
    });

    test('a steward\'s new page and its box: withdrawn in the hold, nothing is written', () async {
      b.steward('Trips', Ids.binderPage, idSteward);
      b.names({'Steward': idSteward});
      b.beforeReplace = (_) => b.choose([]);
      final before = b.fileOf('Trips', Ids.binderPage);
      final files = Directory(b.folder('Trips')).listSync().length;
      for (final (tool, args) in [
        ('create_page', const {'title': 'x'}),
        ('create_box', const {'page_id': Ids.binderPage, 'content': 'grebe'}),
      ]) {
        b.choose([b.grant('Trips')]);
        expect(await b.call(tool, args), changed);
      }
      expect(b.fileOf('Trips', Ids.binderPage), before);
      expect(Directory(b.folder('Trips')).listSync().length, files);
    });

    test('a grant that stays: the write is made', () async {
      writer();
      b.choose([b.grant('Trips')]);
      expect((await b.call('write_box', write)).error, isFalse);
      expect(b.fileOf('Trips', aiPage), contains('grebe'));
      expect(b.log.single.code, idWriterA);
      expect(b.answers.join(), isNot(contains(token(idWriterA))));
    });
  });
}
