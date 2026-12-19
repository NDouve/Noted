// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/secure_clipboard.dart';
import 'package:noted_box_encrypted/noted_box_encrypted.dart' show textDigest;

// Base64url without padding, as the module writes a digest.
String b64(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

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
  late String clearErrorCode;
  late bool failCopy;
  // The desktop copy reports sequence 0 (the runner couldn't record one).
  late bool recordZero;
  // Android without clipboard access (unfocused): the runner can't tell. And a
  // gate that delays the desktop clipboard read.
  late bool cantTell;
  Completer<void>? readGate;
  // Holds the native copy call open.
  Completer<void>? copyGate;
  // The runner's clear matched and emptied the clipboard.
  late bool clearedNatively;

  setUp(() {
    clearedNatively = false;
    cantTell = false;
    readGate = null;
    copyGate = null;
    native = [];
    platform = [];
    held = null;
    stamp = 1700000000000;
    changeCount = 7;
    failClears = 0;
    clearErrorCode = 'clipboard_busy';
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
        case 'clearIfOurs':
          // Desktop (R6): the runner compares the clipboard's sequence number
          // and the digest of its text with what Dart passes, clears only on a
          // match and answers a result code, never text: 0 cleared, 1 not ours.
          if (failClears > 0) {
            failClears--;
            throw PlatformException(code: clearErrorCode);
          }
          await readGate?.future;
          final args = call.arguments as Map;
          final text = held;
          if (text == null) return 1;
          // 0: not recorded; the runner then relies on ownership alone.
          if (args['sequence'] != 0 && args['sequence'] != changeCount) return 1;
          if (b64(args['digest'] as List<int>) != textDigest(text)) return 1;
          held = null;
          changeCount++;
          clearedNatively = true;
          return 0;
        case 'clear':
          // Android and iOS (their own check just before).
          if (failClears > 0) {
            failClears--;
            throw PlatformException(code: 'clipboard_busy');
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

  bool cleared() => clearedNatively || native.any((c) => c.method == 'clear');

  // Native clear calls of either kind.
  int clearCalls() => native.where((c) => c.method == 'clear' || c.method == 'clearIfOurs').length;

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

    // R6: ownership is checked natively. Expiry, a retry after a busy clipboard
    // and a lock each send the digest of the copy and its sequence number to the
    // runner and get a result code back; Dart never reads the clipboard's text.
    testWidgets('expiry, retry and lock send clearIfOurs(digest, sequence) and read no text', (t) async {
      install(t);
      final c = SecureClipboard(platform: ClipboardPlatform.windows, timeout: () => const Duration(seconds: 5));
      await c.copy('secret');
      final recorded = changeCount;
      failClears = 1;
      await t.pump(const Duration(seconds: 5)); // expiry: busy
      await t.pump();
      await t.pump(const Duration(seconds: 2)); // the retry
      await t.pump();
      expect(held, isNull);
      await c.copy('second');
      await c.clearIfOurs(); // lock
      final asked = native.where((m) => m.method == 'clearIfOurs').toList();
      expect(asked.length, greaterThanOrEqualTo(3));
      expect((asked.first.arguments as Map)['sequence'], recorded);
      expect(b64((asked.first.arguments as Map)['digest'] as List<int>), textDigest('secret'));
      expect(b64((asked.last.arguments as Map)['digest'] as List<int>), textDigest('second'));
      expect(native.where((m) => m.method == 'clear'), isEmpty);
      expect(platform.where((m) => m.method == 'Clipboard.getData'), isEmpty, reason: 'Dart never reads the clipboard text');
      c.dispose();
    });

    testWidgets('a clipboard that holds the same sequence but other text is not cleared', (t) async {
      install(t);
      final c = SecureClipboard(platform: ClipboardPlatform.macos);
      await c.copy('secret');
      held = 'another app, same count';
      await c.clearIfOurs();
      expect(held, 'another app, same count');
      expect(c.live, isFalse);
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

    // R-4 of the discovery review: a runner that can't read or hash the
    // clipboard text answers an error, never "not ours" (1). The copy stays
    // tracked and the next try, a lock or the quit, clears it.
    testWidgets('guard: an unreadable clipboard answers an error: the copy stays tracked, and a later try clears it', (t) async {
      install(t);
      final c = SecureClipboard(platform: ClipboardPlatform.windows, timeout: () => const Duration(seconds: 30));
      await c.copy('secret');
      clearErrorCode = 'clipboard_unreadable';
      failClears = 1;
      await c.clearIfOurs();
      expect(held, 'secret', reason: 'not cleared, and not given up on');
      expect(c.live, isTrue, reason: 'the copy is still tracked');
      await c.clearIfOurs();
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
      final attempts = clearCalls();
      await t.pump(const Duration(seconds: 5));
      expect(clearCalls(), attempts);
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

  group('origin and box id (R2, R5)', () {
    testWidgets('cancelPendingCopies(origin:) drops the waiting copies of that origin only', (t) async {
      install(t);
      final c = SecureClipboard(platform: ClipboardPlatform.windows);
      final first = Object();
      final second = Object();
      copyGate = Completer<void>();
      final inCall = c.copy('A', origin: first, boxId: 'a'); // in its native call
      await t.pump();
      final sameOrigin = c.copy('B', origin: first, boxId: 'a');
      final other = c.copy('C', origin: second, boxId: 'b');
      c.cancelPendingCopies(origin: first);
      copyGate!.complete();
      expect(await inCall, isTrue, reason: 'the copy already in its platform call finishes');
      expect(await sameOrigin, isFalse);
      expect(await other, isTrue);
      expect(native.where((m) => m.method == 'copy').map((m) => (m.arguments as Map)['text']), ['A', 'C']);
      await c.clearIfOurs();
      c.dispose();
    });

    testWidgets('cancelPendingCopies(boxId:) drops the waiting copies of that box, whichever origin', (t) async {
      install(t);
      final c = SecureClipboard(platform: ClipboardPlatform.windows);
      copyGate = Completer<void>();
      final inCall = c.copy('A', origin: Object(), boxId: 'a');
      await t.pump();
      final aLater = c.copy('B', origin: Object(), boxId: 'a');
      final bCopy = c.copy('C', origin: Object(), boxId: 'b');
      c.cancelPendingCopies(boxId: 'a');
      copyGate!.complete();
      await inCall;
      expect(await aLater, isFalse);
      expect(await bCopy, isTrue);
      await c.clearIfOurs();
      c.dispose();
    });

    testWidgets('clearIfOurs(boxId:) clears only the live copy of that box', (t) async {
      install(t);
      final c = SecureClipboard(platform: ClipboardPlatform.windows);
      await c.copy('secret', origin: Object(), boxId: 'a');
      await c.clearIfOurs(boxId: 'b');
      expect(held, 'secret', reason: 'another box\'s lock leaves the copy');
      expect(c.live, isTrue);
      expect(native.where((m) => m.method == 'clearIfOurs'), isEmpty);
      await c.clearIfOurs(boxId: 'a');
      expect(held, isNull);
      expect(c.live, isFalse);
      c.dispose();
    });

    testWidgets('a clear for box A behind box B\'s copy leaves B\'s copy on the clipboard', (t) async {
      install(t);
      final c = SecureClipboard(platform: ClipboardPlatform.windows);
      copyGate = Completer<void>();
      final a = c.copy('A-text', origin: Object(), boxId: 'a'); // in its call
      await t.pump();
      final b = c.copy('B-text', origin: Object(), boxId: 'b'); // queued
      c.cancelPendingCopies(boxId: 'a');
      final clearing = c.clearIfOurs(boxId: 'a'); // A's own Lock, queued after B's copy
      copyGate!.complete();
      await a;
      expect(await b, isTrue);
      await clearing;
      expect(held, 'B-text');
      expect(c.live, isTrue);
      await c.clearIfOurs();
      c.dispose();
    });
  });

  group('the text never rides an async frame (R3)', () {
    testWidgets('a copy the platform never answers is sent at once, and its holder is empty', (t) async {
      final m = t.binding.defaultBinaryMessenger;
      ByteData? sent;
      m.setMockMessageHandler(channel.name, (message) {
        sent = message;
        return Completer<ByteData?>().future;
      });
      addTearDown(() => m.setMockMessageHandler(channel.name, null));
      final c = SecureClipboard(platform: ClipboardPlatform.windows);
      final copying = c.copy('secret', origin: Object(), boxId: 'a');
      await t.pump();
      expect(sent, isNotNull, reason: 'the call was sent before any await');
      c.cancelPendingCopies();
      // The holder of the sent copy is still there while the reply is pending,
      // and empty (R-7: the check no longer passes when the holder is not
      // looked at).
      expect(c.debugHolders, hasLength(1), reason: 'the sent holder is observed');
      expect(c.debugHolders.whereType<String>(), isEmpty, reason: 'no holder keeps the text');
      expect(sent!.buffer.asUint8List(sent!.offsetInBytes, sent!.lengthInBytes).every((b) => b == 0), isTrue,
          reason: 'the encoded call is zeroed after the send');
      unawaited(copying);
    });

    for (final (what, bad) in [('a U+0000', 'first\u0000second'), ('a lone surrogate', 'first\ud800second')]) {
    testWidgets('text with $what is never sent: the channel would lose or change part of it (R-2)', (t) async {
      install(t);
      final c = SecureClipboard(platform: ClipboardPlatform.windows);
      expect(await c.copy(bad, origin: Object(), boxId: 'a', pageId: 'p'), isFalse);
      expect(native.where((m) => m.method == 'copy'), isEmpty);
      expect(c.live, isFalse);
      c.dispose();
    });
    }

    testWidgets('guard: an error reply is an error, so a Cut deletes nothing', (t) async {
      install(t);
      failCopy = true;
      final c = SecureClipboard(platform: ClipboardPlatform.windows);
      await expectLater(c.copy('secret', origin: Object(), boxId: 'a'), throwsA(isA<PlatformException>()));
      expect(c.live, isFalse);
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
