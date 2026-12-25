// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_connector/src/filing.dart';
import 'package:noted_core/noted_core_read.dart';

import '../../noted_sync/test/fake_graph.dart' show FakeGraph, FaultBody;
import '../../noted_sync/test/faulty_disk.dart';
import 'support/drive_bench.dart';

/// What Microsoft answers while an entry is filed, and what the server's copy of the
/// folder is worth after it.
void main() {
  late DriveBench d;

  Future<void> start({bool isMissing = false}) async {
    d = await DriveBench.start(holding: isMissing ? null : inboxWith(['Milk']));
    addTearDown(d.close);
    expect((await d.ai.call('read_page', {'page_id': lisbon})).$1, 'ok');
  }

  Future<String> read([String page = lisbon, Client? by]) async => (await (by ?? d.ai).call('read_page', {'page_id': page})).$1;
  void goOffline() => d.graph
    ..failNoMore()
    ..fail('/v1.0/', lose: true, times: 1000);

  // What is served of the old copy while OneDrive is out of reach, now and after a
  // restart, and then what once it lists the folder again.
  Future<List<String>> after() async {
    goOffline();
    final said = [await read()];
    await d.restart();
    said.add(await read());
    d.graph.failNoMore();
    said.add(await read());
    return said;
  }

  const withheld = ['storage_unavailable', 'storage_unavailable', 'ok'], served = ['ok', 'ok', 'ok'];

  List<String> marks() => [
    for (final f in Directory('${d.bench.dataPath}/cache').listSync(recursive: true))
      if (f.path.endsWith('refused')) f.path,
  ];

  // Holds the next request whose path contains [part]: completes the first when it has
  // come, and lets it go on with the second.
  (Future<void>, void Function()) hold(String part) {
    final came = Completer<void>(), go = Completer<void>();
    d.graph.slow = (path) async {
      if (!path.contains(part) || came.isCompleted) return;
      came.complete();
      await go.future;
    };
    return (came.future, go.complete);
  }

  test('the folder is listed for the copy and refused to the filing: the old pages stay withheld until it is listed again', () async {
    await start();
    d.graph.fail('/items/${d.folder}/children', status: 403);
    expect(await d.file('Ours', 'e'), ('not_filed', RemoteFiling.denied));
    expect(await after(), withheld);
    goOffline();
    expect(await read(), 'ok', reason: 'an outage is one again');
  });

  group('each answer to each request', () {
    // The last of each: whether the copy is withheld after it.
    final listing = ('the listing', (FakeGraph g) => '/items/${g.idOf('Noted/Trips')}/children');
    final download = ('the download', (FakeGraph g) => '/items/${g.idOf(DriveBench.inbox)}/content');
    final item = ('the look at the file', (FakeGraph g) => '/items/${g.idOf(DriveBench.inbox)}');
    final binder = ('the look at the binder file', (FakeGraph g) => ':/$binderFileName');
    final session = ('the session', (FakeGraph g) => '/createUploadSession');
    final upload = ('the bytes', (FakeGraph g) => '/upload/');
    final commit = ('the commit', (FakeGraph g) => ':/Inbox.md');

    void row((String, String Function(FakeGraph)) request, Map<int, (String, String?, bool)> answers) {
      for (final MapEntry(key: status, value: (said, why, isWithheld)) in answers.entries) {
        final what = status == 0 ? 'no answer' : '$status';
        test('$what to ${request.$1}: $said, and the copy is ${isWithheld ? 'withheld' : 'served'}', () async {
          await start();
          final part = request.$2(d.graph);
          // Only what the filing asks for: its refresh is over with the first listing.
          var isFiling = false;
          final other = d.graph.onRequest;
          d.graph.onRequest = (path) {
            other?.call(path);
            if (isFiling || !path.endsWith('/items/${d.folder}/children')) return;
            isFiling = true;
            d.graph.fail(part, status: status == 0 ? 503 : status, lose: status == 0, times: 1000);
          };
          expect(await d.file('Ours', 'e'), (said, why));
          expect(await after(), isWithheld ? withheld : served);
        });
      }
    }

    for (final r in [listing, download, item, binder]) {
      final isListing = r == listing;
      row(r, {
        403: ('not_filed', RemoteFiling.denied, isListing),
        401: ('not_filed', RemoteFiling.signedOut, true),
        404: ('not_filed', r == binder ? RemoteFiling.binderChanged : RemoteFiling.noFolder, false),
        429: ('not_filed', RemoteFiling.busy, false),
        500: ('not_filed', RemoteFiling.unreachable, false),
        0: ('not_filed', RemoteFiling.unreachable, false),
      });
    }
    for (final r in [session, upload]) {
      row(r, {
        403: ('not_filed', RemoteFiling.refused, false),
        401: ('not_filed', RemoteFiling.signedOut, r == session),
        404: ('not_filed', RemoteFiling.refused, false),
        429: ('not_filed', RemoteFiling.busy, false),
        503: ('not_filed', RemoteFiling.busy, false),
        500: ('not_filed', RemoteFiling.unreachable, false),
        507: ('not_filed', RemoteFiling.full, false),
        0: ('not_filed', RemoteFiling.unreachable, false),
      });
    }
    row(commit, {
      for (final status in [403, 401, 404]) status: ('not_filed', RemoteFiling.refused, false),
      for (final status in [429, 500, 503, 0]) status: ('unknown', RemoteFiling.lost, false),
      507: ('not_filed', RemoteFiling.full, false),
    });

    for (final status in [403, 401, 404, 429, 500, 503]) {
      final isRefused = status < 429;
      test('$status to the commit that makes the inbox: ${isRefused ? 'not_filed' : 'looked at again, and filed'}; the copy is served', () async {
        await start(isMissing: true);
        d.graph.failCommit(status, FaultBody.whole);
        expect(await d.file('Ours', 'e'), isRefused ? ('not_filed', RemoteFiling.refused) : ('filed', null));
        expect(await after(), served);
      });
    }

    test('401 from the address of a download, which the sign-in isn\'t sent to: no sign-out', () async {
      await start();
      d.graph.fail('/storage/${d.graph.idOf(DriveBench.inbox)}/', status: 401, times: 1000);
      expect(await d.file('Ours', 'e'), ('not_filed', RemoteFiling.unreachable));
      expect(await after(), served);
    });

    for (final status in [401, 403]) {
      test('$status to the listing, whose body breaks off: withheld', () async {
        await start();
        d.graph.fail('/items/${d.folder}/children', status: status, times: 1000, body: FaultBody.breaksOff);
        expect((await d.file('Ours', 'e')).$1, 'not_filed');
        expect(await after(), withheld);
      });
    }

    test('the sign-in ends while an entry is filed: withheld', () async {
      await start();
      // The filing asks for a new token, and Microsoft gives none.
      d.graph.fail('/createUploadSession', status: 401, times: 1000);
      d.microsoft.renewError = 'invalid_grant';
      expect(await d.file('Ours', 'e'), ('not_filed', RemoteFiling.signedOut));
      goOffline();
      expect(await read(), 'storage_unavailable');
      expect(marks(), isNotEmpty);
    });
  });

  group('a listing of the folder', () {
    // The second call's refresh has its listing or waits for it, and the first one's
    // filing is refused then.
    Future<String> cross(String held, FutureOr<void> Function() before) async {
      await start();
      final other = await d.connect();
      await read(lisbon, other);
      final (filing, refuse) = hold('/items/${d.folder}/children');
      final filed = d.file('Ours', 'e');
      await filing;
      await before();
      final late = d.graph.slow!;
      final (reading, go) = hold(held);
      final mine = d.graph.slow!;
      d.graph.slow = (path) async {
        await late(path);
        await mine(path);
      };
      final answer = read(lisbon, other);
      await reading;
      d.graph.fail('/items/${d.folder}/children', status: 403);
      refuse();
      expect((await filed).$1, 'not_filed');
      go();
      return await answer;
    }

    void change() => d.graph.replaceFile('Noted/Trips/$lisbon.canvas', utf8.encode(writePage(note(lisbon, 'Lisbon', 'The tram is red.'))));

    test('that came before the refusal doesn\'t end it: the call that made it gets nothing', () async {
      expect(await cross('/content', change), 'storage_unavailable');
      expect(await after(), withheld);
    });

    test('that came before it, for a copy made anew: withheld too', () async {
      expect(
        await cross('/content', () {
          final page = Directory('${d.bench.dataPath}/cache')
              .listSync(recursive: true)
              .whereType<File>()
              .singleWhere((f) => f.path.endsWith('$lisbon.canvas') && f.path.contains('work'));
          page.writeAsStringSync('damaged');
          change();
        }),
        'storage_unavailable',
      );
      expect(await after(), withheld);
    });

    test('that comes after it ends it, for the next call', () async {
      expect(await cross('/delta', change), 'try_again');
      expect(await read(), 'ok');
      expect(marks(), isEmpty);
      expect(await after(), served);
    });
  });

  group('ends what is under way', () {
    test('the filing of another connection to another binder: nothing is sent after it', () async {
      await start();
      d.graph
        ..addFile('Noted/Taxes/$binderFileName', binderFile('b2', 'Taxes'))
        ..addFile('Noted/Taxes/$form.canvas', utf8.encode(writePage(note(form, 'Form 12', 'Due in March.'))))
        ..addFile('Noted/Taxes/$inboxFileName', inboxWith([]));
      await d.press('folder', {'item': d.graph.idOf('Noted/Taxes')});
      await d.press('default', {'binder': 'b2', 'permission': 'readAndFile'});
      await d.press('bind', {'binder': 'b2', 'phrase': 'blue heron', 'fallback': 'nothing'});
      final other = await d.connect();
      final (came, go) = hold('/createUploadSession');
      final second = other.call('file_to_inbox', {'text': 'Theirs', 'entry_id': 'e', 'project_key': 'blue heron', 'binder': 'Taxes'});
      await came;
      d.graph.fail('/items/${d.folder}/children', status: 403);
      expect(await d.file('Ours', 'e'), ('not_filed', RemoteFiling.denied));
      go();
      expect(await second, ('not_filed', RemoteFiling.withdrawn));
      expect(d.graph.writes(WriteStep.commit), isEmpty);
    });
  });

  group('a refusal that comes late', () {
    test('to a folder that is no longer chosen: it holds when the folder is chosen again, until it is listed', () async {
      await start();
      final (came, go) = hold('/items/${d.folder}/children');
      final filed = d.file('Ours', 'e');
      await came;
      await d.press('folder_removed', {'item': d.folder});
      d.graph.fail('/items/${d.folder}/children', status: 403);
      go();
      expect((await filed).$1, 'not_filed');
      expect(marks(), hasLength(1));
      await d.press('folder', {'item': d.folder});
      await d.press('default', {'binder': 'b1', 'permission': 'readAndFile'});
      await d.press('grant', {'connection': d.ai.connectionId, 'binder': 'b1', 'permission': 'readAndFile'});
      d.graph.failNoMore();
      expect(await read(), 'ok');
      expect(marks(), isEmpty);
    });

    test('to another account than the one that is signed in now: its folder is served', () async {
      await start();
      final (came, go) = hold('/items/${d.folder}/children');
      final filed = d.file('Ours', 'e');
      await came;
      await d.press('microsoft-signout');
      d.microsoft.account = 'account-2';
      await d.signIn();
      await d.press('folder', {'item': d.folder});
      await d.press('grant', {'connection': d.ai.connectionId, 'binder': 'b1', 'permission': 'read'});
      expect(await read(), 'ok');
      d.graph.fail('/items/${d.folder}/children', status: 403);
      go();
      expect((await filed).$1, 'not_filed');
      expect(await after(), served);
    });
  });

  group('the mark', () {
    late FaultyDisk disk;
    setUp(() => disk = FaultyDisk()..install());
    tearDown(() => disk.remove());

    // The data folder as it is now, on which a server that was killed starts.
    Directory snapshot() {
      final from = Directory(d.bench.dataPath), to = Directory('${d.bench.temp.path}/snapshot')..createSync();
      for (final e in from.listSync(recursive: true)) {
        final at = '${to.path}${e.path.substring(from.path.length)}';
        if (e is Directory) Directory(at).createSync(recursive: true);
        if (e is File && !e.path.endsWith('lock')) (File(at)..createSync(recursive: true)).writeAsBytesSync(e.readAsBytesSync());
      }
      return to;
    }

    Future<String> startOn(Directory kept) async {
      goOffline();
      await d.bench.stop();
      for (final name in ['cache']) {
        Directory('${d.bench.dataPath}/$name').deleteSync(recursive: true);
        Directory('${kept.path}/$name').renameSync('${d.bench.dataPath}/$name');
      }
      await d.restart();
      return read();
    }

    test('a server killed before Microsoft\'s answer has seen no refusal; one killed after it has', () async {
      for (final isAnswered in [false, true]) {
        await start();
        late Directory kept;
        d.graph.fail('/items/${d.folder}/children', status: 403);
        if (!isAnswered) {
          d.graph.onRequest = (path) {
            if (path.endsWith('/items/${d.folder}/children')) kept = snapshot();
          };
        }
        expect((await d.file('Ours', 'e')).$1, 'not_filed');
        if (isAnswered) kept = snapshot();
        d.graph.onRequest = null;
        expect(await startOn(kept), isAnswered ? 'storage_unavailable' : 'ok');
      }
    });

    test('that can\'t be written: the copy is ended instead', () async {
      await start();
      d.graph.fail('/items/${d.folder}/children', status: 403);
      disk.isFull = true;
      expect((await d.file('Ours', 'e')).$1, 'not_filed');
      expect(disk.refused, contains('make refused'));
      goOffline();
      expect(await read(), 'storage_unavailable');
      disk.isFull = false;
      expect([
        for (final f in Directory('${d.bench.dataPath}/cache').listSync(recursive: true))
          if (f is File) f.path,
      ], isEmpty);
      expect(await after(), withheld);
    });

    test('that can\'t be removed: withheld, until it can', () async {
      await start();
      d.graph.fail('/items/${d.folder}/children', status: 403);
      expect((await d.file('Ours', 'e')).$1, 'not_filed');
      final inIt = File('${marks().single}/x')..createSync();
      expect(await read(), 'storage_unavailable', reason: 'listed again');
      inIt.deleteSync();
      expect(await read(), 'ok');
      expect(marks(), isEmpty);
    });

    test('stays when the folder is gone from OneDrive', () async {
      await start();
      d.graph.fail('/items/${d.folder}/children', status: 403);
      expect((await d.file('Ours', 'e')).$1, 'not_filed');
      d.graph.delete('Noted/Trips');
      expect(await read(), 'storage_unavailable');
      expect(marks(), hasLength(1));
      goOffline();
      await d.restart();
      expect(await read(), 'storage_unavailable');
    });
  });

  test('a server that is stopped while Microsoft answers ends, and one that got the answer keeps it', () async {
    await start();
    final (came, go) = hold('/items/${d.folder}/children');
    d.graph.fail('/items/${d.folder}/children', status: 403);
    unawaited(d.file('Ours', 'e').then((_) {}, onError: (_) {}));
    await came;
    final stopped = d.bench.stop();
    go();
    await stopped;
    final isKept = marks().isNotEmpty;
    goOffline();
    await d.restart();
    expect(await read(), isKept ? 'storage_unavailable' : 'ok');
  });
}
