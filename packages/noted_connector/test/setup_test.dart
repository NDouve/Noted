// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_mcp/noted_mcp.dart';

import 'support/bench.dart';
import 'support/faulty_files.dart';

void main() {
  late Bench bench;
  late Owner owner;
  setUp(() async {
    bench = await Bench.start();
    owner = Owner(bench);
    await owner.signIn();
  });
  tearDown(() => bench.dispose());

  Future<void> done(String action, [Map<String, String> fields = const {}]) async {
    final a = await owner.act(action, fields);
    expect((a.status, a.header('location')), (303, '/setup'), reason: action);
  }

  Future<Client> connected() async {
    final c = Client(bench);
    await c.connect(owner.browser);
    return c;
  }

  Future<String> trips(Client c, [String? phrase]) async => (await c.call('read_page', {'page_id': lisbon, 'project_key': ?phrase})).$1;

  test('signing in needs the owner key and the form this browser was given', () async {
    final browser = Browser(bench);
    final page = await browser.get('/setup');
    expect(page.body, isNot(contains('Trips')));
    Map<String, String> form(String csrf, String key) => {'csrf': csrf, 'action': 'login', 'owner_key': key};
    expect((await browser.post('/setup', form(page.field('csrf'), 'wrong'))).status, 403);
    expect((await browser.post('/setup', form('x', bench.ownerKey))).status, 403);
    expect((await Browser(bench).post('/setup', form(page.field('csrf'), bench.ownerKey))).status, 403, reason: 'another browser');
    expect((await browser.get('/setup')).body, contains('name="owner_key"'));
    expect((await browser.post('/setup', form(page.field('csrf'), bench.ownerKey))).status, 303);
    expect((await browser.get('/setup')).body, isNot(contains('name="owner_key"')));
  });

  test('from an empty setup to an AI that reads and files', () async {
    expect((await owner.page()).body, isNot(contains('Trips')), reason: 'the storage comes first');
    expect((await owner.act('default', {'binder': 'b1', 'permission': 'read'})).status, 400);
    await done('storage', {'kind': 'local'});
    final page = await owner.page();
    expect(page.body, allOf(contains('Trips'), contains('Taxes'), contains('None yet.')));
    await done('default', {'binder': 'b1', 'permission': 'readAndFile'});
    final c = await connected();
    expect(await trips(c), 'ok');
    expect((await c.call('file_to_inbox', {'text': 'x', 'entry_id': 'e'})).$1, 'filed');
    expect((await owner.page()).body, allOf(contains('Claude'), contains('client.example.com'), contains('Signed in')));
  });

  group('on a live connection', () {
    late Client c;
    late String id;
    setUp(() async {
      await done('storage', {'kind': 'local'});
      await done('default', {'binder': 'b1', 'permission': 'read'});
      c = await connected();
      id = c.connectionId;
      expect(await trips(c), 'ok');
    });

    test('storage, default and callback leave it as it is', () async {
      await done('storage', {'kind': 'local'});
      await done('default', {'binder': 'b2', 'permission': 'readAndFile'});
      await done('default', {'binder': 'b1', 'permission': 'readAndFile'});
      await done('callback', {'uri': 'https://app.example.com/callback'});
      await done('callback_removed', {'uri': 'https://app.example.com/callback'});
      expect(bench.store.state.connections[id]!.grants, {'b1': Permission.read});
      expect(await trips(c), 'ok');
      expect((await c.call('read_page', {'page_id': form})).$1, 'no_such_page');
      expect((await c.call('file_to_inbox', {'text': 'x', 'entry_id': 'e'})).$1, 'no_filing_access');
    });

    test('grant gives more, less and nothing, from the next call', () async {
      await done('grant', {'connection': id, 'binder': 'b2', 'permission': 'read'});
      expect((await c.call('read_page', {'page_id': form})).$1, 'ok');
      await done('grant', {'connection': id, 'binder': 'b1', 'permission': 'readAndFile'});
      expect((await c.call('file_to_inbox', {'text': 'x', 'entry_id': 'e', 'binder': 'Trips'})).$1, 'filed');
      await done('grant', {'connection': id, 'binder': 'b1', 'permission': 'read'});
      expect((await c.call('file_to_inbox', {'text': 'x', 'entry_id': 'f', 'binder': 'Trips'})).$1, 'read_only');
      await done('grant', {'connection': id, 'binder': 'b1', 'permission': 'none'});
      expect(await trips(c), 'no_such_page');
      expect((await c.call('read_page', {'page_id': form})).$1, 'ok');
    });

    test('label renames it and it goes on', () async {
      await done('label', {'connection': id, 'label': ' Phone\u202e '});
      expect(bench.store.state.connections[id]!.label, 'Phone');
      expect((await owner.page()).body, contains('<h3>Phone</h3>'));
      expect(await trips(c), 'ok');
      expect((await owner.act('label', {'connection': id, 'label': '\u200b'})).status, 400);
    });

    test('bind asks for the phrase from the next call, unbind no more', () async {
      await done('bind', {'binder': 'b1', 'phrase': ' our phrase ', 'fallback': 'nothing'});
      expect(await trips(c), 'no_such_page');
      expect(await trips(c, 'our phrase'), 'ok');
      expect(await trips(c, 'other'), 'no_such_page');
      await done('bind', {'binder': 'b1', 'phrase': 'new phrase', 'fallback': 'readOnly'});
      expect(await trips(c), 'ok');
      await done('unbind', {'binder': 'b1'});
      expect(await trips(c), 'ok');
      // Where only the phrase gave anything, and where it gave more.
      await done('bind', {'binder': 'b1', 'phrase': 'last phrase', 'fallback': 'nothing'});
      expect(await trips(c), 'no_such_page');
      await done('unbind', {'binder': 'b1'});
      expect(await trips(c), 'ok');
      await done('grant', {'connection': id, 'binder': 'b1', 'permission': 'readAndFile'});
      await done('bind', {'binder': 'b1', 'phrase': 'last phrase', 'fallback': 'readOnly'});
      expect((await c.call('file_to_inbox', {'text': 'x', 'entry_id': 'e'})).$1, 'no_filing_access');
      await done('unbind', {'binder': 'b1'});
      expect((await c.call('file_to_inbox', {'text': 'x', 'entry_id': 'e'})).$1, 'filed');
    });

    test('remove takes the binder from it and from new connections', () async {
      await done('remove', {'binder': 'b1'});
      expect(await trips(c), 'no_such_page');
      expect(await trips(await connected()), 'no_such_page');
    });

    test('revoke ends it at once, and leaves the others', () async {
      final other = await connected();
      await done('revoke', {'connection': id});
      expect(await trips(c), '401');
      expect((await c.renew()).status, 400);
      expect(await trips(other), 'ok');
      expect((await owner.act('revoke', {'connection': id})).status, 400);
    });
  });

  group('no change is made', () {
    late List<(String, Map<String, String>)> actions;
    setUp(() async {
      await done('storage', {'kind': 'local'});
      await done('default', {'binder': 'b1', 'permission': 'read'});
      await done('callback', {'uri': 'https://old.example.com/callback'});
      await done('bind', {'binder': 'b2', 'phrase': 'p', 'fallback': 'nothing'});
      final id = (await connected()).connectionId;
      actions = [
        ('storage', {'kind': 'local'}),
        ('default', {'binder': 'b2', 'permission': 'read'}),
        ('remove', {'binder': 'b1'}),
        ('bind', {'binder': 'b1', 'phrase': 'p', 'fallback': 'nothing'}),
        ('unbind', {'binder': 'b2'}),
        ('label', {'connection': id, 'label': 'x'}),
        ('grant', {'connection': id, 'binder': 'b2', 'permission': 'read'}),
        ('revoke', {'connection': id}),
        ('callback', {'uri': 'https://new.example.com/callback'}),
        ('callback_removed', {'uri': 'https://old.example.com/callback'}),
      ];
    });
    Future<void> refused(int status, Future<Answer> Function(String action, Map<String, String> fields) send) async {
      final before = filesOf(bench.dataPath);
      for (final (action, fields) in actions) {
        expect((await send(action, fields)).status, status, reason: action);
        expect(filesOf(bench.dataPath), before, reason: action);
      }
    }

    test('without the page\'s value, with one used before, or with another browser\'s', () async {
      final other = Owner(bench);
      await other.signIn();
      final page = await owner.page();
      final used = page.field('csrf');
      expect((await owner.browser.post('/setup', {'csrf': used, 'revision': page.field('revision'), 'action': 'none'})).status, 400);
      await refused(403, (a, f) => owner.act(a, f, {'csrf': ''}));
      await refused(403, (a, f) => owner.act(a, f, {'csrf': used}));
      await refused(403, (a, f) async => owner.act(a, f, {'csrf': (await other.page()).field('csrf')}));
    });

    test('from another site, or without being signed in', () async {
      await refused(403, (a, f) async {
        final p = await owner.page();
        final fields = {'csrf': p.field('csrf'), 'revision': p.field('revision'), 'action': a, ...f};
        expect((await owner.browser.post('/setup', fields, headers: {'origin': null})).status, 403);
        return owner.browser.post('/setup', fields, headers: {'origin': 'https://evil.example.com'});
      });
      await refused(403, (a, f) async {
        final p = await owner.page();
        return Browser(bench).post('/setup', {'csrf': p.field('csrf'), 'revision': p.field('revision'), 'action': a, ...f});
      });
    });

    test('from a page that is out of date: 409 with the settings as they are', () async {
      final old = (await owner.page()).field('revision');
      bench.store.change('callback', {'uri': 'https://third.example.com/callback'});
      await refused(409, (a, f) => owner.act(a, f, {'revision': old}));
    });

    test('for values that aren\'t there', () async {
      for (final (action, fields) in [
        ('storage', {'kind': 'other'}),
        ('default', {'binder': 'b1', 'permission': 'all'}),
        ('default', {'binder': 'unknown', 'permission': 'read'}),
        ('grant', {'connection': 'unknown', 'binder': 'b1', 'permission': 'read'}),
        ('grant', {'connection': actions[5].$2['connection']!, 'binder': 'unknown', 'permission': 'read'}),
        ('bind', {'binder': 'b1', 'phrase': '  ', 'fallback': 'nothing'}),
        ('bind', {'binder': 'b1', 'phrase': 'p', 'fallback': 'all'}),
        ('bind', {'binder': 'unknown', 'phrase': 'p', 'fallback': 'nothing'}),
        ('callback', {'uri': 'http://app.example.com/callback'}),
        ('callback', {'uri': 'https://user@app.example.com/callback'}),
        ('remove', {'binder': 'b2x'}),
        ('replace_owner', <String, String>{}),
      ]) {
        final before = filesOf(bench.dataPath);
        expect((await owner.act(action, fields)).status, 400, reason: '$action $fields');
        expect(filesOf(bench.dataPath), before);
      }
    });

    test('when the settings change, or the session ends, while a phrase is worked out', () async {
      for (final meanwhile in ['change', 'session']) {
        final asked = Completer<void>(), go = Completer<void>();
        bench.derive = (phrase, salt) async {
          asked.complete();
          await go.future;
          return Bench.quickKey(phrase, salt);
        };
        final sent = owner.act('bind', {'binder': 'b1', 'phrase': 'slow $meanwhile', 'fallback': 'nothing'});
        await asked.future;
        if (meanwhile == 'change') {
          bench.store.change('callback', {'uri': 'https://third.example.com/callback'});
        } else {
          bench.now = bench.now.add(const Duration(minutes: 31));
        }
        go.complete();
        expect((await sent).status, meanwhile == 'change' ? 409 : 403);
        expect(bench.store.state.bindings.keys, ['b2']);
      }
    });

    test('when the disk is full: 503, and nothing is served until a start', () async {
      bench.files.failAt = (operation) => operation.startsWith('append state');
      expect((await owner.act('remove', {'binder': 'b1'})).status, 503);
      bench.files.failAt = null;
      expect((await owner.page()).status, 503);
      await bench.restart();
      expect(bench.store.state.defaults.keys, ['b1']);
    });
  });

  group('the page', () {
    setUp(() => done('storage', {'kind': 'local'}));

    test('says when AIs would see nothing in a binder', () async {
      const says = 'All pages are Guarded, so AIs see nothing in this binder.';
      expect((await owner.page()).body, isNot(contains(says)));
      bench.putBinder(
        'b2',
        'Taxes',
        access: AiAccess.guarded,
        pages: [note(form, 'Form 12', 'x', ai: 'open')],
      );
      final body = (await owner.page()).body;
      expect(says.allMatches(body), hasLength(1));
      expect(body.indexOf(says), greaterThan(0));
    });

    test('names the folder that is read, not a copy of it, and changes keep to that folder', () async {
      await done('default', {'binder': 'b1', 'permission': 'read'});
      bench.putBinder('b1', 'A copy', folder: 'A copy');
      final body = (await owner.page()).body;
      expect(body, allOf(contains('<h3>Trips</h3>'), isNot(contains('<h3>A copy</h3>'))));
      expect(body, contains('Another folder holds a copy of this binder: A copy. Pages that are in both are given to no AI.'));
      await done('default', {'binder': 'b1', 'permission': 'readAndFile'});
      expect(bench.store.state.folders['b1'], 'b1/Trips');
    });

    test('doesn\'t take a copy for a chosen folder whose binder file can\'t be read for now', () async {
      await done('default', {'binder': 'b1', 'permission': 'read'});
      bench.putBinder('b1', 'A copy', folder: 'A copy');
      final file = '${bench.root}/Trips/$binderFileName';
      File(file).renameSync('${bench.root}/Trips/.$binderFileName.icloud');
      expect((await owner.act('default', {'binder': 'b1', 'permission': 'readAndFile'})).status, 400);
      expect((await owner.page()).body, isNot(contains('<h3>A copy</h3>')));
    });

    test('shows two folders of one binder as a problem and offers neither; a binder that is gone can be removed', () async {
      await done('default', {'binder': 'b1', 'permission': 'read'});
      await done('default', {'binder': 'b2', 'permission': 'read'});
      bench.binderFolder('Trips').renameSync('${bench.root}/Trips old');
      bench.putBinder('b1', 'Trips', folder: 'Trips copy');
      bench.binderFolder('Taxes').deleteSync(recursive: true);
      final body = (await owner.page()).body;
      expect(body, contains('Two folders hold this binder, so it can&#39;t be given: Trips copy, Trips old.'));
      expect(body, contains('A binder that can&#39;t be read now (Taxes)'));
      expect(body, isNot(anyOf(contains('value="default"'), contains('value="bind"'))));
      expect((await owner.act('default', {'binder': 'b1', 'permission': 'readAndFile'})).status, 400);
      await done('remove', {'binder': 'b2'});
      await done('remove', {'binder': 'b1'});
      expect(bench.store.state.defaults, isEmpty);
    });

    test('shows names as text, and no key, phrase, hash or token', () async {
      const markup = '"><script>x</script>';
      bench.putBinder('b1', markup, folder: 'Trips');
      await done('default', {'binder': 'b1', 'permission': 'read'});
      await done('bind', {'binder': 'b1', 'phrase': 'SENTINEL', 'fallback': 'readOnly'});
      final c = await connected();
      await done('label', {'connection': c.connectionId, 'label': markup});
      final a = await owner.page();
      expect(a.body, isNot(contains('<script')));
      expect(a.body, contains('&lt;script&gt;'));
      final state = bench.store.state;
      for (final secret in [
        bench.ownerKey, 'SENTINEL', c.access!, c.refresh!, state.ownerHash, state.salt, state.bindings['b1']!.hash, //
        state.registrationKey, state.connections.values.single.refresh!,
      ]) {
        expect(a.body.contains(secret), isFalse);
      }
      expect(a.header('content-security-policy'), allOf(contains("form-action 'self';"), contains("default-src 'none'")));
      expect(a.header('cache-control'), contains('no-store'));
    });

    test('says that filing isn\'t there yet when the storage can\'t', () async {
      const says = 'This version can&#39;t file to an inbox yet';
      expect((await owner.page()).body, isNot(contains(says)));
      bench.storage.canFile = false;
      expect((await owner.page()).body, contains(says.replaceAll('&#39;', "'")));
    });
  });
}
