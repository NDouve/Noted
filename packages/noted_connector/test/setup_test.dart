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
    expect((a.status, a.header('location')), (303, '/setup#saved'), reason: action);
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
      expect(bench.store.state.connections[id]!.grants, {'b1': (permission: Permission.read, folderId: 'b1/Trips')});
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
      expect(bench.store.state.defaults['b1']!.folderId, 'b1/Trips');
    });

    test('doesn\'t take a copy for a chosen folder whose binder file can\'t be read for now', () async {
      await done('default', {'binder': 'b1', 'permission': 'read'});
      bench.putBinder('b1', 'A copy', folder: 'A copy');
      final file = '${bench.root}/Trips/$binderFileName';
      File(file).renameSync('${bench.root}/Trips/.$binderFileName.icloud');
      expect((await owner.act('default', {'binder': 'b1', 'permission': 'readAndFile'})).status, 400);
      expect((await owner.page()).body, isNot(contains('<h3>A copy</h3>')));
    });

    test('takes no binder while the folders are changing, and changes nothing', () async {
      bench.storage.settled = false;
      for (final (action, fields) in [
        ('default', {'permission': 'read'}),
        ('bind', {'phrase': 'phrase', 'fallback': 'nothing'}),
      ]) {
        final a = await owner.act(action, {'binder': 'b2', ...fields});
        expect(a.status, 400, reason: action);
        expect(a.body, contains('The binder folders are changing just now.'));
      }
      expect({...bench.store.state.defaults.keys, ...bench.store.state.bindings.keys}, isNot(contains('b2')));
    });

    test('shows two folders of one binder as a problem and offers neither, only a phrase; a binder that is gone can be removed', () async {
      await done('default', {'binder': 'b1', 'permission': 'read'});
      await done('default', {'binder': 'b2', 'permission': 'read'});
      bench.binderFolder('Trips').renameSync('${bench.root}/Trips old');
      bench.putBinder('b1', 'Trips', folder: 'Trips copy');
      bench.binderFolder('Taxes').deleteSync(recursive: true);
      final body = (await owner.page()).body;
      expect(
        body,
        contains(
          'Two folders hold this binder, so it can&#39;t be given: Trips copy, Trips old. '
          'Keep one of them in the storage folder, move the other out of it, and load this page again.',
        ),
      );
      expect(body, contains('<h3>Taxes (can&#39;t be read now)</h3>'));
      expect(body, allOf(isNot(contains('value="default"')), contains('value="bind"')));
      expect((await owner.act('default', {'binder': 'b1', 'permission': 'readAndFile'})).status, 400);
      await done('remove', {'binder': 'b2'});
      await done('remove', {'binder': 'b1'});
      expect(bench.store.state.defaults, isEmpty);
    });

    test('a binder that can\'t be read keeps its last name, or has the start of its id when there is none', () async {
      await done('default', {'binder': 'b1', 'permission': 'read'});
      bench.store.change('default', {'binder': '0123456789abcdef', 'folder': '0123456789abcdef/Old', 'permission': 'read'});
      bench.binderFolder('Trips').deleteSync(recursive: true);
      final c = await connected();
      await bench.restart();
      await owner.signIn();
      final body = (await owner.page()).body;
      for (final name in ['Trips', 'Binder 01234567']) {
        expect('<h3>$name (can&#39;t be read now)</h3>'.allMatches(body), hasLength(1));
        expect('>$name (can&#39;t be read now)</label>'.allMatches(body), hasLength(1), reason: 'at the connection ${c.connectionId}');
      }
    });

    test('offers nothing for a binder that isn\'t allowed yet; choosing nothing takes it from new connections only', () async {
      String chosen(String body, String binder) =>
          RegExp('name="action" value="default"><input type="hidden" name="binder" value="$binder">.*?<option value="([a-zA-Z]+)" selected>')
              .firstMatch(body)![1]!;
      final before = (await owner.page()).body;
      expect((chosen(before, 'b1'), chosen(before, 'b2')), ('none', 'none'));
      await done('default', {'binder': 'b1', 'permission': 'read'});
      final body = (await owner.page()).body;
      expect((chosen(body, 'b1'), chosen(body, 'b2')), ('read', 'none'));
      final c = await connected();
      await done('default', {'binder': 'b1', 'permission': 'none'});
      expect(chosen((await owner.page()).body, 'b1'), 'none');
      expect(await trips(c), 'ok', reason: 'a connection keeps what it has');
      expect(await trips(await connected()), 'no_such_page');
      await bench.restart();
      expect(bench.store.state.defaults, isEmpty);
    });

    test('says once that a change was saved, where it was made', () async {
      String? said(String body) => RegExp('(<h[23]>[^<]*</h[23]>)<p class="saved" id="saved" role="status">([^<]*)</p>').firstMatch(body)?[0];
      Future<void> says(String action, Map<String, String> fields, String heading, String text) async {
        await done(action, fields);
        final body = (await owner.page()).body;
        expect(said(body), '$heading<p class="saved" id="saved" role="status">Saved. $text</p>', reason: action);
        expect((await owner.page()).body, isNot(contains('id="saved"')), reason: 'once');
      }

      await says('default', {'binder': 'b1', 'permission': 'read'}, '<h3>Trips</h3>', 'New connections may read.');
      await says(
        'bind',
        {'binder': 'b2', 'phrase': 'p', 'fallback': 'nothing'},
        '<h3>Taxes</h3>',
        'The project phrase is set. Put it in the project&#39;s instructions in the AI app too.',
      );
      await says('unbind', {'binder': 'b2'}, '<h3>Taxes</h3>', 'The binder has no project phrase any more.');
      final id = (await connected()).connectionId;
      await says('label', {'connection': id, 'label': 'Phone'}, '<h3>Phone</h3>', 'It has its new name.');
      await says('grant', {'connection': id, 'binder': 'b2', 'permission': 'read'}, '<h3>Phone</h3>', 'In Taxes it may read.');
      await says('grant', {'connection': id, 'binder': 'b2', 'permission': 'none'}, '<h3>Phone</h3>', 'It doesn&#39;t have the binder any more.');
      await says('remove', {'binder': 'b1'}, '<h3>Trips</h3>', 'No connection has the binder any more.');
      await says('revoke', {'connection': id}, '<h2>Connections</h2>', 'Phone was revoked.');
      const uri = 'https://app.example.com/callback', shown = 'https:&#47;&#47;app.example.com&#47;callback';
      await says('callback', {'uri': uri}, '<h2>Other apps</h2>', 'Apps may use $shown.');
      await says('callback_removed', {'uri': uri}, '<h2>Other apps</h2>', 'Apps may not use $shown any more.');
      // Nothing is said to have been saved when it wasn't.
      expect((await owner.act('unbind', {'binder': 'b1'})).body, isNot(contains('id="saved"')));
    });

    test('choosing nothing where nothing was given says so at the binder, and changes nothing', () async {
      final before = bench.store.state.revision;
      await done('default', {'binder': 'b1', 'permission': 'none'});
      final body = (await owner.page()).body;
      expect(body, contains('<h3>Trips</h3><p class="saved" id="saved" role="status">Nothing was changed: new connections get nothing from this binder.</p>'));
      expect(bench.store.state.revision, before);
    });

    test('says at its field what is wrong with a callback address, and keeps it', () async {
      final a = await owner.act('callback', {'uri': 'http://app.example.com/callback'});
      expect(a.status, 400);
      final problem = RegExp('<p class="notice"[^>]*>').allMatches(a.body).toList();
      expect(problem, hasLength(1), reason: 'not at the top too');
      expect(
        a.body,
        matches(RegExp('<input id="(f[0-9]+)" name="uri"[^>]* value="http:&#47;&#47;app.example.com&#47;callback" aria-invalid="true" aria-describedby="\\1-problem" autofocus><p class="notice" id="\\1-problem"')),
      );
    });

    test('says that filing waits when it was allowed where this version can\'t', () async {
      bench.storage.canFile = false;
      const says = 'may read. Filing to its inbox is allowed too, but this server can&#39;t do that now.';
      await done('default', {'binder': 'b1', 'permission': 'readAndFile'});
      expect((await owner.page()).body, contains('New connections $says'));
      final id = (await connected()).connectionId;
      await done('grant', {'connection': id, 'binder': 'b2', 'permission': 'readAndFile'});
      expect((await owner.page()).body, contains('In Taxes it $says'));
    });

    test('offers to take a binder from all only when a connection has it, and names it plainly', () async {
      await done('default', {'binder': 'b1', 'permission': 'read'});
      expect((await owner.page()).body, isNot(anyOf(contains('Remove from all'), contains('0 connections'))));
      await connected();
      expect((await owner.page()).body, allOf(contains('Remove from all'), contains('1 connection has this binder.')));
      bench.binderFolder('Trips').deleteSync(recursive: true);
      final body = (await owner.page()).body;
      expect(body, contains('>Take Trips away</summary>'));
      expect(body, isNot(contains('be read now) away')));
    });

    test('a binder that is gone and that only new connections would get can be removed', () async {
      await done('default', {'binder': 'b1', 'permission': 'read'});
      bench.binderFolder('Trips').deleteSync(recursive: true);
      final body = (await owner.page()).body;
      expect(body, allOf(contains('>Remove</summary>'), isNot(contains('Remove from all'))));
      await done('remove', {'binder': 'b1'});
    });

    test('puts the text of a step level with its button', () async {
      expect((await owner.page()).body, contains('details .row{align-items:center}'));
    });

    test('takes access away only in a second step that says what stops', () async {
      await done('default', {'binder': 'b1', 'permission': 'read'});
      await done('bind', {'binder': 'b1', 'phrase': 'p', 'fallback': 'readOnly'});
      await done('callback', {'uri': 'https://app.example.com/callback'});
      await connected();
      final body = (await owner.page()).body;
      final steps = [for (final m in RegExp('<details>.*?</details>').allMatches(body)) m[0]!];
      final outside = body.replaceAll(RegExp('<details>.*?</details>'), '');
      final taking = {
        'unbind': 'gets the full access',
        'remove': 'Every connection stops',
        'revoke': 'stops working at once',
        'grant': 'stops reading and filing in Trips at once',
        'callback_removed': 'No app can connect with this address',
      };
      for (final MapEntry(key: action, value: says) in taking.entries) {
        final step = steps.singleWhere((s) => s.contains('name="action" value="$action"'));
        expect(step, allOf(startsWith('<details><summary'), contains(says), contains('<button class="danger"')), reason: action);
        if (action != 'grant') expect(outside, isNot(contains('name="action" value="$action"')), reason: action);
      }
      expect(steps, hasLength(taking.length));
      expect(outside, isNot(contains('value="none">nothing</option></select></div><button aria-label="Change')));
      expect(body, isNot(contains('<details open')));
    });

    test('says in plain words what its terms are, and lets a long value wrap', () async {
      final signIn = (await Browser(bench).get('/setup')).body;
      expect(signIn, contains('The owner key was shown once, where this server was set up'));
      final c = await connected();
      final body = (await owner.page()).body;
      expect(body, contains('A project phrase is a text you make up'));
      expect(body, contains('That is the address the app gets its answer at'));
      expect(body, contains('2026-12-24 10:00 UTC (world time, not your local time)'), reason: c.connectionId);
      expect(body, contains('.row>div{flex:1 1 12rem;min-width:0;overflow-wrap:anywhere}'));
      expect(body, matches(RegExp(r'main\{[^}]*overflow-wrap:anywhere')), reason: 'names, notices and lists too');
      expect(body, contains('a{color:var(--accent)}'));
      expect(body, matches(RegExp(r'select\{[^}]*border-radius:8px')));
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

    test('two connections of one name are told apart at each line and permission, by when they were allowed and the folder', () async {
      await done('storage', {'kind': 'local'});
      await done('default', {'binder': 'b1', 'permission': 'read'});
      final first = await connected();
      // The binder is in another folder for the second one, and the first comes back.
      bench.binderFolder('Trips').renameSync('${bench.root}/Moved');
      bench.now = bench.now.add(const Duration(minutes: 5));
      await done('default', {'binder': 'b1', 'permission': 'read'});
      final second = await connected();
      bench.putBinder('b1', 'Trips');

      const one = 'Claude (allowed 2026-12-24 10:00 UTC)', two = 'Claude (allowed 2026-12-24 10:05 UTC)';
      final body = (await owner.page()).body;
      expect(body, allOf(contains('<li>$one: Trips</li>'), contains('<li>$two: Moved</li>')));
      String card(String name) => body.split('<section class="card">').singleWhere((s) => s.startsWith('<h3>$name</h3>'));
      for (final (name, folder) in [(one, 'Trips'), (two, 'Moved')]) {
        expect(card(name), allOf(contains('>Trips (in the folder $folder)</label>'), contains('aria-label="Change: Trips (in the folder $folder), $name"')));
        expect(card(name), allOf(contains('aria-label="Take Trips away: $name"'), contains('aria-label="Revoke: $name"'), contains('name="label" value="Claude"')));
      }

      // With a name of its own each is as it was.
      await done('label', {'connection': second.connectionId, 'label': 'Phone'});
      final named = (await owner.page()).body;
      expect(named, allOf(contains('<li>Claude: Trips</li>'), contains('<li>Phone: Moved</li>'), contains('<h3>Claude</h3>'), contains('aria-label="Change: Trips, Claude"')));
      expect(named, isNot(anyOf(contains('(allowed'), contains('(in the folder'))));
      expect(first.connectionId, isNot(second.connectionId));
    });

    test('two of one name that were allowed in the same minute are counted', () async {
      await done('storage', {'kind': 'local'});
      for (var i = 0; i < 3; i++) {
        await connected();
      }
      final body = (await owner.page()).body;
      for (final n in ['1 of 3', '2 of 3', '3 of 3']) {
        expect('<h3>Claude (allowed 2026-12-24 10:00 UTC, $n)</h3>'.allMatches(body), hasLength(1));
      }
    });

    test('says that filing isn\'t there when the storage can\'t', () async {
      const says = 'This version can&#39;t file yet.';
      expect((await owner.page()).body, isNot(contains(says)));
      bench.storage.canFile = false;
      expect((await owner.page()).body, contains(says));
    });
  });
}
