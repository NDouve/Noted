// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// R4 (run 2026-12-18-01, task 2): the editor's own end signal
// (`NoteEditorOptions.lockSignal`) reaches the images it shows. A decode held
// at a step takes no further step after the signal, and the render object
// holds no image before the next frame. These tests go red when the signal is
// not handed from the options to the image builder.

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_box_note/src/private_image.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

// A 1 x 1 PNG.
const _png =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

class _Pulse extends ChangeNotifier {
  void fire() => notifyListeners();
}

class _Gated extends PrivateImageSteps {
  final Map<String, Completer<void>> gates = {};
  final List<String> asked = [];

  Future<T> _gated<T>(String step, Future<T> real) async {
    asked.add(step);
    final result = await real;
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
}

final class _Module extends BoxModule<NoteData> {
  _Module(this.signal);

  final Listenable signal;

  @override
  BoxCodec<NoteData> get codec => const NoteCodec();

  @override
  Widget buildEditor(BuildContext context, BoxContext<NoteData> box) => NoteEditorView(
    box: box,
    editable: true,
    options: NoteEditorOptions(lockSignal: signal, privateInput: true),
  );

  @override
  Widget buildView(BuildContext context, BoxContext<NoteData> box) => buildEditor(context, box);
}

void main() {
  late _Gated steps;
  late _Pulse pulse;

  setUp(() {
    steps = _Gated();
    pulse = _Pulse();
    debugSteps = steps;
  });
  tearDown(() => debugSteps = const PrivateImageSteps());

  Future<void> mount(WidgetTester t) async {
    t.view.physicalSize = const Size(1200, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    const codec = NoteCodec();
    final data = NoteData({
      'document': {
        'type': 'page',
        'children': [
          {
            'type': 'image',
            'data': {'url': _png, 'align': 'center', 'width': 40.0},
          },
        ],
      },
    });
    final modules = ModuleRegistry()..register(_Module(pulse), alwaysOn: true, isDefault: true);
    final page = NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(
      BoxRecord.create(
        id: 'n',
        typeId: NoteCodec.id,
        dataVersion: 1,
        bounds: const Bounds(100, 100, 300, 200),
        data: RawJson.encode(codec.encode(data)),
        snapshotText: codec.snapshotText(data),
        rev: 'r',
      ),
    );
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: noteLocalizationsDelegates,
        home: Scaffold(body: PageCanvas(controller: CanvasController(page, modules))),
      ),
    );
    await t.pump();
  }

  Future<void> real(WidgetTester t, [int ms = 300]) async {
    await t.runAsync(() => Future<void>.delayed(Duration(milliseconds: ms)));
    await t.pump();
  }

  testWidgets('the editor\'s end signal stops a decode held at its codec step', (t) async {
    steps.gates['codec'] = Completer<void>();
    await mount(t);
    await real(t);
    expect(steps.asked, ['buffer', 'descriptor', 'codec'], reason: 'the decode waits at the codec');
    pulse.fire();
    steps.gates['codec']!.complete();
    await real(t);
    expect(steps.asked, ['buffer', 'descriptor', 'codec'], reason: 'no frame is asked for after the signal');
    expect(find.byType(RawImage), findsNothing);
  });

  testWidgets('the editor\'s end signal empties the shown image before the next frame', (t) async {
    await mount(t);
    await real(t);
    final render = t.renderObject<RenderImage>(find.byType(RawImage));
    expect(render.image, isNotNull);
    pulse.fire();
    expect(render.image, isNull, reason: 'before any frame');
  });
}
