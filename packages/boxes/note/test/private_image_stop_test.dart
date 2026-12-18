// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// R4 (run 2026-12-18-01, task 2; invariant 3, decisions 0009 and 0267): an
// image decode belongs to the editor generation that asked for it. The end
// signal of the generation (a lock or an editor replacement) and the block's
// disposal stop the decode between its steps, each step disposes what it holds,
// and no frame is asked for after the end. On the signal the shown image goes at
// once: the render object holds none before the next frame.

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_note/src/private_image.dart';

// A 1 x 1 PNG.
const _png =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

/// The decode steps, each holding its result until its gate opens (a result
/// that arrives late), and recording the steps asked for and the resources
/// released.
class _Gated extends PrivateImageSteps {
  final Map<String, Completer<void>> gates = {};
  final List<String> asked = [];
  final List<Object> released = [];
  final List<Object> results = [];

  Future<T> _gated<T>(String step, Future<T> real) async {
    asked.add(step);
    final result = await real;
    results.add(result as Object);
    await gates[step]?.future;
    return result;
  }

  @override
  Future<ui.ImmutableBuffer> buffer(Uint8List bytes) => _gated('buffer', super.buffer(bytes));

  @override
  Future<ui.ImageDescriptor> descriptor(ui.ImmutableBuffer buffer) => _gated('descriptor', super.descriptor(buffer));

  @override
  Future<ui.Codec> codec(ui.ImageDescriptor descriptor) => _gated('codec', super.codec(descriptor));

  @override
  Future<ui.FrameInfo> frame(ui.Codec codec) => _gated('frame', super.frame(codec));

  @override
  void release(Object resource) {
    released.add(resource);
    super.release(resource);
  }
}

void main() {
  late _Gated steps;
  late ValueNotifier<int> stop;

  setUp(() {
    steps = _Gated();
    stop = ValueNotifier<int>(0);
    debugSteps = steps;
  });
  tearDown(() {
    debugSteps = const PrivateImageSteps();
    stop.dispose();
  });

  Future<void> real(WidgetTester t, [int ms = 300]) async {
    await t.runAsync(() => Future<void>.delayed(Duration(milliseconds: ms)));
    await t.pump();
  }

  Future<void> show(WidgetTester t) => t.pumpWidget(
    MaterialApp(
      home: Scaffold(body: PrivateImage(src: _png, width: 40, stop: stop)),
    ),
  );

  const order = ['buffer', 'descriptor', 'codec', 'frame'];

  void end(WidgetTester t, String how) {
    if (how == 'the signal') {
      stop.value++;
    }
  }

  for (final how in ['the signal', 'the block\'s disposal']) {
    for (var i = 0; i < order.length; i++) {
      final step = order[i];
      testWidgets('a $step result that arrives after $how is disposed, and no later step is asked for', (t) async {
        steps.gates[step] = Completer<void>();
        final shown = <ui.Image>[];
        debugDecoded = shown.add;
        addTearDown(() => debugDecoded = null);
        await show(t);
        await real(t, 200);
        expect(steps.asked, contains(step), reason: 'the decode reached $step');
        expect(steps.asked.length, i + 1, reason: 'and waits there');
        if (how == 'the signal') {
          end(t, how);
        } else {
          await t.pumpWidget(const SizedBox());
        }
        steps.gates[step]!.complete();
        await real(t, 200);
        expect(steps.asked, order.sublist(0, i + 1), reason: 'no step after the end was asked for (no getNextFrame)');
        if (step != 'frame') {
          expect(steps.released, contains(steps.results.last), reason: 'the $step result was disposed');
          expect(shown, isEmpty);
        } else {
          expect(shown.single.debugDisposed, isTrue, reason: 'the decoded image was disposed');
        }
        expect(find.byType(RawImage), findsNothing);
      });
    }
  }

  testWidgets('on the signal the render object holds no image before the next frame', (t) async {
    await show(t);
    await real(t);
    final raw = t.widget<RawImage>(find.byType(RawImage));
    final image = raw.image!;
    final render = t.renderObject<RenderImage>(find.byType(RawImage));
    expect(render.image, isNotNull);
    stop.value++;
    expect(render.image, isNull, reason: 'before any frame');
    expect(image.debugDisposed, isTrue);
    await t.pump();
    expect(find.byType(RawImage), findsNothing);
  });

  testWidgets('the signal after the block is gone does nothing and leaves no listener', (t) async {
    await show(t);
    await real(t);
    await t.pumpWidget(const SizedBox());
    // ignore: invalid_use_of_protected_member
    expect(stop.hasListeners, isFalse);
    stop.value++;
  });

  testWidgets('while the first frame is awaited, the buffer is already released (R-9)', (t) async {
    steps.gates['frame'] = Completer<void>();
    await show(t);
    await real(t, 200);
    expect(steps.asked, order, reason: 'the decode waits at the frame');
    expect(steps.released, contains(steps.results[0]), reason: 'the buffer');
    expect(steps.released, isNot(contains(steps.results[1])), reason: 'the codec still needs its descriptor');
    expect(steps.released, isNot(contains(steps.results[2])), reason: 'and is needed for the frame');
    steps.gates['frame']!.complete();
    await real(t, 200);
  });

  testWidgets('guard: without a signal an image decodes and shows', (t) async {
    await show(t);
    await real(t);
    expect(find.byType(RawImage), findsOneWidget);
    expect(steps.asked, order);
    expect(steps.released, hasLength(3), reason: 'buffer, descriptor and codec are released once the frame is made');
  });
}
