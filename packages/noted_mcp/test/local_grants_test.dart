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
import 'running_lock.dart';

// The binders the user chose for the AI apps on this computer: what a call
// without a code reads, what a project binding takes away, and that all of it is
// looked at again before the answer leaves.
void main() {
  late LocalBench b;
  setUp(() => b = LocalBench());

  const tripsOpen = {Ids.binderPage, aiPage, linkPage};
  final elsewhere = {...openIds}..remove(Ids.binderPage);

  group('a chosen binder, without a code', () {
    test('its Privileged pages are read by every read tool, its Guarded one by none', () async {
      b.choose([b.grant('Trips')]);
      expect(await b.listed(), {...openIds, ...tripsOpen, Ids.binderPriv});
      expect((await b.call('read_page', {'page_id': Ids.binderPriv})).text, contains('zebra binder privileged'));
      expect((await b.call('read_box', {'box_id': 'n11'})).text, contains('zebra binder privileged'));
      expect((await b.call('read_box', {'box_id': 'n11', 'page_id': Ids.binderPriv})).text, contains('zebra binder privileged'));
      expect((await b.call('search', {'query': '"zebra binder privileged"'})).text, contains(Ids.binderPriv));
      final guarded = await b.call('read_page', {'page_id': Ids.binderGuarded});
      expect(guarded.text, noSuchPage(Ids.binderGuarded));
      expect((await b.call('read_box', {'box_id': 'n19'})).error, isTrue);
      expect((await b.call('search', {'query': 'guarded'})).text, isNot(contains(Ids.binderGuarded)));
      expect((await b.call('list_binder')).text, isNot(contains(Ids.binderGuarded)));
    });

    test('each Privileged read is in the log as one with the Reader code; a read of an Open page is not', () async {
      b.choose([b.grant('Trips')]);
      await b.call('read_page', {'page_id': Ids.binderPage});
      await b.call('read_box', {'box_id': 'n10'});
      expect(b.log, isEmpty);
      await b.call('read_page', {'page_id': Ids.binderPriv});
      await b.call('list_pages');
      expect([for (final e in b.log) (e.code, e.op, e.result)], [(idTrips, 'read_page', 'ok'), (idTrips, 'list_pages', 'ok')]);
    });

    test('a range of no form is refused before its Reader code is asked: nothing in the log', () async {
      b.choose([b.grant('Trips')]);
      for (final range in refusedRanges) {
        final r = await b.call('read_box', {'box_id': 'n11', 'page_id': Ids.binderPriv, 'range': range});
        expect(r, (text: refusedRangeText, error: true), reason: range);
      }
      expect(b.log, isEmpty);
    });

    test('list_binder gives id, title, parent, order and binder of the visible pages, of every chosen binder', () async {
      b.choose([b.grant('Trips'), b.grant('Taxes')]);
      final r = await b.call('list_binder');
      expect(r.error, isFalse);
      final pages = ((jsonDecode(r.text) as Map)['pages'] as List).cast<Map<String, Object?>>();
      expect({for (final p in pages) p['id']}, {...tripsOpen, Ids.binderPriv, Ids.privBinderPage});
      expect(pages.singleWhere((p) => p['id'] == Ids.privBinderPage), {
        'id': Ids.privBinderPage,
        'title': 'Tax page',
        'parent': null,
        'order': 0,
        'binder': 'Taxes',
      });
    });

    test('a locked and a Guarded binder give nothing, chosen or not', () async {
      b.choose([b.grant('Bare'), b.grant('Vault')]);
      expect(await b.listed(), {...openIds, ...tripsOpen});
      for (final id in [Ids.guardedBinderPage, Ids.locked]) {
        expect((await b.call('read_page', {'page_id': id})).text, noSuchPage(id));
      }
    });
  });

  test('a binder that was not chosen answers every tool exactly as one that is not there', () async {
    b.choose([b.grant('Trips')]);
    final there = await b.everyTool(page: Ids.privBinderPage, box: 'n20', aiBox: 'aiU', word: 'taxes', binder: 'Taxes');
    b.unlist('Taxes');
    expect(await b.everyTool(page: Ids.privBinderPage, box: 'n20', aiBox: 'aiU', word: 'taxes', binder: 'Taxes'), there);
    expect('$there', isNot(contains('Tax page')));
    // What makes it a guard: chosen, most of them say something else.
    b.list(b.folder('Taxes'));
    b.choose([b.grant('Trips'), b.grant('Taxes')]);
    final chosen = await b.everyTool(page: Ids.privBinderPage, box: 'n20', aiBox: 'aiU', word: 'taxes', binder: 'Taxes');
    expect([for (final k in there.keys) if (chosen[k] != there[k]) k.split(' ').first], [
      'list_pages',
      'read_page',
      'read_page', // the page that links to it
      'read_box',
      'read_box',
      'search',
      'search',
      'list_binder',
      'file_to_inbox', // it may only be read
    ]);
  });

  group('no grants at all, as before there were any', () {
    late Map<String, ({String text, bool error})> before;
    Future<Map<String, ({String text, bool error})>> all() => b.everyTool(page: Ids.binderPriv, box: 'n11', aiBox: 'aiT');

    setUp(() async {
      before = await all();
      expect(before.entries.firstWhere((e) => e.key.startsWith('list_binder')).value.text, noCodeText('The steward tools'));
      b.choose([b.grant('Trips')]);
      expect(await all(), isNot(before));
    });

    String text() => b.grantsFile.readAsStringSync();
    final damage = <String, void Function()>{
      'the file is gone': () => b.grantsFile.deleteSync(),
      'the file is damaged': () => b.grantsFile.writeAsStringSync(text().replaceFirst('"salt"', '"slat"')),
      'the file is cut short': () => b.grantsFile.writeAsStringSync(text().substring(0, text().length - 9)),
      'the file is not text': () => b.grantsFile.writeAsBytesSync([0xff, 0xfe, 0x00]),
      'the file is of a newer format': () => b.grantsFile.writeAsStringSync(text().replaceFirst('"format": 1', '"format": 2')),
      'a key is there twice': () => b.grantsFile.writeAsStringSync(text().replaceFirst('"format": 1', '"format": 1, "format": 1')),
      'a folder is where the file was': () {
        b.grantsFile.deleteSync();
        Directory(b.grantsFile.path).createSync();
      },
      'another folder is at the chosen path': () {
        final old = Directory(b.folder('Trips')).renameSync('${b.root.path}/aside');
        final now = Directory(b.folder('Trips'))..createSync();
        for (final f in old.listSync().whereType<File>()) {
          f.copySync('${now.path}/${f.uri.pathSegments.last}');
        }
      },
      'the identity is of another folder': () => b.choose([b.grant('Trips', identity: 'other')]),
      'the grant is for another binder': () {
        final g = b.grant('Trips');
        b.choose([
          LocalGrant(binderId: 'other', folderId: g.folderId, identity: g.identity, permission: g.permission, readerAlias: g.readerAlias),
        ]);
      },
    };
    for (final MapEntry(key: name, value: change) in damage.entries) {
      test(name, () async {
        change();
        expect(await all(), before);
      });
    }

    test('the file can not be read', () async {
      final lock = await RunningLock.holdFile(b.grantsFile.path);
      expect((await b.call('read_page', {'page_id': Ids.binderPriv})).text, noSuchPage(Ids.binderPriv));
      await lock.release();
      expect((await b.call('read_page', {'page_id': Ids.binderPriv})).error, isFalse);
    }, skip: Platform.isWindows ? false : 'locks are mandatory on Windows only');
  });

  test('a grant inside a binder means nothing', () async {
    b.choose([b.grant('Trips')]);
    b.grantsFile.copySync('${b.folder('Trips')}/$localGrantsFileName');
    b.grantsFile.copySync('${b.data.path}/$localGrantsFileName');
    b.grantsFile.deleteSync();
    expect(await b.listed(), {...openIds, ...tripsOpen});
  });

  test('the chosen binder is in two registered places: its pages are refused as without a grant', () async {
    final copy = Directory('${b.root.path}/Copy')..createSync();
    for (final f in Directory(b.folder('Trips')).listSync().whereType<File>()) {
      f.copySync('${copy.path}/${f.uri.pathSegments.last}');
    }
    b.list(copy.path);
    final before = [await b.call('read_page', {'page_id': Ids.binderPriv}), await b.call('list_pages'), await b.call('search', {'query': 'zebra'})];
    b.choose([b.grant('Trips')]);
    expect([await b.call('read_page', {'page_id': Ids.binderPriv}), await b.call('list_pages'), await b.call('search', {'query': 'zebra'})], before);
  });

  group('the Reader code is no good: the Open pages are left', () {
    AiCode reader({DateTime? expires, DateTime? revoked, bool approved = true, String role = 'reader', String? binder}) =>
        codeOf(idTrips, AiCodeTarget.binder(binder ?? b.idOf('Trips')), expires: expires, revoked: revoked, approved: approved, role: role);
    final cases = <String, void Function()>{
      'its name is gone': () => b.names({}),
      'the code is gone': () => b.codes(readers: []),
      'revoked': () => b.codes(readers: [reader(revoked: DateTime.utc(2026, 2))]),
      'expired': () => b.codes(readers: [reader(expires: DateTime.utc(2026, 2))]),
      'not approved': () => b.codes(readers: [reader(approved: false)]),
      'of another role': () => b.codes(readers: [reader(role: 'other')]),
      'for another binder': () => b.codes(readers: [reader(binder: b.idOf('Bare'))]),
    };
    for (final MapEntry(key: name, value: change) in cases.entries) {
      test(name, () async {
        b.choose([b.grant('Trips')]);
        expect(await b.listed(), contains(Ids.binderPriv));
        change();
        expect(await b.listed(), {...openIds, ...tripsOpen});
        expect((await b.call('read_page', {'page_id': Ids.binderPriv})).text, noSuchPage(Ids.binderPriv));
        expect((await b.call('list_binder')).text, isNot(contains(Ids.binderPriv)));
        expect((await b.call('read_page', {'page_id': Ids.binderPage})).error, isFalse);
      });
    }
  });

  group('Noted runs', () {
    test('it is asked with the Reader code, and what it grants in the binder is read', () async {
      b.choose([b.grant('Trips')]);
      // It grants a page of another binder too: that stays unread.
      final f = await b.run((_) => const AiLinkResponse.granted(AiLinkPagesGrant(pages: [Ids.binderPriv, Ids.privBinderPage])).encode());
      expect(await b.listed(), {...openIds, ...tripsOpen, Ids.binderPriv});
      expect((f.requests.single as AiLinkAccess).code, token(idTrips));
      expect(utf8.decode(f.received), isNot(contains(b.trips)));
      expect(b.log, isEmpty, reason: 'the app logs it');
    });

    test('it refuses the code: the Open pages, whatever the saved file says', () async {
      b.choose([b.grant('Trips')]);
      await b.run((_) => AiLinkResponse.error(AiLinkCode.badCode).encode());
      expect(await b.listed(), {...openIds, ...tripsOpen});
    });

    test('it does not answer: what a call with a code gets, not a shorter list', () async {
      b.choose([b.grant('Trips')]);
      await b.run((_) => null);
      final coded = await b.call('list_pages', {'code': token(idTrips)});
      expect(coded.error, isTrue);
      expect(await b.call('list_pages'), coded);
      expect(await b.call('list_binder'), coded);
      // An Open page needs no answer.
      expect((await b.call('read_page', {'page_id': Ids.binderPage})).error, isFalse);
    });

    test('only its lock is there: busy, as a call with a code', () async {
      b.choose([b.grant('Trips')]);
      final lock = await RunningLock.hold(b.data);
      final coded = await b.call('read_page', {'page_id': Ids.binderPriv, 'code': token(idTrips)});
      expect(coded.error, isTrue);
      expect(await b.call('read_page', {'page_id': Ids.binderPriv}), coded);
      await lock.release();
    });
  });

  test('a call with a code or a name is answered as without grants, in a chosen and an unchosen binder', () async {
    b.names({b.trips: idTrips, 'Taxes code': idTaxes});
    Future<List<Object>> all() async => [
      for (final (auth, page, box, ai) in [
        ({'code': token(idTrips)}, Ids.binderPriv, 'n11', 'aiT'),
        ({'code_alias': 'Taxes code'}, Ids.privBinderPage, 'n20', 'aiU'),
        ({'code_alias': 'No such name'}, Ids.binderPriv, 'n11', 'aiT'),
      ])
        await b.everyTool(page: page, box: box, aiBox: ai, auth: auth),
    ];
    final before = await all();
    b.choose([b.grant('Trips')]);
    expect(await all(), before);
  });

  group('a bound binder', () {
    Map<String, Object?> key(String? phrase) => {'project_key': ?phrase};
    Future<Map<String, ({String text, bool error})>> all(Map<String, Object?> auth) =>
        b.everyTool(page: Ids.binderPriv, box: 'n11', aiBox: 'aiT', auth: auth);

    setUp(() => b.codes(
      more: [codeOf(idWriterA, const AiCodeTarget.box('aiT', page: aiPage), role: 'writer')],
      boxes: {
        'aiT': {'closedWrites': true, 'writerPermission': 'append'},
      },
    ));

    test('fallback nothing: without its phrase it is not there, for every tool, with a code too', () async {
      b.choose([b.grant('Trips', fallback: LocalGrantFallback.nothing), b.grant('Taxes')]);
      final auths = [
        const <String, Object?>{},
        {'code': token(idTrips)},
        {'code': token(idWriterA)},
      ];
      final none = [for (final a in auths) await all(a)];
      final wrong = [for (final a in auths) await all({...a, 'project_key': 'quiet harbour 42'})];
      expect(wrong, none);
      expect(none.toString(), allOf(isNot(contains('Binder page')), isNot(contains('Trip helper')), isNot(contains('Trip links')), isNot(contains('Trips')), isNot(contains('heron from T'))));
      expect(none[2].entries.firstWhere((e) => e.key.startsWith('write_box')).value.error, isTrue);
      expect(b.fileOf('Trips', aiPage), contains('heron from T'));
      // As if its folder weren't listed.
      b.unlist('Trips');
      expect(await all(const {}), none.first);
    });

    test('fallback nothing: the phrase opens it', () async {
      b.choose([b.grant('Trips', fallback: LocalGrantFallback.nothing)]);
      expect(await b.listed(), elsewhere);
      expect(await b.listed(key(phrase)), {...openIds, ...tripsOpen, Ids.binderPriv});
      expect(await b.listed(key('  ')), elsewhere);
      final w = await b.call('write_box', {'box_id': 'aiT', 'mode': 'append', 'content': 'grebe', 'code': token(idWriterA), 'project_key': phrase});
      expect(w.error, isFalse, reason: w.text);
      expect(b.fileOf('Trips', aiPage), contains('grebe'));
    });

    test('fallback readOnly: read without the phrase, changed only with it', () async {
      b.choose([b.grant('Trips', fallback: LocalGrantFallback.readOnly)]);
      expect(await b.listed(), {...openIds, ...tripsOpen, Ids.binderPriv});
      final before = b.fileOf('Trips', aiPage);
      final write = {'box_id': 'aiT', 'mode': 'append', 'content': 'grebe', 'code': token(idWriterA)};
      for (final k in [null, 'quiet harbour 42']) {
        final r = await b.call('write_box', {...write, ...key(k)});
        expect((r.text, r.error), (projectReadOnlyText, true));
      }
      expect(b.fileOf('Trips', aiPage), before);
      final open = await b.call('write_box', {...write, ...key(phrase)});
      expect(open.error, isFalse, reason: open.text);
      expect(b.fileOf('Trips', aiPage), contains('grebe'));
    });

    test('fallback readOnly: who has no key of the code is not told the binder is read-only', () async {
      b.choose([b.grant('Trips', fallback: LocalGrantFallback.readOnly)]);
      final wrong = 'noted_${idWriterA}_${'z' * 43}';
      Future<Object> write(String code) => b.call('write_box', {'box_id': 'aiT', 'mode': 'append', 'content': 'x', 'code': code});
      expect(await write(wrong), await write('noted_33000000000000ff_${'z' * 43}'));
    });

    test('the restriction stays when the folder at the path was replaced', () async {
      b.choose([b.grant('Trips', fallback: LocalGrantFallback.nothing, identity: 'other')]);
      expect(await b.listed(), elsewhere);
      expect(await b.listed(key(phrase)), {...openIds, ...tripsOpen}, reason: 'as one that was not chosen');
    });

    test('a phrase is derived once, only when a binder is bound, and only text is one', () async {
      b.choose([b.grant('Trips')]);
      await b.listed(key(phrase));
      expect(b.derived, 0);
      b.choose([b.grant('Trips', fallback: LocalGrantFallback.nothing)]);
      await b.listed();
      expect(b.derived, 0);
      for (var i = 0; i < 3; i++) {
        await b.listed(key(phrase));
      }
      expect(b.derived, 1);
      final bad = await b.call('list_pages', {'project_key': 7});
      expect((bad.text, bad.error), ('project_key must be text.', true));
    });

    test('every tool lists project_key', () async {
      final tools = (await (await b.connect()).listTools()).tools;
      for (final t in tools) {
        expect(t.inputSchema.properties, contains('project_key'), reason: t.name);
      }
    });
  });

  group('looked at again before the answer leaves', () {
    final changes = <String, void Function()>{
      'the grant is taken back': () => b.choose([]),
      'the file is gone': () => b.grantsFile.deleteSync(),
      'the name is gone': () => b.names({}),
      'the code is revoked': () => b.codes(readers: []),
      'the folder is another one': () {
        final old = Directory(b.folder('Trips')).renameSync('${b.root.path}/aside');
        final now = Directory(b.folder('Trips'))..createSync();
        for (final f in old.listSync().whereType<File>()) {
          f.copySync('${now.path}/${f.uri.pathSegments.last}');
        }
      },
    };
    for (final MapEntry(key: name, value: change) in changes.entries) {
      test('$name during a read: the answer has none of the Privileged pages', () async {
        b.choose([b.grant('Trips')]);
        await b.connect();
        final tries = <int>[];
        b.server.local.beforeCheck = (n) async {
          tries.add(n);
          if (n > 0) return;
          expect(b.log, isNotEmpty, reason: 'logged first');
          change();
        };
        expect((await b.call('read_page', {'page_id': Ids.binderPriv})).text, noSuchPage(Ids.binderPriv));
        expect(tries, [0, 1]);
      });
    }

    // The binder is chosen from one read of its file and its pages come from the
    // next: between them its Reader code is asked for.
    final edits = <String, Map<String, Object?> Function(Map<String, Object?>)>{
      'locked': (j) => {...j, 'locked': true},
      'another binder': (j) => {...j, 'binderId': 'zz000000000000000000000000'},
    };
    for (final MapEntry(key: name, value: edit) in edits.entries) {
      for (final (howLong, back) in [('for good', false), ('for a moment', true)]) {
        test('the binder file is replaced $howLong while its Reader is asked, $name: not one answer of both', () async {
          b.choose([b.grant('Trips')]);
          await b.connect();
          final file = File('${b.folder('Trips')}/$binderFileName');
          final whole = file.readAsStringSync();
          var asked = 0;
          await b.run((r) {
            if (asked++ == 0) file.writeAsStringSync(jsonEncode(edit(jsonDecode(whole) as Map<String, Object?>)));
            return const AiLinkResponse.granted(AiLinkPagesGrant(pages: [Ids.binderPriv])).encode();
          });
          final tries = <int>[];
          b.server.local.beforeCheck = (n) async {
            tries.add(n);
            if (back) file.writeAsStringSync(whole);
          };
          final r = await b.call('read_page', {'page_id': Ids.binderPriv});
          expect(r.text, back ? contains('zebra binder privileged') : noSuchPage(Ids.binderPriv));
          expect(tries, [0, 1]);
        });
      }
    }

    test('a binder is bound during a read: the answer is the bound one', () async {
      b.choose([b.grant('Trips')]);
      await b.connect();
      b.server.local.beforeCheck = (n) async {
        if (n == 0) b.choose([b.grant('Trips', fallback: LocalGrantFallback.nothing)]);
      };
      expect(await b.listed(), elsewhere);
    });

    test('changed under every try: answered without grants, and a binding still holds', () async {
      b.choose([b.grant('Taxes'), b.grant('Trips', fallback: LocalGrantFallback.nothing)]);
      await b.connect();
      final tries = <int>[];
      b.server.local.beforeCheck = (n) async {
        tries.add(n);
        b.choose([b.grant('Taxes'), b.grant('Trips', fallback: LocalGrantFallback.nothing)]);
      };
      expect(await b.listed(), elsewhere);
      expect(tries, [0, 1, 2]);
    });

    test('a binder is bound read-only before a write: nothing is changed', () async {
      b.codes(
        more: [codeOf(idWriterA, const AiCodeTarget.box('aiT', page: aiPage), role: 'writer')],
        boxes: {
          'aiT': {'closedWrites': true, 'writerPermission': 'append'},
        },
      );
      b.choose([b.grant('Trips')]);
      await b.connect();
      final before = b.fileOf('Trips', aiPage);
      b.server.local.beforeCheck = (n) async {
        if (n == 0) b.choose([b.grant('Trips', fallback: LocalGrantFallback.readOnly)]);
      };
      final r = await b.call('write_box', {'box_id': 'aiT', 'mode': 'append', 'content': 'x', 'code': token(idWriterA)});
      expect(r.text, projectReadOnlyText);
      expect(b.fileOf('Trips', aiPage), before);
    });
  });

  test('no phrase, code or name is in an answer or the log', () async {
    b.choose([b.grant('Trips', fallback: LocalGrantFallback.readOnly), b.grant('Taxes', fallback: LocalGrantFallback.nothing)]);
    for (final auth in [
      const <String, Object?>{},
      {'project_key': phrase},
      {'project_key': 'quiet harbour 42'},
      {'project_key': phrase, 'code_alias': b.trips},
      {'project_key': phrase, 'code': token(idTaxes)},
    ]) {
      await b.everyTool(page: Ids.binderPriv, box: 'n11', aiBox: 'aiT', auth: auth);
    }
    expect(b.log, isNotEmpty);
    final secrets = [phrase, 'quiet harbour 42', b.trips, b.taxes_, token(idTrips).split('_').last];
    for (final s in secrets) {
      expect(b.rawLog, isNot(contains(s)));
      expect(b.answers.join('\n'), isNot(contains(s)));
    }
  });
}
