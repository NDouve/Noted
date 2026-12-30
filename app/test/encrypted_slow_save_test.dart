// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// What is typed in an encrypted box while the save of its page does not return
// is kept for recovery as the page file would have it: encrypted. Unlocked, and
// after a lock, no file holds the text in any form.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/encrypted_access_service.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/secure_clipboard.dart';
import 'package:noted_box_encrypted/noted_box_encrypted.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/real_io.dart';
import 'support/settle_saves.dart';
import 'support/trouble_world.dart';

const _first = 'NOTED-HUNG-SAVE-4c1d', _second = 'NOTED-HUNG-SAVE-9e7b';

// A fast stand-in for Argon2id.
Future<List<int>> _derive(DeriveRequest r) async {
  final out = List<int>.filled(32, 0);
  final bytes = [...r.passphrase, ...r.salt];
  for (var i = 0; i < bytes.length; i++) {
    out[i % 32] = (out[i % 32] * 31 + bytes[i] + i) & 0xff;
  }
  return out;
}

bool _has(List<int> bytes, List<int> part) {
  for (var i = 0; i + part.length <= bytes.length; i++) {
    var k = 0;
    while (k < part.length && bytes[i + k] == part[k]) {
      k++;
    }
    if (k == part.length) return true;
  }
  return false;
}

/// The forms of [text] that [bytes] hold.
List<String> _formsIn(List<int> bytes, String text) {
  final units = text.codeUnits;
  final utf16 = [for (final u in units) ...[u & 0xff, u >> 8]];
  final utf16be = [for (final u in units) ...[u >> 8, u & 0xff]];
  // Base64 at each of the three places a text can start in its groups, without the
  // characters that depend on what lies beside it.
  Iterable<String> coded(List<int> raw) sync* {
    for (var at = 0; at < 3; at++) {
      final from = at == 0 ? 0 : at + 1;
      final whole = base64Encode([...List.filled(at, 0), ...raw]);
      yield whole.substring(from, (at + raw.length) ~/ 3 * 4);
    }
  }

  String escaped(String Function(String) hex) => units.map((u) => '\\u${hex(u.toRadixString(16).padLeft(4, '0'))}').join();
  final found = <String>[];
  void look(String form, List<int> part) {
    if (_has(bytes, part)) found.add(form);
  }

  look('plain', units);
  look('UTF-16', utf16);
  look('UTF-16, big end first', utf16be);
  for (final (form, raw) in [('plain', units), ('UTF-16', utf16), ('UTF-16, big end first', utf16be)]) {
    for (final c in coded(raw)) {
      look('base64 of $form', c.codeUnits);
      look('base64url of $form', c.replaceAll('+', '-').replaceAll('/', '_').codeUnits);
    }
  }
  look('JSON escapes', escaped((h) => h).codeUnits);
  look('JSON escapes', escaped((h) => h.toUpperCase()).codeUnits);
  look('backwards', units.reversed.toList());
  look('hex', units.map((u) => u.toRadixString(16).padLeft(2, '0')).join().codeUnits);
  return found;
}

// Time and the files go on together.
Future<void> _pass(WidgetTester t, [int steps = 10]) async {
  for (var i = 0; i < steps; i++) {
    await t.pump(const Duration(milliseconds: 100));
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
  }
}

// The app with an empty encrypted box, unlocked and saved, whose editor has the keyboard.
Future<({Directory dir, Notebook nb, FailStore store, EncryptedAccessService access})> _withBox(WidgetTester t, {Duration saveDelay = Duration.zero}) async {
  t.view.physicalSize = const Size(1280, 800);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  FlutterSecureStorage.setMockInitialValues({});
  late Directory dir;
  late Notebook nb;
  late FailStore store;
  late EncryptedAccessService access;
  await t.runAsync(() async {
    dir = await Directory.systemTemp.createTemp('noted_hung_marker');
    access = EncryptedAccessService(
      currentPageId: () => nb.currentId,
      binderIdOfPage: (_) => null,
      binderTitle: (_) => null,
      searchScope: () => nb.searchScope(),
      disallowedBoxTypes: (id) => nb.disallowedBoxTypesFor(id),
      setCaptureExcluded: (_) async {},
      clipboard: SecureClipboard(platform: ClipboardPlatform.linux),
      platform: TargetPlatform.windows,
      web: false,
    );
    store = FailStore(Directory('${dir.path}/pages')..createSync());
    nb = Notebook(
      store,
      buildModules(encryptedAccess: access, encryptedDerive: _derive),
      saveDelay: saveDelay,
      bindersFile: File('${dir.path}/binders.json'),
      templatesDirectory: Directory('${dir.path}/templates'),
      recoveryDirectory: Directory('${dir.path}/recovery'),
    );
    await nb.loadChecked();
  });
  appEncryptedAccess = access;
  addTearDown(() => appEncryptedAccess = null);
  final settings = AppSettings(File('${dir.path}/settings.json'), profileMarker: File('${dir.path}/binders.json'));
  await t.pumpWidget(NotedApp(notebook: nb, settings: settings));
  await _pass(t);
  final canvas = t.state<PageCanvasState>(find.byType(PageCanvas));
  unawaited(canvas.commands[EncryptedCommands.insert]!.run());
  final dialog = find.byKey(const ValueKey('enc-passphrase-dialog'));
  for (var i = 0; i < 100 && dialog.evaluate().isEmpty; i++) {
    await _pass(t, 1);
  }
  await t.pumpAndSettle();
  await t.enterText(find.byKey(const ValueKey('enc-passphrase')), 'hung save passphrase');
  await t.enterText(find.byKey(const ValueKey('enc-passphrase-confirm')), 'hung save passphrase');
  await t.tap(find.byKey(const ValueKey('enc-ok')));
  await t.pumpAndSettle();
  await settleSaves(t, nb);
  return (dir: dir, nb: nb, store: store, access: access);
}

// The app and its files go.
Future<void> _close(WidgetTester t, Directory dir, Notebook nb, EncryptedAccessService access) async {
  await t.pumpWidget(const SizedBox());
  access.dispose();
  await settleNotebooks(tester: t, under: dir);
  await t.runAsync(() async {
    nb.dispose();
    await deleteTestFolder(dir);
  });
}

void main() {
  test('the search finds each form', () {
    final utf16 = [for (final u in _first.codeUnits) ...[u, 0]];
    for (final (form, text) in [
      ('plain', 'x${_first}y'.codeUnits),
      ('UTF-16', [1, 2, ...utf16]),
      ('JSON escapes', _first.codeUnits.map((u) => '\\u00${u.toRadixString(16)}').join().codeUnits),
      for (var n = 0; n < 4; n++) ('base64 of plain', base64Encode(utf8.encode('{"text":"${'z' * n}$_first and more"}')).codeUnits),
      for (var n = 0; n < 4; n++) ('base64 of UTF-16', base64Encode([...List.filled(n, 7), ...utf16, 9, 9]).codeUnits),
    ]) {
      expect(_formsIn(text, _first), contains(form));
    }
    expect(_formsIn('nothing of it'.codeUnits, _first), isEmpty);
  });

  testWidgets('text typed in an encrypted box while a save does not return is kept encrypted', (t) async {
    final (:dir, :nb, :store, :access) = await _withBox(t);
    Future<void> pass([int steps = 10]) => _pass(t, steps);

    List<File> kept() => [
      if (Directory('${dir.path}/recovery').existsSync())
        for (final f in Directory('${dir.path}/recovery').listSync(recursive: true).whereType<File>())
          if (f.path.endsWith('.entry')) f,
    ];
    // The body of the box now, as the page holds it; null while it is empty.
    String? body() {
      final box = nb.current!.page.nodes.whereType<BoxRecord>().single;
      return ((box.data!.decode()! as Map)['body'] as Map?)?['c'] as String?;
    }

    Future<void> expectOnlyEncrypted(String when, {int entries = 1}) async {
      // Each step of the file work takes one of the test's: many are needed.
      for (final going = inRealTime(); going() && !kept().any((f) => f.readAsStringSync().contains(body()!));) {
        await pass(1);
      }
      expect(kept(), hasLength(entries), reason: when);
      expect(kept().where((f) => f.readAsStringSync().contains(body()!)), isNotEmpty, reason: '$when: what was typed last is kept');
      for (final f in dir.listSync(recursive: true).whereType<File>()) {
        for (final text in [_first, _second]) {
          expect(_formsIn(f.readAsBytesSync(), text), isEmpty, reason: '$when: ${f.path}');
        }
      }
    }

    // From here no save returns.
    store.stall = Completer<void>();
    addTearDown(() {
      if (!store.stall!.isCompleted) store.stall!.complete();
    });
    expect(kept(), isEmpty);
    final empty = body();
    expect(t.testTextInput.hasAnyClients, isTrue, reason: 'the editor of the box takes the keyboard');
    t.testTextInput.enterText(_first);
    await pass(50);
    expect(find.textContaining(_first, findRichText: true), findsOneWidget, reason: 'on screen while unlocked');
    expect(body(), isNot(empty), reason: 'set-up');
    await expectOnlyEncrypted('unlocked');
    final before = body();
    t.testTextInput.enterText('$_first $_second');
    await pass(20);
    expect(body(), isNot(before), reason: 'set-up');
    // What the save that hangs may have put in place, and the edits since.
    await expectOnlyEncrypted('typed on', entries: 2);
    // Locked while the save still hangs.
    access.lockAllNow();
    await pass(50);
    expect(find.textContaining(_second, findRichText: true), findsNothing);
    await expectOnlyEncrypted('locked', entries: 2);

    // The drive answers: the page takes the edits, and nothing stays kept.
    final last = body();
    store.stall!.complete();
    await pass(20);
    await settleSaves(t, nb);
    expect(kept(), isEmpty);
    expect(File('${dir.path}/pages/${nb.currentId}.canvas').readAsStringSync(), contains(last!));
    await _close(t, dir, nb, access);
  });

  testWidgets('typed on without a pause in an encrypted box: what is saved meanwhile is encrypted, and so is each file on the way', (t) async {
    final (:dir, :nb, :store, :access) = await _withBox(t, saveDelay: const Duration(milliseconds: 500));
    final page = File('${dir.path}/pages/${nb.currentId}.canvas');
    // No file holds any of it: not the page, one half written, one set aside, or recovery's.
    void look(String when) {
      for (final f in dir.listSync(recursive: true).whereType<File>()) {
        final List<int> bytes;
        try {
          bytes = f.readAsBytesSync();
        } on FileSystemException {
          continue; // replaced since it was listed
        }
        expect(_formsIn(bytes, _first), isEmpty, reason: '$when: ${f.path}');
      }
    }

    nb.syncHook = (point, _) async => look(point);
    debugAfterMoveAside = (_) async => look('aside');
    addTearDown(() => debugAfterMoveAside = null);
    final empty = page.readAsStringSync(), before = store.attempts;
    var keys = 0;
    int? begun; // the keys typed when the first of these saves began
    store.onAttempt = () {
      begun ??= keys;
      look('write');
    };
    Future<void> key() async {
      t.testTextInput.enterText('$_first ${'x' * keys++}');
      await _pass(t, 2);
      look('typing');
    }

    // A key each 200 ms, so no pause that saves by itself, until [done]. Not with the
    // test's clock standing still: a page file that is busy is tried again on it.
    Future<void> typeUntil(bool Function() done, String what) async {
      final asked = Polled(done);
      for (final going = inRealTime(); !asked.holds();) {
        expect(going(), isTrue, reason: '$what while typing');
        await key();
        // Real time goes on as fast: recovery's own limit is on the test's clock.
        await t.runAsync(() => realIoPause(190));
      }
    }

    while (keys < 14) {
      await key();
    }
    expect(store.attempts, before, reason: 'none before 3 s');
    // Saves are refused from the second on.
    await typeUntil(() => page.readAsStringSync() != empty, 'the save after 3 s ends');
    expect(begun, lessThan(40), reason: 'typing puts a save off for 3 s (15 keys), however slow the drive is after that');
    expect(store.attempts - before, lessThanOrEqualTo(keys ~/ 15), reason: 'one each 3 s at most');
    store.failWith = accessDenied();
    final landed = store.attempts;
    await typeUntil(() => store.attempts > landed, 'the next one is refused');
    await typeUntil(
      () => Directory('${dir.path}/recovery').listSync(recursive: true).any((f) => f.path.endsWith('.entry')),
      'the refused edits are kept',
    );
    expect(find.textContaining(_first, findRichText: true), findsOneWidget, reason: 'the box is unlocked still, and shows all of it');
    store.failWith = null;
    await flushSaves(t, nb);
    look('at the end');
    nb.syncHook = null;
    store.onAttempt = null;
    await _close(t, dir, nb, access);
  });
}
