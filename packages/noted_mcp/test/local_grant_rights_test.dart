// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_mcp/noted_mcp.dart';

import 'closed_test.dart' show codeOf, token;
import 'fixture.dart';
import 'local_bench.dart';

// What a grant reaches: a folder that was renamed, what an answer links to, a box
// id that is there twice, codes that can't be read, a box that isn't allowed and
// arguments no code could use.
void main() {
  late LocalBench b;
  setUp(() => b = LocalBench());

  AiCode writer(String id, {String box = 'aiT', String page = aiPage}) => codeOf(id, AiCodeTarget.box(box, page: page), role: 'writer');
  const small = Bounds(0, 0, 100, 40);

  // Saves [p] in [binder], a new page or an existing one.
  void save(String binder, NotedPage p) => File('${b.folder(binder)}/${p.id}.canvas').writeAsStringSync(writePage(p));
  NotedPage saved(String binder, String id) => readPage(b.fileOf(binder, id));

  group('a chosen folder that is elsewhere', () {
    String rename(String to) {
      final path = '${b.root.path}${Platform.pathSeparator}$to';
      b.choose([b.grant('Trips')]);
      Directory(b.folder('Trips')).renameSync(path);
      b.unlist('Trips');
      b.list(path);
      return path;
    }

    test('another name in the same folder: still read', () async {
      rename('Journeys');
      expect(await b.listed(), contains(Ids.binderPriv));
      expect((await b.call('read_page', {'page_id': Ids.binderPriv})).text, contains('zebra binder privileged'));
      expect((await b.call('list_binder')).text, contains(Ids.binderPriv));
    });

    test('in another folder: not read', () async {
      Directory('${b.root.path}/deeper').createSync();
      rename('deeper${Platform.pathSeparator}Trips');
      expect(await b.listed(), isNot(contains(Ids.binderPriv)));
    });

    test('another folder with the new name: not read', () async {
      final path = rename('Journeys');
      final aside = Directory(path).renameSync('${b.root.path}/aside');
      Directory(path).createSync();
      for (final f in aside.listSync().whereType<File>()) {
        f.copySync('$path/${f.uri.pathSegments.last}');
      }
      expect(await b.listed(), isNot(contains(Ids.binderPriv)));
    });

    test('renamed during a read: read again under the new name', () async {
      b.choose([b.grant('Trips')]);
      await b.connect();
      final tries = <int>[];
      b.server.local.beforeCheck = (n) async {
        tries.add(n);
        if (n == 0) rename('Journeys');
      };
      expect(await b.listed(), contains(Ids.binderPriv));
      expect(tries, [0, 1]);
    });
  });

  group('what an answer links to', () {
    const toTaxes = 'noted:page/${Ids.privBinderPage}';

    test('an Open page and its box link to a Privileged page of a chosen binder', () async {
      b.choose([b.grant('Trips')]);
      expect((await b.call('read_page', {'page_id': linkPage})).text, isNot(contains(toTaxes)));
      expect(b.log, isEmpty, reason: 'nothing of Trips was needed');
      b.choose([b.grant('Trips'), b.grant('Taxes')]);
      expect((await b.call('read_page', {'page_id': linkPage})).text, contains(toTaxes));
      expect((await b.call('read_box', {'box_id': 'lnk'})).text, contains(toTaxes));
      expect([for (final e in b.log) (e.code, e.op, e.result)], [(idTaxes, 'read_page', 'ok'), (idTaxes, 'read_page', 'ok')]);
    });

    test('a Privileged page to one of another chosen binder', () async {
      final p = saved('Trips', Ids.binderPriv);
      save('Trips', p.insertNode(box('l2', 'noted.note', richNote(linkedOff: Ids.privBinderPage, linkedOn: Ids.binderPage), small)));
      b.choose([b.grant('Trips')]);
      expect((await b.call('read_page', {'page_id': Ids.binderPriv})).text, isNot(contains(toTaxes)));
      b.choose([b.grant('Trips'), b.grant('Taxes')]);
      expect((await b.call('read_page', {'page_id': Ids.binderPriv})).text, contains(toTaxes));
    });

    test('a link to a Guarded page, or with a refused code, stays text', () async {
      save(
        'Trips',
        page(linkPage, 'Trip links', nodes: [box('lnk', 'noted.note', richNote(linkedOff: Ids.binderGuarded, linkedOn: Ids.binderPage), small)]),
      );
      b.choose([b.grant('Trips'), b.grant('Taxes')]);
      expect((await b.call('read_page', {'page_id': linkPage})).text, isNot(contains(Ids.binderGuarded)));
      expect(b.log, isEmpty);
    });

    test('the code behind it is refused: the page is read, without the link', () async {
      b.codes(readers: [codeOf(idTrips, AiCodeTarget.binder(b.idOf('Trips')))]);
      b.choose([b.grant('Trips'), b.grant('Taxes')]);
      final r = await b.call('read_page', {'page_id': linkPage});
      expect(r.error, isFalse);
      expect(r.text, isNot(contains(toTaxes)));
    });

    // The page linked to is Privileged in Taxes; Noted answers for Trips only.
    Future<void> taxesUnanswered() async {
      b.choose([b.grant('Trips'), b.grant('Taxes')]);
      final trips = [Ids.binderPage, Ids.binderPriv, aiPage, linkPage];
      await b.run((r) => r.code == token(idTrips) ? AiLinkResponse.granted(AiLinkPagesGrant(pages: trips)).encode() : null);
    }

    for (final (tool, args) in [
      ('read_page', {'page_id': linkPage}),
      ('read_box', {'box_id': 'lnk'}),
      ('search', {'query': 'zebra'}),
      ('list_pages', <String, Object?>{}),
      ('list_binder', <String, Object?>{}),
    ]) {
      test('$tool: Noted runs and does not answer for the page behind it: busy, as with its code', () async {
        await taxesUnanswered();
        final coded = await b.call('read_page', {'page_id': Ids.privBinderPage, 'code': token(idTaxes)});
        expect(coded.error, isTrue);
        expect(await b.call(tool, args), coded);
      });
    }

    test('read_page of a sealed box, whose source has its title there: busy too', () async {
      final sealed = box('s1', 'noted.note', richNote(linkedOff: Ids.binderPage, linkedOn: Ids.binderPage), small)
          .withSeal(BoxSeal(rev: 'r', at: 1, by: 'steward', source: const BoxSealSource(page: Ids.privBinderPage, box: null, title: 'Tax')));
      save('Trips', page(linkPage, 'Trip links', nodes: [sealed]));
      await taxesUnanswered();
      final coded = await b.call('read_page', {'page_id': Ids.privBinderPage, 'code': token(idTaxes)});
      expect(await b.call('read_page', {'page_id': linkPage}), coded);
    });

    test('Noted runs and refuses the code behind it: the page is read, without the link', () async {
      b.choose([b.grant('Trips'), b.grant('Taxes')]);
      await b.run((_) => AiLinkResponse.error(AiLinkCode.badCode).encode());
      final r = await b.call('read_page', {'page_id': linkPage});
      expect((r.error, r.text.contains(toTaxes)), (false, false));
    });
    test('the grant behind it is taken back during the read: the link is gone', () async {
      b.choose([b.grant('Taxes')]);
      await b.connect();
      b.server.local.beforeCheck = (n) async {
        if (n == 0) b.choose([]);
      };
      expect((await b.call('read_page', {'page_id': linkPage})).text, isNot(contains(toTaxes)));
    });
  });

  group('a box id on more than one page', () {
    Map<String, Object?> write() => {'box_id': 'aiT', 'mode': 'append', 'content': 'grebe'};
    const other = 'd300000000000003';

    void setUpWriter() {
      b.codes(more: [writer(idWriterA)], boxes: {'aiT': {'closedWrites': true, 'writerPermission': 'append'}});
      b.names({'Helper': idWriterA});
      b.choose([b.grant('Trips')]);
    }

    void second(String ai) =>
        save('Trips', page(other, 'Twin', ai: ai, nodes: [box('aiT', aiBoxTypeId, aiBoxData('the twin'), small)]));

    test('write_box: no name is used, as when none fits', () async {
      setUpWriter();
      for (final ai in ['open', 'privileged']) {
        second(ai);
        final r = await b.call('write_box', write());
        expect((r.text, r.error), (noCodeText('write_box'), true));
      }
      expect(b.fileOf('Trips', aiPage), isNot(contains('grebe')));
    });

    test('its folder is listed on its own too: one page, so the name is used', () async {
      setUpWriter();
      b.steward('Trips', Ids.binderPage, idSteward);
      for (final id in [aiPage, Ids.binderPage]) {
        final p = saved('Trips', id);
        save('Trips', p.withMeta(PageMeta.tryRead(p.meta.fields.set(aiAccessKey, RawJson.encode('open')))!));
      }
      b.listAlone(b.folder('Trips'));
      final library = await NotedLibrary.load(b.data);
      expect(library.pages.where((p) => p.id == aiPage), hasLength(2), reason: 'the control');
      expect((await b.call('write_box', write())).text, startsWith('Written'));
      // A steward's box, named without its page.
      b.names({'Steward': idSteward});
      final r = await b.call('update_inbox_entry', {'entry_id': 'e1', 'status': 'filed', 'box_id': 'n10'});
      expect(r.text, isNot(noCodeText('update_inbox_entry')));
    });
    test('write_box: a page the call can not see does not count', () async {
      setUpWriter();
      second('guarded');
      expect((await b.call('write_box', write())).error, isFalse);
    });
  });

  group('the saved codes can not be read', () {
    void damage() => File('${b.data.path}/ai-access.json').writeAsStringSync('{');

    test('a call with a code beside a bound binder is told so, as without a binding', () async {
      final args = {'page_id': Ids.binderPriv, 'code': token(idTrips)};
      damage();
      final today = await b.call('read_page', args);
      expect(today.text, storeUnreadableText);
      b.choose([b.grant('Taxes', fallback: LocalGrantFallback.nothing)]);
      expect(await b.call('read_page', args), today);
      expect((await b.call('write_box', {'box_id': 'aiT', 'mode': 'append', 'content': 'x', 'code': token(idWriterA)})).text, storeUnreadableText);
    });

    test('the same while Noted runs: not a bad code', () async {
      b.choose([b.grant('Taxes', fallback: LocalGrantFallback.nothing)]);
      damage();
      await b.run((r) => AiLinkResponse.error(r.code == token(idTrips) ? AiLinkCode.busy : AiLinkCode.badCode).encode());
      expect((await b.call('read_page', {'page_id': Ids.binderPriv, 'code': token(idTrips)})).text, storeUnreadableText);
    });

    test('a call that would need one of the saved names is told so', () async {
      b.names({'Helper': idWriterA});
      b.choose([b.grant('Trips')]);
      damage();
      expect((await b.call('write_box', {'box_id': 'aiT', 'mode': 'append', 'content': 'x'})).text, storeUnreadableText);
    });
  });

  group('an AI box its page does not allow is never decoded', () {
    late List<String> decoded;
    late ClosedAccess access;
    late NotedLibrary library;

    Future<void> open({required bool allowed}) async {
      final p = saved('Trips', aiPage);
      save('Trips', p.withMeta(p.meta.withBoxType(aiBoxTypeId, allowed)));
      decoded = [];
      library = await NotedLibrary.load(b.data);
      access = ClosedAccess(
        b.data,
        quiet: true,
        decode: (r) {
          decoded.add(r.text);
          return r.decode();
        },
      );
    }

    Iterable<String> ofBox() => decoded.where((d) => d.contains('heron from T'));
    setUp(() => b.codes(more: [writer(idWriterA)], boxes: {'aiT': {'closedWrites': true, 'writerPermission': 'append'}}));

    for (final MapEntry(key: name, value: look) in <String, Future<Object?> Function()>{
      'where a code belongs': () => access.homesOf(idWriterB, library),
      'whether a saved name fits': () => access.probe(token(idWriterA), 'write_box', library),
      'whether a key is known': () => access.holdsKey(token(idWriterB), 'write_box', library),
    }.entries) {
      test(name, () async {
        await open(allowed: true);
        await look();
        expect(ofBox(), isNotEmpty, reason: 'the control');
        await open(allowed: false);
        await look();
        expect(ofBox(), isEmpty);
      });
    }

    test('its saved name does not fit; its code still belongs to the binder', () async {
      await open(allowed: false);
      expect(await access.probe(token(idWriterA), 'write_box', library), isNull);
      expect(await access.homesOf(idWriterA, library), hasLength(1));
    });
  });

  group('arguments no code could use are refused before a grant counts', () {
    final cases = <String, (String, Map<String, Object?>)>{
      'search': ('search', {'query': '  '}),
      'write_box, box_id': ('write_box', {'box_id': '', 'mode': 'append', 'content': 'x'}),
      'write_box, expect_revision': ('write_box', {'box_id': 'aiT', 'mode': 'replace', 'content': 'x', 'expect_revision': 'no'}),
      'write_box, entry_id': ('write_box', {'box_id': 'aiT', 'mode': 'append', 'content': 'x', 'entry_id': 'a b'}),
      'write_box, entry_id with replace': ('write_box', {'box_id': 'aiT', 'mode': 'replace', 'content': 'x', 'entry_id': 'a'}),
      'propose_merge': ('propose_merge', {'request_id': ' ', 'content': 'x'}),
      'create_box, type': ('create_box', {'page_id': aiPage, 'type': 'map'}),
      'create_box, an AI box with content': ('create_box', {'page_id': aiPage, 'type': 'ai', 'content': 'x'}),
      'create_box, label': ('create_box', {'page_id': aiPage, 'content': 'x', 'label': 'no'}),
      'edit_box, label': ('edit_box', {'page_id': aiPage, 'box_id': 'aiT', 'label': 'no'}),
    };
    for (final MapEntry(key: name, value: (tool, args)) in cases.entries) {
      test(name, () async {
        final today = await b.call(tool, {...args, 'code': token(idTrips)});
        expect(today.error, isTrue);
        // A binding would say read-only, and several names would be offered.
        b.names({'First': idTrips, 'Second': idTrips});
        b.choose([b.grant('Trips', fallback: LocalGrantFallback.readOnly)]);
        expect(await b.call(tool, {...args, 'code': token(idTrips)}), today);
        expect(await b.call(tool, args), today);
        expect(await b.call(tool, {...args, 'project_key': phrase}), today);
        expect(b.derived, 0, reason: 'no grant was looked at');
        final malformed = await b.call(tool, {...args, 'code': 'nonsense'});
        b.grantsFile.deleteSync();
        expect(malformed, await b.call(tool, {...args, 'code': 'nonsense'}));
      });
    }
  });
}
