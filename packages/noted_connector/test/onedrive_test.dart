// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_connector/src/data_folder.dart';
import 'package:noted_connector/src/microsoft.dart';
import 'package:noted_connector/src/mirror.dart';
import 'package:noted_connector/src/onedrive.dart';
import 'package:noted_core/noted_core.dart' show noFileStampsForTest;
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_sync/noted_sync.dart' show GraphClient;

import '../../noted_sync/test/fake_graph.dart';
import '../../noted_sync/test/faulty_disk.dart';
import 'support/bench.dart';
import 'support/fake_microsoft.dart';

/// A binder's file, as a test's OneDrive holds it.
List<int> binderBytes(String id, String title, {AiAccess access = AiAccess.open}) =>
    utf8.encode(Binder.create(id: id, title: title, color: binderPalette.first).withAiAccess(access).write());

List<int> pageBytes(NotedPage p) => utf8.encode(writePage(p));

void main() {
  late FakeMicrosoft microsoft;
  late TestClock clock;
  late Bench bench;
  late Owner owner;
  Duration wait = const Duration(seconds: 60);

  OneDriveStorage drive() => bench.used as OneDriveStorage;
  MicrosoftSignIn signIn() => drive().signIn;

  setUp(() async {
    wait = const Duration(seconds: 60);
    microsoft = await FakeMicrosoft.start();
    clock = TestClock();
    microsoft.graph
      ..addFile('Noted/Trips/$binderFileName', binderBytes('b1', 'Trips'))
      ..addFile('Noted/Trips/$lisbon.canvas', pageBytes(note(lisbon, 'Lisbon', 'The tram is yellow.')))
      ..addFile('Noted/Taxes/$binderFileName', binderBytes('b2', 'Taxes'))
      ..addFile('Noted/Taxes/$form.canvas', pageBytes(note(form, 'Form 12', 'Due in March.')))
      ..addFolder('Photos');
    bench = await Bench.start(
      onDrive: (files, store) =>
          driveOn(microsoft, files: files, store: store, clock: clock, wait: wait, setupWait: wait),
    );
    owner = Owner(bench);
    await owner.signIn();
  });
  tearDown(() async {
    await bench.dispose();
    await microsoft.close();
  });

  Future<void> done(String action, [Map<String, String> fields = const {}]) async {
    final a = await owner.act(action, fields);
    expect((a.status, a.header('location')), (303, '/setup#saved'), reason: '$action ${a.status == 303 ? '' : a.body}');
  }

  Future<void> signInToMicrosoft() async {
    await done('microsoft-start');
    microsoft.approve();
    await clock.poll(signIn());
    expect(signIn().isSignedIn, isTrue, reason: '${signIn().problem}');
  }

  Future<void> choose(String path) => done('folder', {'item': microsoft.graph.idOf(path)});

  Future<Client> connected({List<String> folders = const ['Noted/Trips'], List<String> binders = const ['b1']}) async {
    await done('storage', {'kind': 'onedrive'});
    await signInToMicrosoft();
    for (final f in folders) {
      await choose(f);
    }
    for (final b in binders) {
      await done('default', {'binder': b, 'permission': 'readAndFile'});
    }
    final c = Client(bench);
    await c.connect(owner.browser);
    return c;
  }

  Future<(String, String)> read(Client c, [String page = lisbon]) async {
    final a = await c.send({
      'id': 7,
      'method': 'tools/call',
      'params': {
        'name': 'read_page',
        'arguments': {'page_id': page},
      },
    });
    final content = (a.json['result']! as Map<String, Object?>)['content']! as List<Object?>;
    final all = jsonDecode((content.single! as Map<String, Object?>)['text']! as String) as Map<String, Object?>;
    return (all['status']! as String, '${all['warning'] ?? ''}\n${all['data']}');
  }

  Future<void> refused(Client c, String why) async {
    final (status, data) = await read(c);
    expect(status, 'storage_unavailable');
    expect(data, contains(why));
  }

  List<String> cached() {
    final at = Directory('${bench.dataPath}/cache');
    for (var tries = 1;; tries++) {
      try {
        return !at.existsSync() ? [] : [for (final f in at.listSync(recursive: true).whereType<File>()) f.path];
      } on PathNotFoundException {
        // A folder deleted while it was being listed: list again, since what is left isn't known.
        if (tries == 100) rethrow;
        sleep(const Duration(milliseconds: 10));
      }
    }
  }

  void goOffline([int times = 1000]) => microsoft.graph.fail('/v1.0/', lose: true, times: times);

  test('from an empty setup to an AI that reads a binder on OneDrive', () async {
    final c = await connected();
    final (status, data) = await read(c);
    expect(status, 'ok');
    expect(data, contains('The tram is yellow.'));
    microsoft.graph.replaceFile('Noted/Trips/$lisbon.canvas', pageBytes(note(lisbon, 'Lisbon', 'The tram is red.')));
    expect((await read(c)).$2, contains('The tram is red.'), reason: 'an answer begins with what OneDrive holds');
    expect((await c.call('file_to_inbox', {'text': 'x', 'entry_id': 'e'})).$1, 'not_filed');
  });

  group('the sign-in', () {
    setUp(() => done('storage', {'kind': 'onedrive'}));

    test('shows the code and Microsoft\'s address, and no secret', () async {
      await done('microsoft-start');
      final page = (await owner.page()).body;
      expect(page, allOf(contains('ABCD-1234'), contains('https:&#47;&#47;microsoft.com&#47;devicelogin'), isNot(contains('device-secret'))));
      microsoft.approve();
      await clock.poll(signIn());
      final after = (await owner.page()).body;
      expect(after, allOf(contains('Signed in to Microsoft as account-1@example.com'), isNot(contains('refresh-1')), isNot(contains('ABCD'))));
      expect(microsoft.forms.first['scope'], 'Files.ReadWrite offline_access openid profile');
    });

    test('an address that is not Microsoft\'s is not shown', () async {
      microsoft.verificationUri = 'https://microsoft.com.example.net/';
      await done('microsoft-start');
      expect((await owner.page()).body, isNot(anyOf(contains('example.net'), contains('ABCD-1234'))));
      expect(signIn().pending, isNull);
    });

    test('waits longer when it is told to', () async {
      await done('microsoft-start');
      microsoft.pollError = 'slow_down';
      await clock.poll(signIn());
      expect(clock.polls, [const Duration(seconds: 7), const Duration(seconds: 12)]);
    });

    test('a code that was refused, ran out or was cancelled signs nobody in', () async {
      for (final error in ['authorization_declined', 'expired_token']) {
        await done('microsoft-start');
        microsoft.pollError = error;
        await clock.poll(signIn());
        expect((signIn().pending, signIn().isSignedIn), (null, false), reason: error);
        expect((await owner.page()).body, contains('role="alert"'), reason: error);
      }
      await done('microsoft-start');
      await done('microsoft-cancel');
      microsoft.approve();
      await clock.poll(signIn());
      // Nothing waits for a sign-in that was cancelled.
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect((signIn().pending, signIn().isSignedIn), (null, false));
      expect(bench.store.state.oneDrive, isNull);
    });

    for (final (what, cancelThen) in [
      ('with tokens', () => microsoft.beforeToken = (_) async => signIn().cancel()),
      ('which drive it is', () => microsoft.graph.slow = (_) async => signIn().cancel()),
    ]) {
      test('a cancel while Microsoft answers $what signs nobody in', () async {
        await done('microsoft-start');
        microsoft.approve();
        cancelThen();
        await clock.poll(signIn());
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(signIn().isSignedIn, isFalse);
        expect(bench.store.state.oneDrive, isNull);
        expect(File('${bench.dataPath}/${FileTokenStore.name}').existsSync(), isFalse);
      });
    }

    test('without an app id the page says what is missing', () async {
      await bench.stop();
      bench.onDrive = (files, store) => driveOn(microsoft, files: files, store: store, clientId: null, clock: clock);
      await bench.restart();
      owner = Owner(bench);
      await owner.signIn();
      expect((await owner.page()).body, contains('NOTED_MS_CLIENT_ID'));
    });

    test('a work account is told that filing is not possible there', () async {
      microsoft.graph.driveType = 'business';
      await signInToMicrosoft();
      expect((await owner.page()).body, contains('filing to an inbox isn&#39;t possible there'));
    });

    test('microsoft-start, -cancel and -signout need the form\'s value and revision', () async {
      final before = microsoft.forms.length;
      for (final action in ['microsoft-start', 'microsoft-cancel', 'microsoft-signout']) {
        expect((await owner.act(action, const {}, {'csrf': 'x'})).status, 403, reason: action);
        expect((await owner.act(action, const {}, {'revision': '999'})).status, 409, reason: action);
        expect((await Browser(bench).post('/setup', {'action': action})).status, 403, reason: action);
      }
      expect(microsoft.forms.length, before);
    });
  });

  group('rotationCrash', () {
    test('the new refresh token is in the file before the old one goes, at every step of the write', () async {
      await connected();
      expect(File('${bench.dataPath}/${FileTokenStore.name}').readAsStringSync(), contains(microsoft.refresh));
      final folder = Directory.systemTemp.createTempSync('noted_connector_tokens');
      addTearDown(() => folder.deleteSync(recursive: true));
      final data = DataFolder.open('${folder.path}/data', create: true);
      addTearDown(data.close);
      final whole = StoreFiles(data);
      await FileTokenStore(whole).write('k', 'old');
      var i = 0;
      for (; i < 20; i++) {
        final files = _Failing(data, i);
        try {
          await FileTokenStore(files).write('k', 'new');
          break;
        } on FileSystemException {
          expect(await FileTokenStore(whole).read('k'), 'old', reason: 'step $i');
        }
      }
      expect(i, greaterThanOrEqualTo(3));
      expect(await FileTokenStore(whole).read('k'), 'new');
    });

    test('a renewed token that can\'t be kept ends the sign-in, and nothing is served', () async {
      for (final step in ['create ${FileTokenStore.name}.new', 'replace ${FileTokenStore.name}']) {
        final c = await connected();
        expect((await read(c)).$1, 'ok');
        final old = microsoft.refresh;
        clock.time = clock.time.add(const Duration(hours: 2));
        final forms = microsoft.forms.length;
        bench.files.failAt = (operation) => operation == step;
        await refused(c, OneDriveStorage.signedOut);
        bench.files.failAt = null;
        final renewals = microsoft.forms.skip(forms).where((f) => f['grant_type'] == 'refresh_token');
        expect(renewals.map((f) => f['refresh_token']), [old], reason: 'Microsoft renewed the token that was read: $step');
        expect(microsoft.refresh, isNot(old));
        expect((await owner.page()).body, contains('Sign in to Microsoft again'));
        await done('microsoft-signout');
        await done('folder_removed', {'item': microsoft.graph.idOf('Noted/Trips')});
      }
    });
  });

  group('a refused sign-in', () {
    test('ends the answers, also after a restart without OneDrive', () async {
      final c = await connected();
      expect((await read(c)).$1, 'ok');
      microsoft.renewError = 'invalid_grant';
      clock.time = clock.time.add(const Duration(hours: 2));
      await refused(c, OneDriveStorage.signedOut);
      expect((await owner.page()).body, contains('Sign in to Microsoft again'));
      await bench.stop();
      microsoft.isDown = true;
      goOffline();
      await bench.restart();
      await refused(c, OneDriveStorage.signedOut);
    });

    test('holds too when Microsoft renews it and Graph still refuses: not an old copy as when it is out of reach', () async {
      final c = await connected();
      expect((await read(c)).$1, 'ok');
      microsoft.graph.fail('/v1.0/', status: 401, times: 1000);
      await refused(c, OneDriveStorage.signedOut);
    });

    test('is over when the owner signs in to the same account: the folders and connections stay', () async {
      final c = await connected();
      microsoft.renewError = 'invalid_grant';
      clock.time = clock.time.add(const Duration(hours: 2));
      expect((await read(c)).$1, 'storage_unavailable');
      microsoft.renewError = null;
      await signInToMicrosoft();
      expect((await read(c)).$1, 'ok');
    });
  });

  group('a refusal by Microsoft is kept with the copy', () {
    // What refuses, by where it is met. Each with a second folder that isn't refused.
    final sites = <(String, void Function(FakeGraph g))>[
      ('401 after a good renewal', (g) => g.fail('/v1.0/', status: 401, times: 1000)),
      ('403 on the folder\'s listing', (g) => g.fail('/items/${g.idOf('Noted/Trips')}/delta', status: 403, times: 1000)),
      ('401 whose body breaks off', (g) => g.fail('/v1.0/', status: 401, times: 1000, body: FaultBody.breaksOff)),
      (
        '403 whose body breaks off',
        (g) => g.fail('/items/${g.idOf('Noted/Trips')}/delta', status: 403, times: 1000, body: FaultBody.breaksOff),
      ),
      (
        '403 on the list of a new folder in it',
        (g) {
          g.addFolder('Noted/Trips/Sub');
          g.fail('/items/${g.idOf('Noted/Trips/Sub')}/children', status: 403, times: 1000);
        },
      ),
      (
        '403 on the folder itself, after a listing that wasn\'t found',
        (g) => g
          ..fail('/items/${g.idOf('Noted/Trips')}/delta', status: 404, times: 1000)
          ..fail('/items/${g.idOf('Noted/Trips')}', status: 403, times: 1000),
      ),
    ];
    for (final (what, refuse) in sites) {
      test('$what: nothing is served from an old copy, offline and after a restart, until a listing succeeds', () async {
        final c = await connected(folders: ['Noted/Trips', 'Noted/Taxes'], binders: ['b1', 'b2']);
        expect(((await read(c)).$1, (await read(c, form)).$1), ('ok', 'ok'));
        refuse(microsoft.graph);
        expect(((await read(c)).$1, (await read(c, form)).$1), ('storage_unavailable', 'storage_unavailable'));
        microsoft.graph.failNoMore();
        goOffline();
        expect(((await read(c)).$1, (await read(c, form)).$1), ('storage_unavailable', 'storage_unavailable'), reason: 'offline');
        await bench.stop();
        await bench.restart();
        expect(((await read(c)).$1, (await read(c, form)).$1), ('storage_unavailable', 'storage_unavailable'), reason: 'restarted');
        microsoft.graph.failNoMore();
        expect(((await read(c)).$1, (await read(c, form)).$1), ('ok', 'ok'), reason: 'listed again');
        goOffline();
        expect((await read(c)).$1, 'ok', reason: 'an outage is one again');
      });
    }

    for (final (what, fail) in <(String, void Function(FakeGraph g))>[
      ('429', (g) => g.fail('/v1.0/', status: 429, retryAfter: '1', times: 1000)),
      ('500', (g) => g.fail('/v1.0/', status: 500, times: 1000)),
      ('503', (g) => g.fail('/v1.0/', status: 503, retryAfter: '1', times: 1000)),
      ('no network', (g) => g.fail('/v1.0/', lose: true, times: 1000)),
    ]) {
      test('$what is an outage: the copy is served, with its age', () async {
        final c = await connected();
        expect((await read(c)).$1, 'ok');
        fail(microsoft.graph);
        final (status, data) = await read(c);
        expect((status, data.contains('OneDrive can\'t be reached now')), ('ok', true));
      });
    }
  });

  group('a refusal that can\'t be written with the copy', () {
    late FaultyDisk disk;
    setUp(() => disk = FaultyDisk()..install());
    tearDown(() => disk.remove());

    void refuse() => microsoft.graph.fail('/delta', status: 403, times: 1000);
    void allowNothing() {
      microsoft.graph.failNoMore();
      goOffline();
    }

    Future<void> restartWithout(Client c) async {
      await bench.restart();
      for (var i = 0; i < 2; i++) {
        expect((await read(c)).$1, 'storage_unavailable', reason: 'restarted, out of reach');
      }
    }

    test('ends the copy instead: nothing is served after a restart without network', () async {
      final c = await connected();
      expect((await read(c)).$1, 'ok');
      refuse();
      disk.isFull = true;
      expect((await read(c)).$1, 'storage_unavailable');
      expect(disk.refused, contains('make refused'));
      final left = [...cached(), ...drive().leftFiles];
      allowNothing();
      await refused(c, OneDriveStorage.refused);
      await restartWithout(c);
      expect(left, isEmpty);
      disk.isFull = false;
      await restartWithout(c);
      microsoft.graph.failNoMore();
      expect((await read(c)).$2, contains('The tram is yellow.'), reason: 'listed again');
    });

    for (final isRoom in [false, true]) {
      test('and whose copy can\'t be ended either: withheld, and tried again at each call until ${isRoom ? 'it is written' : 'the copy is ended'}', () async {
        final c = await connected();
        expect((await read(c)).$1, 'ok');
        refuse();
        disk
          ..isFull = true
          ..keeps = (path) => path.endsWith('journal.json');
        await refused(c, OneDriveStorage.refused);
        allowNothing();
        for (var i = 0; i < 3; i++) {
          disk.refused.clear();
          await refused(c, OneDriveStorage.refused);
          expect(disk.refused, containsAllInOrder(['make refused', 'delete journal.json']));
          expect(cached(), contains(endsWith('$lisbon.canvas')), reason: 'nothing goes before the journal');
        }
        isRoom ? disk.isFull = false : disk.keeps = null;
        await refused(c, OneDriveStorage.refused);
        expect(cached(), isRoom ? isNotEmpty : isEmpty);
        disk
          ..isFull = false
          ..keeps = null;
        await restartWithout(c);
        microsoft.graph.failNoMore();
        expect((await read(c)).$1, 'ok');
      });
    }

    test('a copy that lost no more than its journal isn\'t served, and is made anew when it is listed', () async {
      final c = await connected();
      expect((await read(c)).$1, 'ok');
      refuse();
      disk
        ..isFull = true
        ..keeps = (path) => path.endsWith('.canvas');
      await refused(c, OneDriveStorage.refused);
      expect(cached(), [endsWith('$lisbon.canvas')]);
      expect(drive().leftFiles, [endsWith('$lisbon.canvas')]);
      allowNothing();
      disk
        ..isFull = false
        ..keeps = null;
      await restartWithout(c);
      microsoft.graph
        ..failNoMore()
        ..replaceFile('Noted/Trips/$lisbon.canvas', pageBytes(note(lisbon, 'Lisbon', 'The tram is red.')));
      await _until(() async => (await read(c)).$2.contains('The tram is red.'));
    });

    test('ends what is left of an older copy too', () async {
      final c = await connected();
      expect((await read(c)).$1, 'ok');
      // A file somebody wrote in it holds the first copy's journal back.
      final page = File(cached().singleWhere((p) => p.endsWith('$lisbon.canvas') && p.contains('work')));
      page.writeAsBytesSync(pageBytes(note(lisbon, 'Lisbon', 'Written here.')));
      await read(c);
      await _until(() async => (await read(c)).$2.contains('The tram is yellow.'));
      await _until(() => drive().leftFiles.isNotEmpty);
      expect(cached().where((p) => p.endsWith('journal.json')), hasLength(2));
      page.writeAsBytesSync(pageBytes(note(lisbon, 'Lisbon', 'The tram is yellow.')));
      refuse();
      disk.isFull = true;
      await refused(c, OneDriveStorage.refused);
      expect(cached().where((p) => p.endsWith('journal.json')), isEmpty);
      disk.isFull = false;
      allowNothing();
      await restartWithout(c);
    });

    test('no server starts in a data folder that can\'t be written', () async {
      await bench.stop();
      disk.isReadOnly = (path) => path.endsWith(DataFolder.lockName);
      expect(() => DataFolder.open(bench.dataPath), throwsA(isA<DataFolderProblem>()));
      disk.isReadOnly = null;
      await bench.restart();
    });
  });

  test('a sign-out ends the answers at once, deletes the token and the copies, and asks for a new sign-in', () async {
    final c = await connected();
    expect((await read(c)).$1, 'ok');
    expect(cached(), isNotEmpty);
    await done('microsoft-signout');
    await refused(c, OneDriveStorage.signedOut);
    await _until(() => cached().isEmpty);
    expect(File('${bench.dataPath}/${FileTokenStore.name}').readAsStringSync(), isNot(contains('refresh-')));
    expect(drive().leftFiles, isEmpty);
    expect((await owner.act('microsoft-signout')).status, 400);
  });

  test('accountSwitch: another account gets none of the first one\'s folders, grants or copies', () async {
    final c = await connected();
    expect((await read(c)).$1, 'ok');
    await done('bind', {'binder': 'b1', 'phrase': 'blue heron', 'fallback': 'nothing'});
    expect((await read(c)).$1, isNot('ok'), reason: 'without the phrase');
    await done('microsoft-signout');
    microsoft.account = 'account-2';
    await signInToMicrosoft();
    expect(bench.store.state.oneDrive!.folders, isEmpty);
    expect(bench.store.state.defaults, isEmpty);
    expect((await read(c)).$1, isNot('ok'));
    await _until(() => cached().isEmpty);
    // The same folder, but of another account: it has to be given again.
    await choose('Noted/Trips');
    expect((await read(c)).$1, isNot('ok'));
    // And without the first one's project phrase.
    await done('grant', {'connection': bench.store.state.connections.keys.single, 'binder': 'b1', 'permission': 'read'});
    expect((await read(c)).$1, 'ok');
  });

  test('a restricted copy that went from folder to folder during the call isn\'t missed', () async {
    microsoft.graph
      ..addFile('Noted/Work/$binderFileName', binderBytes('b3', 'Work'))
      ..addFile('Noted/Work/$lisbon.canvas', pageBytes(note(lisbon, 'Lisbon', 'The tram is yellow.', ai: 'sealed')));
    final c = await connected(folders: ['Noted/Trips', 'Noted/Taxes', 'Noted/Work']);
    expect((await read(c)).$1, 'no_such_page');
    final graph = microsoft.graph;
    final a = graph.idOf('Noted/Taxes'), b = graph.idOf('Noted/Work');
    // Graph says of a folder that an item left it as that it was deleted.
    void move(String from, String to) {
      graph
        ..logRaw({'id': graph.idOf('$from/$lisbon.canvas'), 'deleted': <String, Object?>{}})
        ..move('$from/$lisbon.canvas', to);
    }

    var round = 0, moves = 0;
    final first = [Completer<void>(), Completer<void>()];
    graph.slow = (path) async {
      clock.time = clock.time.add(const Duration(seconds: 1));
      if (!path.endsWith('/delta')) return;
      final isA = path.contains('/$a/'), isB = path.contains('/$b/');
      if (!isA && !isB || round > 1) return;
      // The first round lists A and then B, the second one B and then A. The copy is
      // always in the folder that is listed later, until that is.
      if (isA == (round == 0)) return first[round].complete();
      await first[round].future;
      await Future<void>.delayed(Duration.zero);
      round == 0 ? move('Noted/Work', 'Noted/Taxes') : move('Noted/Taxes', 'Noted/Work');
      moves++;
      round++;
    };
    final (status, data) = await read(c);
    expect((status, data.contains('yellow'), moves), ('no_such_page', false, 2));
  });

  group('offlineRead', () {
    test('the copy is served with its age, however old, and says what isn\'t in it', () async {
      final c = await connected();
      expect((await read(c)).$1, 'ok');
      microsoft.graph.replaceFile('Noted/Trips/$lisbon.canvas', pageBytes(note(lisbon, 'Lisbon', 'The tram is red.')));
      goOffline();
      clock.time = clock.time.add(const Duration(days: 40));
      final (status, data) = await read(c);
      expect(status, 'ok');
      expect(data, allOf(contains('The tram is yellow.'), contains('40 days ago'), contains('new restrictions included')));
    });

    test('and after a restart', () async {
      final c = await connected();
      expect((await read(c)).$1, 'ok');
      await bench.stop();
      goOffline();
      clock.time = clock.time.add(const Duration(minutes: 50));
      await bench.restart();
      final (status, data) = await read(c);
      expect(status, 'ok');
      expect(data, allOf(contains('The tram is yellow.'), contains('minutes ago')));
    });

    test('folders that were never seen as they are at one moment give no answer', () async {
      final c = await connected(folders: ['Noted/Trips', 'Noted/Taxes'], binders: ['b1', 'b2']);
      expect((await read(c)).$1, 'ok');
      clock.time = clock.time.add(const Duration(minutes: 5));
      // One folder can't be asked about any more, and the other one changed since.
      microsoft.graph
        ..fail('/items/${microsoft.graph.idOf('Noted/Trips')}/', lose: true, times: 1000)
        ..replaceFile('Noted/Taxes/$form.canvas', pageBytes(note(form, 'Form 12', 'Due in May.')));
      await refused(c, OneDriveStorage.changing);
    });

    test('nothing can be chosen or allowed meanwhile, and the page says why', () async {
      await connected();
      goOffline();
      expect((await owner.page()).body, contains('OneDrive can&#39;t be reached now'));
      expect((await owner.act('default', {'binder': 'b1', 'permission': 'readAndFile'})).status, 400);
      final page = await owner.browser.get(Client(bench).target());
      expect(page.body, allOf(contains('Nothing can be allowed now'), isNot(contains('value="allow"'))));
    });
  });

  group('partialRound', () {
    test('a copy whose last round didn\'t finish is not served, before or after a restart', () async {
      final c = await connected();
      expect((await read(c)).$1, 'ok');
      microsoft.graph
        ..replaceFile('Noted/Trips/$lisbon.canvas', pageBytes(note(lisbon, 'Lisbon', 'The tram is red.')))
        ..failDownloads(lose: true, times: 1000);
      expect((await read(c)).$1, 'storage_unavailable');
      await bench.stop();
      goOffline();
      await bench.restart();
      expect((await read(c)).$1, 'storage_unavailable');
    });

    test('a first copy that isn\'t whole says so', () async {
      final c = await connected();
      microsoft.graph.failDownloads(lose: true, times: 1000);
      await done('folder_removed', {'item': microsoft.graph.idOf('Noted/Trips')});
      await done('folder', {'item': microsoft.graph.idOf('Noted/Trips')});
      await refused(c, OneDriveStorage.incomplete);
    });
  });

  test('guard: a mass removal on OneDrive is taken over, not asked about', () async {
    for (var i = 0; i < 40; i++) {
      final id = 'c${'$i'.padLeft(15, '0')}';
      microsoft.graph.addFile('Noted/Trips/$id.canvas', pageBytes(note(id, 'Day $i', 'x')));
    }
    final c = await connected();
    expect((await read(c, 'c000000000000003')).$1, 'ok');
    for (var i = 0; i < 40; i++) {
      microsoft.graph.delete('Noted/Trips/c${'$i'.padLeft(15, '0')}.canvas');
    }
    expect((await read(c, 'c000000000000003')).$1, isNot('ok'));
    expect((await read(c)).$1, 'ok');
    // The pull waits a while before it deletes, for a move in two steps.
    clock.time = clock.time.add(const Duration(minutes: 1));
    expect((await read(c)).$1, 'ok');
    expect(cached().where((p) => p.contains('c0000000')), isEmpty);
  });

  test('missingParent: a folder that is gone from OneDrive takes its binder and its copy with it', () async {
    final c = await connected(folders: ['Noted/Trips', 'Noted/Taxes'], binders: ['b1', 'b2']);
    expect((await read(c)).$1, 'ok');
    microsoft.graph.delete('Noted/Trips');
    expect((await read(c)).$1, isNot(anyOf('ok', 'storage_unavailable')));
    expect((await read(c, form)).$1, 'ok');
    await _until(() => !cached().any((p) => p.contains(lisbon)));
    goOffline();
    expect((await read(c)).$1, isNot('ok'), reason: 'and it stays away without OneDrive');
  });

  group('a folder that is gone from OneDrive while the disk is full', () {
    late FaultyDisk disk;
    late Client c;
    setUp(() => disk = FaultyDisk()..install());
    tearDown(() => disk.remove());

    // Trips and Taxes are copied and read, then there is no room and Trips is gone.
    Future<void> gone() async {
      c = await connected(folders: ['Noted/Trips', 'Noted/Taxes'], binders: ['b1', 'b2']);
      expect([(await read(c)).$1, (await read(c, form)).$1], ['ok', 'ok']);
      microsoft.graph.delete('Noted/Trips');
      disk.isFull = true;
    }

    // It is back as it was, but for the text of its page.
    void back() {
      final graph = microsoft.graph..failNoMore();
      final folder = graph.items.values.singleWhere((i) => i.name == 'Trips');
      for (final i in graph.items.values) {
        if (i == folder || i.parent == folder.id) i.gone = false;
      }
      graph
        ..rename('Noted/Trips', 'Trips')
        ..rename('Noted/Trips/$binderFileName', binderFileName)
        ..replaceFile('Noted/Trips/$lisbon.canvas', pageBytes(note(lisbon, 'Lisbon', 'The tram is back.')));
    }

    final isFresh = startsWith('\n');
    final isOld = contains('OneDrive can\'t be reached now');

    Future<void> gets(String status, Matcher says, {String page = lisbon, String? reason}) async {
      final (got, data) = await read(c, page);
      expect(got, status, reason: reason ?? data);
      expect(data, says, reason: reason);
    }

    Future<void> isAway({String reason = ''}) async {
      for (var i = 0; i < 2; i++) {
        final (status, data) = await read(c);
        expect(status, isNot('ok'), reason: reason);
        expect(data, isNot(contains('tram')), reason: reason);
      }
    }

    test('is served no more, also after a restart without network, and the other folders are when a new copy finds room', () async {
      await gone();
      disk.onDelete = (path) => path.endsWith('journal.json') ? () => disk.isFull = false : null;
      await isAway();
      expect(disk.refused, [startsWith('make ')], reason: 'the first new copy had no room, the second had');
      await gets('ok', allOf(isFresh, contains('Due in March.')), page: form);
      expect(cached().where((p) => p.contains(lisbon)), isEmpty);
      goOffline();
      await isAway(reason: 'out of reach');
      await gets('ok', isOld, page: form);
      await bench.restart();
      await isAway(reason: 'restarted, out of reach');
      microsoft.graph.failNoMore();
      await gets('ok', isFresh, page: form);
      back();
      await _until(() async => (await read(c)).$2.contains('The tram is back.'));
    });

    test('is served no more when there is no room for a new copy either; the other folders are with their age, until one changes', () async {
      await gone();
      await isAway();
      expect(cached().where((p) => p.contains(lisbon)), isEmpty);
      await gets('ok', isOld, page: form);
      microsoft.graph.replaceFile('Noted/Taxes/$form.canvas', pageBytes(note(form, 'Form 12', 'Due in May.')));
      clock.time = clock.time.add(const Duration(minutes: 1));
      await gets('storage_unavailable', contains(OneDriveStorage.changing), page: form);
      await bench.restart();
      await gets('storage_unavailable', contains(OneDriveStorage.incomplete), page: form);
      // Room again, but no network.
      disk.isFull = false;
      goOffline();
      await bench.restart();
      await isAway(reason: 'restarted, out of reach');
      microsoft.graph.failNoMore();
      await gets('ok', allOf(isFresh, contains('Due in May.')), page: form);
      await isAway();
      back();
      await _until(() async => (await read(c)).$2.contains('The tram is back.'));
    });

    test('and whose copies can\'t be ended is withheld and tried again each time it is heard, until the server restarts without network', () async {
      await gone();
      disk.keeps = (path) => path.endsWith('journal.json');
      for (var i = 0; i < 3; i++) {
        disk.refused.clear();
        expect((await read(c)).$1, isNot('ok'));
        expect(disk.refused, containsAllInOrder([startsWith('make '), 'delete journal.json']));
      }
      goOffline();
      await isAway(reason: 'out of reach');
      expect(cached(), contains(endsWith('$lisbon.canvas')));
      await bench.restart();
      await gets('ok', isOld, reason: 'a known limit');
      microsoft.graph.failNoMore();
      disk
        ..isFull = false
        ..keeps = null;
      await isAway(reason: 'heard again');
      await _until(() => !cached().any((p) => p.contains(lisbon)));
    });

    test('and is back while its copies couldn\'t be ended is served from them only once it is listed', () async {
      await gone();
      disk.keeps = (path) => path.endsWith('journal.json');
      await isAway();
      back();
      goOffline();
      await isAway(reason: 'not listed yet');
      microsoft.graph.failNoMore();
      disk
        ..isFull = false
        ..keeps = null;
      await _until(() async => (await read(c)).$1 == 'ok');
      await gets('ok', allOf(isFresh, contains('The tram is back.')));
    });

    test('isn\'t served when the server ends before the copy is deleted whole', () async {
      await gone();
      // What a stop after the journal leaves.
      disk.keeps = (path) => path.endsWith('.canvas');
      await isAway();
      expect(cached().where((p) => p.contains(lisbon)), hasLength(1));
      disk
        ..isFull = false
        ..keeps = null;
      goOffline();
      await bench.restart();
      await isAway(reason: 'restarted, out of reach');
    });

    test('isn\'t taken for gone by a listing that failed, was refused or was cut off', () async {
      await gone();
      final files = cached().toSet();
      for (final (status, lose, says) in [(503, false, isOld), (200, true, isOld), (403, false, contains(OneDriveStorage.refused))]) {
        microsoft.graph.fail('/delta', status: status, retryAfter: '1', lose: lose, times: 1000);
        if (status == 403) disk.isFull = false;
        expect((await read(c)).$2, says, reason: '$status');
        expect(cached().toSet(), files, reason: '$status');
        microsoft.graph.failNoMore();
      }
    });

    test('isn\'t heard of while its damaged copy can\'t be made anew: the old one is served with its age', () async {
      c = await connected(folders: ['Noted/Trips', 'Noted/Taxes'], binders: ['b1', 'b2']);
      microsoft.graph.addFile('Noted/Trips/c000000000000001.canvas', pageBytes(note('c000000000000001', 'Porto', 'The boat is blue.')));
      expect((await read(c, 'c000000000000001')).$1, 'ok');
      File(cached().singleWhere((p) => p.endsWith('$lisbon.canvas') && p.contains('work'))).writeAsBytesSync(utf8.encode('damaged'));
      microsoft.graph.delete('Noted/Trips');
      disk.isFull = true;
      goOffline();
      await read(c);
      microsoft.graph.failNoMore();
      // A known limit.
      await _until(() async => (await read(c, 'c000000000000001')).$1 == 'ok');
      await gets('ok', isOld, page: 'c000000000000001');
      disk.isFull = false;
      await isAway();
      expect((await read(c, 'c000000000000001')).$1, isNot('ok'));
    });

    test('and is taken off the chosen folders while its copies are deleted leaves none', () async {
      await gone();
      var asked = 0;
      disk.onDelete = (path) => !path.endsWith('journal.json')
          ? null
          : () {
              if (asked++ > 0) return;
              disk.isFull = false;
              bench.store.change('folder_removed', {'item': microsoft.graph.items.values.singleWhere((i) => i.name == 'Trips').id});
              drive().follow();
            };
      // The change of the folders reaches this call.
      expect((await read(c, form)).$1, 'try_again');
      expect(asked, greaterThan(0));
      expect((await read(c, form)).$1, 'ok');
      await _until(() => Directory('${bench.dataPath}/cache').listSync().length == 1);
      expect((await read(c)).$1, isNot('ok'));
    });
  });

  test('a page that got a restriction on OneDrive is not read any more', () async {
    final c = await connected();
    expect((await read(c)).$1, 'ok');
    microsoft.graph.replaceFile('Noted/Trips/$binderFileName', binderBytes('b1', 'Trips', access: AiAccess.guarded));
    expect((await read(c)).$1, isNot('ok'));
  });

  test('a page in two chosen folders is read from none, whatever the AI was given', () async {
    microsoft.graph.addFile('Noted/Taxes/$lisbon.canvas', pageBytes(note(lisbon, 'Lisbon', 'Another tram.')));
    final c = await connected(folders: ['Noted/Trips', 'Noted/Taxes']);
    expect((await read(c)).$1, isNot('ok'));
  });

  test('two chosen folders with one binder: the page says to remove one from the chosen folders', () async {
    microsoft.graph.addFile('Copy/$binderFileName', binderBytes('b1', 'Trips'));
    await done('storage', {'kind': 'onedrive'});
    await signInToMicrosoft();
    await choose('Noted/Trips');
    await choose('Copy');
    final page = (await owner.page()).body;
    expect(page, allOf(contains('Two folders hold this binder'), contains('remove the other from the chosen folders')));
    expect((await owner.act('default', {'binder': 'b1', 'permission': 'read'})).status, 400);
  });

  test('a file of the copy that was changed here is not read, and the copy is made anew', () async {
    final c = await connected();
    expect((await read(c)).$1, 'ok');
    final at = File(cached().singleWhere((p) => p.endsWith('$lisbon.canvas') && p.contains('work')));
    at.writeAsBytesSync(pageBytes(note(lisbon, 'Lisbon', 'Written here.')));
    // Two at once: the one that finds it second waits for the new copy too.
    for (final (status, data) in await Future.wait([read(c), read(c)])) {
      expect(data, isNot(contains('Written here.')));
      expect(status, 'ok');
      expect(data, contains('The tram is yellow.'));
    }
  });

  group('a damaged copy', () {
    // The page the damage isn't in, and the folders of the copies on the disk.
    late Client c;
    late String key;
    Future<void> damaged() async {
      microsoft.graph.addFile('Noted/Trips/$form.canvas', pageBytes(note(form, 'Form 12', 'Due in March.')));
      c = await connected();
      expect((await read(c)).$1, 'ok');
      final at = File(cached().singleWhere((p) => p.endsWith('$lisbon.canvas') && p.contains('work')));
      key = '${bench.dataPath}/cache/${at.path.split(RegExp(r'[/\\]')).reversed.skip(3).first}';
      at.writeAsBytesSync(pageBytes(note(lisbon, 'Lisbon', 'Written here.')));
    }

    List<String> copies() => [for (final e in Directory(key).listSync()) e.path.split(RegExp(r'[/\\]')).last]..sort();

    Future<void> isKept() async {
      for (var i = 0; i < 3; i++) {
        await read(c, form);
        final (status, data) = await read(c, form);
        expect(status, 'ok');
        expect(data, allOf(contains('Due in March.'), contains('OneDrive can\'t be reached now')));
      }
      expect((await read(c)).$2, isNot(contains('Written here.')));
    }

    for (final isCut in [false, true]) {
      test('is kept while a new one ${isCut ? 'doesn\'t get all its files' : 'can\'t reach OneDrive'}, also after a restart', () async {
        await damaged();
        isCut ? microsoft.graph.failDownloads(lose: true, times: 1000) : goOffline();
        await isKept();
        expect(copies(), ['1', '2']);
        await bench.restart();
        await isKept();
        microsoft.graph.failNoMore();
        final (status, data) = await read(c);
        expect(status, 'ok');
        expect(data, allOf(contains('The tram is yellow.'), isNot(contains('can\'t be reached'))));
        // Of the old one nothing stays but the file that isn't the server's own, and
        // the journal that tells so.
        await _until(() => drive().leftFiles.isNotEmpty);
        expect(drive().leftFiles, unorderedEquals([endsWith('journal.json'), endsWith('$lisbon.canvas')]));
        expect(copies(), hasLength(2));
        // The whole one is used from now on.
        goOffline();
        expect((await read(c)).$2, contains('The tram is yellow.'));
        await bench.restart();
        expect((await read(c)).$2, contains('The tram is yellow.'));
      });
    }

    for (final (what, spoil) in <(String, void Function(String))>[
      ('is removed', (at) => Directory(at).deleteSync(recursive: true)),
      ('has a journal nobody can read', (at) => File('$at/state/journal.json').writeAsStringSync('{')),
    ]) {
      test('is replaced also when the new one $what on its way', () async {
        await damaged();
        microsoft.graph.failDownloads(lose: true, times: 1000);
        await isKept();
        spoil('$key/2');
        await isKept();
        microsoft.graph.failNoMore();
        await read(c);
        expect((await read(c)).$2, contains('The tram is yellow.'));
      });
    }

    test('goes at once when the folder is gone from OneDrive', () async {
      await damaged();
      goOffline();
      await isKept();
      microsoft.graph
        ..failNoMore()
        ..delete('Noted/Trips');
      expect((await read(c, form)).$1, isNot(anyOf('ok', 'storage_unavailable')));
      goOffline();
      await bench.restart();
      expect((await read(c, form)).$1, isNot('ok'));
    });
  });

  // The copy of a folder with two pages, without the calls that read it.
  Future<FolderMirror> mirrored() async {
    final graph = microsoft.graph..addFile('Noted/Trips/$form.canvas', pageBytes(note(form, 'Form 12', 'Due in March.')));
    await connected();
    await bench.stop();
    final folder = DataFolder.open(bench.dataPath);
    final copies = Copies(CacheFolder(StoreFiles(folder)), () => false);
    final mirror = FolderMirror(
      item: graph.idOf('Noted/Trips'),
      key: 'ab' * 32,
      label: 'Trips',
      driveId: FakeGraph.driveId,
      graph: GraphClient(token: ({bool forceRefresh = false}) async => graph.expectedToken, origin: graph.origin),
      copies: copies,
      clock: clock,
    );
    addTearDown(() async {
      await mirror.stop();
      // An old copy may still be on its way out.
      await copies.idle;
      folder.close();
    });
    await mirror.refresh(1);
    return mirror;
  }

  group('a copy in which a file was changed here', () {
    late FolderMirror mirror;
    void change() => File(mirror.copy!.files.singleWhere((f) => f.name == '$lisbon.canvas').path!)
        .writeAsBytesSync(pageBytes(note(lisbon, 'Lisbon', 'Written here.')));

    test('isn\'t whole for a second reader either, before it is made anew', () async {
      mirror = await mirrored();
      final copy = mirror.copy!;
      change();
      expect(await mirror.read(copy), isNull);
      expect(await mirror.read(copy), isNull);
      await mirror.refresh(2);
      expect(await mirror.read(mirror.copy!), {binderFileName: isNotNull, '$lisbon.canvas': isNotNull, '$form.canvas': isNotNull});
    });

    test('isn\'t whole for a reader that comes while it is first made anew', () async {
      mirror = await mirrored();
      final copy = mirror.copy!;
      change();
      expect(await mirror.read(copy), isNull);
      final reached = Completer<void>(), go = Completer<void>();
      microsoft.graph.slow = (path) async {
        if (!path.endsWith('/content')) return;
        if (!reached.isCompleted) reached.complete();
        await go.future;
      };
      final running = mirror.refresh(2);
      await reached.future;
      final (now, second) = (mirror.copy, await mirror.read(copy));
      go.complete();
      await running;
      expect(now, isNull);
      expect(second, isNull);
      expect(await mirror.read(mirror.copy!), {binderFileName: isNotNull, '$lisbon.canvas': isNotNull, '$form.canvas': isNotNull});
    });

    test('goes without that file when making it anew didn\'t help, and isn\'t made anew again', () async {
      mirror = await mirrored();
      change();
      expect(await mirror.read(mirror.copy!), isNull);
      await mirror.refresh(2);
      for (var i = 3; i < 6; i++) {
        // A disk that never keeps it.
        change();
        final at = mirror.copy!.files.first.path;
        for (var reader = 0; reader < 2; reader++) {
          expect(await mirror.read(mirror.copy!), {binderFileName: isNotNull, '$lisbon.canvas': isNull, '$form.canvas': isNotNull});
        }
        await mirror.refresh(i);
        expect(mirror.copy!.files.first.path, at);
      }
    });

    // Reads the copy after [change], and again after the refresh [number]: whether the page is there.
    Future<bool> heals(int number) async {
      change();
      final first = await mirror.read(mirror.copy!);
      await mirror.refresh(number);
      if (first != null) {
        expect(first['$lisbon.canvas'], isNull);
        return false;
      }
      return (await mirror.read(mirror.copy!))!['$lisbon.canvas'] != null;
    }

    test('is made anew a second time too, and then once an hour for a disk that damages it each time', () async {
      mirror = await mirrored();
      expect(await heals(2), isTrue);
      expect(await heals(3), isTrue, reason: 'as the first time');
      final before = microsoft.graph.requests.where((r) => r.path.endsWith('/content')).length;
      for (var i = 4; i < 8; i++) {
        expect(await heals(i), isFalse);
      }
      expect(microsoft.graph.requests.where((r) => r.path.endsWith('/content')).length, before);
      clock.time = clock.time.add(const Duration(hours: 1));
      expect(await heals(8), isTrue);
      expect(await heals(9), isFalse);
    });

    test('and was never read whole since it was made anew, is made anew again after an hour, but not twice at once', () async {
      mirror = await mirrored();
      change();
      expect(await mirror.read(mirror.copy!), isNull);
      await mirror.refresh(2);
      expect(await heals(3), isFalse);
      clock.time = clock.time.add(const Duration(hours: 1));
      goOffline();
      change();
      expect(await mirror.read(mirror.copy!), isNull);
      await mirror.refresh(4);
      clock.time = clock.time.add(const Duration(hours: 1));
      // The new copy is still on its way: the old one is served without the file.
      expect(await mirror.read(mirror.copy!), {binderFileName: isNotNull, '$lisbon.canvas': isNull, '$form.canvas': isNotNull});
      microsoft.graph.failNoMore();
      await mirror.refresh(5);
      expect((await mirror.read(mirror.copy!))!['$lisbon.canvas'], isNotNull);
    });
  });

  test('a copy whose files are deleted since its folder is gone isn\'t taken for damaged by a read under way', () async {
    final mirror = await mirrored(), graph = microsoft.graph;
    final names = [for (final f in mirror.copy!.files) f.name];
    var number = 2;
    // Until damage of any file here says that making the copy anew doesn't help now.
    for (final name in [...names, names.first]) {
      File(mirror.copy!.files.singleWhere((f) => f.name == name).path!).writeAsStringSync('damaged');
      expect(await mirror.read(mirror.copy!), isNull);
      await mirror.refresh(number++);
      expect((await mirror.read(mirror.copy!))![name], isNotNull);
    }
    final copy = mirror.copy!, disk = FaultyDisk()..install();
    addTearDown(disk.remove);
    Future<Map<String, List<int>?>?>? reading;
    int? before, during;
    graph
      ..slow = ((_) async => before = mirror.rounds)
      ..delete('Noted/Trips');
    disk
      ..isFull = true
      ..onDelete = (path) => !path.endsWith('journal.json')
          ? null
          : () {
              during ??= mirror.rounds;
              File(copy.files.last.path!).deleteSync();
              reading ??= mirror.read(copy);
            };
    await mirror.refresh(number);
    expect(during, greaterThan(before!), reason: 'a read that began before asks again');
    expect(await reading, isNull);
    expect([mirror.copy, mirror.gone], [isNull, isNotNull]);
  });

  test('a file that a running round has just replaced isn\'t taken for damage', () async {
    final mirror = await mirrored(), graph = microsoft.graph;
    final copy = mirror.copy!;
    expect(await mirror.read(copy), hasLength(3));

    // The round has replaced the first page and waits for the second.
    graph
      ..replaceFile('Noted/Trips/$lisbon.canvas', pageBytes(note(lisbon, 'Lisbon', 'The tram is red.')))
      ..replaceFile('Noted/Trips/$form.canvas', pageBytes(note(form, 'Form 12', 'Due in May.')));
    final reached = Completer<void>(), go = Completer<void>();
    var asked = 0;
    graph.slow = (path) async {
      if (!path.endsWith('/content') || ++asked < 2) return;
      if (!reached.isCompleted) reached.complete();
      await go.future;
    };
    final running = mirror.refresh(2);
    await reached.future;
    expect(await mirror.read(copy), isNull);
    go.complete();
    await running;
    expect(mirror.copy, isNotNull, reason: 'the copy is whole again');
    graph.fail('/v1.0/', lose: true, times: 1000);
    await mirror.refresh(3);
    expect(await mirror.read(mirror.copy!), hasLength(3), reason: 'and still there without OneDrive');
  });

  test('a folder that is removed while it is copied is not copied to its end', () async {
    for (var i = 0; i < 40; i++) {
      final id = 'c${'$i'.padLeft(15, '0')}';
      microsoft.graph.addFile('Noted/Trips/$id.canvas', pageBytes(note(id, 'Day $i', 'x')));
    }
    await done('storage', {'kind': 'onedrive'});
    await signInToMicrosoft();
    final reached = Completer<void>(), go = Completer<void>();
    microsoft.graph.slow = (path) async {
      if (!path.endsWith('/content')) return;
      if (!reached.isCompleted) reached.complete();
      await go.future;
    };
    await choose('Noted/Trips');
    final running = drive().discover();
    await reached.future;
    // As the setup page does it, which would wait for the copy first.
    bench.store.change('folder_removed', {'item': microsoft.graph.idOf('Noted/Trips')});
    drive().follow();
    go.complete();
    await running;
    await _until(() => cached().isEmpty);
    expect(microsoft.graph.requests.where((r) => r.path.endsWith('/content')).length, lessThan(20));
  });

  test('partialRound: a file of somebody else in a page\'s place doesn\'t hide the page', () async {
    final c = await connected();
    final work = File(cached().singleWhere((p) => p.endsWith('$lisbon.canvas') && p.contains('work'))).parent.path;
    File('$work/$form.canvas').writeAsStringSync('mine');
    microsoft.graph.addFile('Noted/Trips/$form.canvas', pageBytes(note(form, 'Form 12', 'Due in March.')));
    final (status, data) = await read(c, form);
    expect((status, data.contains('Due in March.')), ('ok', true));
  });

  test('a page OneDrive refuses to give is left out, and the others are read', () async {
    final c = await connected();
    microsoft.graph
      ..addFile('Noted/Trips/$form.canvas', pageBytes(note(form, 'Form 12', 'Due in March.')))
      ..fail('/items/${microsoft.graph.idOf('Noted/Trips/$form.canvas')}/content', status: 403, times: 1000);
    expect((await read(c, form)).$1, 'no_such_page');
    expect((await read(c)).$1, 'ok');
  });

  test('a file nobody knows in the copy is left there and named on the page', () async {
    await connected();
    final work = Directory('${bench.dataPath}/cache').listSync(recursive: true).whereType<Directory>().firstWhere((d) => d.path.endsWith('work'));
    File('${work.path}/mine.txt').writeAsStringSync('mine');
    await done('microsoft-signout');
    await _until(() => drive().leftFiles.isNotEmpty);
    expect(cached().map((p) => p.split(RegExp(r'[/\\]')).last), ['mine.txt']);
    expect((await owner.page()).body, contains('mine.txt'));
  });

  test('a copy that was half made or half deleted when the server ended goes at the next start', () async {
    final key = 'ab' * 32;
    await bench.stop();
    for (final path in ['1/work', '2']) {
      Directory('${bench.dataPath}/cache/$key/$path').createSync(recursive: true);
    }
    await bench.restart();
    await _until(() => !Directory('${bench.dataPath}/cache/$key').existsSync());
    expect(drive().leftFiles, isEmpty);
  });

  group('the setup page says', () {
    setUp(() async {
      await done('storage', {'kind': 'onedrive'});
    });

    for (final isFilingOn in [false, true]) {
      test('what the data folder gives away, with filing ${isFilingOn ? 'on' : 'off'}', () async {
        await bench.stop();
        bench.onDrive = (files, store) => driveOn(microsoft, files: files, store: store, clock: clock, isFilingOn: isFilingOn);
        await bench.restart();
        owner = Owner(bench);
        await owner.signIn();
        const says =
            'Anyone who can open its data folder can read the copies, and can read, change and delete everything in this OneDrive, whether filing is on or off.';
        expect((await owner.page()).body, contains(says), reason: 'before the sign-in');
        await signInToMicrosoft();
        expect((await owner.page()).body, contains(says));
      });

      test('what filing ${isFilingOn ? 'writes' : 'being off means for a connection that may file'}', () async {
        await bench.stop();
        bench.onDrive = (files, store) => driveOn(microsoft, files: files, store: store, clock: clock, isFilingOn: isFilingOn);
        await bench.restart();
        owner = Owner(bench);
        await owner.signIn();
        final page = (await owner.page()).body;
        const writes = 'Filing adds the entry to Inbox.md in the binder&#39;s folder on your OneDrive, and makes that file when there is none.';
        const reads = 'Filing to inboxes is switched off: a connection that may read and file only reads';
        expect(page, contains(isFilingOn ? writes : reads));
        expect(page, isNot(contains(isFilingOn ? reads : writes)));
        // Never broken after its hyphens on a narrow screen.
        if (!isFilingOn) expect(page, contains('<code>--onedrive-filing</code>'));
        expect(page, contains('code{white-space:nowrap}'));
      });
    }

    test('that a page in a folder that isn\'t chosen doesn\'t restrict its copy', () async {
      await signInToMicrosoft();
      expect((await owner.page()).body, contains('A restriction has to be on the page in a folder you choose: one set only on a copy in another folder doesn&#39;t hold here.'));
    });

    test('that a sign-out keeps the folders and permissions for the same account', () async {
      await signInToMicrosoft();
      const kept = 'The chosen folders and the permissions are kept for when you sign in with the same account again.';
      expect((await owner.page()).body, contains(kept));
      await done('microsoft-signout');
      expect((await owner.page()).body, contains(kept));
    });

    test('that it still waits for Microsoft, on every load', () async {
      await done('microsoft-start');
      for (var i = 0; i < 2; i++) {
        expect((await owner.page()).body, contains('Microsoft hasn&#39;t confirmed the sign-in yet.'));
      }
      microsoft.approve();
      await clock.poll(signIn());
      expect((await owner.page()).body, isNot(contains('hasn&#39;t confirmed')));
    });

    test('to choose a folder while there is none, and otherwise that no binder was found', () async {
      await signInToMicrosoft();
      var page = (await owner.page()).body;
      expect(page, allOf(contains('Choose a binder&#39;s folder above first.'), isNot(contains('No binder was found'))));
      await choose('Noted/Trips');
      microsoft.graph.delete('Noted/Trips');
      page = (await owner.page()).body;
      expect(page, allOf(contains('No binder was found.'), isNot(contains('folder above first'))));
    });

    test('what the owner can do, and not what an AI is told of the owner', () async {
      Future<void> says(String text) async {
        final consent = await owner.browser.get(Client(bench).target());
        for (final body in [(await owner.page()).body, consent.body]) {
          expect(body, contains(text));
          expect(body, isNot(contains('ts owner')));
        }
      }

      await says('The server isn&#39;t signed in to OneDrive now. Sign in to Microsoft to go on.');
      await signInToMicrosoft();
      await choose('Noted/Trips');
      microsoft.graph.fail('/delta', status: 403, times: 1000);
      await says('Microsoft doesn&#39;t let the server read one of the chosen folders. Look at it on OneDrive, or sign out of Microsoft and in again.');
    });

    test('at the folders what is wrong with one, and leads back to them', () async {
      await signInToMicrosoft();
      final a = await owner.act('folder', {'item': microsoft.graph.idOf('Photos')});
      expect(a.status, 400);
      const problem = 'That folder holds no binder.';
      expect(problem.allMatches(a.body), hasLength(1));
      expect(a.body.indexOf(problem), greaterThan(a.body.indexOf('id="folders"')));
      expect(a.body.indexOf('id="folders"'), greaterThan(0));
      for (final page in [a.body, (await owner.page()).body, (await owner.browser.get('/setup?folder=${microsoft.graph.idOf('Noted')}')).body]) {
        final links = RegExp('href="/setup\\?folder=[^"]*"').allMatches(page).map((m) => m[0]!);
        expect(links, isNotEmpty);
        expect(links, everyElement(endsWith('#folders"')));
      }
      final choose = (await owner.browser.get('/setup?folder=${microsoft.graph.idOf('Noted')}')).body;
      expect(choose, contains('action="/setup#folders"'));
      // Nowhere to say it at: at the top.
      await done('microsoft-signout');
      expect((await owner.act('folder', {'item': 'nowhere'})).body, contains('role="alert"'));
    });
  });

  test('looking for a folder: only one with a binder can be chosen', () async {
    await done('storage', {'kind': 'onedrive'});
    await signInToMicrosoft();
    final top = (await owner.browser.get('/setup?folder=')).body;
    expect(top, allOf(contains('Your OneDrive'), contains('Noted'), contains('Photos'), isNot(contains('>Choose<'))));
    final inside = (await owner.browser.get('/setup?folder=${microsoft.graph.idOf('Noted')}')).body;
    expect(inside, allOf(contains('Trips'), contains('>Choose<'), contains('>Up<')));
    expect((await owner.act('folder', {'item': microsoft.graph.idOf('Photos')})).status, 400);
    expect((await owner.act('folder', {'item': 'nowhere'})).status, 400);
    await choose('Noted/Trips');
    expect((await owner.act('folder', {'item': microsoft.graph.idOf('Noted/Trips')})).status, 400, reason: 'chosen already');
    expect((await owner.page()).body, contains('Folder: Noted&#47;Trips'));
  });

  test('looking for a folder Microsoft refuses says so, and not that OneDrive is out of reach', () async {
    await done('storage', {'kind': 'onedrive'});
    await signInToMicrosoft();
    final at = '/setup?folder=${microsoft.graph.idOf('Noted')}';
    microsoft.graph.fail('/items/', status: 403, times: 1000);
    expect((await owner.browser.get(at)).body, contains('Microsoft doesn&#39;t let this server open that folder.'));
    microsoft.graph.failNoMore();
    goOffline();
    expect((await owner.browser.get(at)).body, contains('OneDrive can&#39;t be reached now.'));
  });

  test('settings of another storage give nothing until the owner chooses this one', () async {
    final c = await connected();
    await bench.stop();
    final onDrive = bench.onDrive;
    bench.onDrive = null;
    await bench.restart();
    expect((await read(c)).$1, isNot('ok'));
    owner = Owner(bench);
    await owner.signIn();
    expect((await owner.page()).body, contains('The settings you have are for another storage'));
    expect((await owner.browser.get(Client(bench).target())).body, isNot(contains('value="allow"')));
    await done('storage', {'kind': 'local'});
    expect(bench.store.state.defaults, isEmpty);
    await bench.stop();
    bench.onDrive = onDrive;
    await bench.restart();
    expect((await read(c)).$1, isNot('ok'));
    // Nothing is chosen on OneDrive any more.
    await _until(() => cached().isEmpty);
  });

  test('allowedOrigins, onlyInboxWrites: only the sign-in gets a POST and only Graph gets the token', () async {
    final c = await connected();
    expect((await read(c)).$1, 'ok');
    await owner.browser.get('/setup?folder=');
    await done('microsoft-signout');
    final graph = microsoft.graph.requests;
    expect(graph, isNotEmpty);
    expect(graph.map((r) => r.method).toSet(), {'GET'});
    for (final r in graph) {
      expect(r.authorization == null, !r.path.startsWith('/v1.0/'), reason: r.path);
    }
    expect(microsoft.forms.map((f) => f['path']).toSet(), {'/common/oauth2/v2.0/devicecode', '/common/oauth2/v2.0/token'});
  });

  test('a stop during a round ends it, and nothing is written afterwards', () async {
    await connected();
    final reached = Completer<void>(), go = Completer<void>();
    microsoft.graph
      ..replaceFile('Noted/Trips/$lisbon.canvas', pageBytes(note(lisbon, 'Lisbon', 'The tram is red.')))
      ..slow = (path) async {
        if (!path.endsWith('/content')) return;
        if (!reached.isCompleted) reached.complete();
        await go.future;
      };
    final running = drive().discover();
    await reached.future;
    await bench.stop();
    final after = {for (final p in cached()) p: File(p).lastModifiedSync()};
    go.complete();
    await running;
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect({for (final p in cached()) p: File(p).lastModifiedSync()}, after);
  });

  test('a call waits no longer than it may, and is told that the copy is on its way', () async {
    await done('storage', {'kind': 'onedrive'});
    await signInToMicrosoft();
    await choose('Noted/Trips');
    await done('default', {'binder': 'b1', 'permission': 'read'});
    final c = Client(bench);
    await c.connect(owner.browser);
    await done('folder_removed', {'item': microsoft.graph.idOf('Noted/Trips')});
    await bench.stop();
    wait = const Duration(milliseconds: 200);
    await bench.restart();
    owner = Owner(bench);
    await owner.signIn();
    final go = Completer<void>();
    addTearDown(() => go.isCompleted ? null : go.complete());
    await choose('Noted/Trips');
    microsoft.graph.slow = (path) => path.endsWith('/content') ? go.future : Future.value();
    microsoft.graph.replaceFile('Noted/Trips/$lisbon.canvas', pageBytes(note(lisbon, 'Lisbon', 'The tram is red.')));
    await refused(c, OneDriveStorage.loading);
    go.complete();
  });

  for (final (what, stamps) in [('with file stamps', true), ('without them', false)]) {
    test('volumeMatrix: $what a copy is read, renewed, kept over a restart and deleted, and the token renewed', () async {
      noFileStampsForTest = !stamps;
      addTearDown(() => noFileStampsForTest = false);
      final c = await connected();
      expect((await read(c)).$2, contains('The tram is yellow.'));
      microsoft.graph
        ..replaceFile('Noted/Trips/$lisbon.canvas', pageBytes(note(lisbon, 'Lisbon', 'The tram is red.')))
        ..addFile('Noted/Trips/$form.canvas', pageBytes(note(form, 'Form 12', 'Due in March.')));
      expect((await read(c)).$2, contains('The tram is red.'));
      expect((await read(c, form)).$1, 'ok');
      microsoft.graph.delete('Noted/Trips/$form.canvas');
      expect((await read(c, form)).$1, 'no_such_page');
      clock.time = clock.time.add(const Duration(hours: 2));
      expect((await read(c)).$1, 'ok');
      expect(File('${bench.dataPath}/${FileTokenStore.name}').readAsStringSync(), contains(microsoft.refresh));
      await bench.restart();
      expect((await read(c)).$2, contains('The tram is red.'));
      owner = Owner(bench);
      await owner.signIn();
      await done('microsoft-signout');
      await _until(() => cached().isEmpty);
      expect(drive().leftFiles, isEmpty);
    });
  }

  test('volumeMatrix: a page another program has open is renewed or kept as it was, and never read half', () async {
    final c = await connected();
    final at = cached().singleWhere((p) => p.endsWith('$lisbon.canvas') && p.contains('work'));
    final open = File(at).openSync();
    try {
      microsoft.graph.replaceFile('Noted/Trips/$lisbon.canvas', pageBytes(note(lisbon, 'Lisbon', 'The tram is red.')));
      final (status, data) = await read(c);
      // Windows can refuse to replace a file that is open; the others replace it.
      expect((status, data.contains('The tram is red.')), anyOf(('ok', true), Platform.isWindows ? ('storage_unavailable', false) : ('ok', true)));
    } finally {
      open.closeSync();
    }
    expect((await read(c)).$2, contains('The tram is red.'));
  });
}

Future<void> _until(FutureOr<bool> Function() isSo) async {
  final since = Stopwatch()..start();
  while (!await isSo()) {
    if (since.elapsed > const Duration(seconds: 10)) fail('It didn\'t come about.');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

/// Fails at the [_at]th thing that is done to a file.
final class _Failing extends StoreFiles {
  _Failing(super.folder, this._at);

  final int _at;
  int _done = 0;

  void _next() {
    if (_done++ == _at) throw const FileSystemException('failed');
  }

  @override
  void dropTemporary(String name) {
    _next();
    super.dropTemporary(name);
  }

  @override
  void create(String name, List<int> bytes) {
    _next();
    super.create(name, bytes);
    _next();
  }

  @override
  void replace(String from, String to) {
    _next();
    super.replace(from, to);
  }
}
