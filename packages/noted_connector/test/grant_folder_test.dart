// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';

import 'support/drive_bench.dart';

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

  // The consent page a new connection would show.
  Future<String> consent() async => (await owner.browser.get(Client(bench).target())).body;

  const kept = ' Filing to its inbox stays allowed in Trips: it works again when the binder is back in a folder of that name.';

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
      expect(body, allOf(contains('<h3>Trips</h3>'), contains('<li>First: nothing now. Allowed in Trips: read and file to its inbox.</li>'), contains(own)));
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
      expect('$moved$kept'.allMatches((await owner.page()).body), hasLength(2));
      await done('grant', {'connection': first.connectionId, 'binder': 'b1', 'permission': 'read'});
      expect(moved.allMatches((await owner.page()).body), hasLength(1));
      await done('default', {'binder': 'b1', 'permission': 'readAndFile'});
      expect((await owner.page()).body, isNot(contains(moved)));
    });

    test('the consent page says what a new connection keeps for the first folder, and it files there when the binder is back', () async {
      expect(await consent(), contains('<li>Trips: read. Allowed in Trips. Now in Moved. Reading only here.$kept</li>'));
      final second = await connected();
      for (var i = 0; i < 2; i++) {
        expect(await file(second, 'Trips'), ['not_filed', nowhere]);
        await restart();
      }
      move('b1', 'Moved', 'Trips');
      expect(await consent(), contains('<li>Trips: read and file to its inbox</li>'));
      for (var i = 0; i < 2; i++) {
        expect(await file(second, 'Trips'), ['filed', ['b1/Trips']]);
        await restart();
      }
    });

    test('back in a new folder of that name counts too: here a folder is its name', () async {
      expect(await file(first, 'Trips'), ['not_filed', nowhere], reason: 'the server saw that Trips was gone');
      bench.binderFolder('Moved').deleteSync(recursive: true);
      bench.putBinder('b1', 'Trips', pages: [note(lisbon, 'Lisbon', 'x')]);
      expect(await file(first, 'Trips'), ['filed', ['b1/Trips']]);
    });

    // What both pages say of the default, and the setup page of the connection too, for a
    // permission of Trips. Consent has its own first words.
    const moved = 'Allowed in Trips. Now in Moved. Reading only here.';
    const all = 'read and file to its inbox', cannot = ' This server can&#39;t file now.', inChats = ', only in chats with your project phrase';
    String back({String phrase = '', String more = ''}) =>
        ' Filing to its inbox stays allowed in Trips$phrase: it works again when the binder is back in a folder of that name$more.';
    void nothing() {}
    void unread() => File('${bench.root}/Trips/$binderFileName').renameSync('${bench.root}/Trips/.$binderFileName.icloud');
    for (final (what, permission, fallback, canFile, arrange, consents, setup) in <(String, String, String?, bool, void Function(), String, String)>[
      ('moved, read', 'read', null, true, nothing, 'read. $moved<', '$moved<'),
      ('moved, read, a phrase', 'read', 'nothing', false, nothing, 'read$inChats. $moved<', '$moved<'),
      ('moved', 'readAndFile', null, true, nothing, 'read. $moved${back()}<', '$moved${back()}<'),
      ('moved, no filing', 'readAndFile', null, false, nothing, 'read. $moved${back(more: ' and this server can file')}<', '$moved${back(more: ' and this server can file')}<'),
      ('moved, a phrase or nothing', 'readAndFile', 'nothing', true, nothing, 'read$inChats. $moved${back(phrase: inChats)}<', '$moved${back(phrase: inChats)}<'),
      ('moved, a phrase or only read', 'readAndFile', 'readOnly', true, nothing, 'read. $moved${back(phrase: inChats)}<', '$moved${back(phrase: inChats)}<'),
      (
        'moved, a phrase or only read, no filing', 'readAndFile', 'readOnly', false, nothing, //
        'read. $moved${back(phrase: inChats, more: ' and this server can file')}<', '$moved${back(phrase: inChats, more: ' and this server can file')}<',
      ),
      ('moved, not settled', 'readAndFile', null, true, () => bench.storage.settled = false, 'read. Allowed in Trips. Last seen in Moved. Reading only there.${back()}<', 'Allowed in Trips. Last seen in Moved. Reading only there.${back()}<'),
      (
        'its first folder can\'t be read', 'readAndFile', null, true, () {
          bench.putBinder('b1', 'Trips');
          unread();
        }, //
        '$all. Allowed in Trips. Nothing is given while the binder can&#39;t be read.<', 'nothing now. Allowed in Trips: $all.<',
      ),
      ('in no folder', 'readAndFile', 'readOnly', true, () => bench.binderFolder('Moved').deleteSync(recursive: true),
        '$all, without your project phrase only read. Allowed in Trips. Nothing is given while the binder can&#39;t be read.<',
        'nothing now. Allowed in Trips: $all, without your project phrase only read.<',
      ),
      ('in no folder, no filing', 'readAndFile', 'readOnly', false, () => bench.binderFolder('Moved').deleteSync(recursive: true),
        'read. Filing to its inbox is allowed too$inChats, but this server can&#39;t do that now. Allowed in Trips. Nothing is given while the binder can&#39;t be read.<',
        'nothing now. Allowed in Trips: $all, without your project phrase only read.$cannot<',
      ),
      ('in no folder that is known, not settled', 'readAndFile', null, true, () {
          bench.binderFolder('Moved').deleteSync(recursive: true);
          bench.storage.settled = false;
        },
        '$all. Allowed in Trips. Where the binder is now can&#39;t be checked.<', 'can&#39;t be checked now. Allowed in Trips: $all.<',
      ),
      ('in two others', 'read', 'nothing', true, () => bench.putBinder('b1', 'Trips', folder: 'Third'), 'Two folders hold this binder, so it can&#39;t be given: Moved, Third.', 'nothing now. Allowed in Trips: read$inChats.<'),
      ('in two others, no filing', 'readAndFile', 'nothing', false, () => bench.putBinder('b1', 'Trips', folder: 'Third'), 'Two folders hold this binder, so it can&#39;t be given: Moved, Third.', 'nothing now. Allowed in Trips: $all$inChats.$cannot<'),
    ]) {
      test('both pages say what holds now and what is kept: $what', () async {
        move('b1', 'Moved', 'Trips');
        await done('default', {'binder': 'b1', 'permission': permission});
        await done('grant', {'connection': first.connectionId, 'binder': 'b1', 'permission': permission});
        if (fallback != null) await done('bind', {'binder': 'b1', 'phrase': 'a phrase', 'fallback': fallback});
        move('b1', 'Trips', 'Moved');
        bench.storage.canFile = canFile;
        arrange();
        expect(await consent(), contains(consents));
        final body = (await owner.page()).body;
        final [binders, connections] = body.split('<h2>Connections</h2>');
        expect(binders, contains(setup));
        expect(connections, contains(setup));
        if (permission == 'read') expect(await consent(), isNot(contains('iling to its inbox')));
        if (what.contains('not settled')) expect(body, isNot(contains('nothing now')));
      });
    }

    test('a phrase counts for filing that this server can\'t do now, also where the binder was allowed', () async {
      move('b1', 'Moved', 'Trips');
      await done('bind', {'binder': 'b1', 'phrase': 'a phrase', 'fallback': 'readOnly'});
      bench.storage.canFile = false;
      expect(await consent(), contains('<li>Trips: read. Filing to its inbox is allowed too$inChats, but this server can&#39;t do that now.</li>'));
    });

    test('the list of connections says what each keeps for its own folder', () async {
      final second = await connected();
      await done('grant', {'connection': second.connectionId, 'binder': 'b1', 'permission': 'readAndFile'});
      await done('label', {'connection': second.connectionId, 'label': 'Second'});
      await done('default', {'binder': 'b1', 'permission': 'readAndFile'});
      await done('label', {'connection': first.connectionId, 'label': 'First'});
      // The folder of the default and of Second can't be read; First's isn't there.
      bench.putBinder('b1', 'Trips', folder: 'Third');
      File('${bench.root}/Moved/$binderFileName').renameSync('${bench.root}/Moved/.$binderFileName.icloud');
      expect((await owner.page()).body, allOf(contains('<li>First: Third, reading only.${back()}</li>'), contains('<li>Second: nothing now. Allowed in Moved: $all.</li>')));
      bench.storage.settled = false;
      expect(
        (await owner.page()).body,
        allOf(
          contains('<li>First: last seen in Third, reading only there.${back()}</li>'),
          contains('<li>Second: can&#39;t be checked now. Allowed in Moved: $all.</li>'),
          isNot(contains('nothing now')),
        ),
      );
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

  // Random orders of what the owner, a sync and the AIs do, with a stop now and then,
  // against a model with nothing in it but the folders and each connection's own last
  // permission.
  for (final (seed, always) in [(1, false), (2, false), (3, false), (4, true), (123552630, false), (Random().nextInt(1 << 30), false)]) {
    test('seed $seed${always ? ', a restart after every step' : ''}: no connection has more, or less, than its own permission', () async {
      final random = Random(seed);
      T any<T>(Iterable<T> of) => of.elementAt(random.nextInt(of.length));
      const folders = ['Trips', 'Taxes', 'Third', 'Fourth', 'Fifth', 'Sixth'], names = {'b1': 'Trips', 'b2': 'Taxes'};
      // Each binder's two pages. A copy of its folder may have both, one or none.
      const pages = {
        'b1': [lisbon, 'a000000000000003'],
        'b2': [form, 'a000000000000004'],
      };
      final disk = <String, ({String binder, Set<String> pages})>{};
      final defaults = <String, (String, String)>{};
      final live = <Client, Map<String, (String, String)>>{};
      final revoked = <Client>[];
      // The filings that were cut off: who filed what where, and whether it landed, and how
      // often that inbox was written by then.
      final cut = <({Client by, String binder, String folder, String id, bool landed, int writes})>[];
      final writes = <String, int>{};
      void wrote(String folder) => writes[folder] = (writes[folder] ?? 0) + 1;
      final did = <String>[];
      String why() => 'seed $seed: ${did.join('; ')}';
      await done('storage', {'kind': 'local'});

      void put(String binder, String folder, Set<String> of) {
        bench.putBinder(binder, names[binder]!, folder: folder, pages: [for (final p in of) note(p, 'Page', 'x')]);
        disk[folder] = (binder: binder, pages: of);
      }

      for (final b in names.entries) {
        put(b.key, b.value, {...pages[b.key]!});
      }
      List<String> holding(String binder) => [
        for (final f in disk.entries)
          if (f.value.binder == binder) f.key,
      ];
      // Where a permission for [folder] is read: there, or in the only one that is left.
      String? placeOf(String binder, String? folder) => switch (holding(binder)) {
        final all when all.contains(folder) => folder,
        [final only] => only,
        _ => null,
      };
      // The folder a new permission is for, null when that isn't clear.
      String? meant(String binder, [Client? c]) {
        final all = {for (final has in live.values) ?has[binder]?.$2};
        return placeOf(binder, live[c]?[binder]?.$2 ?? defaults[binder]?.$2 ?? (all.length == 1 ? all.single : null));
      }

      bool may(Client c, String binder) => switch (live[c]?[binder]) {
        ('readAndFile', final folder) => holding(binder).contains(folder),
        _ => false,
      };
      List<(Client, String)> filers() => [
        for (final c in live.keys)
          for (final b in names.keys)
            if (may(c, b)) (c, b),
      ];
      // Who has a permission for a folder that is there.
      List<(Client, String)> there() => [
        for (final MapEntry(key: c, value: has) in live.entries)
          for (final MapEntry(key: b, value: (_, folder)) in has.entries)
            if (holding(b).contains(folder)) (c, b),
      ];
      List<String> foldersWith(String text) => [
        for (final f in bench.inbox.files.entries)
          for (final _ in text.allMatches(utf8.decode(f.value.bytes))) f.key,
      ];

      Future<void> connect() async {
        if (defaults.entries.any((d) => placeOf(d.key, d.value.$2) == null)) {
          await expectLater(connected(), throwsStateError, reason: why());
        } else {
          live[await connected()] = {...defaults};
        }
      }

      // Presses [action], which the model has as [change] when [isAllowed]. With [stop]
      // the server stops there between the two writes of it: 0 before the first, 1 in it, 2
      // before the second, 3 in that.
      Future<void> press(String action, Map<String, String> fields, bool isAllowed, void Function() change, [int? stop]) async {
        if (stop != null) {
          bench.files
            ..written = stop.isOdd ? 20 : 0
            ..failAt = (operation) => operation == 'append ${stop < 2 ? 'state' : 'heads'}.v1.jsonl';
        }
        final a = await owner.act(action, fields);
        expect(a.status, !isAllowed ? 400 : stop == null ? 303 : 503, reason: why());
        if (isAllowed && (stop ?? 2) >= 2) change();
        if (stop == null) return;
        for (final c in live.keys) {
          if (isAllowed) expect(await read(c, lisbon), '503', reason: 'after the stop. ${why()}');
        }
        await restart();
      }

      await connect();
      await connect();
      for (var step = 0; step < 40; step++) {
        final binder = any(names.keys), c = any(live.keys), who = live.keys.toList().indexOf(c);
        final permission = any(['none', 'read', 'readAndFile', 'readAndFile']);
        final free = folders.where((f) => !disk.containsKey(f)), stop = random.nextInt(4) == 0 ? random.nextInt(4) : null;
        final stopped = stop == null ? '' : ', stopped at $stop';
        switch (random.nextInt(always ? 22 : 23)) {
          case 0 || 1 || 2 || 3:
            did.add('grant $who $binder $permission$stopped');
            final to = meant(binder, c);
            final isAllowed = permission == 'none' ? live[c]!.containsKey(binder) : to != null;
            await press('grant', {'connection': c.connectionId, 'binder': binder, 'permission': permission}, isAllowed, () {
              permission == 'none' ? live[c]!.remove(binder) : live[c]![binder] = (permission, to!);
            }, stop);
          case 4 || 5:
            // To take away what isn't there writes nothing.
            final isNothing = permission == 'none' && !defaults.containsKey(binder);
            did.add('default $binder $permission${isNothing ? '' : stopped}');
            final to = meant(binder);
            await press('default', {'binder': binder, 'permission': permission}, permission == 'none' || to != null, () {
              permission == 'none' ? defaults.remove(binder) : defaults[binder] = (permission, to!);
            }, isNothing ? null : stop);
          case 6 || 7 when free.isNotEmpty:
            final from = any(holding(binder)), to = any(free);
            did.add('move $binder from $from to $to');
            move(binder, from, to);
            disk[to] = disk.remove(from)!;
          case 8 || 9 when free.length > 1:
            final to = any(free), of = {for (final p in pages[binder]!) if (random.nextBool()) p};
            did.add('copy of $binder in $to with ${of.length} pages');
            put(binder, to, of);
          case 10 || 11 when holding(binder).length > 1:
            final from = any(holding(binder));
            did.add('$from of $binder is deleted');
            bench.binderFolder(from).deleteSync(recursive: true);
            disk.remove(from);
          case 12:
            did.add('remove $binder$stopped');
            await press('remove', {'binder': binder}, defaults.containsKey(binder) || live.values.any((has) => has.containsKey(binder)), () {
              defaults.remove(binder);
              for (final has in live.values) {
                has.remove(binder);
              }
            }, stop);
          case 13 when live.length > 1:
            did.add('revoke $who');
            await done('revoke', {'connection': c.connectionId});
            live.remove(c);
            revoked.add(c);
          case 13 || 14 when live.length < 4:
            did.add('connect');
            await connect();
          case 15 || 16 || 17 || 18 when filers().isNotEmpty:
            final (by, b) = any(filers());
            final landed = random.nextBool();
            final id = 'cut${cut.length}', folder = live[by]![b]!.$2;
            did.add('${live.keys.toList().indexOf(by)} files $id in $folder, stopped ${landed ? 'after' : 'before'} the write');
            landed ? bench.inbox.loseReply = true : bench.inbox.stopBeforeWrite = true;
            final (status, _) = await by.call('file_to_inbox', {'text': 'Text $id.', 'entry_id': id, 'binder': names[b]});
            expect(status, isNot(anyOf('filed', 'already_filed')), reason: why());
            if (landed) wrote('$b/$folder');
            cut.add((by: by, binder: b, folder: '$b/$folder', id: id, landed: landed, writes: writes['$b/$folder'] ?? 0));
            await restart();
          case 19:
            did.add('a phrase for $binder and back');
            await done('bind', {'binder': binder, 'phrase': 'a phrase', 'fallback': 'nothing'});
            for (final p in pages[binder]!) {
              expect(await read(c, p), isNot('ok'), reason: why());
            }
            await done('unbind', {'binder': binder});
          case 20 when there().isNotEmpty:
            // The granted folder's binder file can't be read for a while: a copy of
            // the folder is not read in its place.
            final (by, b) = any(there());
            final folder = live[by]![b]!.$2, at = '${bench.root}/$folder';
            did.add('the binder file of $folder can\'t be read for ${live.keys.toList().indexOf(by)}');
            // Beside one whole copy, which would be the only folder left to read.
            for (final other in holding(b).where((f) => f != folder).toList()) {
              bench.binderFolder(other).deleteSync(recursive: true);
              disk.remove(other);
            }
            // One is free: all six are in use only after this step, by two folders of one
            // binder and four of the other, and the others of [b] have just gone.
            final copy = any(folders.where((f) => !disk.containsKey(f)));
            did.add('beside one copy in $copy');
            put(b, copy, {...pages[b]!});
            final real = '$at/$binderFileName', hidden = '$at/.$binderFileName.icloud';
            File(real).renameSync(hidden);
            for (final p in pages[b]!) {
              expect(await read(by, p), isNot('ok'), reason: why());
            }
            final [status, landed] = await file(by, names[b]!);
            expect([status == 'filed', landed], [false, nowhere], reason: why());
            File(hidden).renameSync(real);
          case 21 when permission != 'none' && live[c] != null && free.isNotEmpty:
            // A form of a page shown before the binder's folder moved.
            final shown = meant(binder, c);
            if (shown == null) break;
            final page = await owner.page();
            final to = any(free);
            did.add('a form for $who $binder $permission after $shown moved to $to');
            move(binder, shown, to);
            disk[to] = disk.remove(shown)!;
            final a = await owner.browser.post('/setup', {
              'csrf': page.field('csrf'), 'revision': page.field('revision'), 'action': 'grant', //
              'connection': c.connectionId, 'folder': '$binder/$shown', 'permission': permission,
            });
            // Nothing is saved: another folder is meant now, or none is.
            expect(a.status, meant(binder, c) == null ? 400 : 409, reason: why());
          case _:
            did.add('restart');
            await restart();
        }
        if (always) await restart();

        // One that was cut off is sent again: it is there once at most, and in its folder.
        // It is written again only while nothing else was: the owner may have cleared it.
        if (cut.isNotEmpty && random.nextBool()) {
          final i = random.nextInt(cut.length), e = cut[i];
          final isOpen = may(e.by, e.binder) && '${e.binder}/${live[e.by]![e.binder]!.$2}' == e.folder;
          did.add('${e.id} again');
          final (status, _) = await e.by.call('file_to_inbox', {'text': 'Text ${e.id}.', 'entry_id': e.id, 'binder': names[e.binder]});
          final isFiled = isOpen && !e.landed && (writes[e.folder] ?? 0) == e.writes;
          expect(status, isOpen ? (e.landed ? 'already_filed' : isFiled ? 'filed' : 'unknown') : isNot('filed'), reason: why());
          if (isFiled) wrote(e.folder);
          cut[i] = (by: e.by, binder: e.binder, folder: e.folder, id: e.id, landed: e.landed || isFiled, writes: e.writes);
        }
        for (final e in cut) {
          expect(foldersWith('Text ${e.id}.'), [if (e.landed) e.folder], reason: '${e.id}. ${why()}');
        }

        for (final MapEntry(key: c, value: has) in live.entries) {
          final who = live.keys.toList().indexOf(c);
          // With a permission it isn't clear for which folder, no page is given at all.
          final isUnclear = has.entries.any((g) => placeOf(g.key, g.value.$2) == null);
          for (final b in names.keys) {
            final from = has.containsKey(b) && !isUnclear ? placeOf(b, has[b]!.$2) : null;
            for (final p in pages[b]!) {
              final isGiven = from != null && [for (final f in disk.entries) if (f.value.pages.contains(p)) f.key].join() == from;
              expect(await read(c, p), isGiven ? 'ok' : 'no_such_page', reason: '$who reads $p of $b. ${why()}');
            }
            final [status, landed] = await file(c, names[b]!);
            expect([status == 'filed', landed], [may(c, b), may(c, b) ? ['$b/${has[b]!.$2}'] : nowhere], reason: '$who files in $b: $status. ${why()}');
            if (may(c, b)) wrote('$b/${has[b]!.$2}');
          }
        }
        if (revoked.isNotEmpty) expect(await read(revoked.last, lisbon), '401', reason: why());
        final ungiven = [
          for (final b in names.keys)
            if (meant(b) == null && !live.values.any((has) => has.containsKey(b) && placeOf(b, has[b]!.$2) != null)) b,
        ];
        expect('so it can&#39;t be given'.allMatches((await owner.page()).body), hasLength(ungiven.length), reason: 'the page. ${why()}');
      }
    });
  }

  // The same on OneDrive, for what Microsoft answers: its refusals of a folder, to a
  // filing and to a read, no answer at all, and a server that stops between two writes.
  for (final seed in [1, 2, 3, Random().nextInt(1 << 30)]) {
    test('OneDrive, seed $seed: a refused folder is withheld until it is listed again, and an entry is there once', () async {
      final random = Random(seed);
      T any<T>(List<T> of) => of[random.nextInt(of.length)];
      const names = ['Trips', 'Taxes'], pages = {'Trips': lisbon, 'Taxes': form};
      final d = await DriveBench.start(holding: inboxWith(['Milk']));
      addTearDown(d.close);
      d.graph
        ..addFile('Noted/Taxes/$binderFileName', binderFile('b2', 'Taxes'))
        ..addFile('Noted/Taxes/$form.canvas', utf8.encode(writePage(note(form, 'Form 12', 'Due in March.'))))
        ..addFile('Noted/Taxes/$inboxFileName', inboxWith([]));
      await d.press('folder', {'item': d.graph.idOf('Noted/Taxes')});
      await d.press('default', {'binder': 'b2', 'permission': 'readAndFile'});
      final ai = await d.connect();

      // What Microsoft does now, and the folders it refused since it last listed them.
      var isUp = true;
      final refusing = <String>{}, withheld = <String>{};
      // The entries that were tried: the folder, whether it is there, and how many the
      // folder had when the server stopped in it, null when it didn't.
      final entries = <String, ({String folder, bool landed, int? stoppedAt})>{};
      int inThere(String folder) => entries.values.where((e) => e.landed && e.folder == folder).length;
      final did = <String>[];
      String why() => 'seed $seed: ${did.join('; ')}';
      String idOf(String folder) => d.graph.idOf('Noted/$folder');

      void answer() {
        d.graph.failNoMore();
        if (!isUp) d.graph.fail('/v1.0/', lose: true, times: 1 << 30);
        for (final f in refusing) {
          d.graph.fail('/items/${idOf(f)}', status: 403, times: 1 << 30);
        }
      }

      // Every call asks for each folder first.
      void asked() {
        if (!isUp) return;
        withheld
          ..clear()
          ..addAll(refusing);
      }

      Future<String> send(String folder, String id) async =>
          (await ai.call('file_to_inbox', {'text': 'Text $id.', 'entry_id': id, 'binder': folder})).$1;

      for (var step = 0; step < 40; step++) {
        final folder = any(names), id = 'e$step';
        switch (random.nextInt(17)) {
          case 0 || 1:
            isUp = !isUp;
            did.add(isUp ? 'OneDrive is back' : 'OneDrive is away');
            answer();
          case 2 || 3:
            did.add('Microsoft ${refusing.remove(folder) ? 'lets $folder in' : 'refuses ${(refusing..add(folder)).last}'}');
            answer();
          case 4 || 5:
            did.add('$id into $folder');
            asked();
            final status = await send(folder, id);
            final isFiled = isUp && withheld.isEmpty;
            expect(status, isFiled ? 'filed' : 'not_filed', reason: why());
            entries[id] = (folder: folder, landed: isFiled, stoppedAt: null);
          case 6 || 7 || 8 when isUp && refusing.isEmpty:
            // The folder is still listed for the call, and refused to its filing.
            did.add('$id into $folder is refused');
            asked();
            d.graph.fail('/items/${idOf(folder)}/children', status: 403);
            expect(await send(folder, id), 'not_filed', reason: why());
            withheld.add(folder);
            entries[id] = (folder: folder, landed: false, stoppedAt: null);
            answer();
            if (random.nextBool()) {
              did.add('OneDrive is away');
              isUp = false;
              answer();
              if (random.nextBool()) {
                did.add('restart');
                await d.restart();
              }
            }
          case 9 || 10 || 11 || 12 when isUp && refusing.isEmpty:
            // The disk takes nothing from there on: what it holds is what the next start finds.
            final at = any(WriteStep.values);
            did.add('$id into $folder, stopped at the ${at.name}');
            asked();
            d.graph.onWrite = (s, _) async {
              if (s != at) return;
              d.graph.onWrite = null;
              d.bench.files.failAt = (_) => true;
              if (at != WriteStep.commit) d.graph.refuse[at] = [(503, 'x')];
            };
            expect(await send(folder, id), isNot(anyOf('filed', 'already_filed')), reason: why());
            entries[id] = (folder: folder, landed: at == WriteStep.commit, stoppedAt: inThere(folder));
            await d.restart();
          case >= 6 && < 16 when !isUp || refusing.isNotEmpty:
            did.add('all is well again');
            isUp = true;
            refusing.clear();
            answer();
          case _:
            did.add('restart');
            await d.restart();
        }

        if (entries.isNotEmpty && random.nextInt(3) == 0) {
          final again = any(entries.keys.toList()), e = entries[again]!;
          did.add('$again again');
          asked();
          final status = await send(e.folder, again), isOpen = isUp && withheld.isEmpty;
          // As there: once stopped, it is written again only while nothing else was.
          final isFiled = isOpen && !e.landed && (e.stoppedAt ?? inThere(e.folder)) == inThere(e.folder);
          expect(status, isOpen ? (e.landed ? 'already_filed' : isFiled ? 'filed' : 'unknown') : isNot('filed'), reason: why());
          entries[again] = (folder: e.folder, landed: e.landed || isFiled, stoppedAt: e.stoppedAt);
        }
        for (final MapEntry(key: id, value: e) in entries.entries) {
          final there = [
            for (final f in names)
              for (final _ in 'Text $id.'.allMatches(utf8.decode(d.graph.lookup('Noted/$f/$inboxFileName')!.bytes))) f,
          ];
          expect(there, [if (e.landed) e.folder], reason: '$id. ${why()}');
        }
        // Not after each step: a read is a listing too.
        if (random.nextBool()) {
          did.add('read');
          for (final f in names) {
            asked();
            expect((await ai.call('read_page', {'page_id': pages[f]})).$1, withheld.isEmpty ? 'ok' : 'storage_unavailable', reason: '$f. ${why()}');
          }
        }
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
