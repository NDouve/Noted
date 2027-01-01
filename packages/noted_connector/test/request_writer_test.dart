// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The writer of the change-request queue: the append, and what it leaves when
// something happens at any of its steps. Section 2's checks are stood in for by
// one switch here; request_tools_test.dart has them.

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_connector/src/request_writer.dart';
import 'package:noted_connector/src/storage.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_core/src/storage/exclusive_move.dart' show debugNoReplaceErrno;
import 'package:noted_core/src/storage/exclusive_publish.dart' show debugLinkErrno, debugPublishAsAndroid, folderIdentity, nonLinkPublisher;
import 'package:noted_core/src/storage/replace_if_unchanged.dart' show debugBeforeCompare, debugSharingAsWindows, debugSharingRetryDelays;

const String binder = 'b1';
const String month = 'noted-requests-2027-01.jsonl';
const String lockName = 'noted-running.lock';

final class Receipts implements RequestReceipts {
  final Map<String, RequestReceipt> all = {};
  bool broken = false;

  @override
  RequestReceipt? of(String connectionId, String requestId) => all['$connectionId/$requestId'];

  @override
  void keep(String connectionId, String requestId, RequestReceipt receipt) {
    if (broken) throw const FileSystemException('No space.');
    all['$connectionId/$requestId'] = receipt;
  }
}

String line(String entry, {String content = 'Hello', String connection = 'c1'}) => utf8.decode(
  ChangeRequest.write(
    id: requestId(connection, entry),
    connection: connection,
    label: 'AI',
    at: '2027-01-01T09:00:00Z',
    page: 'p1',
    box: 'x1',
    mode: 'append',
    content: content,
    ask: true,
  ).bytes,
);

final String header = utf8.decode(requestHeaderBytes(binder));

/// A binder folder on this computer, Noted's data folder beside it, and one
/// writer's world.
final class World {
  World({bool withNoted = true, Directory? at}) {
    root = at ?? Directory.systemTemp.createTempSync('noted_requests_');
    binders = Directory('${root.path}/binders')..createSync(recursive: true);
    trips = Directory('${binders.path}/Trips')..createSync();
    noted = Directory('${root.path}/noted')..createSync();
    if (withNoted) File('${noted.path}/$lockName').createSync();
    identity = folderIdentity(trips.path)!;
    writer = writerOf(receipts);
    addTearDown(() {
      if (root.existsSync()) root.deleteSync(recursive: true);
    });
  }

  late final Directory root, binders, trips, noted;
  late final String identity;
  final Receipts receipts = Receipts();
  late RequestWriter writer;
  DateTime now = DateTime.utc(2027, 1, 1, 10);

  /// Whether section 2 holds.
  bool stands = true;

  RequestWriter writerOf(Receipts receipts, {bool noNotedHere = false}) =>
      RequestWriter(ChangeSwitch(binderRoot: binders.path, notedData: noNotedHere ? null : noted), receipts, now: () => now);

  File get file => File('${trips.path}/$month');
  String get text => file.existsSync() ? file.readAsStringSync() : '';

  RequestOrder order(String entry, {String content = 'Hello', String box = 'x1', String connection = 'c1'}) {
    final id = requestId(connection, entry);
    return RequestOrder(
      connectionId: connection,
      requestId: id,
      binderId: binder,
      folderId: 'b1/Trips',
      identity: identity,
      page: 'p1',
      box: box,
      hash: requestHash(page: 'p1', box: box, mode: 'append', content: content),
      label: 'AI',
      line: (at, label) =>
          ChangeRequest.write(id: id, connection: connection, label: label, at: at, page: 'p1', box: box, mode: 'append', content: content, ask: true),
      check: () async => (
        refusal: stands ? null : (status: 'unknown', data: 'no'),
        stands: () => stands,
        unchanged: () => true,
      ),
    );
  }

  Future<RequestAnswer> send(String entry, {String content = 'Hello', String box = 'x1'}) =>
      writer.send(order(entry, content: content, box: box));

  RequestReceipt? receipt(String entry) => receipts.of('c1', requestId('c1', entry));

  /// Every file of the binder folder by name.
  Map<String, String> get files => {
    if (trips.existsSync())
      for (final f in trips.listSync().whereType<File>()) f.uri.pathSegments.last: utf8.decode(f.readAsBytesSync(), allowMalformed: true),
  };

  /// The request ids of every whole line of the queue files and their asides,
  /// with how often each is there in [name]'s file.
  int count(String entry, [String name = month]) =>
      '"id":"${requestId('c1', entry)}"'.allMatches(files[name] ?? '').length;

  /// What is on the disk now, for a writer that starts after a crash.
  World crashed() {
    final to = Directory.systemTemp.createTempSync('noted_requests_crash_');
    final copy = World(at: to, withNoted: File('${noted.path}/$lockName').existsSync());
    for (final f in trips.listSync().whereType<File>()) {
      f.copySync('${copy.trips.path}/${f.uri.pathSegments.last}');
    }
    copy.receipts.all.addAll(receipts.all);
    return copy;
  }
}

/// Whether another program can take Noted's lock, which is what Noted starting
/// would do.
Future<bool> notedCanStart(World w) async {
  final p = await Process.start('dart', ['../noted_mcp/test/lock_holder.dart', '${w.noted.path}/$lockName', 'keep'], runInShell: Platform.isWindows);
  final errors = p.stderr.drain<void>();
  final said = await p.stdout.transform(utf8.decoder).transform(const LineSplitter()).firstWhere((_) => true, orElse: () => '').timeout(const Duration(seconds: 60));
  await p.stdin.close();
  await errors;
  await p.exitCode;
  return said == 'locked';
}

/// Noted running, until the test ends or [stop].
Future<Future<void> Function()> runNoted(World w) async {
  final p = await Process.start('dart', ['../noted_mcp/test/lock_holder.dart', '${w.noted.path}/$lockName', 'keep'], runInShell: Platform.isWindows);
  var stopped = false;
  Future<void> stop() async {
    if (stopped) return;
    stopped = true;
    await p.stdin.close();
    await p.exitCode.timeout(const Duration(seconds: 30), onTimeout: () => p.kill() ? -1 : -1);
  }

  addTearDown(stop);
  final said = await p.stdout.transform(utf8.decoder).transform(const LineSplitter()).first.timeout(const Duration(seconds: 60));
  expect(said, 'locked');
  return stop;
}

// The steps of a send to a folder without a file, and with one.
const List<RequestStep> _fresh = [
  RequestStep.looked,
  RequestStep.locked,
  RequestStep.checked,
  RequestStep.putRight,
  RequestStep.receipt,
  RequestStep.header,
  RequestStep.staged,
  RequestStep.movingAside,
  RequestStep.movedAside,
  RequestStep.publishing,
  RequestStep.recorded,
  RequestStep.published,
];
final List<RequestStep> _onFile = [
  for (final s in _fresh)
    if (s != RequestStep.header) s,
];

// [does] once, at [step].
void at(World w, RequestStep step, void Function() does) {
  var done = false;
  w.writer.onStep = (s) {
    if (s != step || done) return;
    done = true;
    does();
  };
}

void main() {
  test('a first request makes the file with its header, a second adds a line', () async {
    final w = World();
    final seen = <RequestStep>[];
    w.writer.onStep = seen.add;
    final first = await w.send('e1');
    expect((first.status, first.data), ('queued', RequestWriter.waiting));
    expect(seen.toSet(), _fresh.toSet());
    expect(w.files.keys, [month]);
    expect(w.text, header + utf8.decode(w.order('e1').line('2027-01-01T10:00:00.000Z', 'AI').bytes));
    final before = w.text;
    seen.clear();
    expect((await w.send('e2')).status, 'queued');
    expect(seen, _onFile);
    expect(w.text, startsWith(before));
    expect(w.count('e2'), 1);
    expect(w.receipt('e2')!.isLanded, isTrue);
    expect(w.receipt('e2')!.base, isNull);
    expect(w.receipt('e2')!.done, isNull);
  });

  test('the next month has its own file, and a retry does not write there again', () async {
    final w = World();
    await w.send('e1');
    w.now = DateTime.utc(2027, 2, 1);
    expect((await w.send('e1')).status, 'already_queued');
    await w.send('e2');
    expect(w.files.keys.toSet(), {month, 'noted-requests-2027-02.jsonl'});
    expect(w.count('e1', 'noted-requests-2027-02.jsonl'), 0);
  });

  group('the retry table', () {
    test('same content and the line there: already_queued, and its result', () async {
      final w = World();
      await w.send('e1');
      final before = w.files;
      for (var i = 0; i < 2; i++) {
        // After a restart, and with the records lost.
        w.writer = w.writerOf(i == 0 ? w.receipts : Receipts());
        final again = await w.send('e1');
        expect((again.status, again.data), ('already_queued', RequestWriter.waiting));
      }
      expect(w.files, before);
      File('${w.trips.path}/noted-request-results-0123456789abcdef.jsonl').writeAsStringSync(
        '{"noted":"request-results","format":1,"binderId":"b1"}\n'
        '{"id":"${requestId('c1', 'e1')}","at":"2027-01-01T11:00:00Z","state":"applied","revision":"0123456789abcdef"}\n',
      );
      w.writer = w.writerOf(w.receipts);
      final done = await w.send('e1');
      expect(done.status, 'already_queued');
      expect(done.data, {'state': 'applied', 'revision': '0123456789abcdef'});
      expect(w.receipt('e1')!.done, isNotNull);
    });

    // A send that stops at [step] as a crash does: what is on the disk then.
    Future<World> stoppedAt(RequestStep step, {bool onFile = true}) async {
      final w = World();
      if (onFile) await w.send('e0');
      late World after;
      at(w, step, () => after = w.crashed());
      await w.send('e1');
      return after;
    }

    test('pending without a recorded hash: written like a new request', () async {
      final w = await stoppedAt(RequestStep.receipt);
      expect(w.receipt('e1')!.base, isNull);
      w.now = w.now.add(const Duration(hours: 1));
      expect((await w.send('e1')).status, 'queued');
      expect(w.count('e1'), 1);
      expect(w.text, contains('"at":"2027-01-01T10:00:00.000Z"'), reason: 'the receipt\'s time');
      expect(w.text, isNot(contains('11:00')));
    });

    test('pending, no line, the file as recorded: the same line lands once', () async {
      final w = await stoppedAt(RequestStep.movingAside);
      // The recorded hash is written right before the publication: a crash there
      // leaves it with the file as it was.
      final crashed = await stoppedAt(RequestStep.recorded);
      expect(crashed.receipt('e1')!.base, isNotNull);
      expect(w.count('e1'), 0);
      for (final c in [w, crashed]) {
        c.now = c.now.add(const Duration(hours: 1));
        expect((await c.send('e1')).status, 'queued');
        expect(c.count('e1'), 1);
        expect(c.count('e0'), 1);
        expect(c.text, isNot(contains('11:00')));
        expect((await c.send('e1')).status, 'already_queued');
        expect(c.count('e1'), 1);
      }
    });

    test('pending, no line, the file not as recorded: unknown, and never written', () async {
      final w = await stoppedAt(RequestStep.recorded);
      // Put back by hand as it was before, and then another's line in it.
      final aside = w.trips.listSync().whereType<File>().firstWhere((f) => f.path.contains('.cas-'));
      aside.renameSync(w.file.path);
      w.file.writeAsStringSync(line('other'), mode: FileMode.append);
      final before = w.text;
      expect((await w.send('e1')).status, 'unknown');
      expect((await w.send('e1')).status, 'unknown');
      expect(w.text, before);
      // Gone altogether.
      w.file.deleteSync();
      for (final f in w.trips.listSync()) {
        f.deleteSync();
      }
      expect((await w.send('e1')).status, 'unknown');
      expect(w.files, isEmpty);
    });

    test('landed, line and file gone: already_queued, and its result when there is one', () async {
      final w = World();
      await w.send('e1');
      w.file.deleteSync();
      expect((await w.send('e1')).status, 'already_queued');
      expect(w.files, isEmpty);
    });

    test('other content, page, box or mode: the entry_id was used', () async {
      final w = World();
      await w.send('e1');
      final before = w.files;
      for (final lost in [false, true]) {
        if (lost) w.writer = w.writerOf(Receipts());
        for (final (content, box) in [('Bye', 'x1'), ('Hello', 'x2')]) {
          final answer = await w.send('e1', content: content, box: box);
          expect((answer.status, answer.data), ('not_queued', RequestWriter.usedId));
        }
      }
      expect(w.files, before);
      // And where only the receipt remembers it.
      w.writer = w.writerOf(w.receipts);
      w.file.deleteSync();
      expect((await w.send('e1', content: 'Bye')).data, RequestWriter.usedId);
    });

    test('another program\'s line with the same id: the entry_id was used, and nothing is written', () async {
      final w = World();
      w.file.writeAsStringSync('$header${line('e1', content: 'Other')}');
      final before = w.text;
      expect((await w.send('e1')).data, RequestWriter.usedId);
      // In a conflict copy, beside a line that is right.
      w.file.writeAsStringSync('$header${line('e1')}');
      File('${w.trips.path}/noted-requests-2027-01 (1).jsonl').writeAsStringSync('$header${line('e1', content: 'Other')}');
      expect((await w.send('e1')).data, RequestWriter.usedId);
      expect(w.count('e1'), 1);
      expect(before, isNotEmpty);
    });
  });

  test('another writer at each step: both lines are kept, and neither file is cut', () async {
    for (final onFile in [false, true]) {
      for (final step in onFile ? _onFile : _fresh) {
        final w = World();
        if (onFile) await w.send('e0');
        at(w, step, () {
          // As another connector does: the whole file anew with its line.
          final old = w.file.existsSync() ? w.file.readAsStringSync() : header;
          File('${w.trips.path}/other.tmp')
            ..writeAsStringSync('$old${line('other')}')
            ..renameSync(w.file.path);
        });
        final answer = await w.send('e1');
        final reason = '$step, on a file: $onFile, $answer ${w.files.keys}';
        final all = [for (final f in w.files.entries) if (!f.key.endsWith('.tmp')) f.value].join();
        expect(all, contains(line('other')), reason: reason);
        if (onFile) expect(all, contains('"id":"${requestId('c1', 'e0')}"'), reason: reason);
        expect(answer.status, anyOf('queued', 'not_queued'), reason: reason);
        if (answer.status == 'queued') expect(all, contains('"id":"${requestId('c1', 'e1')}"'), reason: reason);
        for (final f in w.files.entries) {
          expect(f.value, endsWith('\n'), reason: '$reason ${f.key}');
          expect(isRequestFileName(f.key) || f.key.contains('.cas-'), isTrue, reason: '$reason ${f.key}');
        }
      }
    }
  });

  test('two requests at once go one after the other', () async {
    final w = World();
    final answers = await Future.wait([w.send('e1'), w.send('e2'), w.send('e1')]);
    expect([for (final a in answers) a.status], ['queued', 'queued', 'already_queued']);
    expect((w.count('e1'), w.count('e2')), (1, 1));
    expect(w.files.keys, [month]);
  });

  test('a file that changed once is tried again, and the request lands', () async {
    final w = World();
    await w.send('e0');
    at(w, RequestStep.staged, () => w.file.writeAsStringSync(line('other'), mode: FileMode.append));
    expect((await w.send('e1')).status, 'queued');
    expect((w.count('e0'), w.count('e1')), (1, 1));
    expect(w.text, contains(line('other')));
  });

  test('while an earlier publication may have landed, a send that stops is unknown', () async {
    final w = World();
    await w.send('e0');
    late World after;
    at(w, RequestStep.recorded, () => after = w.crashed());
    await w.send('e1');
    expect(after.receipt('e1')!.base, isNotNull);
    // Nothing of the file can be read now: it is not at its name.
    File('${after.noted.path}/$lockName').deleteSync();
    expect((await after.send('e1')).status, 'unknown');
    // A request that was never about to be published is just not queued.
    expect((await after.send('e2')).data, RequestWriter.running);
  });

  test('a file that keeps changing is given up after five tries', () async {
    final w = World();
    await w.send('e0');
    var tries = 0;
    w.writer.onStep = (s) {
      if (s == RequestStep.staged) w.file.writeAsStringSync(line('other${tries++}'), mode: FileMode.append);
    };
    final answer = await w.send('e1');
    expect((answer.status, answer.data), ('not_queued', RequestWriter.changing));
    expect(tries, RequestWriter.tries);
    expect(w.count('e1'), 0);
    expect(w.receipt('e1')!.base, isNull);
    expect(w.files.keys, [month]);
  });

  test('section 2 failing at each step: nothing is sent, and once published the line stays', () async {
    for (final onFile in [false, true]) {
      for (final step in onFile ? _onFile : _fresh) {
        final w = World();
        if (onFile) await w.send('e0');
        final before = w.files;
        at(w, step, () => w.stands = false);
        final answer = await w.send('e1');
        final reason = '$step, on a file: $onFile, $answer';
        // `recorded` is inside the step that asks and publishes.
        if (step == RequestStep.recorded || step == RequestStep.published) {
          expect(answer.status, 'queued', reason: reason);
          expect(w.count('e1'), 1, reason: reason);
          continue;
        }
        expect(answer.status, anyOf('unknown', 'not_queued'), reason: reason);
        expect(w.count('e1'), 0, reason: reason);
        // A header alone may have been made before.
        expect(w.files.keys.toSet().difference({month}), isEmpty, reason: reason);
        if (onFile) expect(w.files, before, reason: reason);
      }
    }
  });

  test('Noted running: not queued, and nothing is written', () async {
    final w = World();
    final stop = await runNoted(w);
    final answer = await w.send('e1');
    expect((answer.status, answer.data), ('not_queued', RequestWriter.running));
    expect(w.files, isEmpty);
    expect(w.receipts.all, isEmpty);
    await stop();
    expect((await w.send('e1')).status, 'queued');
  });

  test('Noted started at each step: before the lock nothing is sent, after it Noted can\'t start', () async {
    // Before the lock is taken.
    final early = World();
    Future<void> Function()? stop;
    early.writer.onStep = (s) async {
      if (s == RequestStep.looked) stop = await runNoted(early);
    };
    expect((await early.send('e1')).data, RequestWriter.running);
    expect(early.files, isEmpty);
    await stop!();
    // While it is held.
    for (final step in [RequestStep.locked, RequestStep.receipt, RequestStep.published]) {
      final w = World();
      bool? started;
      w.writer.onStep = (s) async {
        if (s == step) started = await notedCanStart(w);
      };
      expect((await w.send('e1')).status, 'queued');
      expect(started, isFalse, reason: '$step');
      expect(await notedCanStart(w), isTrue, reason: 'the lock is let go of');
    }
    // The steps that can't wait: the lock is held there too, as the file is
    // replaced under it.
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('the limit of the lock: nothing is moved after it', () async {
    final w = World();
    await w.send('e0');
    final before = w.files;
    w.writer.lockLimit = Duration.zero;
    w.writer.onStep = (s) async {
      // Until the lock is let go of: Noted can start.
      if (s == RequestStep.staged) expect(await notedCanStart(w), isTrue);
    };
    final answer = await w.send('e1');
    expect((answer.status, answer.data), ('not_queued', RequestWriter.heldTooLong));
    expect(w.files, before);
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('what can\'t be told counts as running; with no Noted here the lock isn\'t asked', () async {
    final w = World(withNoted: false);
    expect((await w.send('e1')).data, RequestWriter.running);
    Directory('${w.noted.path}/$lockName').createSync();
    expect((await w.send('e1')).data, RequestWriter.running);
    expect(w.files, isEmpty);
    w.writer = w.writerOf(w.receipts, noNotedHere: true);
    expect((await w.send('e1')).status, 'queued');
  });

  test('a crash at each step: no half line, and the same call ends with one line', () async {
    for (final onFile in [false, true]) {
      for (final step in onFile ? _onFile : _fresh) {
        final w = World();
        if (onFile) await w.send('e0');
        late World after;
        at(w, step, () => after = w.crashed());
        await w.send('e1');
        final reason = '$step, on a file: $onFile, left ${after.files.keys}';
        for (final f in after.files.entries) {
          if (isRequestFileName(f.key) || f.key.contains('.cas-')) expect(f.value, endsWith('\n'), reason: '$reason ${f.key}');
        }
        if (onFile) {
          final whole = [for (final f in after.files.entries) if (!f.key.endsWith('.tmp')) f.value].join();
          expect(whole, contains('"id":"${requestId('c1', 'e0')}"'), reason: reason);
        }
        final again = await after.send('e1');
        expect(again.status, anyOf('queued', 'already_queued'), reason: reason);
        expect(after.count('e1'), 1, reason: reason);
        if (onFile) expect(after.count('e0'), 1, reason: '$reason: a file set aside is put back');
        expect(after.files.keys.where((n) => n.contains('.cas-')), isEmpty, reason: reason);
      }
    }
  });

  test('a set-aside file is put back before another request, and one that can\'t be stops everything', () async {
    final w = World();
    final aside = File('${w.trips.path}/$month.1-0a-0b.cas-old')..writeAsStringSync('$header${line('e0')}');
    expect((await w.send('e1')).status, 'queued');
    expect((w.count('e0'), w.count('e1'), aside.existsSync()), (1, 1, false));
    // Two of them: which is the newer isn't known.
    w.file.renameSync(aside.path);
    File('${w.trips.path}/$month.2-0a-0b.cas-verified').writeAsStringSync(header);
    final before = w.files;
    expect((await w.send('e2')).data, RequestWriter.setAsideStays);
    // And no other month is started beside it.
    w.now = DateTime.utc(2027, 2, 1);
    expect((await w.send('e2')).data, RequestWriter.setAsideStays);
    expect(w.files, before);
    // Nothing of other names is touched.
    final page = File('${w.trips.path}/Page.md.1-0a-0b.cas-old')..writeAsStringSync('page');
    File('${w.trips.path}/$month.2-0a-0b.cas-verified').deleteSync();
    expect((await w.send('e2')).status, 'queued');
    expect(page.existsSync(), isTrue);
    expect(File('${w.trips.path}/Page.md').existsSync(), isFalse);
  });

  test('a drive that can\'t publish without replacing is refused before anything is moved', () async {
    final w = World();
    File('${w.trips.path}/$month.1-0a-0b.cas-old').writeAsStringSync('$header${line('e0')}');
    final before = w.files;
    debugLinkErrno = 1;
    debugNoReplaceErrno = 38;
    addTearDown(() {
      debugLinkErrno = null;
      debugNoReplaceErrno = null;
    });
    expect((await w.send('e1')).data, RequestWriter.noExclusive);
    expect(w.files, before);
    expect(w.receipts.all, isEmpty);
  }, skip: Platform.isWindows ? 'The seams stand in for a Linux drive.' : false);

  test('a file that isn\'t one to add to is left as it is', () async {
    final good = '$header${line('e0')}';
    for (final (name, bytes, why) in [
      ('not ours', 'notes\n', RequestWriter.notOurs),
      ('empty', '', RequestWriter.notOurs),
      ('newer', '{"noted":"requests","format":2,"binderId":"b1"}\n', RequestWriter.notOurs),
      ('another binder', '{"noted":"requests","format":1,"binderId":"b2"}\n', RequestWriter.notOurs),
      ('no last LF', good.substring(0, good.length - 1), RequestWriter.arriving),
      ('half a header', header.substring(0, 12), RequestWriter.arriving),
      ('over the limit', '$good${' ' * requestFileMaxBytes}\n', RequestWriter.fileFull),
    ]) {
      final w = World();
      w.file.writeAsStringSync(bytes);
      final answer = await w.send('e1');
      expect((answer.status, answer.data), ('not_queued', why), reason: name);
      expect(w.files, {month: bytes}, reason: name);
      expect(w.receipts.all, isEmpty, reason: name);
    }
  });

  test('damaged lines stay as they are, and the request is added after them', () async {
    final w = World();
    w.file.writeAsStringSync('$header{oops\n\n');
    expect((await w.send('e1')).status, 'queued');
    expect(w.text, startsWith('$header{oops\n\n{"id"'));
  });

  test('a link or a folder at the file\'s name: nothing is written, there or through it', () async {
    final w = World();
    Directory(w.file.path).createSync();
    expect((await w.send('e1')).data, RequestWriter.unreadableQueue);
    Directory(w.file.path).deleteSync();
    final target = File('${w.root.path}/elsewhere')..writeAsStringSync(header);
    Link(w.file.path).createSync(target.path);
    expect((await w.send('e1')).data, RequestWriter.unreadableQueue);
    expect(target.readAsStringSync(), header);
    expect(Link(w.file.path).existsSync(), isTrue);
  }, skip: Platform.isWindows ? 'A link needs a privilege on Windows.' : false);

  test('a folder at the file\'s name: nothing is written', () async {
    final w = World();
    Directory(w.file.path).createSync();
    expect((await w.send('e1')).data, RequestWriter.unreadableQueue);
    expect(w.files, isEmpty);
    expect(w.receipts.all, isEmpty);
  });

  test('the folder replaced at each step: the other folder gets nothing', () async {
    for (final step in _onFile) {
      final w = World();
      await w.send('e0');
      var replaced = false;
      at(w, step, () {
        try {
          w.trips.renameSync('${w.binders.path}/Old');
        } on FileSystemException {
          // Windows keeps a folder that has an open file.
          return;
        }
        w.trips.createSync();
        replaced = true;
      });
      final answer = await w.send('e1');
      if (!replaced) continue;
      final reason = '$step $answer';
      if (step == RequestStep.published) {
        expect(answer.status, 'unknown', reason: reason);
      } else {
        expect(answer.status, anyOf('not_queued', 'unknown'), reason: reason);
        expect(File('${w.binders.path}/Old/$month').existsSync() ? File('${w.binders.path}/Old/$month').readAsStringSync() : '', isNot(contains(requestId('c1', 'e1'))), reason: reason);
      }
      expect(w.files, isEmpty, reason: reason);
    }
  });

  test('the storage gone at each step: never queued, and no folder is made', () async {
    for (final onFile in [false, true]) {
      for (final step in onFile ? _onFile : _fresh) {
        final w = World();
        if (onFile) await w.send('e0');
        var gone = false;
        at(w, step, () {
          try {
            w.binders.renameSync('${w.root.path}/away');
            gone = true;
          } on FileSystemException {
            // Windows keeps a folder that has an open file.
          }
        });
        final answer = await w.send('e1');
        if (!gone) continue;
        final reason = '$step, on a file: $onFile, $answer';
        expect(answer.status, anyOf('not_queued', 'unknown'), reason: reason);
        expect(w.binders.existsSync(), isFalse, reason: reason);
      }
    }
  });

  test('a receipt that can\'t be kept: nothing is sent', () async {
    final w = World();
    await w.send('e0');
    final before = w.files;
    w.receipts.broken = true;
    expect((await w.send('e1')).status, 'not_queued');
    expect(w.files, before);
    // And not where only the hash before the publication can't be.
    w.receipts.broken = false;
    at(w, RequestStep.staged, () => w.receipts.broken = true);
    expect((await w.send('e1')).status, 'not_queued');
    expect(w.files, before);
  });

  test('the limits: content that grows when escaped, a full file, 200 waiting', () async {
    final w = World();
    final grows = String.fromCharCodes(Uint8List(requestContentMaxBytes ~/ 2)..fillRange(0, requestContentMaxBytes ~/ 2, 1));
    expect((await w.send('e1', content: grows)).data, RequestWriter.lineTooLong);
    expect(w.files, isEmpty);
    expect(w.receipts.all, isEmpty);

    final nearly = '$header${' ' * (requestFileMaxBytes - header.length - 101)}\n';
    w.file.writeAsStringSync(nearly);
    expect((await w.send('e1')).data, RequestWriter.fileFull);
    expect(w.text, nearly);

    w.file.writeAsStringSync('$header${[for (var i = 0; i < requestMaxUnfinished; i++) line('w$i')].join()}');
    final full = w.text;
    expect((await w.send('e1')).data, RequestWriter.tooManyWaiting);
    expect((await w.send('w0')).status, 'already_queued');
    expect(w.text, full);
    // One with a result waits no more.
    File('${w.trips.path}/noted-request-results-0123456789abcdef.jsonl').writeAsStringSync(
      '{"noted":"request-results","format":1,"binderId":"b1"}\n'
      '{"id":"${requestId('c1', 'w0')}","state":"rejected","why":"declined"}\n',
    );
    expect((await w.send('e1')).status, 'queued');
  });

  test('only the month\'s file is written: pages, the binder file and results stay', () async {
    final w = World();
    final others = {
      'Page.md': 'page',
      'Inbox.md': 'inbox',
      'binder.json': '{}',
      'noted-request-results-0123456789abcdef.jsonl': '{"noted":"request-results","format":1,"binderId":"b1"}\n',
      'noted-requests-2027-01 (1).jsonl': header,
    };
    for (final e in others.entries) {
      File('${w.trips.path}/${e.key}').writeAsStringSync(e.value);
    }
    await w.send('e1');
    await w.send('e2');
    expect(w.files, {...others, month: w.text});
  });

  group('a file another program holds', () {
    FileSystemException held([int code = 32]) => FileSystemException('Held.', 'x', OSError('Held.', code));

    // A world as on Windows, whose pauses are counted and not waited.
    (World, List<int>) windows() {
      debugSharingAsWindows = true;
      debugSharingRetryDelays = const [];
      addTearDown(() {
        debugSharingAsWindows = null;
        debugSharingRetryDelays = null;
      });
      final w = World(), pauses = <int>[];
      w.writer.pause = (attempt) async => pauses.add(attempt);
      return (w, pauses);
    }

    // Each place of a send: [hold] makes it fail [times] times from now on.
    final places = <String, ({bool onFile, void Function(World, void Function()) hold})>{
      'a read under the lock': (
        onFile: true,
        hold: (w, fail) {
          var isLocked = false;
          w.writer.onStep = (s) => isLocked = isLocked || s == RequestStep.locked;
          w.writer.debugBeforeRead = (_) {
            if (isLocked) fail();
          };
        },
      ),
      'making a temporary file': (onFile: true, hold: (w, fail) => w.writer.debugHold = (p) => p == 'stage' ? fail() : null),
      'the probe of the drive': (onFile: true, hold: (w, fail) => w.writer.debugHold = (p) => p == 'probe' ? fail() : null),
      'publishing the header': (onFile: false, hold: (w, fail) => w.writer.onStep = (s) => s == RequestStep.header ? fail() : null),
      'the compare': (
        onFile: true,
        hold: (w, fail) {
          debugBeforeCompare = (target) {
            if (target.endsWith(month)) fail();
          };
          addTearDown(() => debugBeforeCompare = null);
        },
      ),
      'the move aside': (onFile: true, hold: (w, fail) => w.writer.onStep = (s) => s == RequestStep.movingAside ? fail() : null),
      'the read of the file set aside': (onFile: true, hold: (w, fail) => w.writer.onStep = (s) => s == RequestStep.movedAside ? fail() : null),
      'the publication': (onFile: true, hold: (w, fail) => w.writer.onStep = (s) => s == RequestStep.publishing ? fail() : null),
    };

    for (final MapEntry(key: name, value: place) in places.entries) {
      test('$name: looked at again, and told as it is when it stays held', () async {
        for (final code in [5, 32, 33]) {
          final (w, pauses) = windows();
          if (place.onFile) await w.send('e0');
          var left = 1;
          place.hold(w, () {
            if (left-- > 0) throw held(code);
          });
          expect((await w.send('e1')).status, 'queued', reason: '$code');
          expect(w.count('e1'), 1, reason: '$code');
          expect(w.count('e0'), place.onFile ? 1 : 0, reason: '$code');
        }
        final (w, pauses) = windows();
        if (place.onFile) await w.send('e0');
        place.hold(w, () => throw held());
        final answer = await w.send('e1');
        expect((answer.status, answer.data), ('not_queued', RequestWriter.heldByAnother));
        expect(pauses, isNotEmpty);
        expect(pauses.length, lessThanOrEqualTo(RequestWriter.tries));
        expect(w.count('e1'), 0);
        expect(w.count('e0'), place.onFile ? 1 : 0);
        // And the same call again queues it once.
        w.writer = w.writerOf(w.receipts);
        debugBeforeCompare = null;
        expect((await w.send('e1')).status, 'queued');
        expect(w.count('e1'), 1);
      });
    }

    test('putting a set-aside file back: held is not "interrupted"', () async {
      final (w, _) = windows();
      final aside = File('${w.trips.path}/$month.1-a-b.cas-old')..writeAsStringSync(header);
      var left = 1;
      w.writer.debugHold = (p) {
        if (p == 'putBack' && left-- > 0) throw held();
      };
      expect((await w.send('e1')).status, 'queued');
      w.file.renameSync(aside.path);
      w.writer.debugHold = (p) => p == 'putBack' ? throw held() : null;
      expect((await w.send('e2')).data, RequestWriter.heldByAnother);
    });

    test('a temporary file that is held when it is opened is not left behind', () async {
      final (w, _) = windows();
      await w.send('e0');
      var left = 1;
      w.writer.debugHold = (p) {
        if (p == 'open' && left-- > 0) throw held();
      };
      expect((await w.send('e1')).status, 'queued');
      expect(w.files.keys, [month]);
    });

    test('held while an earlier call\'s receipt records a write: unknown', () async {
      final (first, _) = windows();
      await first.send('e0');
      late World w;
      at(first, RequestStep.recorded, () => w = first.crashed());
      await first.send('e1');
      w.trips.listSync().whereType<File>().firstWhere((f) => f.path.contains('.cas-')).renameSync(w.file.path);
      expect(w.receipt('e1')!.base, isNotNull);
      w.writer.pause = (_) async {};
      w.writer.debugHold = (p) => p == 'stage' ? throw held() : null;
      expect((await w.send('e1')).status, 'unknown');
      expect(w.count('e1'), 0);
    });

    test('a file set aside that another program holds when it is to go back: looked at again', () async {
      final (w, _) = windows();
      await w.send('e0');
      void restore() {
        debugPublishAsAndroid = null;
        nonLinkPublisher = null;
      }

      addTearDown(restore);
      // The file changed while it was set aside, so it is put back, and that fails.
      at(w, RequestStep.movingAside, () {
        w.file.writeAsStringSync(line('e9'), mode: FileMode.append);
        debugPublishAsAndroid = true;
        nonLinkPublisher = (from, target, hook, {retainLink = false}) => throw held();
      });
      w.writer.pause = (_) async => restore();
      expect((await w.send('e1')).status, 'queued');
      expect([w.count('e0'), w.count('e9'), w.count('e1')], [1, 1, 1]);
    });

    test('the limit of the lock holds through the looking', () async {
      final (w, _) = windows();
      await w.send('e0');
      var waited = Duration.zero;
      w.writer.debugHeldFor = () => waited;
      w.writer.pause = (_) async => waited = const Duration(seconds: 6);
      w.writer.debugHold = (p) => p == 'stage' ? throw held() : null;
      expect((await w.send('e1')).data, RequestWriter.heldTooLong);
      expect(w.count('e1'), 0);
    });

    test('off Windows an error is what it was', () async {
      final w = World();
      await w.send('e0');
      w.writer.debugHold = (p) => p == 'stage' ? throw held(13) : null;
      expect((await w.send('e1')).data, RequestWriter.cantWrite);
      expect(w.writer.debugError, isA<FileSystemException>());
    });
  });

  group('after the review', () {
    const copyName = r'^noted-requests-2027-01-recovered-[0-9a-f]{8}\.jsonl$';
    const aside = '$month.1-a-b.cas-old';
    File inTrips(World w, String name) => File('${w.trips.path}/$name');

    // What a retry can meet: each alone keeps a request from being written.
    final blockers = <String, Future<void> Function(World)>{
      'Noted running': (w) async => await runNoted(w),
      'a queue file that is a folder': (w) async => Directory('${w.trips.path}/noted-requests-2020-01.jsonl').createSync(),
      'two set-aside files': (w) async {
        for (final n in ['1-a-b', '2-a-b']) {
          inTrips(w, 'noted-requests-2026-12.jsonl.$n.cas-old').writeAsStringSync(header);
        }
      },
      'section 2 failing': (w) async => w.stands = false,
      'section 2 failing on the way': (w) async => at(w, RequestStep.putRight, () => w.stands = false),
    };

    for (final MapEntry(key: name, value: block) in ({...blockers}..remove('section 2 failing on the way')).entries) {
      test('a landed request is answered for whatever the folder shows: $name', () async {
        final w = World();
        await w.send('e1');
        w.file.deleteSync();
        await block(w);
        expect((await w.send('e1')).status, 'already_queued');
      });
    }

    for (final MapEntry(key: name, value: block) in ({...blockers}..remove('section 2 failing')).entries) {
      test('a request whose line may have landed is unknown, never not_queued: $name', () async {
        final w = World();
        await w.send('e0');
        late World after;
        at(w, RequestStep.recorded, () => after = w.crashed());
        await w.send('e1');
        after.trips.listSync().whereType<File>().firstWhere((f) => f.path.contains('.cas-')).renameSync(after.file.path);
        expect(after.receipt('e1')!.base, isNotNull);
        await block(after);
        final answer = await after.send('e1');
        expect(answer.status, 'unknown');
        expect(after.count('e1'), 0);
      });
    }

    test('a retry that meets another writer keeps what it recorded: unknown', () async {
      final w = World();
      await w.send('e0');
      late World after;
      at(w, RequestStep.recorded, () => after = w.crashed());
      await w.send('e1');
      after.trips.listSync().whereType<File>().firstWhere((f) => f.path.contains('.cas-')).renameSync(after.file.path);
      final base = after.receipt('e1')!.base;
      // A newer file at the path right before the publication, which was recorded.
      at(after, RequestStep.movedAside, () => after.file.writeAsStringSync('$header${line('other')}'));
      expect((await after.send('e1')).status, 'unknown');
      expect(after.count('e1'), 0);
      expect(after.receipt('e1')!.base, base);
      // Another line with its id, and other content: still not "not queued".
      after.file.writeAsStringSync(line('e1', content: 'Other'), mode: FileMode.append);
      expect((await after.send('e1')).status, 'unknown');
    });

    test('a set-aside file beside the month\'s file, every line in it, is removed', () async {
      final w = World();
      await w.send('e0');
      inTrips(w, aside).writeAsStringSync(w.text);
      expect((await w.send('e1')).status, 'queued');
      expect(w.files.keys, [month]);
    });

    test('a set-aside file with a line of its own becomes a copy that the readers join', () async {
      final w = World();
      await w.send('e0');
      final old = '$header${line('e9')}';
      inTrips(w, aside).writeAsStringSync(old);
      expect((await w.send('e1')).status, 'queued');
      final copy = w.files.keys.singleWhere((n) => n != month);
      expect(copy, matches(RegExp(copyName)));
      expect(w.files[copy], old);
      expect((await w.send('e9')).status, 'already_queued');
    });

    test('a set-aside file\'s lines count while it is there', () async {
      final w = World();
      await w.send('e0');
      inTrips(w, aside).writeAsStringSync('$header${line('e9')}');
      await runNoted(w);
      expect((await w.send('e9')).status, 'already_queued');
      expect((await w.send('e9', content: 'Bye')).data, RequestWriter.usedId);
    });

    test('a file that changed and came back while it was set aside ends as a copy', () async {
      final w = World();
      await w.send('e0');
      var done = false;
      w.writer.onStep = (s) {
        if (done) return;
        if (s == RequestStep.movingAside) w.file.writeAsStringSync(line('e8'), mode: FileMode.append);
        if (s == RequestStep.movedAside) {
          done = true;
          w.file.writeAsStringSync('$header${line('e7')}');
        }
      };
      expect((await w.send('e1')).status, 'queued');
      expect(done, isTrue);
      expect(w.files.keys.where((n) => n.contains('.cas-')), isEmpty);
      final copy = w.files.keys.singleWhere((n) => n != month);
      expect(copy, matches(RegExp(copyName)));
      expect(w.files[copy], contains('"id":"${requestId('c1', 'e8')}"'));
    });

    test('the lock held too long in one synchronous stretch: nothing is moved', () async {
      final w = World();
      await w.send('e0');
      final before = w.files;
      var held = Duration.zero;
      w.writer.debugHeldFor = () => held;
      at(w, RequestStep.movingAside, () => held = const Duration(seconds: 6));
      final answer = await w.send('e1');
      expect((answer.status, answer.data), ('not_queued', RequestWriter.heldTooLong));
      expect(w.files, before);
    });

    test('a queue file that can\'t be judged: nothing new is written, and what is known still is', () async {
      final newer = '{"noted":"requests","format":2,"binderId":"$binder"}\n';
      final over = '$header${'x' * requestFileMaxBytes}\n';
      for (final (name, content) in [
        ('noted-requests-2026-12.jsonl', newer),
        ('noted-requests-2027-01 (1).jsonl', over),
        ('noted-requests-2026-12.jsonl', 'something else\n'),
        ('noted-request-results-0123456789abcdef.jsonl', '{"noted":"request-results","format":2,"binderId":"$binder"}\n'),
        ('noted-request-results-0123456789abcdef.jsonl', over),
      ]) {
        final w = World();
        await w.send('e0');
        inTrips(w, name).writeAsStringSync(content);
        final before = w.files;
        final answer = await w.send('e1');
        expect((answer.status, answer.data), ('not_queued', RequestWriter.unjudgedQueue), reason: name);
        expect(w.files, before, reason: name);
        expect(w.receipt('e1'), isNull, reason: name);
        w.writer = w.writerOf(Receipts());
        expect((await w.send('e0')).status, 'already_queued', reason: name);
      }
    });

    test('the queue files of a folder are read up to a total', () async {
      final w = World();
      for (var i = 0; i < 9; i++) {
        inTrips(w, 'noted-requests-2026-0${i + 1}.jsonl').writeAsStringSync('$header${'x' * (requestFileMaxBytes - header.length - 1)}\n');
      }
      final answer = await w.send('e1');
      expect((answer.status, answer.data), ('not_queued', RequestWriter.queuesTooLarge));
      expect(w.file.existsSync(), isFalse);
    });

    test('what a killed run left is removed, by its exact name only, once it is old', () async {
      final w = World();
      final left = [
        '.$month.noted_connector-999-0123456789abcdef.tmp',
        '.noted-requests.noted_connector-999-0123456789abcdef.tmp',
        '.noted-requests.noted_connector-999-0123456789abcdef-probe.tmp',
      ];
      final others = [
        '.page.canvas.noted_connector-999-0123456789abcdef.tmp',
        '.$month.noted_connector-999-0123456789abcde.tmp',
        '$month.noted_connector-999-0123456789abcdef.tmp',
        '.$month.noted_mcp-999-0123456789abcdef.tmp',
      ];
      for (final n in [...left, ...others]) {
        inTrips(w, n)
          ..writeAsStringSync('words')
          ..setLastModifiedSync(DateTime.now().subtract(const Duration(minutes: 11)));
      }
      // Another process may be writing this one.
      const young = '.$month.noted_connector-998-0123456789abcdef.tmp';
      inTrips(w, young)
        ..writeAsStringSync('words')
        ..setLastModifiedSync(DateTime.now().subtract(const Duration(minutes: 9)));
      expect((await w.send('e1')).status, 'queued');
      expect(w.files.keys.toSet(), {month, young, ...others});
    });

    test('a temporary file that this process is writing is left alone', () async {
      final w = World(withNoted: false);
      w.writer = w.writerOf(w.receipts, noNotedHere: true);
      final other = w.writerOf(w.receipts, noNotedHere: true);
      var done = false;
      w.writer.onStep = (s) async {
        if (s != RequestStep.staged || done) return;
        done = true;
        // As if the send had taken long.
        w.trips.listSync().whereType<File>().singleWhere((f) => f.path.endsWith('.tmp')).setLastModifiedSync(DateTime.now().subtract(const Duration(minutes: 11)));
        // Another send sweeps the folder, and writes nothing.
        final swept = await other.send(w.order('e2', content: 'x' * requestLineMaxBytes));
        expect(swept.data, RequestWriter.lineTooLong);
        expect(w.trips.listSync().where((f) => f.path.endsWith('.tmp')), hasLength(1));
      };
      expect((await w.send('e1')).status, 'queued');
      expect(done, isTrue);
    });

    test('the lock or the grant gone while a set-aside file is put back: that is the reason', () async {
      for (final isLate in [true, false]) {
        final w = World();
        inTrips(w, aside).writeAsStringSync(header);
        var asked = 0;
        w.writer.debugHeldFor = () {
          // After the first question of the try.
          if (++asked == 1) return Duration.zero;
          if (!isLate) w.stands = false;
          return isLate ? const Duration(seconds: 6) : Duration.zero;
        };
        final answer = await w.send('e1');
        expect((answer.status, answer.data), ('not_queued', isLate ? RequestWriter.heldTooLong : RequestWriter.withdrawn));
        expect(w.files.keys, [aside]);
      }
    });

    test('a queue file gone between the listing and the read is a change: looked at again', () async {
      File copy(World w, int n) => inTrips(w, 'noted-requests-2027-01 ($n).jsonl');
      final once = World();
      at(once, RequestStep.locked, () => copy(once, 1).writeAsStringSync(header));
      once.writer.debugBeforeRead = (path) {
        if (path == copy(once, 1).path) copy(once, 1).deleteSync();
      };
      expect((await once.send('e1')).status, 'queued');
      // One that is gone at every look ends the looking.
      final always = World();
      var n = 1;
      at(always, RequestStep.locked, () => copy(always, n).writeAsStringSync(header));
      always.writer.debugBeforeRead = (path) {
        copy(always, n++).deleteSync();
        copy(always, n).writeAsStringSync(header);
      };
      expect((await always.send('e1')).data, RequestWriter.unreadableQueue);
      expect(always.file.existsSync(), isFalse);
    });

    test('the month\'s file taken back by another writer while it is set aside: looked at again', () async {
      final w = World();
      await w.send('e0');
      at(w, RequestStep.movedAside, () => w.trips.listSync().whereType<File>().singleWhere((f) => f.path.endsWith('.cas-old')).renameSync(w.file.path));
      expect((await w.send('e1')).status, 'queued');
      expect(w.count('e0'), 1);
      expect(w.count('e1'), 1);
    });

    test('two servers writing in one folder never answer a drive or a set-aside reason', () async {
      final w = World(withNoted: false);
      final binders = w.binders.path, identity = w.identity;
      final said = await Future.wait([
        for (final who in ['a', 'b', 'c', 'd']) Isolate.run(() => _manySends(binders, identity, who)),
      ]);
      // What another writer holds is answered as that (`heldByAnother`), which is
      // true then. `cantWrite` is for what no writer should cause, so it fails
      // here, and the exception the writer met is shown.
      final all = w.files.entries.where((f) => !f.key.endsWith('.tmp'));
      for (final (:id, :status, :data, :error) in said.expand((a) => a)) {
        expect(data, isNot(anyOf(RequestWriter.noExclusive, RequestWriter.setAsideStays, RequestWriter.cantWrite)), reason: 'the writer met: $error');
        final inMonth = '"id":"$id"'.allMatches(w.files[month] ?? '').length;
        expect(inMonth, lessThanOrEqualTo(1), reason: 'doubled; the writer met: $error');
        if (status == 'queued') {
          expect(all.any((f) => f.value.contains('"id":"$id"')), isTrue, reason: 'lost; the writer met: $error');
        }
      }
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('every refusal, against what is known of the request', () async {
      final refusals = <(String, String?)>[
        ('no_such_box', null),
        ('not_allowed', null),
        ('not_permitted', null),
        ('stale', null),
        for (final why in [
          RequestWriter.running,
          RequestWriter.unreadableQueue,
          RequestWriter.unjudgedQueue,
          RequestWriter.queuesTooLarge,
          RequestWriter.notOurs,
          RequestWriter.arriving,
          RequestWriter.setAsideStays,
          RequestWriter.noExclusive,
          RequestWriter.tooManyWaiting,
          RequestWriter.fileFull,
          RequestWriter.lineTooLong,
          RequestWriter.changing,
          RequestWriter.withdrawn,
          RequestWriter.heldTooLong,
          RequestWriter.cantWrite,
          RequestWriter.usedId,
        ])
          ('not_queued', why),
      ];
      final hash = requestHash(page: 'p1', box: 'x1', mode: 'append', content: 'Hello');
      RequestReceipt receipt({String? base, bool isLanded = false, String binderId = binder}) {
        final r = RequestReceipt(binderId: binderId, folderId: 'b1/Trips', page: 'p1', box: 'x1', hash: hash, at: '2027-01-01T09:00:00Z', label: 'AI');
        if (isLanded) return r.landed();
        return base == null ? r : r.replacing(month, base);
      }

      for (final (status, why) in refusals) {
        final given = (status: status, data: why);
        final reason = '$status, $why';
        expect(RequestWriter.settled(null, hash, given), given, reason: reason);
        expect(RequestWriter.settled(receipt(), hash, given), given, reason: reason);
        for (final seen in [receipt(base: 'b'), receipt(isLanded: true), receipt(base: 'b', binderId: 'b2')]) {
          expect(RequestWriter.settled(seen, hash, given), (status: 'unknown', data: RequestWriter.unsure), reason: reason);
          // Another request under this id is not this one.
          expect(RequestWriter.settled(seen, 'other', given), given, reason: reason);
        }
      }
      for (final status in ['queued', 'already_queued', 'unknown']) {
        final given = (status: status, data: null);
        expect(RequestWriter.settled(receipt(isLanded: true), hash, given), given);
      }
      // And what the writer answers goes through it.
      final w = World();
      w.receipts.keep('c1', requestId('c1', 'e1'), receipt(base: 'b', binderId: 'b2'));
      expect((await w.send('e1')).status, 'unknown');
    });
  });
}

// Runs in an isolate: sends one request after another to the folder, beside
// others doing the same. What each was answered, and what the writer last met.
Future<List<({String id, String status, String data, String? error})>> _manySends(String binders, String identity, String who) async {
  final writer = RequestWriter(ChangeSwitch(binderRoot: binders), Receipts(), now: () => DateTime.utc(2027, 1, 1, 10));
  final said = <({String id, String status, String data, String? error})>[];
  for (var i = 0; i < 40; i++) {
    final id = requestId(who, 'e$i');
    final answer = await writer.send(
      RequestOrder(
        connectionId: who,
        requestId: id,
        binderId: binder,
        folderId: 'b1/Trips',
        identity: identity,
        page: 'p1',
        box: 'x1',
        hash: requestHash(page: 'p1', box: 'x1', mode: 'append', content: 'Hello'),
        label: 'AI',
        line: (at, label) => ChangeRequest.write(id: id, connection: who, label: label, at: at, page: 'p1', box: 'x1', mode: 'append', content: 'Hello', ask: true),
        check: () async => (refusal: null, stands: () => true, unchanged: () => true),
      ),
    );
    said.add((id: id, status: answer.status, data: '${answer.data}', error: writer.debugError?.toString()));
    writer.debugError = null;
  }
  return said;
}
