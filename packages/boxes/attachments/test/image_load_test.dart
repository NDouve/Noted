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

  @override
  Future<Uint8List?> read(String fileName) async {
    reads.add(fileName);
    await gates[fileName]?.future;
    if (failing.contains(fileName)) throw const FileSystemException('gone');
    return super.read(fileName);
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

    testWidgets('the same hash under another file name keeps the picture', (t) async {
      store.folder[nameOf(a)] = a;
      await open(t, inFolder(a));
      await settleReal(t, until: picture);
      expect(picture, findsOneWidget);
      Directory('${store.cacheDirectory.path}${Platform.pathSeparator}images').deleteSync(recursive: true);
      await sync(t, inFolder(a, file: '${contentHash(a)}.jpg'));
      expect(picture, findsOneWidget);
      await settleReal(t, until: picture);
      expect(picture, findsOneWidget);
      expect(store.reads, [nameOf(a)]);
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
