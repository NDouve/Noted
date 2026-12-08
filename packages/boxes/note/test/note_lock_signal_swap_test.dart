// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A note editor re-registers its lock signal when its options change
// (invariant 3, 0247): the question before opening a link closes on the new
// signal, not the old one.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

class _Pulse extends ChangeNotifier {
  void fire() => notifyListeners();
}

/// A note box whose lock signal is whatever [signal] holds now.
final class _SwapModule extends BoxModule<NoteData> {
  _SwapModule(this.signal);

  final ValueNotifier<Listenable> signal;

  @override
  BoxCodec<NoteData> get codec => const NoteCodec();

  @override
  Widget buildEditor(BuildContext context, BoxContext<NoteData> box) => ValueListenableBuilder<Listenable>(
    valueListenable: signal,
    builder: (_, s, _) => NoteEditorView(box: box, editable: true, options: NoteEditorOptions(lockSignal: s)),
  );

  @override
  Widget buildView(BuildContext context, BoxContext<NoteData> box) => buildEditor(context, box);
}

void main() {
  testWidgets('the confirmation closes on the new signal, not the old one', (t) async {
    t.view.physicalSize = const Size(1200, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final first = _Pulse();
    final second = _Pulse();
    final signal = ValueNotifier<Listenable>(first);
    final modules = ModuleRegistry()..register(_SwapModule(signal), alwaysOn: true, isDefault: true);
    const codec = NoteCodec();
    final data = NoteData({
      'document': {
        'type': 'page',
        'children': [
          {
            'type': 'paragraph',
            'data': {
              'delta': [
                {'insert': 'hello world'},
              ],
            },
          },
        ],
      },
    });
    final page = NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(
      BoxRecord.create(
        id: 'n',
        typeId: NoteCodec.id,
        dataVersion: 1,
        bounds: const Bounds(100, 100, 300, 40),
        data: RawJson.encode(codec.encode(data)),
        snapshotText: codec.snapshotText(data),
        rev: 'r',
      ),
    );
    final c = CanvasController(page, modules);
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: noteLocalizationsDelegates,
        home: Scaffold(body: PageCanvas(controller: c)),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.textContaining('hello world', findRichText: true));
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
    // The host gives the editor another signal (its options change).
    signal.value = second;
    await t.pump();
    unawaited(linkOpener('ms-msdt:/id keys'));
    await t.pump(const Duration(milliseconds: 100));
    expect(find.text('Open this link?'), findsOneWidget);
    first.fire();
    await t.pumpAndSettle();
    expect(find.text('Open this link?'), findsOneWidget, reason: 'the old signal is no longer watched');
    second.fire();
    await t.pumpAndSettle();
    expect(find.text('Open this link?'), findsNothing);
  });
}
