// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Web spike entry point (throwaway): one page held in memory, a note box and a
// drawing box on the canvas. No storage, sync or sign-in.

import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:noted_box_drawing/noted_box_drawing.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

void main() => runApp(const _WebSpike());

class _WebSpike extends StatefulWidget {
  const _WebSpike();
  @override
  State<_WebSpike> createState() => _WebSpikeState();
}

class _WebSpikeState extends State<_WebSpike> {
  late final ModuleRegistry modules;
  late final CanvasController controller;
  final tools = CanvasToolSelection();

  @override
  void initState() {
    super.initState();
    modules = ModuleRegistry()
      ..register(const NoteModule(), alwaysOn: true, isDefault: true)
      ..register(DrawingModule());
    var page = NotedPage.create(
      PageMeta.create(id: 'web-spike', title: 'Web spike', order: 0),
    );
    const noteCodec = NoteCodec();
    final note = NoteData({
      'document': {
        'type': 'page',
        'children': [
          {
            'type': 'paragraph',
            'data': {
              'delta': [
                {'insert': 'Hello from the browser. Click to type.'},
              ],
            },
          },
        ],
      },
    });
    page = page.insertNode(
      BoxRecord.create(
        id: newId(),
        typeId: noteCodec.typeId,
        dataVersion: noteCodec.dataVersion,
        bounds: const Bounds(40, 40, 360, 120),
        data: RawJson.encode(noteCodec.encode(note)),
        snapshotText: noteCodec.snapshotText(note),
        rev: newId(),
      ),
    );
    const drawCodec = DrawingCodec();
    final ink = DrawingData(
      strokes: [
        Stroke(
          id: 's1',
          points: Float64List.fromList([
            for (var i = 0; i < 40; i++) ...[
              i * 8.0,
              60 + 40 * (i % 10 < 5 ? i % 10 : 10 - i % 10) / 5,
              0.5,
              i * 10.0,
            ],
          ]),
        ),
      ],
    );
    page = page.insertNode(
      BoxRecord.create(
        id: newId(),
        typeId: drawCodec.typeId,
        dataVersion: drawCodec.dataVersion,
        bounds: const Bounds(440, 40, 360, 200),
        data: RawJson.encode(drawCodec.encode(ink)),
        snapshotText: '',
        rev: newId(),
      ),
    );
    controller = CanvasController(page, modules);
    // Probe hook: the in-memory page's nodes as JSON text, for the automation.
    globalContext['__notedDump'] = (() {
      return '[${controller.page.nodes.map((n) => n.toRaw().text).join(',')}]'
          .toJS;
    }).toJS;
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: notedThemeData(Brightness.light),
    localizationsDelegates: const [
      GlobalMaterialLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      ...noteLocalizationsDelegates,
    ],
    supportedLocales: const [Locale('en')],
    home: Scaffold(body: PageCanvas(controller: controller, tools: tools)),
  );
}

