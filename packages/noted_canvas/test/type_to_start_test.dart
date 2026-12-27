// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Typing starts a note (0318): which pages and modules it works on.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

class _Codec extends BoxCodec<String> {
  const _Codec();
  @override
  String get typeId => 'test.text';
  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  String create() => '';
  @override
  String decode(Object? json, int storedVersion) => json! as String;
  @override
  Object? encode(String data) => data;
  @override
  String snapshotText(String data) => data;
  @override
  AiExposure aiExposure(String data) => AiText(data);
}

class _Other extends _Codec {
  const _Other();
  @override
  String get typeId => 'test.other';
}

class _OtherModule extends _Module {
  _OtherModule() : super(false);
  @override
  BoxCodec<String> get codec => const _Other();
}

class _Module extends BoxModule<String> {
  _Module(this.takes);
  final bool takes;
  @override
  BoxCodec<String> get codec => const _Codec();
  @override
  String? dataForTypedText(String text) => takes ? text : null;
  @override
  Widget buildEditor(BuildContext context, BoxContext<String> box) => Text(box.data);
  @override
  Widget buildView(BuildContext context, BoxContext<String> box) => Text(box.data);
}

void main() {
  Future<CanvasController> pump(
    WidgetTester t, {
    bool takes = true,
    bool readOnly = false,
    Set<String> disallowed = const {},
  }) async {
    final modules = ModuleRegistry()
      ..register(_Module(takes), isDefault: true)
      ..register(_OtherModule());
    final c = CanvasController(NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)), modules)
      ..disallowedTypes = disallowed;
    addTearDown(c.dispose);
    await t.pumpWidget(
      MaterialApp(home: Scaffold(body: PageCanvas(controller: c, readOnly: readOnly, disallowedTypes: disallowed))),
    );
    t.state<PageCanvasState>(find.byType(PageCanvas)).typeToStart();
    await t.pump();
    return c;
  }

  testWidgets('typed text makes a box of the default module, which is asked for the text once', (t) async {
    final c = await pump(t);
    t.testTextInput.updateEditingValue(const TextEditingValue(text: 'ab'));
    await t.pump();
    final box = c.page.nodes.single.id;
    expect((c.page.nodes.single as BoxRecord).data!.decode(), 'ab');
    expect(c.takeTypedText('other'), isNull);
    expect(c.takeTypedText(box), 'ab');
    expect(c.takeTypedText(box), isNull);
    expect(t.testTextInput.hasAnyClients, isFalse);
  });

  testWidgets('a composition is shown, not put in the page; an unmounted canvas keeps it', (t) async {
    final c = await pump(t);
    t.testTextInput.updateEditingValue(const TextEditingValue(text: 'ni', composing: TextRange(start: 0, end: 2)));
    await t.pump();
    expect(c.page.nodes, isEmpty);
    expect(c.canUndo, isFalse);
    expect(find.text('ni'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await t.pump();
    expect((c.page.nodes.single as BoxRecord).data!.decode(), 'ni');
    c.undo();
    expect(c.page.nodes, isEmpty);
  });

  testWidgets('another type being disallowed leaves a composition alone', (t) async {
    final c = await pump(t);
    t.testTextInput.updateEditingValue(const TextEditingValue(text: 'ni', composing: TextRange(start: 0, end: 2)));
    await t.pump();
    const off = {'test.other'};
    c.disallowedTypes = off;
    await t.pumpWidget(
      MaterialApp(home: Scaffold(body: PageCanvas(controller: c, disallowedTypes: off))),
    );
    await t.pump();
    expect(find.text('ni'), findsOneWidget);
    t.testTextInput.updateEditingValue(const TextEditingValue(text: 'ni'));
    await t.pump();
    expect((c.page.nodes.single as BoxRecord).data!.decode(), 'ni');
  });

  testWidgets('an editor that never asks for the text leaves it in the box, once', (t) async {
    final c = await pump(t);
    t.testTextInput.updateEditingValue(const TextEditingValue(text: 'ab'));
    for (var i = 0; i < 8; i++) {
      await t.pump();
    }
    expect(t.testTextInput.hasAnyClients, isFalse);
    final box = c.page.nodes.single as BoxRecord;
    expect(box.data!.decode(), 'ab');
    expect(c.takeTypedText(box.id), isNull);
    c.undo();
    expect(c.page.nodes, isEmpty);
  });

  testWidgets('a canvas without a default module takes no typing, and its allowed types can change', (t) async {
    final c = CanvasController(
      NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)),
      ModuleRegistry()..register(_OtherModule()),
    );
    addTearDown(c.dispose);
    Future<void> show(Set<String> off) => t.pumpWidget(
      MaterialApp(home: Scaffold(body: PageCanvas(controller: c, disallowedTypes: off))),
    );
    await show(const {});
    t.state<PageCanvasState>(find.byType(PageCanvas)).typeToStart();
    await t.pump();
    expect(t.testTextInput.hasAnyClients, isFalse);
    c.disallowedTypes = const {'test.other'};
    await show(const {'test.other'});
    expect(t.takeException(), isNull);
    expect(c.page.nodes, isEmpty);
  });

  for (final (what, takes, readOnly, disallowed) in [
    ('a module that gives no data for typed text', false, false, <String>{}),
    ('a read-only page', true, true, <String>{}),
    ('a page that does not allow the type', true, false, {'test.text'}),
  ]) {
    testWidgets('$what takes no typing', (t) async {
      final c = await pump(t, takes: takes, readOnly: readOnly, disallowed: disallowed);
      expect(t.testTextInput.hasAnyClients, isFalse);
      expect(c.page.nodes, isEmpty);
    });
  }
}
