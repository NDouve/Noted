// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_report/noted_box_report.dart';
import 'package:noted_box_report/src/slicer/slicer_module.dart';
import 'package:noted_box_report/src/slicer/slicer_view.dart';
import 'package:noted_box_sheet/noted_box_sheet.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'page_test_support.dart';

/// A Visual box that shows the sum of the last column of its result.
final class _ChartModule extends BoxModule<VisualData> {
  const _ChartModule();

  @override
  BoxCodec<VisualData> get codec => const VisualCodec();
  @override
  Widget buildEditor(BuildContext context, BoxContext<VisualData> box) => _Chart(box);
  @override
  Widget buildView(BuildContext context, BoxContext<VisualData> box) => _Chart(box);
}

class _Chart extends StatefulWidget {
  const _Chart(this.box);

  final BoxContext<VisualData> box;

  @override
  State<_Chart> createState() => _ChartState();
}

class _ChartState extends State<_Chart> {
  VisualReader? _reader;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final canvas = context.findAncestorStateOfType<PageCanvasState>()!.controller;
    _reader ??= VisualReader(PageReport.of(canvas.boxes))
      ..addListener(() => setState(() {}))
      ..show(widget.box.data, attachments: widget.box.attachments);
  }

  @override
  void didUpdateWidget(_Chart old) {
    super.didUpdateWidget(old);
    _reader!.show(widget.box.data, attachments: widget.box.attachments);
  }

  @override
  void dispose() {
    _reader?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Text(switch (_reader!.state) {
    VisualReady(:final result) =>
      'sum ${result.rows.fold<double>(0, (sum, row) => sum + ((row.last as double?) ?? 0)).toStringAsFixed(0)}',
    final state => state?.text ?? '',
  }, key: ValueKey('chart-${widget.box.boxId}'));
}

/// [box] at a place on the page.
BoxRecord placed(BoxRecord box, double x, double y, double width, double height) =>
    box.withBounds(Bounds(x, y, width, height));

/// A page on a real canvas with Sheet, Visual and Slicer boxes.
///
/// The Sheet `s` is at the left, the Visual `v` in the middle and the Slicer `f`
/// at the right; a test places others itself.
final class SlicerWorld {
  SlicerWorld(this.t, List<BoxRecord> boxes, {bool isReadOnly = false}) {
    final registry = ModuleRegistry()
      ..register(SheetModule(), isDefault: true)
      ..register(const _ChartModule())
      ..register(module);
    var page = NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0));
    for (final box in boxes) {
      page = page.insertNode(switch (box.id) {
        's' => placed(box, 20, 40, 300, 200),
        'v' => placed(box, 340, 40, 200, 100),
        'f' => placed(box, 580, 40, 220, 280),
        _ => box,
      });
    }
    c = CanvasController(page, registry, readOnly: isReadOnly);
    addTearDown(files.dispose);
    addTearDown(c.dispose);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async => null);
  }

  final WidgetTester t;
  final SlicerModule module = SlicerModule();
  final MemoryFiles files = MemoryFiles();
  late final CanvasController c;
  final GlobalKey<PageCanvasState> canvas = GlobalKey();

  Future<void> pump({
    Brightness brightness = Brightness.light,
    bool touch = false,
    double textScale = 1,
    Size window = const Size(1400, 900),
  }) async {
    t.view.physicalSize = window;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(RepaintBoundary(key: pictureKey, child: _app(brightness, touch, textScale)));
    await settle();
  }

  /// The whole window, for pictures.
  static const Key pictureKey = ValueKey('picture');

  Widget _app(Brightness brightness, bool touch, double textScale) => MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: notedThemeData(brightness, touch: touch),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
      child: child!,
    ),
    home: Scaffold(
      body: ListenableBuilder(
        listenable: c,
        builder: (_, _) =>
            PageCanvas(key: canvas, controller: c, disallowedTypes: c.disallowedTypes, attachments: files),
      ),
    ),
  );

  /// Lets the sources be read, the results calculated and the frames drawn.
  Future<void> settle() async {
    for (var i = 0; i < 8; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  Finder view([String id = 'f']) =>
      find.byWidgetPredicate((widget) => widget is SlicerBoxView && widget.box.boxId == id);

  Finder within(Finder finder, [String id = 'f']) => find.descendant(of: view(id), matching: finder);

  Finder text(String text, [String id = 'f']) => within(find.text(text), id);

  Finder key(String key, [String id = 'f']) => within(find.byKey(ValueKey(key)), id);

  Future<void> tap(Finder finder) async {
    await t.tap(finder);
    await settle();
  }

  /// Taps the value or the choice [label].
  Future<void> pick(String label, [String id = 'f']) => tap(text(label, id));

  Future<void> menu(String item, [String id = 'f']) async {
    await tap(key('slicer-menu', id));
    await tap(find.text(item));
  }

  Future<void> type(String field, String value, [String id = 'f']) async {
    await t.tap(key(field, id));
    await t.pump();
    await t.enterText(key(field, id), value);
    await t.pump();
  }

  Future<void> enter() async {
    await t.testTextInput.receiveAction(TextInputAction.done);
    await settle();
  }

  Future<void> press(LogicalKeyboardKey key) async {
    await t.sendKeyEvent(key);
    await settle();
  }

  Future<void> undo() async {
    c.undo();
    await settle();
  }

  /// What the Visual [id] shows.
  String chart([String id = 'v']) => t.widget<Text>(find.byKey(ValueKey('chart-$id'))).data!;

  SlicerData slicerData([String id = 'f']) => c.boxes[id]!.data! as SlicerData;

  /// The stored pick.
  Object? storedPick([String id = 'f']) => slicerData(id).json['pick'];

  String snapshot([String id = 'f']) => (c.page.node(id)! as BoxRecord).snapshotText;

  /// Every text on the screen and every semantics label of the Slicer [id].
  String shownText([String id = 'f']) {
    final texts = <String>[
      for (final widget in t.widgetList<Text>(within(find.byType(Text), id)))
        widget.data ?? widget.textSpan!.toPlainText(),
      for (final widget in t.widgetList<EditableText>(within(find.byType(EditableText), id))) widget.controller.text,
      for (final widget in t.widgetList<Semantics>(within(find.byType(Semantics), id))) widget.properties.label ?? '',
    ];
    return texts.join('\n');
  }

  /// Puts another record in the place of a box, as another device did.
  Future<void> replace(BoxRecord box) async {
    final old = c.page.node(box.id)!.bounds!;
    c.applyExternal(c.page.replaceNode(box.withBounds(old)));
    await settle();
  }

  Future<void> remove(String id) async {
    c.applyExternal(c.page.removeNode(id));
    await settle();
  }
}
