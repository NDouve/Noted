// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Invariant 3 (decisions 0009 and 0267): an image already in an encrypted note
// is drawn without Flutter's shared image cache, which would keep its bytes
// (the `MemoryImage` key) after the box locks, and without a network request
// for a URL image. A plain note keeps the cache (the control).

import 'dart:convert';
import 'dart:io';

import 'package:appflowy_editor/appflowy_editor.dart' show AppFlowyEditor;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_encrypted/noted_box_encrypted.dart';
import 'package:noted_box_encrypted/src/seal.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support.dart';

const _pass = 'first passphrase';

// A 1 x 1 PNG.
const _png =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';
const _url = 'https://secret.example/photo.png';

final _document = {
  'document': {
    'type': 'page',
    'children': [
      {
        'type': 'paragraph',
        'data': {
          'delta': [
            {'insert': 'SECRETLINE'},
          ],
        },
      },
      {
        'type': 'image',
        'data': {'url': _png, 'align': 'center', 'width': 40.0},
      },
      {
        'type': 'image',
        'data': {'url': _url, 'align': 'center', 'width': 40.0},
      },
    ],
  },
};

void main() {
  late FakeEncryptedAccess access;
  late ModuleRegistry modules;
  late GlobalKey<PageCanvasState> key;
  // Flutter's NetworkImage keeps one static HttpClient, so a client made by an
  // earlier test would hide a request; this hook is asked for the client on
  // every load.
  late List<String> requests;

  setUp(() {
    debugAllowWeakKdf = true;
    key = GlobalKey<PageCanvasState>();
    access = FakeEncryptedAccess(context: () => key.currentContext);
    modules = ModuleRegistry()
      ..register(const NoteModule(), alwaysOn: true, isDefault: true)
      ..register(EncryptedModule(access: access, derive: fakeDerive));
    requests = [];
    debugNetworkImageHttpClientProvider = () {
      requests.add('request');
      return HttpClient();
    };
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });
  // The binding checks that painting debug variables are unset when the test
  // body ends, before any tear-down.
  void widgetTest(String name, Future<void> Function(WidgetTester t) body) => testWidgets(name, (t) async {
    try {
      await body(t);
    } finally {
      debugNetworkImageHttpClientProvider = null;
    }
  });

  Future<void> frames(WidgetTester t, [int n = 8]) async {
    for (var i = 0; i < n; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  // Image decoding runs on another thread, outside the test's fake clock.
  Future<void> decoded(WidgetTester t) async {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await frames(t);
  }

  Future<void> pump(WidgetTester t, NotedPage page) async {
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: notedThemeData(Brightness.light),
        localizationsDelegates: noteLocalizationsDelegates,
        home: Scaffold(
          body: PageCanvas(key: key, controller: CanvasController(page, modules, onChanged: (_) {})),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  void expectCacheEmpty(String when) {
    final cache = PaintingBinding.instance.imageCache;
    expect(cache.currentSize, 0, reason: '$when: the shared image cache holds an entry');
    expect(cache.liveImageCount, 0, reason: '$when: the shared image cache holds a live image');
    expect(cache.pendingImageCount, 0, reason: '$when: the shared image cache has a pending image');
  }

  widgetTest('control: a plain note\'s image goes through the shared image cache', (t) async {
    final note = BoxRecord.create(
      id: 'n',
      typeId: 'noted.note',
      dataVersion: 1,
      bounds: const Bounds(100, 100, 360, 300),
      data: RawJson.encode(_document),
      snapshotText: 'SECRETLINE',
      rev: 'r-n',
    );
    await pump(t, pageOf([note]));
    await decoded(t);
    final cache = PaintingBinding.instance.imageCache;
    expect(cache.currentSize + cache.liveImageCount + cache.pendingImageCount, greaterThan(0));
    expect(requests, isNotEmpty, reason: 'the hook sees the URL image\'s request, so the checks below can fail');
  });

  widgetTest('an encrypted note\'s images use no shared image cache and no network', (t) async {
    final (data, _) = await sealedData(
      passphrase: _pass,
      inner: bodyPlaintext('noted.note', 1, jsonEncode(_document)),
    );
    const codec = EncryptedCodec();
    final record = BoxRecord.create(
      id: 'e',
      typeId: codec.typeId,
      dataVersion: codec.dataVersion,
      bounds: const Bounds(100, 100, 360, 400),
      data: RawJson.encode(codec.encode(data)),
      snapshotText: codec.snapshotText(data),
      rev: 'r-e',
    );
    await pump(t, pageOf([record]));
    await t.tap(find.byKey(const ValueKey('enc-unlock')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const ValueKey('enc-passphrase')), _pass);
    await t.tap(find.byKey(const ValueKey('enc-ok')));
    await t.pumpAndSettle();
    await decoded(t);
    expect(requests, isEmpty, reason: 'no request for the URL image');
    expectCacheEmpty('unlocked');
    expect(find.byType(RawImage), findsOneWidget, reason: 'the base64 image is drawn');
    expect(find.byKey(const ValueKey('private-image-placeholder')), findsOneWidget, reason: 'the URL image is a placeholder');
    // The same in the editor the box opens when it is clicked.
    await t.tapAt(t.getTopLeft(find.textContaining('SECRETLINE', findRichText: true)) + const Offset(60, 8));
    await frames(t);
    await decoded(t);
    expect(find.byType(AppFlowyEditor), findsOneWidget);
    expect(find.byType(RawImage), findsOneWidget);
    expect(find.byKey(const ValueKey('private-image-placeholder')), findsOneWidget);
    expectCacheEmpty('editing');
    expect(requests, isEmpty);
    access.lockAllNow();
    await t.pumpAndSettle();
    expect(find.byType(RawImage), findsNothing);
    expectCacheEmpty('after the lock');
    expect(requests, isEmpty);
  });
}
