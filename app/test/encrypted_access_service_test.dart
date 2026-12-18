// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/encrypted_access_service.dart';
import 'package:noted/src/search_scope.dart';
import 'package:noted/src/secure_clipboard.dart';
import 'package:noted_box_encrypted/noted_box_encrypted.dart';
import 'package:noted_core/noted_core.dart';

NotedPage _page(String id) => NotedPage.create(PageMeta.create(id: id, title: id, order: 0));

void main() {
  late List<bool> excluded;
  late int locks;
  late int auths;

  setUp(() {
    excluded = [];
    locks = 0;
    auths = 0;
    FlutterSecureStorage.setMockInitialValues({});
  });

  EncryptedAccessService service({
    TargetPlatform platform = TargetPlatform.android,
    bool web = false,
    String? current = 'p1',
    Map<String, String> binders = const {},
    List<String> pages = const [],
    bool skipped = false,
    Set<String> disallowedEncrypted = const {},
    AppSettings? settings,
    bool authResult = true,
    int? androidSdk = 33,
    Future<bool> Function(String reason)? auth,
    SecureClipboard? clipboard,
  }) {
    final s = EncryptedAccessService(
      currentPageId: () => current,
      binderIdOfPage: (id) => binders[id],
      binderTitle: (id) => id == 'b1' ? 'Work' : null,
      disallowedBoxTypes: (id) => {if (disallowedEncrypted.contains(id)) encryptedBoxTypeId},
      searchScope: () => SearchScope(
        [for (final p in pages) SearchablePage(p, 'loc', () async => _page(p))],
        [if (skipped) const NotSearched('Away', 'Folder not available.')],
      ),
      settings: settings,
      authenticate:
          auth ??
          (_) async {
            auths++;
            return authResult;
          },
      setCaptureExcluded: (e) async => excluded.add(e),
      clipboard: clipboard ?? SecureClipboard(platform: clipboardPlatformOf(platform, web: web)),
      platform: platform,
      web: web,
      androidSdk: androidSdk,
    );
    s.lockAll.addListener(() => locks++);
    return s;
  }

  group('scopes', () {
    test('a standalone page is the app scope; a binder page its binder\'s', () {
      expect(service().scopeOfOpenPage(), appScope);
      expect(service(binders: {'p1': 'b1'}).scopeOfOpenPage(), 'binder:b1');
      expect(service(current: null).scopeOfOpenPage(), appScope);
    });

    test('labels', () {
      final s = service();
      expect(s.scopeLabel(appScope), 'All standalone pages');
      expect(s.scopeLabel('binder:b1'), 'Work');
      expect(s.scopeLabel('binder:gone'), 'A binder that isn’t open');
    });

    test('the pages of a scope, and whether some were skipped', () async {
      final s = service(pages: ['p1', 'p2', 'p3'], binders: {'p2': 'b1'}, skipped: true);
      final app = s.pagesOfScope(appScope);
      expect(app.loaders, hasLength(2));
      expect(app.skipped, isTrue);
      final work = s.pagesOfScope('binder:b1');
      expect(work.loaders, hasLength(1));
      expect((await work.loaders.single()).id, 'p2');
      expect(service(pages: ['p1']).pagesOfScope(appScope).skipped, isFalse);
    });
  });

  test('a page that disallows encrypted boxes is not among the pages of its scope', () async {
    final s = service(pages: ['p1', 'p2', 'p3'], disallowedEncrypted: {'p2'});
    final ids = [for (final load in s.pagesOfScope(appScope).loaders) (await load()).id];
    expect(ids, ['p1', 'p3']);
  });

  group('remembering', () {
    test('never on Linux or the web; copy is off on the web only', () {
      expect(service(platform: TargetPlatform.linux).canRemember, isFalse);
      expect(service(web: true).canRemember, isFalse);
      expect(service(platform: TargetPlatform.windows).canRemember, isTrue);
      expect(service(platform: TargetPlatform.android).canRemember, isTrue);
      // Android 8 and an unknown version: the passphrase every time.
      expect(service(platform: TargetPlatform.android, androidSdk: 27).canRemember, isFalse);
      expect(service(platform: TargetPlatform.android, androidSdk: null).canRemember, isFalse);
      expect(service(platform: TargetPlatform.android, androidSdk: 28).canRemember, isTrue);
      expect(service(web: true).canCopy, isFalse);
      // No runner side keeps a Linux copy out of clipboard history (B2).
      expect(service(platform: TargetPlatform.linux).canCopy, isFalse);
      expect(service(platform: TargetPlatform.windows).canCopy, isTrue);
    });

    test('the web opens no encrypted box until its Argon2id is checked (B3)', () {
      expect(service(web: true).canOpen, isFalse);
      expect(service(platform: TargetPlatform.linux).canOpen, isTrue);
      expect(service(platform: TargetPlatform.iOS).canOpen, isTrue);
    });

    test('a KEK is written, read back and forgotten; nothing else in the store is touched', () async {
      FlutterSecureStorage.setMockInitialValues({'ms.refresh': 'token'});
      final s = service();
      final name = rememberKeyName(appScope, KdfParams.create(salt: List<int>.filled(16, 1)));
      await s.writeKek(name, List<int>.generate(32, (i) => i));
      expect(await s.readKek(name), List<int>.generate(32, (i) => i));
      await s.writeKek('not.ours', [1, 2, 3]);
      expect(await const FlutterSecureStorage().read(key: 'not.ours'), isNull);
      await s.forgetKeks();
      expect(await s.readKek(name), isNull);
      expect(await const FlutterSecureStorage().read(key: 'ms.refresh'), 'token');
    });

    test('Linux reads and writes nothing, and never asks for biometrics', () async {
      final s = service(platform: TargetPlatform.linux);
      final name = rememberKeyName(appScope, KdfParams.create(salt: List<int>.filled(16, 1)));
      await s.writeKek(name, [1]);
      expect(await const FlutterSecureStorage().read(key: name), isNull);
      expect(await s.authenticate('x'), isFalse);
      expect(auths, 0);
    });

    test('a failed or refused authentication is false', () async {
      expect(await service(authResult: false).authenticate('x'), isFalse);
      expect(await service().authenticate('x'), isTrue);
    });
  });

  group('relock', () {
    testWidgets('hidden and paused lock everything; inactive only on a phone or tablet', (t) async {
      final desktop = service(platform: TargetPlatform.windows);
      desktop.didChangeAppLifecycleState(AppLifecycleState.inactive);
      expect(locks, 0);
      desktop.didChangeAppLifecycleState(AppLifecycleState.hidden);
      expect(locks, 1);
      desktop.didChangeAppLifecycleState(AppLifecycleState.paused);
      expect(locks, 2);
      locks = 0;
      final phone = service(platform: TargetPlatform.iOS);
      phone.didChangeAppLifecycleState(AppLifecycleState.inactive);
      expect(locks, 1);
    });

    testWidgets('coming back to the front retries a clear left pending (R-2)', (t) async {
      final clip = _CountingClipboard();
      final s = service(clipboard: clip);
      s.didChangeAppLifecycleState(AppLifecycleState.paused);
      expect(clip.retries, 0);
      s.didChangeAppLifecycleState(AppLifecycleState.resumed);
      expect(clip.retries, 1);
    });

    testWidgets('a copy not made (no runner side) while an older copy is live is not a successful copy', (t) async {
      const channel = MethodChannel('noted/secure_clipboard');
      var fail = false;
      final m = t.binding.defaultBinaryMessenger;
      m.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'copy' && fail) throw MissingPluginException();
        return null;
      });
      addTearDown(() => m.setMockMethodCallHandler(channel, null));
      final clip = SecureClipboard(platform: ClipboardPlatform.windows);
      final s = service(platform: TargetPlatform.windows, clipboard: clip);
      expect(await s.secureCopy('first', origin: Object(), boxId: 'b', pageId: 'p'), isTrue);
      fail = true;
      expect(await s.secureCopy('second', origin: Object(), boxId: 'b', pageId: 'p'), isFalse);
      expect(clip.live, isTrue, reason: 'the first copy is still tracked');
      clip.dispose();
    });

    // A copy queued behind a slow clipboard operation never writes after the
    // box locks, by any way it locks (invariant 3).
    final lockWays = <String, Future<void> Function(EncryptedAccessService s)>{
      'Lock all': (s) async => s.lockAllNow(),
      'the box\'s own lock': (s) async => s.clearBoxCopy(boxId: 'b', pageId: 'p'),
      'quit': (s) => s.quit(),
    };
    lockWays.forEach((name, lock) {
      testWidgets('a copy queued behind a slow one is dropped by $name, and the live copy is cleared', (t) async {
        const channel = MethodChannel('noted/secure_clipboard');
        final copies = <String>[];
        final clears = <Map<Object?, Object?>>[];
        final gate = Completer<void>();
        final m = t.binding.defaultBinaryMessenger;
        m.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'copy') {
            copies.add((call.arguments as Map)['text'] as String);
            await gate.future;
            return 1;
          }
          if (call.method == 'clearIfOurs') {
            clears.add(call.arguments as Map<Object?, Object?>);
            return 0;
          }
          return null;
        });
        m.setMockMethodCallHandler(SystemChannels.platform, (call) async => null);
        addTearDown(() {
          m.setMockMethodCallHandler(channel, null);
          m.setMockMethodCallHandler(SystemChannels.platform, null);
        });
        final clip = SecureClipboard(platform: ClipboardPlatform.windows);
        final s = service(platform: TargetPlatform.windows, clipboard: clip);
        final first = s.secureCopy('first', origin: Object(), boxId: 'b', pageId: 'p');
        await t.pump();
        final second = s.secureCopy('SECRET-CUT', origin: Object(), boxId: 'b', pageId: 'p');
        // (Quit waits for the clear, which waits behind the held copy.)
        final locking = lock(s);
        gate.complete();
        await locking;
        await first;
        expect(await second, isFalse);
        expect(copies, ['first'], reason: 'the queued copy never reached the platform');
        await t.pump();
        expect(clears, hasLength(1), reason: 'the copy that was sent is cleared');
        expect(clip.live, isFalse);
        clip.dispose();
      });
    });

    testWidgets('another box\'s own lock cancels nothing of this box\'s and leaves its live copy', (t) async {
      const channel = MethodChannel('noted/secure_clipboard');
      final copies = <String>[];
      var clears = 0;
      final gate = Completer<void>();
      final m = t.binding.defaultBinaryMessenger;
      m.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'copy') {
          copies.add((call.arguments as Map)['text'] as String);
          if (copies.length == 1) return 1;
          await gate.future;
          return 2;
        }
        if (call.method == 'clearIfOurs') clears++;
        return 0;
      });
      addTearDown(() => m.setMockMethodCallHandler(channel, null));
      final clip = SecureClipboard(platform: ClipboardPlatform.windows);
      final s = service(platform: TargetPlatform.windows, clipboard: clip);
      expect(await s.secureCopy('of b', origin: Object(), boxId: 'b', pageId: 'p'), isTrue);
      final waiting = s.secureCopy('of b again', origin: Object(), boxId: 'b', pageId: 'p');
      await t.pump();
      final queued = s.secureCopy('of b queued', origin: Object(), boxId: 'b', pageId: 'p');
      s.clearBoxCopy(boxId: 'a', pageId: 'p');
      gate.complete();
      expect(await waiting, isTrue);
      expect(await queued, isTrue, reason: 'box A\'s lock did not cancel box B\'s waiting copy');
      await t.pump();
      expect(clears, 0, reason: 'nor clear box B\'s copy');
      expect(clip.live, isTrue);
      clip.dispose();
    });

    // A page saved as a copy keeps its box ids under a new page id (R-5 of the
    // discovery review): the box id alone does not tell whose copy is live.
    testWidgets('the same box id on another page: its Lock leaves this page\'s copy, and its own Lock clears it', (t) async {
      const channel = MethodChannel('noted/secure_clipboard');
      var clears = 0;
      final m = t.binding.defaultBinaryMessenger;
      m.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'copy') return 1;
        if (call.method == 'clearIfOurs') clears++;
        return 0;
      });
      addTearDown(() => m.setMockMethodCallHandler(channel, null));
      final clip = SecureClipboard(platform: ClipboardPlatform.windows);
      final s = service(platform: TargetPlatform.windows, clipboard: clip);
      expect(await s.secureCopy('of a on one', origin: Object(), boxId: 'a', pageId: 'one'), isTrue);
      s.clearBoxCopy(boxId: 'a', pageId: 'two');
      await t.pump();
      expect(clears, 0, reason: 'the other page\'s box did not clear it');
      expect(clip.live, isTrue);
      s.clearBoxCopy(boxId: 'a', pageId: 'one');
      await t.pump();
      expect(clears, 1);
      expect(clip.live, isFalse);
      clip.dispose();
    });

    testWidgets('the same box id on another page: its Lock does not cancel this page\'s waiting copy', (t) async {
      const channel = MethodChannel('noted/secure_clipboard');
      final gate = Completer<void>();
      var n = 0;
      final m = t.binding.defaultBinaryMessenger;
      m.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'copy') {
          if (++n > 1) await gate.future;
          return n;
        }
        return 0;
      });
      addTearDown(() => m.setMockMethodCallHandler(channel, null));
      final clip = SecureClipboard(platform: ClipboardPlatform.windows);
      final s = service(platform: TargetPlatform.windows, clipboard: clip);
      expect(await s.secureCopy('first', origin: Object(), boxId: 'a', pageId: 'one'), isTrue);
      final sent = s.secureCopy('second', origin: Object(), boxId: 'a', pageId: 'one');
      await t.pump();
      final queued = s.secureCopy('queued', origin: Object(), boxId: 'a', pageId: 'one');
      s.clearBoxCopy(boxId: 'a', pageId: 'two');
      gate.complete();
      expect(await sent, isTrue);
      expect(await queued, isTrue, reason: 'the other page\'s Lock cancelled nothing here');
      clip.dispose();
    });

    testWidgets('an error reply makes secureCopy answer false', (t) async {
      const channel = MethodChannel('noted/secure_clipboard');
      final m = t.binding.defaultBinaryMessenger;
      m.setMockMethodCallHandler(channel, (call) async => throw PlatformException(code: 'clipboard_busy'));
      addTearDown(() => m.setMockMethodCallHandler(channel, null));
      final clip = SecureClipboard(platform: ClipboardPlatform.windows);
      final s = service(platform: TargetPlatform.windows, clipboard: clip);
      expect(await s.secureCopy('x', origin: Object(), boxId: 'b', pageId: 'p'), isFalse);
      clip.dispose();
    });

    testWidgets('cancelCopies(origin:) drops one origin\'s waiting copies, the null origin all of them', (t) async {
      const channel = MethodChannel('noted/secure_clipboard');
      final copies = <String>[];
      final gate = Completer<void>();
      final m = t.binding.defaultBinaryMessenger;
      m.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'copy') {
          copies.add((call.arguments as Map)['text'] as String);
          await gate.future;
          return 1;
        }
        return 0;
      });
      addTearDown(() => m.setMockMethodCallHandler(channel, null));
      final clip = SecureClipboard(platform: ClipboardPlatform.windows);
      final s = service(platform: TargetPlatform.windows, clipboard: clip);
      final one = Object();
      final two = Object();
      final inCall = s.secureCopy('in call', origin: one, boxId: 'a', pageId: 'p');
      await t.pump();
      final a = s.secureCopy('one', origin: one, boxId: 'a', pageId: 'p');
      final b = s.secureCopy('two', origin: two, boxId: 'b', pageId: 'p');
      final c = s.secureCopy('three', origin: two, boxId: 'b', pageId: 'p');
      s.cancelCopies(origin: one);
      s.cancelCopies();
      gate.complete();
      await inCall;
      expect(await a, isFalse);
      expect(await b, isFalse);
      expect(await c, isFalse);
      expect(copies, ['in call']);
      s.clearSecureCopy();
      await t.pump();
      clip.dispose();
    });

    testWidgets('a biometric prompt (inactive) locks nothing; paused still locks (N2)', (t) async {
      final prompt = Completer<bool>();
      final s = service(platform: TargetPlatform.iOS, auth: (_) => prompt.future);
      final asked = s.authenticate('x');
      s.didChangeAppLifecycleState(AppLifecycleState.inactive);
      expect(locks, 0);
      s.didChangeAppLifecycleState(AppLifecycleState.resumed);
      prompt.complete(true);
      expect(await asked, isTrue);
      s.didChangeAppLifecycleState(AppLifecycleState.inactive);
      expect(locks, 1, reason: 'no prompt any more');
      // During a prompt, going to the background still locks.
      final again = Completer<bool>();
      final s2 = service(platform: TargetPlatform.android, auth: (_) => again.future);
      locks = 0;
      final asked2 = s2.authenticate('x');
      s2.didChangeAppLifecycleState(AppLifecycleState.inactive);
      s2.didChangeAppLifecycleState(AppLifecycleState.paused);
      expect(locks, 1);
      again.complete(false);
      expect(await asked2, isFalse);
    });

    testWidgets('the auto-lock fires after the setting without activity, and activity restarts it', (t) async {
      final settings = AppSettings(null)..encryptedAutoLock = const Duration(minutes: 2);
      final s = service(settings: settings);
      s.setAnyUnlocked(true);
      await t.pump(const Duration(seconds: 90));
      s.noteActivity();
      await t.pump(const Duration(seconds: 90));
      expect(locks, 0);
      await t.pump(const Duration(seconds: 31));
      expect(locks, 1);
      // Nothing unlocked and no KEK held (see R-3 below): no timer.
      s.setAnyUnlocked(false);
      await t.pump(const Duration(minutes: 10));
      expect(locks, 1);
      s.dispose();
    });

    testWidgets('the auto-lock runs while the module holds a KEK, with no box mounted, and empties the session (R-3)', (
      t,
    ) async {
      final settings = AppSettings(null)..encryptedAutoLock = const Duration(minutes: 2);
      final s = service(settings: settings);
      final m = EncryptedModule(access: s, derive: (r) async => List<int>.filled(32, 7));
      final kdf = KdfParams.create(salt: List<int>.filled(16, 1), memory: 64, iterations: 1);
      // A box was unlocked (its scope's KEK kept), then left with the page.
      m.session.put(appScope, kdf, await m.deriveKek('passphrase one', kdf));
      s.setAnyUnlocked(true);
      s.setAnyUnlocked(false);
      await t.pump(const Duration(minutes: 1));
      expect(m.session.isEmpty, isFalse);
      await t.pump(const Duration(minutes: 1, seconds: 1));
      expect(locks, 1);
      expect(m.session.isEmpty, isTrue, reason: 'the next mount asks for the passphrase');
      // No key, no box: no timer.
      await t.pump(const Duration(minutes: 10));
      expect(locks, 1);
      s.dispose();
    });

    testWidgets('lock all at quit', (t) async {
      final s = service();
      await s.quit();
      expect(locks, 1);
    });

    test('a clipboard clear that never answers does not hold the quit', () async {
      final s = service(clipboard: _HungClipboard());
      await s.quit(limit: const Duration(milliseconds: 50));
      expect(locks, 1, reason: 'the boxes locked before the clear');
    });
  });

  group('screen capture (B2)', () {
    testWidgets('on as soon as a box unlocks; a lifecycle lock never turns it off; off after a frame once resumed', (
      t,
    ) async {
      final s = service();
      s.setAnyUnlocked(true);
      await t.pump();
      expect(excluded, [true]);
      // The app leaves the screen: everything locks, protection stays on.
      s.didChangeAppLifecycleState(AppLifecycleState.inactive);
      s.didChangeAppLifecycleState(AppLifecycleState.paused);
      s.setAnyUnlocked(false);
      await t.pump();
      await t.pump();
      expect(excluded, [true]);
      expect(s.captureExcluded, isTrue);
      // Back in front: off after a frame with nothing unlocked.
      s.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await t.pump();
      expect(excluded, [true, false]);
      expect(s.captureExcluded, isFalse);
    });

    testWidgets('a box unlocked again before the frame keeps it on', (t) async {
      final s = service();
      s.setAnyUnlocked(true);
      s.setAnyUnlocked(false);
      s.setAnyUnlocked(true);
      await t.pump();
      expect(excluded, [true]);
      expect(s.captureExcluded, isTrue);
      // Its auto-lock timer goes with it.
      s.dispose();
    });
  });
}

class _CountingClipboard extends SecureClipboard {
  _CountingClipboard() : super(platform: ClipboardPlatform.android);

  int retries = 0;

  @override
  Future<void> retryPending() async => retries++;
}

/// A secure clipboard whose clear never answers.
class _HungClipboard extends SecureClipboard {
  _HungClipboard() : super(platform: ClipboardPlatform.windows);

  @override
  Future<void> clearIfOurs({String? boxId, String? pageId}) => Completer<void>().future;
}
