// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_connector/src/journal.dart';
import 'package:noted_core/noted_core_read.dart';

import 'support/drive_bench.dart';

/// What the owner's pages call a folder on OneDrive that holds no binder any more. The
/// store knows it by a hash, which no page, answer or problem line shows.
void main() {
  late DriveBench d;
  setUp(() async => d = await DriveBench.start(holding: inboxWith(['Milk'])));
  tearDown(() => d.close());

  final hash = RegExp('[0-9a-f]{64}');
  const known = 'Allowed in Noted&#47;Trips. Now in Noted&#47;Moved. Reading only here. Filing to its inbox stays allowed in Noted&#47;Trips: it works again when ';
  const back = 'the binder is back in that same folder.', chosen = 'that same folder is chosen again and the binder is in it.';

  // A page without its style and tags, whose form values nobody sees.
  String seen(Answer page) => page.body.split('</head>').last.replaceAll(RegExp('<[^>]*>'), '\n');

  // What both pages show, checked for a hash.
  Future<({String setup, String consent})> pages() async {
    final setup = await d.owner.page(), consent = await d.owner.browser.get(Client(d.bench).target());
    expect([setup.status, consent.status], [200, 200]);
    for (final p in [setup, consent]) {
      expect(seen(p), isNot(contains(hash)));
    }
    return (setup: setup.body, consent: consent.body);
  }

  // Each `folder` change in the journal: the names, in order. A start compacts it.
  List<Object?> named() => [
    for (final line in const LineSplitter().convert(File('${d.bench.dataPath}/${Journal.stateName}').readAsStringSync()))
      if (jsonDecode(line) case {'event': 'folder', 'data': {'name': final name}}) name,
  ];
  Object? stored(String item) => d.bench.store.state.oneDrive!.folders[item];

  // A sync leaves the binder in another chosen folder, and nothing in its first one.
  Future<void> moved() async {
    final trips = d.graph.lookup('Noted/Trips/$binderFileName')!.bytes;
    d.graph.addFile('Noted/Moved/$binderFileName', binderFile('b5', 'Before'));
    await d.press('folder', {'item': d.graph.idOf('Noted/Moved')});
    d.graph.replaceFile('Noted/Moved/$binderFileName', trips);
    d.move('Noted/Trips/$lisbon.canvas', 'Noted/Moved');
    d.graph
      ..delete('Noted/Trips/$binderFileName')
      ..delete(DriveBench.inbox);
  }

  for (final (what, arrange, again) in <(String, Future<void> Function(), String)>[
    ('is empty', () async {}, back),
    ('is gone', () async => d.graph.delete('Noted/Trips'), back),
    ('isn\'t chosen any more', () => d.press('folder_removed', {'item': d.folder}), chosen),
  ]) {
    test('the first folder $what: both pages name it, also after a restart', () async {
      await moved();
      await arrange();
      for (var i = 0; i < 3; i++) {
        final (:setup, :consent) = await pages();
        expect('$known$again'.allMatches(setup), hasLength(2), reason: 'at the default and at the connection, $i');
        expect(consent, contains('<li>Trips: read. $known$again</li>'));
        final (status, why) = await d.file('Ours', 'e');
        expect([status, '$why'], ['not_filed', isNot(contains(hash))]);
        await d.restart();
      }
      expect(d.bench.problems.join('\n'), isNot(contains(hash)));
    });
  }

  test('a folder that is chosen again with the binder in it is filed to again', () async {
    final item = d.folder;
    await moved();
    await d.press('folder_removed', {'item': item});
    d.graph
      ..addFile('Noted/Trips/$binderFileName', d.graph.lookup('Noted/Moved/$binderFileName')!.bytes)
      ..addFile(DriveBench.inbox, inboxWith(['Milk']))
      ..delete('Noted/Moved/$binderFileName');
    expect((await d.file('Ours', 'e')).$1, isNot('filed'));
    await d.press('folder', {'item': item});
    expect((await d.file('Ours', 'f')).$1, 'filed');
    expect(d.bench.store.state.toJson()['oneDrive'], containsPair('folders', containsPair(item, 'Noted/Trips')));
  });

  test('one that an older version removed has no name, and the pages say so', () async {
    final item = d.folder;
    await moved();
    d.bench.store.change('folder_removed', {'item': item});
    d.drive.follow();
    const none = 'Allowed in a folder whose name isn&#39;t known. Now in Noted&#47;Moved.';
    final (:setup, :consent) = await pages();
    expect([setup, consent], everyElement(contains(none)));
    await d.restart();
    expect([(await pages()).setup, (await pages()).consent], everyElement(contains(none)));
  });

  test('signed out, the setup page still names the folder, and doesn\'t say that nothing is given', () async {
    await d.press('microsoft-signout');
    final setup = (await pages()).setup;
    expect(setup, contains('can&#39;t be checked now. Allowed in Noted&#47;Trips: read and file to its inbox.'));
    expect(setup, isNot(contains('nothing now')));
  });

  group('a folder that is renamed', () {
    test('keeps its new name when it is gone, once it was on a page', () async {
      final item = d.folder, revision = d.bench.store.state.revision;
      d.graph.rename('Noted/Trips', 'Voyages');
      expect((await d.ai.call('read_page', {'page_id': lisbon})).$1, 'ok');
      expect([named(), stored(item)], [['Noted/Trips'], 'Noted/Trips'], reason: 'an AI\'s call writes no name');
      for (var i = 0; i < 3; i++) {
        await pages();
      }
      expect([named(), stored(item)], [['Noted/Trips', 'Noted/Voyages'], 'Noted/Voyages']);
      expect(d.bench.store.state.revision, revision);

      d.graph.addFile('Noted/Moved/$binderFileName', d.graph.lookup('Noted/Voyages/$binderFileName')!.bytes);
      d.graph.delete('Noted/Voyages');
      await d.press('folder', {'item': d.graph.idOf('Noted/Moved')});
      for (var i = 0; i < 2; i++) {
        expect((await pages()).setup, contains('Allowed in Noted&#47;Voyages. Now in Noted&#47;Moved.'));
        expect(stored(item), 'Noted/Voyages');
        await d.restart();
      }
    });

    test('while it is empty: its new name', () async {
      await moved();
      await pages();
      d.graph.rename('Noted/Trips', 'Voyages');
      expect((await pages()).consent, contains('Allowed in Noted&#47;Voyages. Now in Noted&#47;Moved.'));
      expect(named(), ['Noted/Trips', 'Noted/Moved', 'Noted/Voyages']);
    });

    test('is on the consent page at once, and Allow is taken', () async {
      await moved();
      await pages();
      d.graph.rename('Noted/Moved', 'Now');
      final before = d.bench.store.state.connections.length;
      final page = await d.owner.browser.get(Client(d.bench).target());
      expect(page.body, contains('Now in Noted&#47;Now.'));
      expect(stored(d.graph.idOf('Noted/Now')), 'Noted/Now');
      final a = await d.owner.browser.post('/authorize', {
        'transaction': page.field('transaction'), 'csrf': page.field('csrf'), 'revision': page.field('revision'), 'action': 'allow', //
      });
      expect((a.status, d.bench.store.state.connections.length), (303, before + 1), reason: a.body);
    });

    for (final (what, change) in <(String, void Function(String item))>[
      ('it is removed', (item) => d.bench.store.change('folder_removed', {'item': item})),
      ('another account signs in', (_) => d.bench.store.change('account', {'account': 'other', 'drive': 'other', 'personal': true})),
    ]) {
      test('and $what while a page waits: no name is written', () async {
        final item = d.folder;
        d.graph.rename('Noted/Trips', 'Voyages');
        var isDone = false;
        d.graph.onAnyRequest = () {
          if (isDone) return;
          isDone = true;
          // Before the storage takes it up.
          change(item);
        };
        await d.owner.page();
        expect(isDone, isTrue);
        expect([named(), d.bench.store.state.oneDrive!.folders], [['Noted/Trips'], isEmpty]);
      });
    }

    for (final (file, written) in [(Journal.stateName, 0), (Journal.stateName, 20), (Journal.headsName, 0), (Journal.headsName, 5)]) {
      test('and the disk is full at $file after $written bytes: a restart opens, and the next page has the name', () async {
        d.graph.rename('Noted/Trips', 'Voyages');
        d.bench.files
          ..written = written
          ..failAt = (operation) => operation == 'append $file';
        expect((await d.owner.page()).status, 503);
        await d.restart();
        await pages();
        expect(stored(d.graph.idOf('Noted/Voyages')), 'Noted/Voyages');
        expect((await d.file('Ours', 'e')).$1, 'filed');
      });
    }

    test('to markup and hidden characters, and removed: it is text on the pages', () async {
      d.graph.rename('Noted/Trips', 'a<b>&"\u202e\nz');
      await pages();
      final item = d.bench.store.state.oneDrive!.folders.keys.single;
      d.graph.addFile('Noted/Moved/$binderFileName', binderFile('b1', 'Trips'));
      await d.press('folder', {'item': d.graph.idOf('Noted/Moved')});
      await d.press('folder_removed', {'item': item});
      final (:setup, :consent) = await pages();
      expect([setup, consent], everyElement(contains('Allowed in Noted&#47;a&lt;b&gt;&amp;&quot; z. Now in')));
    });
  });
}
