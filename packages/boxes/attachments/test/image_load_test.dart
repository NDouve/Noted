// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'fake_store.dart';
import 'image_page.dart';

/// A store whose reads of the files in [gates] wait for their gate, and those
/// in [failing] then throw.
class _GatedStore extends FakeStore {
  final Map<String, Completer<void>> gates = {};
  final Set<String> failing = {};
  final List<String> reads = [];

  /// Files whose next read finds nothing.
  final Set<String> missingOnce = {};

  /// Gates like [gates], but the read has its bytes when it waits.
  final Map<String, Completer<void>> gatesAfter = {};

  @override
  Future<Uint8List?> read(String fileName) async {
    reads.add(fileName);
    await gates[fileName]?.future;
    if (missingOnce.remove(fileName)) return null;
    if (failing.contains(fileName)) throw const FileSystemException('gone');
    final bytes = await super.read(fileName);
    await gatesAfter[fileName]?.future;
    return bytes;
  }
}

void main() {
  late _GatedStore store;
  late CanvasController c;
  final picture = find.byKey(const ValueKey('image-box-picture'));
  final syncing = find.byKey(const ValueKey('still-syncing'));
  final a = redPng;
  final b = Uint8List.fromList([...redPng, 0]);
  String nameOf(Uint8List bytes) => '${contentHash(bytes)}.png';
  AttachmentRef inFolder(Uint8List bytes, {String? file}) =>
      AttachmentRef(name: 'x.png', size: bytes.length, hash: contentHash(bytes), file: file ?? nameOf(bytes));

  setUp(() => store = _GatedStore());
  tearDown(() => store.cacheDirectory.deleteSync(recursive: true));

  Future<void> open(WidgetTester t, AttachmentRef ref) async {
    c = CanvasController(pageOf([imageRecord(ref)]), attachmentModules());
    await pumpPage(t, c, store);
  }

  Future<void> sync(WidgetTester t, AttachmentRef ref) async {
    c.applyExternal(c.page.replaceNode(imageRecord(ref, rev: 'r-2')), save: false);
    await t.pump();
  }

  /// [settleReal] until the store was asked for [bytes], as `until` there.
  Future<void> untilRead(WidgetTester t, Uint8List bytes) async {
    final clock = Stopwatch()..start();
    do {
      await settleReal(t);
    } while (!store.reads.contains(nameOf(bytes)) && clock.elapsed.inSeconds < 20);
  }

  group('a read is for one attachment (2026-12-19 R-7)', () {
    testWidgets('the read of A ends after B was synced: B, still missing, shows Still syncing', (t) async {
      store.folder[nameOf(a)] = a;
      store.gates[nameOf(a)] = Completer();
      await open(t, inFolder(a));
      await untilRead(t, a);
      expect(store.reads, [nameOf(a)]);
      await sync(t, inFolder(b));
      store.gates[nameOf(a)]!.complete();
      await settleReal(t, until: syncing);
      expect(picture, findsNothing);
      expect(syncing, findsOneWidget);
      // B arrives.
      store.arrive(nameOf(b), b);
      await settleReal(t, until: picture);
      expect(picture, findsOneWidget);
    });

    testWidgets('the read of A ends after B was synced: B is read next and shown', (t) async {
      store.folder.addAll({nameOf(a): a, nameOf(b): b});
      store.gates[nameOf(a)] = Completer();
      store.gates[nameOf(b)] = Completer();
      await open(t, inFolder(a));
      await untilRead(t, a);
      await sync(t, inFolder(b));
      store.gates[nameOf(a)]!.complete();
      await untilRead(t, b);
      expect(picture, findsNothing);
      expect(store.reads, [nameOf(a), nameOf(b)]);
      store.gates[nameOf(b)]!.complete();
      await settleReal(t, until: picture);
      expect(picture, findsOneWidget);
    });

    testWidgets('a picture already shown goes at once when B is synced', (t) async {
      store.folder[nameOf(a)] = a;
      await open(t, inFolder(a));
      await settleReal(t, until: picture);
      expect(picture, findsOneWidget);
      await sync(t, inFolder(b));
      expect(picture, findsNothing);
      expect(syncing, findsOneWidget);
    });

    // A busy machine (Windows CI) takes longer than settleReal's fixed rounds.
    testWidgets('a read that takes long is waited for', (t) async {
      store.folder[nameOf(a)] = a;
      final gate = store.gates[nameOf(a)] = Completer();
      await open(t, inFolder(a));
      await t.runAsync(() async => Timer(const Duration(seconds: 1), gate.complete));
      await settleReal(t, until: picture);
      expect(picture, findsOneWidget);
    });

    testWidgets('the same hash under another file name keeps the picture while that file is checked', (t) async {
      final jpg = '${contentHash(a)}.jpg';
      store.folder.addAll({nameOf(a): a, jpg: a});
      await open(t, inFolder(a));
      await settleReal(t, until: picture);
      expect(picture, findsOneWidget);
      final gate = store.gates[jpg] = Completer();
      await sync(t, inFolder(a, file: jpg));
      await settleReal(t);
      expect(picture, findsOneWidget);
      expect(store.reads, [nameOf(a), jpg]);
      gate.complete();
      await settleReal(t);
      expect(picture, findsOneWidget);
      // Checked once.
      expect(store.reads, [nameOf(a), jpg]);
    });

    // 2026-12-30 discovery-7 R-4. The display copy in the cache is of the hash,
    // whatever became of the file.
    for (final cached in [true, false]) {
      final how = cached ? 'with its display copy cached' : 'with no display copy';
      Future<void> shown(WidgetTester t) async {
        store.folder[nameOf(a)] = a;
        await open(t, inFolder(a));
        await settleReal(t, until: picture);
        expect(displayCopyFile(store.cacheDirectory, contentHash(a)).existsSync(), isTrue);
        if (!cached) displayCopyFile(store.cacheDirectory, contentHash(a)).deleteSync();
      }

      testWidgets('a shown picture whose box then holds damaged data is damaged, $how', (t) async {
        await shown(t);
        await sync(
          t,
          AttachmentRef(name: 'x.png', size: a.length, hash: contentHash(a), damagedData: base64Encode([1, 2, 3])),
        );
        expect(picture, findsOneWidget);
        final damaged = find.text('This image is damaged');
        await settleReal(t, until: damaged);
        expect(damaged, findsOneWidget);
        expect(picture, findsNothing);
        expect(store.notices.single, contains('is damaged'));
      });

      testWidgets('a shown picture whose box then names a missing file is still syncing, and comes back, $how', (t) async {
        await shown(t);
        final jpg = '${contentHash(a)}.jpg';
        await sync(t, inFolder(a, file: jpg));
        await settleReal(t, until: syncing);
        expect(syncing, findsOneWidget);
        expect(picture, findsNothing);
        store.arrive(jpg, a);
        await settleReal(t, until: picture);
        expect(picture, findsOneWidget);
      });
    }

    testWidgets('a file that arrives while a shown picture is checked is looked at again (R-4)', (t) async {
      store.folder[nameOf(a)] = a;
      await open(t, inFolder(a));
      await settleReal(t, until: picture);
      final jpg = '${contentHash(a)}.jpg';
      final gate = store.gates[jpg] = Completer();
      await sync(t, inFolder(a, file: jpg));
      await settleReal(t);
      expect(store.reads.last, jpg);
      store.missingOnce.add(jpg);
      store.arrive(jpg, a);
      gate.complete();
      await settleReal(t);
      expect(store.reads.where((r) => r == jpg), hasLength(2));
      expect(picture, findsOneWidget);
    });

    // 2026-12-30 verification R-10. The read of the .jpg is held while the box
    // goes back to its .png.
    group('back to an earlier file while another is checked (R-10):', () {
      final jpg = '${contentHash(a)}.jpg';

      Future<void> heldJpg(WidgetTester t) async {
        store.folder.addAll({nameOf(a): a, jpg: a});
        await open(t, inFolder(a));
        await settleReal(t, until: picture);
        store.gates[jpg] = Completer();
        await sync(t, inFolder(a, file: jpg));
        await settleReal(t);
        expect(store.reads, [nameOf(a), jpg]);
      }

      testWidgets('it is read again, and found damaged', (t) async {
        await heldJpg(t);
        // Its full size: a shorter file is still arriving.
        store.arrive(nameOf(a), Uint8List(a.length));
        await sync(t, inFolder(a));
        final png = store.gates[nameOf(a)] = Completer();
        store.gates[jpg]!.complete();
        await settleReal(t);
        expect(store.reads, [nameOf(a), jpg, nameOf(a)]);
        expect(picture, findsOneWidget, reason: 'it stays until the check ends');
        png.complete();
        final damaged = find.text('This image is damaged');
        await settleReal(t, until: damaged);
        expect(damaged, findsOneWidget);
        expect(picture, findsNothing);
      });

      testWidgets('a good one keeps the picture', (t) async {
        await heldJpg(t);
        await sync(t, inFolder(a));
        store.gates[jpg]!.complete();
        await settleReal(t);
        expect(store.reads, [nameOf(a), jpg, nameOf(a)]);
        expect(picture, findsOneWidget);
      });
    });

    // 2026-12-30 verification R-12. The read has the good bytes when the box
    // goes to another file and back, and the file is damaged meanwhile.
    group('a read from before the box went away and back shows nothing (R-12):', () {
      final jpg = '${contentHash(a)}.jpg';
      final damaged = find.text('This image is damaged');

      testWidgets('PNG, JPG, PNG, JPG with the same hash', (t) async {
        store.folder.addAll({nameOf(a): a, jpg: a});
        await open(t, inFolder(a));
        await settleReal(t, until: picture);
        final first = store.gatesAfter[jpg] = Completer();
        await sync(t, inFolder(a, file: jpg));
        await settleReal(t);
        expect(store.reads, [nameOf(a), jpg]);
        await sync(t, inFolder(a));
        store.arrive(jpg, Uint8List(a.length));
        await sync(t, inFolder(a, file: jpg));
        final second = store.gatesAfter[jpg] = Completer();
        first.complete();
        await settleReal(t);
        expect(store.reads, [nameOf(a), jpg, jpg]);
        expect(picture, findsOneWidget, reason: 'it stays until the check ends');
        second.complete();
        await settleReal(t, until: damaged);
        expect(damaged, findsOneWidget);
        expect(picture, findsNothing);
      });

      testWidgets('A, B, A with another hash between', (t) async {
        store.folder.addAll({nameOf(a): a, nameOf(b): b});
        final first = store.gatesAfter[nameOf(a)] = Completer();
        await open(t, inFolder(a));
        await untilRead(t, a);
        await sync(t, inFolder(b));
        store.arrive(nameOf(a), Uint8List(a.length));
        await sync(t, inFolder(a));
        first.complete();
        await settleReal(t, until: damaged);
        expect(store.reads, [nameOf(a), nameOf(a)]);
        expect(damaged, findsOneWidget);
        expect(picture, findsNothing);
      });
    });

    testWidgets('a damaged embedded copy replaced by a good one under the same hash is shown', (t) async {
      await open(
        t,
        AttachmentRef(name: 'x.png', size: a.length, hash: contentHash(a), damagedData: base64Encode([1, 2, 3])),
      );
      await settleReal(t, until: find.text('This image is damaged'));
      expect(find.text('This image is damaged'), findsOneWidget);
      await sync(t, AttachmentRef(name: 'x.png', size: a.length, hash: contentHash(a), bytes: a));
      await settleReal(t, until: picture);
      expect(picture, findsOneWidget);
    });

    testWidgets('a read of A that fails after B was synced does not keep B from loading', (t) async {
      store.folder.addAll({nameOf(a): a, nameOf(b): b});
      store.gates[nameOf(a)] = Completer();
      store.failing.add(nameOf(a));
      final errors = <Object>[];
      await runZonedGuarded(() => open(t, inFolder(a)), (e, _) => errors.add(e));
      await untilRead(t, a);
      await sync(t, inFolder(b));
      store.gates[nameOf(a)]!.complete();
      await settleReal(t, until: picture);
      expect(errors.single, isA<FileSystemException>());
      expect(picture, findsOneWidget);
    });
  });
}
