// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:noted_core/noted_core.dart' show inboxFileMaxBytes;
import 'package:noted_sync/noted_sync.dart';

import 'fake_graph.dart';

const at = 'Noted/Trips/Inbox.md';

Uint8List text(String s) => Uint8List.fromList(utf8.encode(s));
bool go() => true;

void main() {
  late FakeGraph fake;
  late GraphInbox inbox;
  late String folder;
  var refreshes = 0;

  final refused = <String>[];

  GraphInbox over(http.Client client) {
    addTearDown(client.close);
    return GraphInbox(
      GraphClient(
        origin: fake.origin,
        client: client,
        maxThrottleRetries: 0,
        timeout: const Duration(milliseconds: 500),
        token: ({bool forceRefresh = false}) async {
          if (forceRefresh) {
            refreshes++;
            return fake.expectedToken;
          }
          return 'tok';
        },
      ),
      FakeGraph.driveId,
      client: client,
      onFolderRefused: () => refused.add('folder'),
      onSignInRefused: () => refused.add('sign-in'),
    );
  }

  setUp(() async {
    refused.clear();
    fake = await FakeGraph.start();
    folder = fake.addFolder('Noted/Trips');
    refreshes = 0;
    inbox = over(http.Client());
  });
  tearDown(() => fake.close());

  Future<RemoteInboxFile> found() async =>
      await inbox.read(folder) as RemoteInboxFile;
  String now() => utf8.decode(fake.lookup(at)!.bytes);
  const landed = (end: RemoteWriteEnd.landed, wasSent: true);

  group('says at once what is refused for good', () {
    const binder = 'Noted/Trips/noted-binder.json';
    Future<void> end(Future<Object?> call) async {
      try {
        await call;
      } on Exception {
        // What a filing makes of it is tested there.
      }
    }

    // Each request, what its 403 says, and what its 401 says.
    final requests = <(String, String Function(), Future<Object?> Function(), List<String>, List<String>)>[
      ('the listing', () => '/items/$folder/children', () => inbox.read(folder), ['folder'], ['sign-in']),
      ('the download', () => '/content', () => inbox.read(folder), [], ['sign-in']),
      ('the item', () => '/items/${fake.idOf(at)}', () => inbox.read(folder), [], ['sign-in']),
      ('the address of the download', () => '/storage/', () => inbox.read(folder), [], []),
      ('the binder file', () => ':/noted-binder.json', () => inbox.hasBinderFile(folder, text('one')), [], ['sign-in']),
      ('its download', () => '/content', () => inbox.hasBinderFile(folder, text('one')), [], ['sign-in']),
      ('the session', () => '/createUploadSession', () async => inbox.replace(folder, await found(), text('two'), go), [], ['sign-in']),
      ('the bytes', () => '/upload/', () async => inbox.replace(folder, await found(), text('two'), go), [], []),
      ('the commit', () => ':/Inbox.md', () async => inbox.replace(folder, await found(), text('two'), go), [], []),
    ];
    for (final (what, part, call, of403, of401) in requests) {
      test(what, () async {
        fake
          ..addFile(at, text('one'))
          ..addFile(binder, text('one'));
        for (final (status, says) in [(403, of403), (401, of401), (404, []), (429, []), (500, [])]) {
          refused.clear();
          fake.fail(part(), status: status, times: 1000);
          await end(call());
          expect(refused, says, reason: '$status');
          fake.failNoMore();
        }
        refused.clear();
        fake.fail(part(), lose: true, times: 1000);
        await end(call());
        expect(refused, isEmpty, reason: 'no answer');
      });
    }

    test('before the call ends', () async {
      fake.fail('/children', status: 403);
      final order = <String>[];
      await inbox.read(folder).then((_) {}, onError: (_) => order.addAll([...refused, 'ended']));
      expect(order, ['folder', 'ended']);
    });
  });

  group('hasBinderFile', () {
    const binder = 'Noted/Trips/noted-binder.json';
    Future<bool> has() => inbox.hasBinderFile(folder, text('one'));

    test('is so for the same bytes under the exact name only', () async {
      expect(await has(), isFalse);
      fake.addFile(binder, text('one'));
      expect(await has(), isTrue);
      fake.replaceFile(binder, text('two'));
      expect(await has(), isFalse, reason: 'other bytes as long');
      fake.replaceFile(binder, text('one more'));
      expect(await has(), isFalse);
      fake.replaceFile(binder, text('one'));
      fake.rename(binder, 'Noted-Binder.json');
      expect(await has(), isFalse);
      fake.delete(binder);
      fake.addFolder(binder);
      expect(await has(), isFalse);
      fake.delete(binder);
      fake.addSpecial(binder, 'remoteItem');
      expect(await has(), isFalse);
    });

    test('is not so when it changes while it is read', () async {
      for (final change in <void Function()>[
        () => fake.replaceFile(binder, text('two')),
        () => fake.rename(binder, 'Other.json'),
        () => fake.move(binder, 'Noted'),
      ]) {
        fake.addFile(binder, text('one'));
        fake.onRequest = (path) {
          if (!path.startsWith('/storage/')) return;
          fake.onRequest = null;
          change();
        };
        expect(await has(), isFalse);
        for (final left in [binder, 'Noted/noted-binder.json']) {
          if (fake.lookup(left) != null) fake.delete(left);
        }
      }
    });

    test('throws while OneDrive doesn\'t show it', () async {
      fake.addFile(binder, text('one'));
      for (final part in ['/items', '/content']) {
        for (final status in [403, 500]) {
          fake.fail(part, status: status);
          await expectLater(has(), throwsA(isA<RemoteException>()));
        }
      }
    });
  });

  group('mayCommit', () {
    test('is asked once, when only the commit is left; a no sends none', () async {
      fake.addFile(at, text('one'));
      final old = await found();
      for (final isAllowed in [false, true]) {
        for (final isNew in [true, false]) {
          final before = fake.writes().length;
          var asked = 0;
          Future<bool> may() async {
            asked++;
            expect(fake.writes().length, before + 2);
            return isAllowed;
          }

          final to = isNew ? fake.addFolder('Noted/New$isAllowed') : folder;
          final done = isNew
              ? await inbox.create(to, text('two'), go, mayCommit: may)
              : await inbox.replace(to, old, text('two'), go, mayCommit: may);
          expect(done, isAllowed ? landed : (end: RemoteWriteEnd.stopped, wasSent: false));
          expect([asked, fake.writes().length], [1, before + (isAllowed ? 3 : 2)]);
        }
      }
    });

    test('mayGo has the last word', () async {
      fake.addFile(at, text('one'));
      var isAllowed = true;
      final done = await inbox.replace(folder, await found(), text('two'), () => isAllowed, mayCommit: () async {
        isAllowed = false;
        return true;
      });
      expect(done, (end: RemoteWriteEnd.stopped, wasSent: false));
      expect(now(), 'one');
    });
  });

  group('read', () {
    test('a file comes whole, with the entity tag as its version', () async {
      final id = fake.addFile(at, text('one'));
      final f = await found();
      expect((f.id, utf8.decode(f.bytes), f.version), (id, 'one', 'e$id.1'));
    });

    test('none, a folder, another case, a shortcut, one too large', () async {
      expect(await inbox.read(folder), isA<RemoteInboxMissing>());
      Future<RemoteInboxProblem> why() async =>
          (await inbox.read(folder) as RemoteInboxUnusable).why;
      fake.addFolder(at);
      expect(await why(), RemoteInboxProblem.folder);
      fake.delete(at);
      fake.addFile('Noted/Trips/inbox.MD', text('x'));
      expect(await why(), RemoteInboxProblem.otherCase);
      fake.delete('Noted/Trips/inbox.MD');
      fake.addSpecial(at, 'remoteItem');
      expect(await why(), RemoteInboxProblem.notAFile);
      fake.delete(at);
      fake.addFile(at, Uint8List(inboxFileMaxBytes + 1));
      expect(await why(), RemoteInboxProblem.tooLarge);
      expect(fake.downloadCount, 0);
    });

    test('a copy that a sync client made beside it is passed over', () async {
      fake.addFile('Noted/Trips/Inbox-PC.md', text('theirs'));
      expect(await inbox.read(folder), isA<RemoteInboxMissing>());
      fake.addFile(at, text('one'));
      expect(utf8.decode((await found()).bytes), 'one');
    });

    test('beforeSession: what changes while it is read is not taken', () async {
      final changes = <String, void Function()>{
        'an edit': () => fake.replaceFile(at, text('two')),
        'a new name': () => fake.rename(at, 'Other.md'),
        'another folder': () => fake.move(at, 'Noted'),
      };
      for (final c in changes.entries) {
        fake.addFile(at, text('one'));
        var isDone = false;
        fake.onRequest = (path) {
          if (isDone || !path.startsWith('/storage/')) return;
          isDone = true;
          c.value();
        };
        await expectLater(
          inbox.read(folder),
          throwsA(isA<RemoteChanged>()),
          reason: c.key,
        );
        for (final p in [at, 'Noted/Trips/Other.md', 'Noted/Inbox.md']) {
          if (fake.lookup(p) != null) fake.delete(p);
        }
      }
    });

    test('bytes that are not those of the hash are not taken', () async {
      fake
        ..addFile(at, text('one'))
        ..corruptContent = true;
      await expectLater(inbox.read(folder), throwsA(isA<RemoteChanged>()));
    });
  });

  test(
    'a replacement is a session, the bytes and a commit, each conditional on '
    'what was read',
    () async {
      final id = fake.addFile(at, text('one'));
      expect(
        await inbox.replace(folder, await found(), text('two'), go),
        landed,
      );
      expect(now(), 'two');
      final [session, upload, commit] = fake.writes();
      expect(
        (session.method, session.path),
        ('POST', '/v1.0/drives/drv1/items/$id/createUploadSession'),
      );
      expect(session.ifMatch, 'e$id.1');
      expect(session.json, {
        'item': {
          '@microsoft.graph.conflictBehavior': 'replace',
          'name': 'Inbox.md',
        },
        'deferCommit': true,
      });
      expect((upload.method, upload.authorization), ('PUT', null));
      expect(upload.contentRange, 'bytes 0-2/3');
      expect(
        (commit.method, Uri.decodeComponent(commit.path)),
        ('PUT', '/v1.0/drives/drv1/items/$folder:/Inbox.md'),
      );
      expect(commit.ifMatch, 'e$id.1');
      expect(commit.json!['@microsoft.graph.conflictBehavior'], 'replace');
    },
  );

  test('create: a new file, only where there is none', () async {
    expect(await inbox.create(folder, text('one'), go), landed);
    expect(now(), 'one');
    for (final r in fake.writes().where((r) => r.step != WriteStep.upload)) {
      final json = r.json!;
      expect(
        ((json['item'] ?? json) as Map)['@microsoft.graph.conflictBehavior'],
        'fail',
      );
      expect(r.ifMatch, isNull);
    }
    expect(await inbox.create(folder, text('two'), go), (
      end: RemoteWriteEnd.changed,
      wasSent: false,
    ));
    expect(now(), 'one');
  });

  for (final step in WriteStep.values) {
    test('an edit just before the ${step.name} survives, and so does a file '
        'that appears', () async {
      fake.addFile(at, text('one'));
      final f = await found();
      void Function()? then = () => fake.replaceFile(at, text('theirs'));
      fake.onWrite = (s, _) async {
        if (s != step) return;
        then?.call();
        then = null;
      };
      final changed = (
        end: RemoteWriteEnd.changed,
        wasSent: step != WriteStep.session,
      );
      expect(await inbox.replace(folder, f, text('two'), go), changed);
      expect(now(), 'theirs');
      fake.delete(at);
      then = () => fake.addFile(at, text('theirs too'));
      expect(await inbox.create(folder, text('two'), go), changed);
      expect(now(), 'theirs too');
    });

    test('nothing goes out from the ${step.name} on once it may not', () async {
      fake.addFile(at, text('one'));
      final f = await found();
      var asked = 0;
      expect(
        await inbox.replace(folder, f, text('two'), () => asked++ < step.index),
        (end: RemoteWriteEnd.stopped, wasSent: false),
      );
      expect(fake.writes(), hasLength(step.index));
      expect(now(), 'one');
    });
  }

  for (final step in WriteStep.values) {
    test('while the ${step.name} waits for its connection: it doesn\'t go once '
        'it may not, or once nobody waits', () async {
      fake.addFile(at, text('one'));
      final slow = _Slow();
      final writer = over(slow);
      final f = await found();
      var isAllowed = true;
      slow.beforeConnected = (nth) async {
        if (nth == step.index) isAllowed = false;
      };
      expect(
        await writer.replace(folder, f, text('two'), () => isAllowed),
        (end: RemoteWriteEnd.stopped, wasSent: false),
      );
      expect(fake.writes(), hasLength(step.index));

      slow.connections = 0;
      final late = Completer<void>();
      slow.beforeConnected = (nth) async {
        if (nth == step.index) await late.future;
      };
      await expectLater(
        writer.replace(folder, f, text('two'), go),
        throwsA(isA<RemoteTransport>()),
      );
      late.complete();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(fake.writes(), hasLength(2 * step.index));
      expect(now(), 'one');
    });
  }

  group('the commit is sent once', () {
    late RemoteInboxFile f;
    setUp(() async {
      fake.addFile(at, text('one'));
      f = await found();
    });
    Future<RemoteWrite> write() => inbox.replace(folder, f, text('two'), go);

    test('lostReply: it landed and nobody said so', () async {
      fake.loseAnswer[WriteStep.commit] = 1;
      expect(await write(), (end: RemoteWriteEnd.unanswered, wasSent: true));
      expect(now(), 'two');
      expect(fake.writes(WriteStep.commit), hasLength(1));
    });

    test('a time-out', () async {
      final held = Completer<void>();
      addTearDown(held.complete);
      fake.onWrite = (s, _) =>
          s == WriteStep.commit ? held.future : Future.value();
      expect(await write(), (end: RemoteWriteEnd.unanswered, wasSent: true));
      expect(fake.writes(WriteStep.commit), hasLength(1));
    });

    for (final (status, code, end) in [
      (401, 'InvalidAuthenticationToken', RemoteWriteEnd.refused),
      (403, 'accessDenied', RemoteWriteEnd.refused),
      (404, 'itemNotFound', RemoteWriteEnd.refused),
      (408, 'timeout', RemoteWriteEnd.unanswered),
      (409, 'nameAlreadyExists', RemoteWriteEnd.changed),
      (409, 'other', RemoteWriteEnd.refused),
      (412, 'preconditionFailed', RemoteWriteEnd.changed),
      (423, 'resourceLocked', RemoteWriteEnd.refused),
      (429, 'activityLimitReached', RemoteWriteEnd.unanswered),
      (302, 'x', RemoteWriteEnd.unanswered),
      (202, 'x', RemoteWriteEnd.unanswered),
      (500, 'x', RemoteWriteEnd.unanswered),
      (503, 'x', RemoteWriteEnd.unanswered),
      (507, 'insufficientStorage', RemoteWriteEnd.full),
    ]) {
      test('$status $code: ${end.name}', () async {
        fake.refuse[WriteStep.commit] = [(status, code)];
        expect(await write(), (end: end, wasSent: true));
        expect(fake.writes(WriteStep.commit), hasLength(1));
        expect(now(), 'one');
      });
    }
  });

  test(
    'before the commit: what each answer comes to, and nothing is written',
    () async {
      fake.addFile(at, text('one'));
      final f = await found();
      for (final step in [WriteStep.session, WriteStep.upload]) {
        for (final (status, code, end) in [
          (403, 'accessDenied', RemoteWriteEnd.refused),
          (507, 'insufficientStorage', RemoteWriteEnd.full),
          (412, 'preconditionFailed', RemoteWriteEnd.changed),
        ]) {
          fake.refuse[step] = [(status, code)];
          expect(await inbox.replace(folder, f, text('two'), go), (
            end: end,
            wasSent: false,
          ), reason: '$step $status');
        }
        for (final (status, error) in [
          (429, isA<RemoteThrottled>()),
          (503, isA<RemoteThrottled>()),
          (500, isA<GraphException>()),
          (302, isA<GraphException>()),
        ]) {
          fake.refuse[step] = [(status, 'x')];
          await expectLater(
            inbox.replace(folder, f, text('two'), go),
            throwsA(error),
            reason: '$step $status',
          );
        }
        fake.loseAnswer[step] = 1;
        await expectLater(
          inbox.replace(folder, f, text('two'), go),
          throwsA(isA<RemoteTransport>()),
        );
      }
      expect(fake.writes(WriteStep.commit), isEmpty);
      expect(now(), 'one');
    },
  );

  for (final body in [FaultBody.breaksOff, FaultBody.neverEnds]) {
    test('the status of a write counts when its answer\'s body ${body.name}', () async {
      fake.addFile(at, text('one'));
      final f = await found();
      Future<RemoteWrite> write(String part, int status) {
        fake.fail(part, status: status, body: body);
        return inbox.replace(folder, f, text('two'), go);
      }

      for (final part in ['/createUploadSession', '/upload/']) {
        for (final (status, end) in [
          (403, RemoteWriteEnd.refused),
          (507, RemoteWriteEnd.full),
          (412, RemoteWriteEnd.changed),
        ]) {
          expect(await write(part, status), (end: end, wasSent: false), reason: '$part $status');
        }
        for (final (status, error) in [
          (429, isA<RemoteThrottled>()),
          (503, isA<RemoteThrottled>()),
          (500, isA<GraphException>()),
        ]) {
          await expectLater(write(part, status), throwsA(error), reason: '$part $status');
        }
      }
      fake.fail('/upload/', status: 401, body: body);
      await expectLater(inbox.replace(folder, f, text('two'), go), throwsA(isA<GraphUnauthorized>()));
      expect(refreshes, 0);
      fake.fail('/createUploadSession', status: 401, body: body, times: 2);
      await expectLater(inbox.replace(folder, f, text('two'), go), throwsA(isA<GraphUnauthorized>()));
      expect(refreshes, 1);

      expect(fake.writes(WriteStep.commit), isEmpty);
      for (final (status, end) in [
        (401, RemoteWriteEnd.refused),
        (403, RemoteWriteEnd.refused),
        (412, RemoteWriteEnd.changed),
        (507, RemoteWriteEnd.full),
        // Nobody knows what became of these.
        (408, RemoteWriteEnd.unanswered),
        (429, RemoteWriteEnd.unanswered),
        (500, RemoteWriteEnd.unanswered),
        (503, RemoteWriteEnd.unanswered),
      ]) {
        final before = fake.writes(WriteStep.commit).length;
        // By its name alone: a session's address goes on after it.
        fake.failCommit(status, body);
        expect(await inbox.replace(folder, f, text('two'), go), (end: end, wasSent: true), reason: 'commit $status');
        expect(fake.writes(WriteStep.commit), hasLength(before + 1));
      }
      expect(now(), 'one');
    });
  }

  test(
    'an old token is renewed once for the session, never for the commit',
    () async {
      fake.addFile(at, text('one'));
      final f = await found();
      fake.refuse[WriteStep.session] = [(401, 'x')];
      expect(await inbox.replace(folder, f, text('two'), go), landed);
      expect(refreshes, 1);
      final next = await found();
      fake.refuse[WriteStep.session] = [(401, 'x'), (401, 'x')];
      await expectLater(
        inbox.replace(folder, next, text('three'), go),
        throwsA(isA<RemoteUnauthorized>()),
      );
      expect(now(), 'two');
    },
  );

  test(
    'allowedOrigins: an upload address in the clear on another host, or none, '
    'gets nothing',
    () async {
      fake.addFile(at, text('one'));
      final f = await found();
      for (final address in [
        'http://files.example.com/upload',
        'https://name:word@files.example.com/upload',
        'ftp://files.example.com/x',
        'upload/1',
        '::',
      ]) {
        fake.uploadAt = (_) => address;
        await expectLater(
          inbox.replace(folder, f, text('two'), go),
          throwsA(
            isA<GraphRefusedLink>().having(
              (e) => '$e',
              'text',
              isNot(contains('example')),
            ),
          ),
          reason: address,
        );
      }
      expect(fake.writes(WriteStep.upload), isEmpty);
      expect(fake.writes(WriteStep.commit), isEmpty);
    },
  );

  test(
    'bytes a store published before it was told to are not written again',
    () async {
      fake
        ..addFile(at, text('one'))
        ..ignoresDefer = true;
      expect(await inbox.replace(folder, await found(), text('two'), go), (
        end: RemoteWriteEnd.unanswered,
        wasSent: true,
      ));
      expect(fake.writes(WriteStep.commit), isEmpty);
    },
  );

  test('onlyInboxWrites: the fake server fails a test that writes elsewhere', () async {
    final other = await FakeGraph.start();
    other.addFile('Noted/Trips/page.canvas', [1]);
    final client = HttpClient();
    addTearDown(client.close);
    final r = await client.postUrl(
      other.origin.resolve(
        '/v1.0/drives/drv1/items/${other.idOf('Noted/Trips/page.canvas')}/createUploadSession',
      ),
    );
    r.write('{"item":{}}');
    await (await r.close()).drain<void>();
    await expectLater(other.close(), throwsStateError);
  });
}

/// A client with a new connection for each request, which waits for
/// [beforeConnected] before it is there.
final class _Slow extends http.BaseClient {
  _Slow() {
    _io.connectionFactory = (to, _, _) async {
      final nth = connections++;
      final socket = await Socket.connect(to.host, to.port);
      return ConnectionTask.fromSocket(
        beforeConnected(nth).then((_) => socket),
        socket.destroy,
      );
    };
  }

  final HttpClient _io = HttpClient();
  late final http.Client _client = IOClient(_io);
  int connections = 0;
  Future<void> Function(int nth) beforeConnected = (_) async {};

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      _client.send(request..persistentConnection = false);

  @override
  void close() => _io.close(force: true);
}
