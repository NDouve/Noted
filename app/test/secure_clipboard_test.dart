// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/secure_clipboard.dart';

void main() {
  const channel = MethodChannel('noted/secure_clipboard');
  late List<MethodCall> native;
  late List<MethodCall> platform;
  // What the system clipboard holds (for the desktop hash check).
  String? held;
  // The Android clip's stamp and the iOS change count the fakes report.
  late int stamp;
  late int changeCount;
  // How many native clears fail as a busy clipboard, and whether a copy fails.
  late int failClears;
  late bool failCopy;
  // The desktop copy reports sequence 0 (the runner couldn't record one).
  late bool recordZero;
  // Android without clipboard access (unfocused): the runner can't tell. And a
  // gate that delays the desktop clipboard read.
  late bool cantTell;
  Completer<void>? readGate;
  // Holds the native copy call open.
  Completer<void>? copyGate;

  setUp(() {
    cantTell = false;
    readGate = null;
    copyGate = null;
    native = [];
    platform = [];
    held = null;
    stamp = 1700000000000;
    changeCount = 7;
    failClears = 0;
    failCopy = false;
    recordZero = false;
  });

  void install(WidgetTester t, {bool nativeSide = true}) {
    final m = t.binding.defaultBinaryMessenger;
    // Without a native side the channel answers as a missing plugin does. (No
    // handler at all never answers in a test, so the call would hang.)
    m.setMockMethodCallHandler(channel, !nativeSide ? (call) async => throw MissingPluginException() : (call) async {
      native.add(call);
      switch (call.method) {
        case 'copy':
          // (The real Windows runner reads the sequence number after close.)
          await copyGate?.future;
          if (failCopy) throw PlatformException(code: 'clipboard_busy');
          held = (call.arguments as Map)['text'] as String?;
          changeCount++;
          return switch ((call.arguments as Map)['label']) {
            null => recordZero ? 0 : changeCount,
            _ => stamp,
          };
        case 'isOurs':
          if (cantTell) return null;
          return (call.arguments as Map)['stamp'] == stamp && (call.arguments as Map)['label'] == secureClipLabel;
        case 'changeCount':
          return changeCount;
        case 'clear':
          if (failClears > 0) {
            failClears--;
            throw PlatformException(code: 'clipboard_busy');
          }
          // Desktop: clears only while the sequence is still the copy's, and
          // says whether it did (the check and the clear are one native call).
          final args = call.arguments;
          if (args is Map && args['sequence'] != null) {
            // 0: not recorded; the runner then relies on ownership alone.
            if (args['sequence'] != 0 && args['sequence'] != changeCount) return false;
            held = null;
            changeCount++;
            return true;
          }
          held = null;
          return null;
      }
      return null;
    });
    m.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      platform.add(call);
      if (call.method == 'Clipboard.getData') {
        final text = held;
        await readGate?.future;
        return text == null ? null : {'text': text};
      }
      if (call.method == 'Clipboard.setData') held = (call.arguments as Map)['text'] as String?;
      return null;
    });
    addTearDown(() {
      m.setMockMethodCallHandler(channel, null);
      m.setMockMethodCallHandler(SystemChannels.platform, null);
    });
  }

  bool cleared() => native.any((c) => c.method == 'clear');

  group('desktop (the hash)', () {
    testWidgets('the copy goes through the runner and is cleared at the timeout while still ours', (t) async {
      install(t);
      final c = SecureClipboard(platform: ClipboardPlatform.windows, timeout: () => const Duration(seconds: 30));
      await c.copy('secret');
      expect(native.single.method, 'copy');
      expect(platform.where((m) => m.method == 'Clipboard.setData'), isEmpty);
      expect(c.secondsLeft, 30);
      await t.pump(const Duration(seconds: 10));
      expect(c.secondsLeft, lessThanOrEqualTo(20));
      await t.pump(const Duration(seconds: 21));
      expect(cleared(), isTrue);
      expect(c.live, isFalse);
      c.dispose();
    });

    testWidgets('not cleared once something else was copied', (t) async {
      install(t);
      final c = SecureClipboard(platform: ClipboardPlatform.macos, timeout: () => const Duration(seconds: 30));
      await c.copy('secret');
      held = 'something the user copied later';
      await t.pump(const Duration(seconds: 31));
      expect(cleared(), isFalse);
      expect(held, 'something the user copied later');
      expect(c.live, isFalse);
      c.dispose();
    });

    testWidgets('another app copying between the read and the clear is not erased (R-3)', (t) async {
      install(t);
      final c = SecureClipboard(platform: ClipboardPlatform.windows, timeout: () => const Duration(seconds: 30));
      await c.copy('secret');
      readGate = Completer<void>();
      final clearing = c.clearIfOurs(); // reads 'secret' and waits
      await t.pump();
      held = 'copied by another app';
      changeCount++;
      readGate!.complete();
      await clearing;
      expect(held, 'copied by another app');
      expect(c.live, isFalse);
      c.dispose();
    });

    testWidgets('a copy still owned is cleared with its sequence number', (t) async {
      install(t);
      final c = SecureClipboard(platform: ClipboardPlatform.macos);
      await c.copy('secret');
      final recorded = changeCount;
      await c.clearIfOurs();
      expect(held, isNull);
      expect((native.last.arguments as Map)['sequence'], recorded);
      expect(c.live, isFalse);
      c.dispose();
    });

    testWidgets('a copy that recorded sequence 0 is still cleared (the runner decides by ownership)', (t) async {
      install(t);
      recordZero = true;
      final c = SecureClipboard(platform: ClipboardPlatform.windows);
      await c.copy('secret');
      await c.clearIfOurs();
      expect((native.last.arguments as Map)['sequence'], 0);
      expect(held, isNull);
      c.dispose();
    });

    testWidgets('cleared on lock (clearIfOurs) before the timeout', (t) async {
      install(t);
      final c = SecureClipboard(platform: ClipboardPlatform.windows);
      await c.copy('secret');
      await c.clearIfOurs();
      expect(cleared(), isTrue);
      expect(c.secondsLeft, isNull);
      c.dispose();
    });

    testWidgets('Linux (no runner side): copies nothing, never a plain copy (B2)', (t) async {
      install(t, nativeSide: false);
      final c = SecureClipboard(platform: ClipboardPlatform.linux, timeout: () => const Duration(seconds: 5));
      await c.copy('secret');
      expect(held, isNull);
      expect(platform.where((m) => m.method == 'Clipboard.setData'), isEmpty);
      expect(c.live, isFalse);
      c.dispose();
    });

    testWidgets('a runner without the secure side: nothing copied (no plain fallback)', (t) async {
      install(t, nativeSide: false);
      final c = SecureClipboard(platform: ClipboardPlatform.windows);
      await c.copy('secret');
      expect(held, isNull);
      expect(platform.where((m) => m.method == 'Clipboard.setData'), isEmpty);
      expect(c.live, isFalse);
      c.dispose();
    });
  });

  group('Android (label and timestamp)', () {
    testWidgets('cleared while the clip is still ours', (t) async {
      install(t);
      final c = SecureClipboard(platform: ClipboardPlatform.android);
      await c.copy('secret');
      expect((native.first.arguments as Map)['label'], secureClipLabel);
      await c.clearIfOurs();
      expect(native.map((m) => m.method), ['copy', 'isOurs', 'clear']);
      c.dispose();
    });

    testWidgets('not cleared once another clip replaced it', (t) async {
      install(t);
      final c = SecureClipboard(platform: ClipboardPlatform.android);
      await c.copy('secret');
      stamp++;
      await c.clearIfOurs();
      expect(cleared(), isFalse);
      c.dispose();
    });
  });

  group('iOS (the change count, never a read)', () {
    testWidgets('cleared while the change count is the copy\'s', (t) async {
      install(t);
      final c = SecureClipboard(platform: ClipboardPlatform.ios, timeout: () => const Duration(seconds: 20));
      await c.copy('secret');
      expect((native.first.arguments as Map)['seconds'], 20);
      await c.clearIfOurs();
      expect(cleared(), isTrue);
      expect(platform.where((m) => m.method == 'Clipboard.getData'), isEmpty);
      c.dispose();
    });

    testWidgets('not cleared after another copy', (t) async {
      install(t);
      final c = SecureClipboard(platform: ClipboardPlatform.ios);
      await c.copy('secret');
      changeCount++;
      await c.clearIfOurs();
      expect(cleared(), isFalse);
      c.dispose();
    });
  });

  group('a busy clipboard (review R-5)', () {
    testWidgets('a failed clear keeps the copy tracked and is retried on the next tick', (t) async {
      install(t);
      final c = SecureClipboard(platform: ClipboardPlatform.windows, timeout: () => const Duration(seconds: 5));
      await c.copy('secret');
      failClears = 2;
      await t.pump(const Duration(seconds: 5));
      await t.pump();
      expect(held, 'secret');
      expect(c.live, isTrue);
      await t.pump(const Duration(seconds: 2));
      await t.pump();
      expect(held, isNull);
      expect(c.live, isFalse);
      c.dispose();
    });

    testWidgets('a failed replacement copy keeps tracking the first copy', (t) async {
      install(t);
      final c = SecureClipboard(platform: ClipboardPlatform.windows, timeout: () => const Duration(seconds: 30));
      await c.copy('first');
      failCopy = true;
      await expectLater(c.copy('second'), throwsA(isA<PlatformException>()));
      expect(c.live, isTrue);
      await c.clearIfOurs();
      expect(held, isNull);
      expect(c.live, isFalse);
      c.dispose();
    });

    testWidgets('lock after a failed clear clears again', (t) async {
      install(t);
      final c = SecureClipboard(platform: ClipboardPlatform.windows);
      await c.copy('secret');
      failClears = 1;
      await c.clearIfOurs();
      expect(held, 'secret');
      expect(c.live, isTrue);
      await c.clearIfOurs();
      expect(held, isNull);
      expect(c.live, isFalse);
      c.dispose();
    });

    testWidgets('retries stop after the bound but the copy stays owned: lock still clears (R-5)', (t) async {
      install(t);
      final c = SecureClipboard(platform: ClipboardPlatform.windows, timeout: () => const Duration(seconds: 1));
      await c.copy('secret');
      failClears = 1000;
      for (var i = 0; i < 40; i++) {
        await t.pump(const Duration(seconds: 1));
        await t.pump();
      }
      // The periodic retries and the countdown ended ...
      expect(c.live, isFalse);
      final attempts = native.where((m) => m.method == 'clear').length;
      await t.pump(const Duration(seconds: 5));
      expect(native.where((m) => m.method == 'clear').length, attempts);
      // ... but ownership was kept, so a later lock or quit still clears.
      expect(held, 'secret');
      failClears = 0;
      await c.clearIfOurs();
      expect(held, isNull);
      c.dispose();
    });
  });

  group('no clipboard access in the background (R-2)', () {
    testWidgets('"can\'t tell" keeps ownership; resuming clears the copy', (t) async {
      install(t);
      final c = SecureClipboard(platform: ClipboardPlatform.android);
      await c.copy('secret');
      cantTell = true;
      await c.clearIfOurs(); // the background lock
      expect(cleared(), isFalse);
      cantTell = false;
      await c.retryPending(); // back in the foreground
      expect(cleared(), isTrue);
      expect(c.live, isFalse);
      c.dispose();
    });

    testWidgets('resuming leaves a copy alone when no clear was pending', (t) async {
      install(t);
      final c = SecureClipboard(platform: ClipboardPlatform.android);
      await c.copy('secret');
      await c.retryPending();
      expect(cleared(), isFalse);
      expect(c.live, isTrue);
      c.dispose();
    });

    testWidgets('"can\'t tell" is not "not ours": a later lock still clears once access is back', (t) async {
      install(t);
      final c = SecureClipboard(platform: ClipboardPlatform.android);
      await c.copy('secret');
      cantTell = true;
      await c.clearIfOurs();
      await c.clearIfOurs();
      cantTell = false;
      await c.clearIfOurs();
      expect(cleared(), isTrue);
      c.dispose();
    });
  });

  group('overlapping copies (R-3)', () {
    testWidgets('copy says whether it recorded the copy', (t) async {
      install(t);
      final a = SecureClipboard(platform: ClipboardPlatform.windows);
      expect(await a.copy('x'), isTrue);
      a.dispose();
      expect(await SecureClipboard(platform: ClipboardPlatform.web).copy('x'), isFalse);
      install(t, nativeSide: false);
      expect(await SecureClipboard(platform: ClipboardPlatform.windows).copy('x'), isFalse);
    });

    testWidgets('a clear in flight finishes before a newer copy replaces it: the newer copy stays tracked', (t) async {
      install(t);
      final c = SecureClipboard(platform: ClipboardPlatform.windows, timeout: () => const Duration(seconds: 30));
      await c.copy('first');
      readGate = Completer<void>();
      final clearing = c.clearIfOurs(); // the read is held
      await t.pump();
      final second = c.copy('second');
      await t.pump();
      expect(held, 'first', reason: 'the second copy waits for the clear');
      readGate!.complete();
      await clearing;
      expect(await second, isTrue);
      expect(c.live, isTrue);
      expect(held, 'second');
      await c.clearIfOurs();
      expect(held, isNull);
      c.dispose();
    });

    testWidgets('a second copy records its own sequence, so its clear still lands', (t) async {
      install(t);
      final c = SecureClipboard(platform: ClipboardPlatform.windows, timeout: () => const Duration(seconds: 30));
      await c.copy('first');
      await c.copy('second');
      await c.clearIfOurs();
      expect(held, isNull);
      expect(c.live, isFalse);
      c.dispose();
    });

    // A copy waiting its turn behind a slow clipboard operation when the box
    // locks must not write its text afterwards (invariant 3); the copy already
    // in its platform call is the one the user asked for.
    testWidgets('a queued copy is dropped by cancelPendingCopies; the one in its platform call finishes', (t) async {
      install(t);
      final c = SecureClipboard(platform: ClipboardPlatform.windows);
      copyGate = Completer<void>();
      final first = c.copy('A'); // in its native call
      await t.pump();
      final second = c.copy('B'); // queued behind it
      c.cancelPendingCopies();
      copyGate!.complete();
      expect(await first, isTrue);
      expect(await second, isFalse);
      expect(native.where((m) => m.method == 'copy'), hasLength(1), reason: 'B never reached the platform');
      expect(held, 'A');
      await c.clearIfOurs();
      c.dispose();
    });

    testWidgets('a copy made after cancelPendingCopies is not dropped', (t) async {
      install(t);
      final c = SecureClipboard(platform: ClipboardPlatform.windows);
      c.cancelPendingCopies();
      expect(await c.copy('C'), isTrue);
      expect(held, 'C');
      await c.clearIfOurs();
      c.dispose();
    });

    testWidgets('an older timeout that queued behind a newer copy does not clear it ahead of its countdown', (t) async {
      install(t);
      final c = SecureClipboard(platform: ClipboardPlatform.windows, timeout: () => const Duration(seconds: 5));
      await c.copy('A');
      copyGate = Completer<void>();
      final second = c.copy('B'); // the native call is held open
      await t.pump();
      await t.pump(const Duration(seconds: 5)); // A's timeout fires and waits its turn
      copyGate!.complete();
      expect(await second, isTrue);
      await t.pump();
      expect(c.live, isTrue, reason: 'B is still tracked');
      expect(held, 'B', reason: 'B was not cleared ahead of its own countdown');
      expect(cleared(), isFalse);
      await c.clearIfOurs();
      expect(held, isNull);
      c.dispose();
    });

    testWidgets('an older cleanup whose read is delayed does not cancel a newer copy', (t) async {
      install(t);
      final c = SecureClipboard(platform: ClipboardPlatform.windows, timeout: () => const Duration(seconds: 5));
      await c.copy('A');
      readGate = Completer<void>();
      await t.pump(const Duration(seconds: 5)); // A's timeout starts a read that waits
      final second = c.copy('B'); // B completes while A's read is out
      readGate!.complete();
      await second;
      await t.pump();
      expect(c.live, isTrue, reason: 'B is still tracked');
      expect(held, 'B');
      await c.clearIfOurs(); // lock
      expect(held, isNull);
      c.dispose();
    });
  });

  testWidgets('the web copies nothing', (t) async {
    install(t);
    final c = SecureClipboard(platform: ClipboardPlatform.web);
    await c.copy('secret');
    expect(native, isEmpty);
    expect(platform, isEmpty);
    expect(c.live, isFalse);
    c.dispose();
  });
}
