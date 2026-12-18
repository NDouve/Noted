// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The private image renderer of an encrypted box (invariant 3): it owns the
// decoded image, follows a changed source, and lets the image go with the block.

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_note/src/private_image.dart';

// (`debugDecoded` is the renderer's test hook.)

// A 1 x 1 PNG.
const _png =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

void main() {
  Future<void> settle(WidgetTester t) async {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await t.pump();
  }

  Future<void> show(WidgetTester t, String src) => t.pumpWidget(
    MaterialApp(
      home: Scaffold(body: PrivateImage(src: src, width: 40)),
    ),
  );

  testWidgets('a changed source decodes again and disposes the old image', (t) async {
    await show(t, _png);
    await settle(t);
    final first = t.widget<RawImage>(find.byType(RawImage)).image!;
    expect(first.debugDisposed, isFalse);

    // The same bytes under another string: a new source, so a new decode.
    await show(t, '$_png\n');
    await settle(t);
    final second = t.widget<RawImage>(find.byType(RawImage)).image!;
    expect(identical(first, second), isFalse, reason: 'the new source was decoded again');
    expect(first.debugDisposed, isTrue, reason: 'the old image was disposed');
    expect(second.debugDisposed, isFalse);

    // To a URL: the placeholder, and no image left.
    await show(t, 'https://example.com/a.png');
    await settle(t);
    expect(find.byType(RawImage), findsNothing);
    expect(find.byKey(const ValueKey('private-image-placeholder')), findsOneWidget);
    expect(second.debugDisposed, isTrue);
  });

  testWidgets('the image is disposed with the block', (t) async {
    await show(t, _png);
    await settle(t);
    final image = t.widget<RawImage>(find.byType(RawImage)).image!;
    await t.pumpWidget(const SizedBox());
    expect(image.debugDisposed, isTrue);
  });

  testWidgets('the image of a stale decode is disposed', (t) async {
    final decoded = <ui.Image>[];
    debugDecoded = decoded.add;
    addTearDown(() => debugDecoded = null);
    await show(t, _png);
    await show(t, '$_png\n'); // before the first decode ends
    await settle(t);
    expect(decoded, hasLength(2), reason: 'both sources were decoded');
    expect(decoded.first.debugDisposed, isTrue, reason: 'the stale decode\'s image was disposed');
    expect(decoded.last.debugDisposed, isFalse, reason: 'the current one is shown');
    expect(find.byType(RawImage), findsOneWidget);
  });

  testWidgets('an image whose debug hook throws is still disposed', (t) async {
    final decoded = <ui.Image>[];
    debugDecoded = (image) {
      decoded.add(image);
      throw StateError('hook');
    };
    addTearDown(() => debugDecoded = null);
    // The decode runs unawaited, so its error ends in the zone that started it.
    final errors = <Object>[];
    await runZonedGuarded(() => show(t, _png), (error, _) => errors.add(error));
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await t.pump();
    expect(decoded, hasLength(1));
    expect(decoded.single.debugDisposed, isTrue);
    expect(errors, hasLength(1), reason: 'the hook\'s error is not swallowed');
    expect(errors.single, isA<StateError>());
  });

  testWidgets('a decode that finishes after the source changed is dropped', (t) async {
    await show(t, _png);
    await show(t, 'https://example.com/a.png'); // before the first decode ends
    await settle(t);
    expect(find.byType(RawImage), findsNothing);
    expect(find.byKey(const ValueKey('private-image-placeholder')), findsOneWidget);
  });
}
