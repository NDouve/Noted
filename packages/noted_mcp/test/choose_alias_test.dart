// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_mcp/noted_mcp.dart';

import 'closed_test.dart' show codeOf, token;
import 'fixture.dart';
import 'local_bench.dart';

// A call that needs a code and has none: which of the saved names it means, in
// a binder the user chose.
void main() {
  late LocalBench b;
  setUp(() => b = LocalBench());

  AiCode writer(String id, {String box = 'aiT', String page = aiPage, bool approved = true, DateTime? expires, DateTime? revoked}) =>
      codeOf(id, AiCodeTarget.box(box, page: page), role: 'writer', approved: approved, expires: expires, revoked: revoked);

  Map<String, Object?> allow(List<String> boxes, [String permission = 'append']) => {
    for (final x in boxes) x: {'closedWrites': true, 'writerPermission': permission},
  };

  Map<String, Object?> write([String box = 'aiT', String mode = 'append']) => {'box_id': box, 'mode': mode, 'content': 'grebe'};

  final noCode = noCodeText('write_box');

  ({String text, bool error}) chooseOf(List<String> names) => (
    text: const JsonEncoder.withIndent('  ').convert({'status': 'choose_alias', 'aliases': names}),
    error: true,
  );

  group('write_box', () {
    test('no name fits: the answer of today', () async {
      final today = await b.call('write_box', write());
      expect(today.text, contains(noCode));
      b.choose([b.grant('Trips')]);
      expect(await b.call('write_box', write()), today);
    });

    test('one name fits: it is used, as if it had been given', () async {
      b.codes(more: [writer(idWriterA)], boxes: allow(['aiT']));
      b.names({b.trips: idTrips, 'Helper': idWriterA});
      final today = await b.call('write_box', write());
      expect(today.text, contains(noCode), reason: 'no binder is chosen');
      b.choose([b.grant('Trips')]);
      final r = await b.call('write_box', write());
      expect(r.error, isFalse, reason: r.text);
      expect(b.fileOf('Trips', aiPage), contains('grebe'));
      expect([for (final e in b.log) (e.code, e.op, e.result)], [(idWriterA, 'write_box', 'ok')]);
      expect(r.text, isNot(contains('Helper')));
    });

    test('one name fits and Noted runs: the app gets its code and decides', () async {
      b.codes(more: [writer(idWriterA)], boxes: allow(['aiT']));
      b.names({'Helper': idWriterA});
      b.choose([b.grant('Trips')]);
      final before = b.fileOf('Trips', aiPage);
      final f = await b.run((_) => const AiLinkResponse.written(box: 'aiT').encode());
      expect((await b.call('write_box', write())).error, isFalse);
      expect((f.requests.single as AiLinkWriteBox).code, token(idWriterA));
      expect(b.fileOf('Trips', aiPage), before);
    });

    test('several fit: their names, sorted, and nothing is written', () async {
      b.codes(more: [writer(idWriterA), writer(idWriterB)], boxes: allow(['aiT']));
      b.names({b.trips: idTrips, 'Second': idWriterB, 'First': idWriterA});
      b.choose([b.grant('Trips')]);
      final before = b.fileOf('Trips', aiPage);
      expect(await b.call('write_box', write()), chooseOf(['First', 'Second']));
      expect(b.fileOf('Trips', aiPage), before);
      expect(b.log, isEmpty);
      final named = await b.call('write_box', {...write(), 'code_alias': 'Second'});
      expect(named.error, isFalse, reason: named.text);
      expect(b.log.single.code, idWriterB);
    });

    test('a name or a code that was given and is wrong is never replaced', () async {
      b.codes(more: [writer(idWriterA)], boxes: allow(['aiT']));
      b.names({'Helper': idWriterA});
      final wrong = [
        {...write(), 'code_alias': 'Nobody'},
        {...write(), 'code': token('33000000000000ff')},
        {...write(), 'code': 'nonsense'},
      ];
      final before = b.fileOf('Trips', aiPage);
      final today = [for (final w in wrong) await b.call('write_box', w)];
      b.choose([b.grant('Trips')]);
      expect([for (final w in wrong) await b.call('write_box', w)], today);
      expect(today.every((r) => r.error), isTrue);
      expect(b.fileOf('Trips', aiPage), before);
    });

    test('not offered: a code that is revoked, expired, not approved, for another box or allowed less', () async {
      b.names({'Helper': idWriterA});
      b.choose([b.grant('Trips')]);
      Future<void> none(AiCode code, {Map<String, Object?>? boxes, String mode = 'append'}) async {
        b.codes(more: [code], boxes: boxes ?? allow(['aiT', 'aiA']));
        expect((await b.call('write_box', write('aiT', mode))).text, contains(noCode));
      }

      await none(writer(idWriterA, revoked: DateTime.utc(2026, 2)));
      await none(writer(idWriterA, expires: DateTime.utc(2026, 2)));
      await none(writer(idWriterA, approved: false));
      await none(writer(idWriterA, box: 'aiA', page: Ids.aiOpen));
      await none(codeOf(idWriterA, const AiCodeTarget.box('aiT', page: aiPage)));
      await none(writer(idWriterA), mode: 'replace');
      expect(b.log, isEmpty, reason: 'a name that was only looked at made no call');
      b.codes(more: [writer(idWriterA)], boxes: allow(['aiT'], 'full'));
      expect((await b.call('write_box', write('aiT', 'replace'))).text, isNot(contains(noCode)));
    });

    test('a Guarded target, one in a binder that was not chosen and one that is not there answer the same', () async {
      b.codes(
        more: [writer(idWriterA, box: 'aiX', page: Ids.binderGuarded), writer(idWriterB, box: 'aiU', page: Ids.privBinderPage)],
        boxes: allow(['aiX', 'aiU']),
      );
      b.names({'Guarded': idWriterA, 'Taxes helper': idWriterB});
      b.choose([b.grant('Trips')]);
      final gone = await b.call('write_box', write('nowhere'));
      expect(gone.text, contains(noCode));
      expect(await b.call('write_box', write('aiX')), gone);
      expect(await b.call('write_box', write('aiU')), gone);
      b.choose([b.grant('Trips'), b.grant('Taxes')]);
      expect((await b.call('write_box', write('aiU'))).error, isFalse);
    });

    test('a bound binder: nothing is offered without its phrase', () async {
      b.codes(more: [writer(idWriterA)], boxes: allow(['aiT']));
      b.names({'Helper': idWriterA});
      for (final fallback in LocalGrantFallback.values) {
        b.choose([b.grant('Trips', fallback: fallback)]);
        expect((await b.call('write_box', write())).text, contains(noCode));
        expect((await b.call('write_box', {...write(), 'project_key': 'no'})).text, contains(noCode));
      }
      expect((await b.call('write_box', {...write(), 'project_key': phrase})).error, isFalse);
    });

    test('the grant is taken back just before the write: nothing is written', () async {
      b.codes(more: [writer(idWriterA)], boxes: allow(['aiT']));
      b.names({'Helper': idWriterA});
      b.choose([b.grant('Trips')]);
      await b.connect();
      final before = b.fileOf('Trips', aiPage);
      b.server.local.beforeCheck = (n) async {
        if (n == 0) b.choose([]);
      };
      expect((await b.call('write_box', write())).text, contains(noCode));
      expect(b.fileOf('Trips', aiPage), before);
    });
  });

  test('describe_code and merge_requests: setup\'s own names are never offered, a Reader code of the user is', () async {
    final today = [await b.call('describe_code'), await b.call('merge_requests')];
    expect(today.every((r) => r.error), isTrue);
    b.choose([b.grant('Trips')]);
    expect([await b.call('describe_code'), await b.call('merge_requests')], today);
    // One in the grants is setup's, whatever its form.
    final g = b.grant('Trips');
    b.names({'Plain': idTrips});
    b.choose([LocalGrant(binderId: g.binderId, folderId: g.folderId, identity: g.identity, permission: g.permission, readerAlias: 'Plain')]);
    expect(await b.call('describe_code'), today.first);
    b.choose([g]);
    // A name setup makes, of a binder no longer among the grants, is known by its form.
    b.names({localReaderAlias('33000000000000a9'): idTrips});
    expect(await b.call('describe_code'), today.first);
    b.names({b.trips: idTrips, 'Mine': idTrips});
    final f = await b.run((_) => const AiLinkResponse.merges([]).encode());
    expect((await b.call('merge_requests')).error, isFalse);
    expect((f.requests.single as AiLinkMergeRequests).code, token(idTrips));
    b.names({'Mine': idTrips, 'Yours': idTrips});
    expect(await b.call('merge_requests'), chooseOf(['Mine', 'Yours']));
    expect(await b.call('describe_code'), chooseOf(['Mine', 'Yours']));
  });

  test('describe_code: an Organize name is never offered, and one that is given is sent', () async {
    b.steward('Trips', Ids.binderPage, idSteward);
    b.choose([b.grant('Trips')]);
    const organize = AiLinkResponse.described(kind: 'binder', id: 'b', role: 'organize');
    final f = await b.run((_) => organize.encode());
    b.names({'Mine': idTrips, 'Steward': idSteward});
    expect((await b.call('describe_code')).error, isFalse);
    expect((f.requests.single as AiLinkDescribeCode).code, token(idTrips));
    f.lines.clear();
    b.names({'Steward': idSteward});
    expect((await b.call('describe_code')).text, contains(badCodeText));
    expect(f.requests, isEmpty);
    // The server passes on what the app says of one that is given.
    final given = await b.call('describe_code', {'code_alias': 'Steward'});
    expect(jsonDecode(given.text), {'kind': 'binder', 'id': 'b', 'role': 'organize', 'expires': null});
    expect((f.requests.single as AiLinkDescribeCode).code, token(idSteward));
  });

  group('the steward tools', () {
    test('one Organize name fits: its page is written; list_binder with it is the answer of today', () async {
      b.steward('Trips', Ids.binderPage, idSteward);
      b.names({b.trips: idTrips, 'Steward': idSteward});
      final today = await b.call('list_binder', {'code_alias': 'Steward'});
      expect(today.error, isFalse, reason: today.text);
      final args = {'page_id': Ids.binderPage, 'content': 'grebe'};
      final none = await b.call('create_box', args);
      expect(none.text, contains(noCodeText('The steward tools')));
      b.choose([b.grant('Trips')]);
      expect(await b.call('list_binder', {'code_alias': 'Steward'}), today);
      // A page it can't see is the page that isn't there.
      for (final page in [Ids.binderGuarded, Ids.privBinderPage, 'nowhere']) {
        expect(await b.call('create_box', {...args, 'page_id': page}), none);
      }
      final r = await b.call('create_box', args);
      expect(r.error, isFalse, reason: r.text);
      expect(b.fileOf('Trips', Ids.binderPage), contains('grebe'));
      b.names({'Steward': idSteward, 'Another': idSteward});
      expect(await b.call('steward_info'), chooseOf(['Another', 'Steward']));
    });

    test('a box id on several pages, given without the page: no name is used, as when none fits', () async {
      b.steward('Trips', Ids.binderPage, idSteward);
      b.names({'Steward': idSteward});
      b.choose([b.grant('Trips')]);
      final args = {'entry_id': 'e1', 'status': 'filed', 'box_id': 'n10'};
      final one = await b.call('update_inbox_entry', args);
      expect(one.text, isNot(contains(noCodeText('The steward tools'))));
      File('${b.folder('Trips')}/d300000000000003.canvas').writeAsStringSync(
        writePage(page('d300000000000003', 'Twin', nodes: [box('n10', 'noted.note', simpleNote('the twin'), const Bounds(0, 0, 100, 40))])),
      );
      expect((await b.call('update_inbox_entry', args)).text, noCodeText('The steward tools'));
      expect((await b.call('update_inbox_entry', {...args, 'page_id': Ids.binderPage})).text, isNot(contains(noCodeText('The steward tools'))));
    });

    test('a code of a binder that was not chosen is not offered', () async {
      b.steward('Taxes', Ids.privBinderPage, idSteward);
      b.names({'Steward': idSteward});
      b.choose([b.grant('Trips')]);
      expect((await b.call('steward_info')).text, contains(noCodeText('The steward tools')));
      b.choose([b.grant('Taxes')]);
      expect((await b.call('steward_info')).error, isFalse);
    });

    test('a bound read-only binder: the steward reads and changes nothing', () async {
      b.steward('Trips', Ids.binderPage, idSteward);
      b.names({'Steward': idSteward});
      b.choose([b.grant('Trips', fallback: LocalGrantFallback.readOnly)]);
      final before = b.fileOf('Trips', Ids.binderPage);
      final args = {'page_id': Ids.binderPage, 'content': 'grebe', 'code_alias': 'Steward'};
      expect((await b.call('steward_info', {'code_alias': 'Steward'})).error, isFalse);
      expect(await b.call('create_box', args), (text: projectReadOnlyText, error: true));
      expect(await b.call('create_page', {'title': 'x', 'code_alias': 'Steward'}), (text: projectReadOnlyText, error: true));
      expect(b.fileOf('Trips', Ids.binderPage), before);
      expect((await b.call('create_box', {...args, 'project_key': phrase})).error, isFalse);
    });
  });
}
