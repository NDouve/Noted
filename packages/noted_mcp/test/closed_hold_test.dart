// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_mcp/noted_mcp.dart';

import 'ai_test.dart' show FakeNoted;
import 'closed_test.dart' show idWriter, readLog, token, writeStore, codeOf;
import 'fixture.dart';
import 'running_lock.dart';

// A closed write holds the shared running lock across the page write (run
// 2026-11-06-02, task 1). Lock contention needs a second process, because
// locks don't conflict inside one process on Linux: RunningLock holds the
// app's exclusive lock from a helper process.
//
// "Fails on 61cd4a8" below names the behaviour that the earlier code lacked.

/// Holds back the timers of one duration, a hold's limit, that code run through
/// [run] starts: they fire at [pass] only. Every other timer is real.
final class _LimitTimer {
  _LimitTimer(this.limit);

  final Duration limit;
  final List<_HeldTimer> _timers = [];

  /// How many were started.
  int get started => _timers.length;

  T run<T>(T Function() body) => runZoned(
    body,
    zoneSpecification: ZoneSpecification(
      createTimer: (self, parent, zone, duration, f) {
        if (duration != limit) return parent.createTimer(zone, duration, f);
        final t = _HeldTimer(f);
        _timers.add(t);
        return t;
      },
    ),
  );

  /// The limit passes, for the one hold there is.
  void pass() {
    final t = _timers.single;
    expect(t.isActive, isTrue, reason: 'the hold is still limited');
    t.isActive = false;
    t.callback();
  }
}

final class _HeldTimer implements Timer {
  _HeldTimer(this.callback);

  final void Function() callback;

  @override
  bool isActive = true;
  @override
  int get tick => isActive ? 0 : 1;
  @override
  void cancel() => isActive = false;
}

void main() {
  late Directory root;
  late Directory data;

  setUp(() {
    root = Directory.systemTemp.createTempSync('noted_mcp_hold');
    data = writeFixture(root);
  });
  tearDown(() {
    LockGate.beforeLockForTest = null;
    root.deleteSync(recursive: true);
  });

  // Every test sets the limit to 60 s, except the tests of the limit itself.
  NotedToolbox toolbox({
    Future<void> Function(int attempt)? beforeReplace,
    Future<void> Function(int attempt)? beforeRead,
    Future<void> Function(int attempt)? beforeHold,
    Future<void> Function(int attempt)? beforeRecheck,
    DateTime Function()? clock,
    Duration limit = const Duration(seconds: 60),
    Duration greeting = const Duration(milliseconds: 500),
    void Function(int n)? onLinkSend,
    Duration retryDelay = const Duration(milliseconds: 60),
  }) => NotedToolbox(
    data,
    session: 's',
    app: 'Test App 1.2',
    greetingTimeout: greeting,
    responseTimeout: const Duration(seconds: 5),
    beforeClosedReplace: beforeReplace,
    beforeClosedRead: beforeRead,
    beforeClosedHold: beforeHold,
    beforeClosedRecheck: beforeRecheck,
    closedHoldLimit: limit,
    closedClock: clock,
    onLinkSend: onLinkSend,
    linkRetryDelay: retryDelay,
  );

  String aiOpenPath() => '${data.path}/pages/${Ids.aiOpen}.canvas';
  AiCode writer({String box = 'aiA', String page = Ids.aiOpen}) =>
      codeOf(idWriter, AiCodeTarget.box(box, page: page), role: 'writer');
  Map<String, Object?> allowClosed([String permission = 'append', String box = 'aiA']) => {
    box: {'closedWrites': true, 'writerPermission': permission},
  };

  // Whether the app's exclusive lock can be taken now (it can't while a server
  // holds its shared lock).
  Future<bool> canHold() async {
    try {
      final l = await RunningLock.hold(data);
      await l.release();
      return true;
    } on Object {
      return false;
    }
  }

  Future<ToolOutput> append(NotedToolbox t, [String text = 'new words']) =>
      t.writeBox(boxId: 'aiA', code: token(idWriter), mode: 'append', content: text);

  // Whether the app's exclusive lock can be taken within half a minute: the hold
  // is let go a little after its limit, and a probe is a process start.
  Future<bool> becomesFree() async {
    final waited = Stopwatch()..start();
    while (waited.elapsed < const Duration(seconds: 30)) {
      if (await canHold()) return true;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    return false;
  }

  void expectNoStrays(String path) {
    final stray = [
      for (final f in File(path).parent.listSync())
        if (f.path.endsWith('.tmp') || f.path.contains('-NOTED-MCP-')) f.path,
    ];
    expect(stray, isEmpty);
  }

  group('the hold', () {
    test('1. Noted starting during a write is kept out until the write has landed', () async {
      writeStore(data, [writer()], allowClosed());
      var fired = false;
      bool? during;
      final out = await append(
        toolbox(
          beforeReplace: (_) async {
            fired = true;
            during = await canHold();
          },
        ),
      );
      expect(fired, isTrue);
      expect(during, isFalse, reason: 'the exclusive lock is refused while the write is paused');
      expect(out.isError, isFalse, reason: out.text);
      expect(File(aiOpenPath()).readAsStringSync(), contains('new words'));
      expect(await canHold(), isTrue, reason: 'the hold is gone once the write ended');
    });

    test('2. a queued write takes its own hold at its turn: if Noted is there by then it goes to the link', () async {
      writeStore(data, [writer()], allowClosed('full'));
      final path = aiOpenPath();
      final firstAtReplace = Completer<void>();
      final go = Completer<void>();
      final w1 = append(
        toolbox(
          beforeReplace: (_) async {
            firstAtReplace.complete();
            await go.future;
          },
        ),
        'first change',
      );
      await firstAtReplace.future;
      FakeNoted? fake;
      RunningLock? app;
      var holdSeam = 0;
      final w2 = append(
        toolbox(
          beforeHold: (_) async {
            // Between W1's release and W2's take, Noted starts: it takes its
            // lock, then its link answers.
            holdSeam++;
            app = await RunningLock.hold(data);
            fake = await FakeNoted.start(data, holdLock: false);
            fake!.answer = (_) => const AiLinkResponse.written(box: 'aiA').encode();
          },
        ),
        'second change',
      );
      addTearDown(() async {
        await fake?.close();
        await app?.release();
      });
      go.complete();
      final r1 = await w1;
      final r2 = await w2;
      expect(holdSeam, 1);
      expect(r1.isError, isFalse, reason: r1.text);
      expect(r2.text, 'Written to box aiA.');
      expect(fake!.requests.whereType<AiLinkWriteBox>(), hasLength(1));
      final text = File(path).readAsStringSync();
      expect(text, contains('first change'));
      expect(text, isNot(contains('second change')), reason: 'W2 went to the app, not the file');
    });

    test('3. the retry after a changed page holds again', () async {
      writeStore(data, [writer()], allowClosed());
      final path = aiOpenPath();
      bool? second;
      final out = await append(
        toolbox(
          beforeReplace: (attempt) async {
            if (attempt == 0) File(path).writeAsStringSync('${File(path).readAsStringSync()}\n');
            if (attempt == 1) second = await canHold();
          },
        ),
      );
      expect(second, isFalse, reason: 'the second attempt holds the lock');
      expect(out.isError, isFalse, reason: out.text);
      expect(File(path).readAsStringSync(), contains('new words'));
    });
  });

  group('the limit', () {
    // The tests let the limit pass themselves ([_LimitTimer]) once the write is
    // where they want it: how long a step or a probe takes says nothing.
    const limit = Duration(milliseconds: 300);
    late _LimitTimer timer;
    setUp(() => timer = _LimitTimer(limit));

    test('4a. a read that outlasts the limit ends busy and writes nothing; a slow load before the hold does not count', () async {
      writeStore(data, [writer()], allowClosed());
      final path = aiOpenPath();
      final before = File(path).readAsStringSync();
      var fired = false;
      final out = await timer.run(
        () => append(
          toolbox(
            limit: limit,
            beforeRead: (_) async {
              fired = true;
              timer.pass();
            },
          ),
        ),
      );
      expect(fired, isTrue);
      expect(out.isError, isTrue);
      expect(out.text, contains('busy'));
      expect(File(path).readAsStringSync(), before);
      expectNoStrays(path);
      expect(readLog(data).single.result, 'busy');

      // The second case: the time before take() isn't counted, by a timer or a clock.
      timer = _LimitTimer(limit);
      int? startedBefore;
      int? startedUnder;
      bool? during;
      final ok = await timer.run(
        () => append(
          toolbox(
            limit: limit,
            beforeHold: (_) async {
              await Future<void>.delayed(limit * 3);
              startedBefore = timer.started;
            },
            beforeReplace: (_) async {
              startedUnder = timer.started;
              during = await canHold();
            },
          ),
        ),
      );
      expect(startedBefore, 0, reason: 'the limit starts with the hold');
      expect(startedUnder, 1);
      expect(ok.isError, isFalse, reason: ok.text);
      expect(during, isFalse);
      expect(File(path).readAsStringSync(), contains('new words'));
    });

    test('4b. the timer lets go of a hold stuck in a read: Noted can start, and the late write is busy', () async {
      writeStore(data, [writer()], allowClosed());
      final path = aiOpenPath();
      final before = File(path).readAsStringSync();
      final pending = Completer<void>();
      final reached = Completer<void>();
      // Writes to one page queue: a failure here must not hold up the next test.
      addTearDown(() {
        if (!pending.isCompleted) pending.complete();
      });
      final w = timer.run(
        () => append(
          toolbox(
            limit: limit,
            beforeRead: (_) async {
              reached.complete();
              await pending.future;
            },
          ),
        ),
      );
      await reached.future;
      timer.pass();
      expect(await becomesFree(), isTrue, reason: 'the limit passed while the read is still pending');
      pending.complete();
      final out = await w;
      expect(out.isError, isTrue);
      expect(out.text, contains('busy'));
      expect(File(path).readAsStringSync(), before);
      expectNoStrays(path);
    });

    // Windows only: the page is held open by this process, so the move aside
    // fails with a sharing violation (Dart's open has no delete sharing) and is
    // tried again. The failed move aside did not change the page, so the hold's
    // time limit applies again: at the limit the hold is let go and the retry
    // ends busy, however long the holder keeps the page.
    test('4e. a move aside that meets a sharing violation does not keep the hold past the limit', () async {
      writeStore(data, [writer()], allowClosed());
      final path = aiOpenPath();
      final before = File(path).readAsStringSync();
      final holder = File(path).openSync();
      addTearDown(() {
        try {
          holder.closeSync();
        } on FileSystemException {
          // Already closed.
        }
      });
      final holdClock = Stopwatch();
      const limit = Duration(seconds: 6);
      // The move aside is reached 400 ms before the limit, so the limit passes
      // during the retries (about 1.5 s in all).
      final w = append(
        toolbox(
          limit: limit,
          beforeRecheck: (_) async => holdClock.start(),
          beforeReplace: (_) async {
            final wait = limit - const Duration(milliseconds: 400) - holdClock.elapsed;
            if (wait > Duration.zero) await Future<void>.delayed(wait);
          },
        ),
      );
      final until = limit + const Duration(milliseconds: 500);
      while (!holdClock.isRunning || holdClock.elapsed < until) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(await canHold(), isTrue, reason: 'the limit passed during the retries: the hold is let go');
      final out = await w;
      expect(out.isError, isTrue);
      expect(out.text, contains('busy'));
      holder.closeSync();
      expect(File(path).readAsStringSync(), before);
      expectNoStrays(path);
    }, skip: !Platform.isWindows);

    test('4c. greets() counts against the limit', () async {
      writeStore(data, [writer()], allowClosed());
      final path = aiOpenPath();
      final before = File(path).readAsStringSync();
      // A listener that accepts and never greets.
      final mute = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final held = <Socket>[];
      final connected = Completer<void>();
      mute.listen((s) {
        held.add(s);
        if (!connected.isCompleted) connected.complete();
      });
      addTearDown(() async {
        for (final s in held) {
          s.destroy();
        }
        await mute.close();
      });
      var done = false;
      final w = timer.run(
        () => append(
          toolbox(
            limit: limit,
            // Longer than the test: greets() ends when the listener hangs up.
            greeting: const Duration(minutes: 5),
            // The link file appears only now, so the first probe didn't wait on it.
            beforeHold: (_) async => File('${data.path}/$aiLinkFileName').writeAsStringSync(
              jsonEncode({'format': 2, 'port': mute.port, 'pid': 1, 'secret': aiLinkBase64(List.filled(32, 1))}),
            ),
          ),
        ),
      ).whenComplete(() => done = true);
      await Future.any([connected.future, w]);
      expect(connected.isCompleted, isTrue, reason: 'greets() waits on the listener, under the hold');
      expect(await canHold(), isFalse, reason: 'not before the limit');
      timer.pass();
      expect(await becomesFree(), isTrue, reason: 'the limit lets go of the hold');
      expect(done, isFalse, reason: 'while greets() is still waiting');
      for (final s in held) {
        s.destroy();
      }
      final out = await w;
      expect(out.isError, isTrue);
      expect(out.text, contains('busy'));
      expect(File(path).readAsStringSync(), before);
    });

    test('4d. an expired attempt stops early: no temp file is created and replace is never reached', () async {
      writeStore(data, [writer()], allowClosed());
      final path = aiOpenPath();
      final before = File(path).readAsStringSync();
      var reachedReplace = false;
      var fired = false;
      final out = await timer.run(
        () => append(
          toolbox(
            limit: limit,
            beforeRecheck: (_) async {
              fired = true;
              timer.pass();
            },
            beforeReplace: (_) async => reachedReplace = true,
          ),
        ),
      );
      expect(fired, isTrue);
      expect(reachedReplace, isFalse);
      expect(out.isError, isTrue);
      expect(out.text, contains('busy'));
      expect(File(path).readAsStringSync(), before);
      expectNoStrays(path);
    });
  });

  group('the saved codes after the page was read', () {
    // The store changes (a synced copy) after the first re-check and the page
    // read, before the replace: refused, the page file is not touched.
    test('closed writes turned off there refuse the write', () async {
      writeStore(data, [writer()], allowClosed());
      final path = aiOpenPath();
      final before = File(path).readAsBytesSync();
      var reachedReplace = false;
      final out = await append(
        toolbox(
          beforeRead: (_) async => writeStore(data, [writer()], const {}),
          beforeReplace: (_) async => reachedReplace = true,
        ),
      );
      expect(reachedReplace, isFalse);
      expect(out.isError, isTrue);
      expect(File(path).readAsBytesSync(), before);
      expectNoStrays(path);
    });

    test('a Full replace whose permission is cut to Append only there is refused not_permitted', () async {
      writeStore(data, [writer()], allowClosed('full'));
      final path = aiOpenPath();
      final before = File(path).readAsBytesSync();
      var reachedReplace = false;
      final out = await toolbox(
        beforeRead: (_) async => writeStore(data, [writer()], allowClosed('append')),
        beforeReplace: (_) async => reachedReplace = true,
      ).writeBox(boxId: 'aiA', code: token(idWriter), mode: 'replace', content: 'all new');
      expect(reachedReplace, isFalse);
      expect(out.isError, isTrue);
      expect(out.text, contains("Writer permission doesn't allow"));
      expect(File(path).readAsBytesSync(), before);
      expectNoStrays(path);
    });

    test('a code that expires while the temporary file is written is refused expired, the file unchanged', () async {
      // A controlled clock: the code is valid at every check, then the clock
      // passes its expiry inside the hook, before the commit.
      var now = DateTime.utc(2026, 6, 1);
      final expires = now.add(const Duration(hours: 1));
      writeStore(
        data,
        [codeOf(idWriter, const AiCodeTarget.box('aiA', page: Ids.aiOpen), role: 'writer', expires: expires)],
        allowClosed(),
      );
      final path = aiOpenPath();
      final before = File(path).readAsBytesSync();
      var reached = false;
      final out = await append(
        toolbox(
          clock: () => now,
          beforeReplace: (_) async {
            reached = true;
            now = expires.add(const Duration(minutes: 1));
          },
        ),
      );
      expect(reached, isTrue, reason: 'the earlier checks passed; only the commit saw the expiry');
      expect(out.isError, isTrue);
      expect(out.text, contains('expired'));
      expect(File(path).readAsBytesSync(), before);
      expectNoStrays(path);
    });

    test('a code revoked there refuses the write', () async {
      writeStore(data, [writer()], allowClosed());
      final path = aiOpenPath();
      final before = File(path).readAsBytesSync();
      final out = await append(
        toolbox(beforeRead: (_) async => writeStore(data, const [], const {})),
      );
      expect(out.isError, isTrue);
      expect(File(path).readAsBytesSync(), before);
      expectNoStrays(path);
    });
  });

  group('the gate', () {
    test('5. a probe paused in the gate does not let go of a write\'s hold', () async {
      writeStore(data, [writer()], allowClosed());
      final paused = Completer<void>();
      final reached = Completer<void>();
      var first = true;
      LockGate.beforeLockForTest = () async {
        if (!first) return;
        first = false;
        reached.complete();
        await paused.future;
      };
      final probe = isNotedRunning(data);
      await reached.future;
      bool? during;
      var fired = false;
      final w = append(
        toolbox(
          beforeReplace: (_) async {
            fired = true;
            during = await canHold();
          },
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 150));
      paused.complete();
      expect(await probe, isFalse);
      final out = await w;
      expect(fired, isTrue);
      expect(during, isFalse, reason: 'the probe\'s close (on Linux a drop of every lock) did not free the write\'s hold');
      expect(out.isError, isFalse, reason: out.text);
    }, skip: false);

    test('two holds share one descriptor: the lock stays until the last release, and a release counts once', () async {
      final a = await LockGate.instance.take(data);
      final b = await LockGate.instance.take(data);
      expect(a.lockClass, LockClass.held);
      expect(b.lockClass, LockClass.held);
      expect(await canHold(), isFalse);
      await a.release();
      await a.release(); // again: harmless, and it takes nothing from b
      expect(await canHold(), isFalse, reason: 'b still holds');
      await b.release();
      expect(await canHold(), isTrue);
    });

    test('a hold taken while the app holds the lock says running, and nothing is left held', () async {
      final app = await RunningLock.hold(data);
      final h = await LockGate.instance.take(data);
      expect(h.lockClass, LockClass.running);
      await h.release();
      await app.release();
      final again = await LockGate.instance.take(data);
      expect(again.lockClass, LockClass.held);
      await again.release();
    });
  });

  group('Noted turns out to be running', () {
    test('6. a link that greets under the hold gets the write; the file is untouched', () async {
      writeStore(data, [writer()], allowClosed());
      final path = aiOpenPath();
      final before = File(path).readAsStringSync();
      FakeNoted? fake;
      var fired = false;
      final out = await append(
        toolbox(
          beforeHold: (_) async {
            fired = true;
            fake = await FakeNoted.start(data, holdLock: false);
            fake!.answer = (_) => const AiLinkResponse.written(box: 'aiA').encode();
          },
        ),
      );
      addTearDown(() async => fake?.close());
      expect(fired, isTrue);
      expect(out.text, 'Written to box aiA.');
      expect(fake!.requests.whereType<AiLinkWriteBox>(), hasLength(1));
      expect(File(path).readAsStringSync(), before);
      expect(await canHold(), isTrue, reason: 'the hold was let go');
    });

    test('6b. an ai-link/2 app (format-1 file) counts as running: nothing is written, nothing is sent to it', () async {
      writeStore(data, [writer()], allowClosed());
      final path = aiOpenPath();
      final before = File(path).readAsStringSync();
      FakeNoted? fake;
      final out = await append(
        toolbox(
          retryDelay: const Duration(milliseconds: 50),
          beforeHold: (_) async {
            fake = await FakeNoted.start(
              data,
              holdLock: false,
              format: 1,
              greetLine: '{"noted":"ai-link/2","nonce":"N0NCE"}',
            );
          },
        ),
      );
      addTearDown(() async => fake?.close());
      expect(out.isError, isTrue);
      expect(out.text, contains('different versions'), reason: 'told as a version mismatch, not busy');
      expect(File(path).readAsStringSync(), before, reason: 'never written closed around a running app');
      expect(fake!.received, isEmpty, reason: 'nothing sent to an app of another version');
    });

    test('7. the app holds the lock but its link is not up: one retry, then busy, nothing written', () async {
      writeStore(data, [writer()], allowClosed());
      final path = aiOpenPath();
      final before = File(path).readAsStringSync();
      RunningLock? app;
      var fired = false;
      final sends = <int>[];
      final times = Stopwatch()..start();
      final stamps = <int>[];
      final out = await append(
        toolbox(
          retryDelay: const Duration(seconds: 1),
          onLinkSend: (n) {
            sends.add(n);
            stamps.add(times.elapsedMilliseconds);
          },
          beforeHold: (_) async {
            fired = true;
            app = await RunningLock.hold(data); // no link
          },
        ),
      );
      addTearDown(() async => app?.release());
      expect(fired, isTrue);
      expect(sends, [1, 2]);
      expect(stamps[1] - stamps[0], greaterThanOrEqualTo(900), reason: 'about a second apart');
      expect(out.isError, isTrue);
      expect(out.text, notedBusyText);
      expect(File(path).readAsStringSync(), before);
      expect(readLog(data), isEmpty);
    });

    test('a same-id copy (a leftover aside file) makes the page ambiguous: nothing is read or written until it is gone', () async {
      writeStore(data, [writer()], allowClosed());
      // The copy is written before the canonical file (and the selection itself is
      // unit-tested below with copy-first paths, so no listing order is relied on).
      final path = aiOpenPath();
      final canonical = File(path).readAsStringSync();
      File(path).deleteSync();
      final copy = '${data.path}/pages/${Ids.aiOpen}-NOTED-MCP-x1.canvas'; // "-" sorts before "."
      final stale = page(Ids.aiOpen, 'Stale copy', ai: 'open', nodes: [box('aiA', aiBoxTypeId, aiBoxData('stale copy text'), const Bounds(0, 100, 100, 40))]);
      File(copy).writeAsStringSync(writePage(stale));
      File(path).writeAsStringSync(canonical);
      final copyBefore = File(copy).readAsStringSync();
      // The app's choice between the two is in its memory only: the server picks neither.
      final read = await toolbox().readBox('aiA');
      expect(read.text, noSuchBox('aiA'));
      final out = await append(toolbox());
      expect(out.isError, isTrue);
      expect(out.text, ambiguousPageText);
      expect(File(path).readAsStringSync(), canonical);
      expect(File(copy).readAsStringSync(), copyBefore);
      // One copy left: the canonical file is served and written as before.
      File(copy).deleteSync();
      expect((await toolbox().readBox('aiA')).text, contains('okapi from A'));
      final again = await append(toolbox());
      expect(again.isError, isFalse, reason: again.text);
      expect(File(path).readAsStringSync(), contains('new words'));
    });

    test('8. a missing lock file refuses the write: open Noted once', () async {
      writeStore(data, [writer()], allowClosed());
      File('${data.path}/$aiRunningLockFileName').deleteSync();
      final path = aiOpenPath();
      final before = File(path).readAsStringSync();
      final out = await append(toolbox());
      expect(out.isError, isTrue);
      expect(out.text, openNotedOnceText);
      expect(File(path).readAsStringSync(), before);
      expect(readLog(data).single.result, 'busy');
      expect(File('${data.path}/$aiRunningLockFileName').existsSync(), isFalse, reason: 'the server never creates it');
    });

    test('15. an unusable lock file (a folder) is running: busy with its own text, nothing written', () async {
      writeStore(data, [writer(), codeOf('3000000000000009', const AiCodeTarget.box('aiA', page: Ids.aiOpen))], allowClosed());
      File('${data.path}/$aiRunningLockFileName').deleteSync();
      Directory('${data.path}/$aiRunningLockFileName').createSync();
      final path = aiOpenPath();
      final before = File(path).readAsStringSync();
      final out = await append(toolbox());
      expect(out.isError, isTrue);
      expect(out.text, lockUnusableText);
      expect(File(path).readAsStringSync(), before);
      final read = await toolbox().readBox('aiA', code: token('3000000000000009'));
      expect(read.isError, isTrue);
      expect(read.text, notedBusyText);
    });
  });

  group('the re-check', () {
    Future<void> rewriteStore(List<AiCode> codes, Map<String, Object?> boxes) async => writeStore(data, codes, boxes);

    test('12a. closed writes turned off before the hold are refused', () async {
      writeStore(data, [writer()], allowClosed('full'));
      final path = aiOpenPath();
      final before = File(path).readAsStringSync();
      var fired = false;
      final out = await append(
        toolbox(
          beforeHold: (_) async {
            fired = true;
            await rewriteStore([writer()], const {});
          },
        ),
      );
      expect(fired, isTrue);
      expect(out.text, closedWritesOffText);
      expect(File(path).readAsStringSync(), before);
      expect(readLog(data).single.result, 'not_writable');
    });

    test('12b. a Writer permission reduced before the hold is refused for replace', () async {
      writeStore(data, [writer()], allowClosed('full'));
      final path = aiOpenPath();
      final before = File(path).readAsStringSync();
      var fired = false;
      final out = await toolbox(
        beforeHold: (_) async {
          fired = true;
          await rewriteStore([writer()], allowClosed('append'));
        },
      ).writeBox(boxId: 'aiA', code: token(idWriter), mode: 'replace', content: 'x');
      expect(fired, isTrue);
      expect(out.isError, isTrue);
      expect(out.text, AiLinkCode.notPermitted.defaultMessage);
      expect(File(path).readAsStringSync(), before);
      expect(readLog(data).single.result, 'not_permitted');
    });

    test('12c. a code revoked before the hold is refused as the pre-check refuses it', () async {
      writeStore(data, [writer()], allowClosed());
      final path = aiOpenPath();
      final before = File(path).readAsStringSync();
      var fired = false;
      final out = await append(
        toolbox(
          beforeHold: (_) async {
            fired = true;
            await rewriteStore([codeOf(idWriter, const AiCodeTarget.box('aiA', page: Ids.aiOpen), role: 'writer', revoked: DateTime.utc(2026, 2, 1))], allowClosed());
          },
        ),
      );
      expect(fired, isTrue);
      expect(out.isError, isTrue);
      expect(out.text, contains('not valid'));
      expect(File(path).readAsStringSync(), before);
      expect(readLog(data), isEmpty, reason: 'a revoked code is not logged, by the pre-check either');
    });

    // A page in the Bare binder (nothing set), with its AI box.
    String bare(String id) => '${root.path}/Bare/$id.canvas';
    String bareBinderFile() => '${root.path}/Bare/$binderFileName';
    NotedPage aiPage(String id, {String? parent, String ai = 'open'}) =>
        page(id, 'P $id', parent: parent, ai: ai, nodes: [box('aiN', aiBoxTypeId, aiBoxData('kid'), const Bounds(0, 0, 100, 40))]);

    Future<ToolOutput> writeN(NotedToolbox t) =>
        t.writeBox(boxId: 'aiN', code: token(idWriter), mode: 'append', content: 'words');

    void storeN(String page) => writeStore(data, [writer(box: 'aiN', page: page)], allowClosed('full', 'aiN'));

    test('14a. a binder file that now disallows AI boxes refuses the write (second attempt)', () async {
      final p = aiPage('f000000000000030');
      File(bare(p.id)).writeAsStringSync(writePage(p));
      storeN(p.id);
      final before = File(bare(p.id)).readAsStringSync();
      var holds = 0;
      var reads = 0;
      final out = await writeN(
        toolbox(
          beforeRead: (_) async => reads++,
          beforeHold: (_) async {
            holds++;
            final b = Binder.parse(File(bareBinderFile()).readAsStringSync()).withBoxType(aiBoxTypeId, false);
            File(bareBinderFile()).writeAsStringSync(b.write());
          },
        ),
      );
      expect(holds, 1);
      expect(reads, 0);
      expect(out.isError, isTrue);
      expect(out.text, contains('does not take writes'));
      expect(File(bare(p.id)).readAsStringSync(), before);
      expect(readLog(data).single.result, 'not_writable');
    });

    test('14b. a parent page that now disallows AI boxes refuses the write (binder, two levels down)', () async {
      final g = page('f000000000000040', 'Grand', ai: 'open');
      final par = page('f000000000000041', 'Parent', parent: g.id, ai: 'open');
      final c = aiPage('f000000000000042', parent: par.id);
      for (final p in [g, par, c]) {
        File(bare(p.id)).writeAsStringSync(writePage(p));
      }
      storeN(c.id);
      final before = File(bare(c.id)).readAsStringSync();
      var holds = 0;
      final out = await writeN(
        toolbox(
          beforeHold: (_) async {
            holds++;
            File(bare(g.id)).writeAsStringSync(writePage(g.withMeta(g.meta.withBoxType(aiBoxTypeId, false))));
          },
        ),
      );
      expect(holds, 1);
      expect(out.isError, isTrue);
      expect(out.text, contains('does not take writes'));
      expect(File(bare(c.id)).readAsStringSync(), before);
      expect(readLog(data).single.result, 'not_writable');
    });

    test('14b. a standalone parent in another standalone folder that now disallows AI boxes refuses the write', () async {
      final other = Directory('${root.path}/Second')..createSync();
      final parent = page('f000000000000050', 'Parent', ai: 'privileged');
      final child = aiPage('f000000000000051', parent: parent.id);
      File('${data.path}/pages/${parent.id}.canvas').writeAsStringSync(writePage(parent));
      File('${other.path}/${child.id}.canvas').writeAsStringSync(writePage(child));
      File('${data.path}/binders.json').writeAsStringSync(
        jsonEncode({
          'format': 1,
          'binders': ['${root.path}/Trips', '${root.path}/Taxes', '${root.path}/Bare', '${root.path}/Vault'],
          'standaloneFolders': [other.path],
        }),
      );
      storeN(child.id);
      final before = File('${other.path}/${child.id}.canvas').readAsStringSync();
      var holds = 0;
      final out = await writeN(
        toolbox(
          beforeHold: (_) async {
            holds++;
            File('${data.path}/pages/${parent.id}.canvas').writeAsStringSync(
              writePage(parent.withMeta(parent.meta.withBoxType(aiBoxTypeId, false))),
            );
          },
        ),
      );
      expect(holds, 1);
      expect(out.isError, isTrue);
      expect(out.text, contains('does not take writes'));
      expect(File('${other.path}/${child.id}.canvas').readAsStringSync(), before);
    });

    test('14c. a binder file now locked refuses the write', () async {
      final p = aiPage('f000000000000031');
      File(bare(p.id)).writeAsStringSync(writePage(p));
      storeN(p.id);
      final before = File(bare(p.id)).readAsStringSync();
      var holds = 0;
      final out = await writeN(
        toolbox(
          beforeHold: (_) async {
            holds++;
            final j = jsonDecode(File(bareBinderFile()).readAsStringSync()) as Map<String, Object?>;
            j['locked'] = true;
            File(bareBinderFile()).writeAsStringSync(jsonEncode(j));
          },
        ),
      );
      expect(holds, 1);
      expect(out.isError, isTrue);
      expect(out.text, contains('cannot be edited'));
      expect(File(bare(p.id)).readAsStringSync(), before);
      expect(readLog(data).single.result, 'locked');
    });

    test('14d. a parent that was absent at the load and appears under the hold refuses the write', () async {
      const parentId = 'f000000000000060';
      final child = aiPage('f000000000000061', parent: parentId);
      File('${data.path}/pages/${child.id}.canvas').writeAsStringSync(writePage(child));
      storeN(child.id);
      final path = '${data.path}/pages/${child.id}.canvas';
      final before = File(path).readAsStringSync();
      var holds = 0;
      final out = await writeN(
        toolbox(
          beforeHold: (_) async {
            holds++;
            final parent = page(parentId, 'Late parent', ai: 'open');
            File('${data.path}/pages/$parentId.canvas').writeAsStringSync(
              writePage(parent.withMeta(parent.meta.withBoxType(aiBoxTypeId, false))),
            );
          },
        ),
      );
      expect(holds, 1);
      expect(out.isError, isTrue);
      expect(out.text, contains('does not take writes'));
      expect(File(path).readAsStringSync(), before);
    });

    test('14f. a file that held another page at the pre-check and now holds the missing parent is looked at again', () async {
      const parentId = 'f000000000000082';
      final q = page('f000000000000091', 'Unrelated Q', ai: 'open');
      final slot = '${data.path}/pages/slot.canvas';
      File(slot).writeAsStringSync(writePage(q));
      final child = page(
        'f000000000000081',
        'Child',
        parent: parentId,
        ai: 'open',
        nodes: [box('aiN', aiBoxTypeId, aiBoxData('kid'), const Bounds(0, 0, 100, 40))],
      );
      final path = '${data.path}/pages/${child.id}.canvas';
      File(path).writeAsStringSync(writePage(child));
      writeStore(data, [writer(box: 'aiN', page: child.id)], allowClosed('full', 'aiN'));
      final before = File(path).readAsStringSync();
      var holds = 0;
      final out = await toolbox(
        beforeHold: (_) async {
          holds++;
          // Q's file is replaced by the missing parent P, which disallows AI boxes
          // (a different size, so the stat compare sees it).
          final p = page(parentId, 'The parent, with a longer title than Q has', ai: 'open');
          File(slot).writeAsStringSync(writePage(p.withMeta(p.meta.withBoxType(aiBoxTypeId, false))));
        },
      ).writeBox(boxId: 'aiN', code: token(idWriter), mode: 'append', content: 'words');
      expect(holds, 1);
      expect(out.isError, isTrue);
      expect(out.text, contains('does not take writes'));
      expect(File(path).readAsStringSync(), before);
    });

    test('14e. identical bytes with a new mtime are no difference: the write lands on the first attempt, under the hold', () async {
      final g = page('f000000000000070', 'Parent', ai: 'open');
      final c = aiPage('f000000000000071', parent: g.id);
      for (final p in [g, c]) {
        File(bare(p.id)).writeAsStringSync(writePage(p));
      }
      storeN(c.id);
      var reads = 0;
      bool? during;
      final out = await writeN(
        toolbox(
          beforeRead: (_) async => reads++,
          beforeHold: (_) async {
            for (final path in ['${data.path}/binders.json', bareBinderFile(), bare(g.id)]) {
              final f = File(path);
              f.writeAsBytesSync(f.readAsBytesSync());
              f.setLastModifiedSync(DateTime.now().add(const Duration(seconds: 30)));
            }
          },
          beforeReplace: (_) async => during = await canHold(),
        ),
      );
      expect(out.isError, isFalse, reason: out.text);
      expect(reads, 1, reason: 'first attempt');
      expect(during, isFalse);
      expect(File(bare(c.id)).readAsStringSync(), contains('words'));
    });

    test('a folder that keeps failing to list is no difference', () async {
      // The page's own folder is fine; a standalone folder that is a file fails both times.
      final blocker = File('${root.path}/not-a-folder')..writeAsStringSync('x');
      File('${data.path}/binders.json').writeAsStringSync(
        jsonEncode({
          'format': 1,
          'binders': ['${root.path}/Trips', '${root.path}/Taxes', '${root.path}/Bare', '${root.path}/Vault'],
          'standaloneFolders': [blocker.path],
        }),
      );
      writeStore(data, [writer()], allowClosed());
      final out = await append(toolbox());
      expect(out.isError, isFalse, reason: out.text);
    });
  });

  test('16. a synced link to the lock file is never opened by a read (Linux and macOS)', () async {
    writeStore(data, [writer()], allowClosed());
    final folder = '${data.path}/pages';
    var fired = false;
    bool? during;
    List<String>? listed;
    final t = toolbox();
    final out = await append(
      toolbox(
        beforeHold: (_) async {
          fired = true;
          Link('$folder/x.canvas').createSync('${data.path}/$aiRunningLockFileName');
        },
        beforeReplace: (_) async {
          // A library load through the same toolbox reads every *.canvas.
          listed = (jsonDecode((await t.listPages()).text)['pages'] as List).cast<Map<String, Object?>>().map((p) => '${p['id']}').toList();
          during = await canHold();
        },
      ),
    );
    expect(fired, isTrue);
    expect(listed, isNotNull);
    expect(during, isFalse, reason: 'the read did not close the descriptor that holds the lock');
    expect(out.isError, isFalse, reason: out.text);
  }, skip: Platform.isWindows ? 'POSIX locks are per process; a link to the lock file matters only there' : false);


  test('choosePages keeps the canonical file whatever order the files come in, with Windows paths', () {
    const id = Ids.aiOpen;
    final canon = page(id, 'Canonical', ai: 'open');
    final copy = page(id, 'Copy', ai: 'open');
    const folder = r'C:\Users\x\pages';
    final copyPath = '$folder\\$id-NOTED-MCP-x1.canvas';
    final canonPath = '$folder\\$id.canvas';
    for (final order in [
      [(copy, copyPath), (canon, canonPath)],
      [(canon, canonPath), (copy, copyPath)],
    ]) {
      final chosen = choosePages(order);
      expect(chosen, hasLength(1));
      expect(chosen.single.$2, canonPath);
      expect(chosen.single.$1.meta.title, 'Canonical');
    }
  });

  test('choosePages keeps <id>.canvas over a same-id file with an ordinary name, in both orders', () {
    const id = Ids.aiOpen;
    final canon = page(id, 'Canonical', ai: 'open');
    final other = page(id, 'Other', ai: 'open');
    const folder = r'C:\Users\x\pages';
    for (final name in ['!first.canvas', 'copy.canvas', 'zz.canvas']) {
      final otherPath = '$folder\\$name';
      final canonPath = '$folder\\$id.canvas';
      for (final order in [
        [(other, otherPath), (canon, canonPath)],
        [(canon, canonPath), (other, otherPath)],
      ]) {
        final chosen = choosePages(order);
        expect(chosen, hasLength(1));
        expect(chosen.single.$2, canonPath, reason: name);
      }
    }
  });

  group('LockIdentity: which paths are the lock file', () {
    late Directory dir;
    late String lock;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('noted_identity');
      lock = '${dir.path}${Platform.pathSeparator}$aiRunningLockFileName';
      File(lock).writeAsStringSync('');
      File('${dir.path}${Platform.pathSeparator}other.canvas').writeAsStringSync('x');
    });
    tearDown(() => dir.deleteSync(recursive: true));

    String p(String name) => '${dir.path}${Platform.pathSeparator}$name';

    test('the lock file itself and an unrelated file', () async {
      final id = await LockIdentity.forLockFile(lock);
      expect(await id.isLock(lock), isTrue);
      expect(await id.isLock(p('other.canvas')), isFalse);
      expect(await id.isLock(p('missing.canvas')), isFalse);
    });

    // `FileSystemEntity.identical` says a link and its target differ (its
    // documentation), so the decision resolves links first. Skipped where the
    // platform won't create a link without privileges.
    test('a symlink to the lock file is the lock file (the decision test 16 depends on)', () async {
      try {
        Link(p('x.canvas')).createSync(lock);
      } on FileSystemException {
        markTestSkipped('this machine cannot create symlinks');
        return;
      }
      final id = await LockIdentity.forLockFile(lock);
      expect(await id.isLock(p('x.canvas')), isTrue);
      expect(await id.readBytes(p('x.canvas')), isNull, reason: 'a link to the lock file is never opened');
      // A link to something else, and a dangling one, are not the lock file.
      Link(p('y.canvas')).createSync(p('other.canvas'));
      Link(p('z.canvas')).createSync(p('gone'));
      expect(await id.isLock(p('y.canvas')), isFalse);
      expect(await id.isLock(p('z.canvas')), isFalse);
      // The lock path reached through a link to its folder is the same file.
      final viaFolder = Directory('${dir.path}${Platform.pathSeparator}..${Platform.pathSeparator}${dir.uri.pathSegments.where((s) => s.isNotEmpty).last}');
      expect(await id.isLock('${viaFolder.path}${Platform.pathSeparator}$aiRunningLockFileName'), isTrue);
    });

    test('a hard link to the lock file is the lock file', () async {
      final r = Platform.isWindows
          ? await Process.run('fsutil', ['hardlink', 'create', p('h.canvas'), lock])
          : await Process.run('ln', [lock, p('h.canvas')]);
      if (r.exitCode != 0) {
        markTestSkipped('this machine cannot create hard links');
        return;
      }
      final id = await LockIdentity.forLockFile(lock);
      expect(await id.isLock(p('h.canvas')), isTrue);
    });

    test('with no lock file nothing is refused', () async {
      File(lock).deleteSync();
      final id = await LockIdentity.forLockFile(lock);
      expect(await id.isLock(p('other.canvas')), isFalse);
    });
  });
}
