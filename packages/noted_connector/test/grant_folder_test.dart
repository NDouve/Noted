// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';

import 'support/bench.dart';

/// Every permission is for the one folder it was given in.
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
    expect((a.status, a.header('location')), (303, '/setup#saved'), reason: '$action $fields');
  }

  Future<Client> connected() async {
    final c = Client(bench);
    await c.connect(owner.browser);
    return c;
  }

  Future<void> restart() async {
    await bench.restart();
    owner = Owner(bench);
    await owner.signIn();
  }

  // What a sync does: the binder [id] is in the folder [to] now, and not in [from].
  void move(String id, String from, String to) {
    bench.binderFolder(from).renameSync('${bench.root}/$to');
    if (!bench.inbox.files.containsKey('$id/$to')) bench.inbox.put('$id/$to', inboxNewFileBytes());
  }

  const nowhere = <String>[];
  var entries = 0;
  // Files an entry of its own: what the AI is told, and the folders that hold it.
  Future<List<Object>> file(Client c, String binder) async {
    final text = 'Entry ${entries++}.';
    final (status, _) = await c.call('file_to_inbox', {'text': text, 'entry_id': 'e$entries', 'binder': binder});
    return [
      status,
      [
        for (final f in bench.inbox.files.entries)
          if (utf8.decode(f.value.bytes).contains(text)) f.key,
      ],
    ];
  }

  Future<String> read(Client c, String page) async => (await c.call('read_page', {'page_id': page})).$1;

  group('a binder moves from Trips to Moved', () {
    late Client first;

    setUp(() async {
      await done('storage', {'kind': 'local'});
      await done('default', {'binder': 'b1', 'permission': 'readAndFile'});
      first = await connected();
      expect(await file(first, 'Trips'), ['filed', ['b1/Trips']]);
      move('b1', 'Trips', 'Moved');
    });

    for (final permission in ['read', 'readAndFile']) {
      test('a new default there ($permission) gives the connection of before nothing there', () async {
        await done('default', {'binder': 'b1', 'permission': permission});
        for (var i = 0; i < 2; i++) {
          expect(await read(first, lisbon), 'ok');
          expect(await file(first, 'Trips'), ['not_filed', nowhere]);
          await restart();
        }
        expect((await file(await connected(), 'Trips'))[0], permission == 'read' ? isNot('filed') : 'filed');
      });
    }

    test('another connection that is allowed there files there, the first one doesn\'t, and a new one gets the old default', () async {
      final second = await connected();
      await done('grant', {'connection': second.connectionId, 'binder': 'b1', 'permission': 'readAndFile'});
      final third = await connected();
      expect(await file(second, 'Trips'), ['filed', ['b1/Moved']]);
      expect([await file(first, 'Trips'), await file(third, 'Trips')], everyElement(['not_filed', nowhere]));
      expect([await read(first, lisbon), await read(third, lisbon)], ['ok', 'ok']);
    });

    test('when it is back, what was allowed there holds again, and what was allowed elsewhere doesn\'t', () async {
      final second = await connected();
      await done('grant', {'connection': second.connectionId, 'binder': 'b1', 'permission': 'readAndFile'});
      await done('default', {'binder': 'b1', 'permission': 'read'});
      move('b1', 'Moved', 'Trips');
      expect(await file(first, 'Trips'), ['filed', ['b1/Trips']]);
      expect(await file(second, 'Trips'), ['not_filed', nowhere]);
      expect(await read(second, lisbon), 'ok');
    });

    test('with a copy in the first folder each connection is served from its own, and a page in both from neither', () async {
      final second = await connected();
      await done('grant', {'connection': second.connectionId, 'binder': 'b1', 'permission': 'readAndFile'});
      const inTrips = 'a000000000000003', inMoved = 'a000000000000004';
      final both = note(lisbon, 'Lisbon', 'The tram is yellow.');
      bench
        ..putBinder('b1', 'Trips', folder: 'Moved', pages: [both, note(inMoved, 'Porto', 'x')])
        ..putBinder('b1', 'Trips', pages: [both, note(inTrips, 'Faro', 'x')]);
      Future<List<String>> reads(Client c) async => [for (final p in [lisbon, inTrips, inMoved]) await read(c, p)];
      expect(await reads(first), ['no_such_page', 'ok', 'no_such_page']);
      expect(await reads(second), ['no_such_page', 'no_such_page', 'ok']);
      expect(await file(first, 'Trips'), ['filed', ['b1/Trips']]);
      expect(await file(second, 'Trips'), ['filed', ['b1/Moved']]);
    });

    test('while each is served from its own folder the setup page says so, takes a phrase, and allows no other connection', () async {
      final second = await connected(), third = await connected();
      await done('grant', {'connection': second.connectionId, 'binder': 'b1', 'permission': 'readAndFile'});
      await done('default', {'binder': 'b1', 'permission': 'none'});
      await done('grant', {'connection': third.connectionId, 'binder': 'b1', 'permission': 'none'});
      await done('label', {'connection': first.connectionId, 'label': 'First'});
      await done('label', {'connection': second.connectionId, 'label': 'Second'});
      bench.putBinder('b1', 'Trips');
      expect([await file(first, 'Trips'), await file(second, 'Trips')], [
        ['filed', ['b1/Trips']],
        ['filed', ['b1/Moved']],
      ]);
      final body = (await owner.page()).body;
      expect(body, isNot(contains('so it can&#39;t be given')));
      expect(body, allOf(contains('Two folders hold this binder: Moved, Trips.'), contains('<li>First: Trips</li>'), contains('<li>Second: Moved</li>')));

      for (final folder in ['b1/Trips', 'b1/Moved']) {
        for (final (action, fields) in [('grant', {'connection': third.connectionId}), ('default', const <String, String>{})]) {
          final a = await owner.act(action, {'binder': 'b1', 'folder': folder, 'permission': 'read', ...fields});
          expect((a.status, a.body.contains('Two folders hold that binder.')), (400, true), reason: '$action $folder');
        }
      }
      expect(body, contains('value="bind"'));
      await done('bind', {'binder': 'b1', 'phrase': 'a phrase', 'fallback': 'nothing'});
      expect(await file(first, 'Trips'), [isNot('filed'), nowhere]);
      expect(await file(second, 'Trips'), [isNot('filed'), nowhere]);
    });

    test('while its default\'s folder can\'t be read, the connection of another folder is still shown, and a phrase can be set', () async {
      final second = await connected();
      await done('grant', {'connection': second.connectionId, 'binder': 'b1', 'permission': 'readAndFile'});
      await done('label', {'connection': second.connectionId, 'label': 'Second'});
      await done('label', {'connection': first.connectionId, 'label': 'First'});
      bench.putBinder('b1', 'Trips');
      const own = '<li>Second: Moved</li>';
      expect((await owner.page()).body, allOf(contains('Another folder holds a copy of this binder: Moved.'), contains(own)));
      File('${bench.root}/Trips/$binderFileName').renameSync('${bench.root}/Trips/.$binderFileName.icloud');
      expect((await file(second, 'Trips'))[0], 'filed');
      final body = (await owner.page()).body;
      expect(body, allOf(contains('<h3>Trips</h3>'), contains('<li>First: nothing now. Allowed in Trips.</li>'), contains(own)));
      expect((await owner.act('default', {'binder': 'b1', 'permission': 'read'})).status, 400);
      await done('bind', {'binder': 'b1', 'phrase': 'a phrase', 'fallback': 'nothing'});
      expect(await file(second, 'Trips'), [isNot('filed'), nowhere]);
    });

    test('taking it away or revoking changes that connection only', () async {
      final second = await connected();
      for (final c in [first, second]) {
        await done('grant', {'connection': c.connectionId, 'binder': 'b1', 'permission': 'readAndFile'});
      }
      await done('grant', {'connection': first.connectionId, 'binder': 'b1', 'permission': 'none'});
      expect([await read(first, lisbon), await read(second, lisbon)], ['no_such_page', 'ok']);
      await done('revoke', {'connection': first.connectionId});
      expect([await read(first, lisbon), (await file(second, 'Trips'))[0]], ['401', 'filed']);
    });

    test('the setup page says at the default and at each connection where it was allowed and where it is', () async {
      const moved = 'Allowed in Trips. Now in Moved. Reading only here.';
      expect(moved.allMatches((await owner.page()).body), hasLength(2));
      await done('grant', {'connection': first.connectionId, 'binder': 'b1', 'permission': 'read'});
      expect(moved.allMatches((await owner.page()).body), hasLength(1));
      await done('default', {'binder': 'b1', 'permission': 'readAndFile'});
      expect((await owner.page()).body, isNot(contains(moved)));
    });

    test('the consent page says so too, and what it gives is for the first folder', () async {
      final page = await owner.browser.get(Client(bench).target());
      expect(page.body, contains('<li>Trips: read. Allowed in Trips. Now in Moved. Reading only here.</li>'));
      expect(page.body, isNot(contains('file to its inbox')));
      expect(await file(await connected(), 'Trips'), ['not_filed', nowhere]);
    });
  });

  group('what the owner sees and what is saved are the same folder:', () {
    setUp(() => done('storage', {'kind': 'local'}));

    for (final action in ['default', 'grant']) {
      test('a binder that moved after the page was shown isn\'t allowed ($action)', () async {
        final c = await connected();
        final page = await owner.page();
        move('b1', 'Trips', 'Moved');
        final a = await owner.browser.post('/setup', {
          'csrf': page.field('csrf'), 'revision': page.field('revision'), 'action': action, //
          'binder': 'b1', 'folder': 'b1/Trips', 'permission': 'readAndFile',
          if (action == 'grant') 'connection': c.connectionId,
        });
        expect(a.status, 409);
        expect(a.body, contains('The binder is in another folder now, so nothing was changed.'));
        expect(await read(await connected(), lisbon), 'no_such_page');
        expect(await read(c, lisbon), 'no_such_page');
      });
    }

    test('a form without the folder saves nothing', () async {
      final page = await owner.page();
      final a = await owner.browser.post('/setup', {
        'csrf': page.field('csrf'), 'revision': page.field('revision'), 'action': 'default', 'binder': 'b1', 'permission': 'read', //
      });
      expect((a.status, bench.store.state.defaults.length), (409, 0));
    });

    test('another binder is offered to a connection by its folder', () async {
      final c = await connected();
      final page = await owner.page();
      expect(page.body, contains('<option value="b2&#47;Taxes">Taxes</option>'));
      final a = await owner.browser.post('/setup', {
        'csrf': page.field('csrf'), 'revision': page.field('revision'), 'action': 'grant', //
        'connection': c.connectionId, 'folder': 'b2/Taxes', 'permission': 'read',
      });
      expect(a.status, 303);
      expect([await read(c, form), await read(c, lisbon)], ['ok', 'no_such_page']);
    });
  });

  // Random orders of what the owner, a sync and the AIs do, against a model with
  // nothing in it but each connection's own last permission.
  for (final (seed, always) in [(1, false), (2, false), (3, false), (4, true), (Random().nextInt(1 << 30), false)]) {
    test('seed $seed${always ? ', a restart after every step' : ''}: no connection has more, or less, than its own permission', () async {
      final random = Random(seed);
      T any<T>(List<T> of) => of[random.nextInt(of.length)];
      const folders = ['Trips', 'Taxes', 'Third', 'Fourth'], pages = {'b1': lisbon, 'b2': form}, names = {'b1': 'Trips', 'b2': 'Taxes'};
      final at = {'b1': 'Trips', 'b2': 'Taxes'};
      final defaults = <String, (String, String)>{};
      final live = <Client, Map<String, (String, String)>>{};
      final revoked = <Client>[];
      final did = <String>[];
      await done('storage', {'kind': 'local'});

      Future<void> connect() async => live[await connected()] = {...defaults};
      await connect();
      await connect();
      for (var step = 0; step < 40; step++) {
        final binder = any(['b1', 'b2']);
        var permission = any(['none', 'read', 'readAndFile', 'readAndFile']);
        void set(Map<String, (String, String)> of) => permission == 'none' ? of.remove(binder) : of[binder] = (permission, at[binder]!);
        final c = any(live.keys.toList());
        switch (random.nextInt(always ? 9 : 10)) {
          case 0 || 1 || 2:
            // There is nothing to take away.
            if (!live[c]!.containsKey(binder) && permission == 'none') permission = 'read';
            did.add('grant ${live.keys.toList().indexOf(c)} $binder $permission');
            await done('grant', {'connection': c.connectionId, 'binder': binder, 'permission': permission});
            set(live[c]!);
          case 3 || 4:
            did.add('default $binder $permission');
            await done('default', {'binder': binder, 'permission': permission});
            set(defaults);
          case 5 || 6 || 7:
            final to = any([
              for (final f in folders)
                if (!at.containsValue(f)) f,
            ]);
            did.add('move $binder to $to');
            move(binder, at[binder]!, to);
            at[binder] = to;
          case 8:
            did.add('revoke ${live.keys.toList().indexOf(c)}, connect');
            await done('revoke', {'connection': c.connectionId});
            live.remove(c);
            revoked.add(c);
            await connect();
          case _:
            did.add('restart');
            await restart();
        }
        if (always) await restart();

        final why = 'seed $seed: ${did.join('; ')}';
        for (final MapEntry(key: c, value: has) in live.entries) {
          for (final b in pages.keys) {
            expect(await read(c, pages[b]!), has.containsKey(b) ? 'ok' : 'no_such_page', reason: 'read $b. $why');
            final [status, landed] = await file(c, names[b]!);
            final may = has[b] == ('readAndFile', at[b]!);
            expect([status == 'filed', landed], [may, may ? ['$b/${at[b]}'] : nowhere], reason: 'file $b: $status. $why');
          }
        }
        if (revoked.isNotEmpty) expect(await read(revoked.last, lisbon), '401', reason: why);
      }
    });
  }

  test('the store keeps no folder but that of each permission', () async {
    await done('storage', {'kind': 'local'});
    await done('default', {'binder': 'b1', 'permission': 'read'});
    await restart();
    final state = File('${bench.dataPath}/state.v1.jsonl').readAsStringSync();
    expect(state, contains('"defaults":{"b1":{"permission":"read","folder":"b1/Trips"}}'));
    expect(state, isNot(contains('"folders"')));
  });
}
