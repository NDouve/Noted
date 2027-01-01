// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_collection/noted_box_collection.dart';
import 'package:noted_box_collection/src/ui/cell_editor.dart';
import 'package:noted_box_collection/src/ui/collection_box_view.dart';
import 'package:noted_box_collection/src/ui/collection_editor.dart';
import 'package:noted_box_collection/src/ui/record_cards.dart';
import 'package:noted_box_collection/src/ui/record_table.dart';
import 'package:noted_box_collection/src/ui/table_selection.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'model_test_support.dart';

export 'package:noted_box_collection/src/ui/cell_editor.dart';
export 'package:noted_box_collection/src/ui/collection_box_view.dart';
export 'package:noted_box_collection/src/ui/collection_cell_view.dart';
export 'package:noted_box_collection/src/ui/collection_dialogs.dart';
export 'package:noted_box_collection/src/ui/collection_editor.dart';
export 'package:noted_box_collection/src/ui/collection_header.dart';
export 'package:noted_box_collection/src/ui/record_cards.dart';
export 'package:noted_box_collection/src/ui/record_table.dart';

/// The Collection codec, which counts what the page does with it.
final class CountingCodec extends BoxCodec<CollectionData> {
  static const CollectionCodec _codec = CollectionCodec();

  int encodes = 0, decodes = 0;

  @override
  String get typeId => _codec.typeId;
  @override
  int get dataVersion => _codec.dataVersion;
  @override
  BoxApiVersion get apiVersion => _codec.apiVersion;
  @override
  BoxSizing get sizing => _codec.sizing;
  @override
  CollectionData create() => _codec.create();
  @override
  CollectionData decode(Object? json, int storedVersion) {
    decodes++;
    return _codec.decode(json, storedVersion);
  }

  @override
  Object? encode(CollectionData data) {
    encodes++;
    return _codec.encode(data);
  }

  @override
  String snapshotText(CollectionData data) => _codec.snapshotText(data);
  @override
  bool isEmpty(CollectionData data) => _codec.isEmpty(data);
  @override
  AiExposure aiExposure(CollectionData data) => _codec.aiExposure(data);
}

/// Pages that can be linked, and what was opened of them.
final class FakeLinkHost implements NotedLinkHost {
  final List<String> opened = [];
  NotedLinkResult result = NotedLinkResult.opened;

  @override
  Future<NotedLinkResult> open(NotedLink link) async {
    opened.add(link.id);
    return result;
  }

  @override
  Future<List<LinkablePage>> pages() async => const [
    LinkablePage(pageA, ['Pages', 'Home']),
    LinkablePage(pageB, ['Pages', 'Garage']),
  ];

  @override
  Future<List<LinkableBox>> boxesOn(String pageId) async => const [];
}

/// The app's fonts, for the goldens and for what depends on the width of a text.
Future<void> loadFonts() async {
  final loader = FontLoader('Inter');
  for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
    final file = File('../../../app/assets/fonts/Inter/Inter-$weight.ttf');
    if (!file.existsSync()) return;
    loader.addFont(Future.value(ByteData.sublistView(file.readAsBytesSync())));
  }
  await loader.load();
  final icons = File(
    '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
  );
  await (FontLoader('MaterialIcons')..addFont(Future.value(ByteData.sublistView(icons.readAsBytesSync())))).load();
}

const Key outsideKey = ValueKey('outside');

/// A small box for most tests: text, number (W), checkbox and choice fields.
final CollectionData small = box(
  {
    'r1': {'text': 'Jigsaw', 'number': 650, 'checkbox': true, 'choice': 'saw'},
    'r2': {'text': 'Drill', 'number': 800, 'checkbox': false, 'choice': 'drill'},
    'r3': {'text': 'Lamp', 'number': 12, 'choice': 'lamp'},
  },
  fields: [
    for (final field in fieldsJson)
      if (const {'text', 'number', 'checkbox', 'choice'}.contains((field! as Map)['id'])) field,
  ],
);

/// A page with one Collection box and a text field beside the canvas.
final class CollectionWorld {
  CollectionWorld(
    this.t,
    CollectionData data, {
    Size size = const Size(900, 420),
    PickCollectionPage? pickPage,
    CollectionLimits limits = const CollectionLimits(),
  }) {
    module = CollectionModule(
      clock: () {
        clockReads++;
        return time;
      },
      codec: codec,
      limits: limits,
      pickPage: pickPage,
      openAddress: (address) async => opened.add(address),
    );
    final box = commitBox(createBox(codec, Bounds(20, 20, size.width, size.height)), codec, data);
    id = box.id;
    c = CanvasController(
      NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(box),
      ModuleRegistry()..register(module, isDefault: true),
    );
    addTearDown(c.dispose);
    addTearDown(() => notedLinkHost = null);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') clipboard = (call.arguments as Map)['text'] as String?;
      if (call.method == 'Clipboard.getData' && clipboard != null) return {'text': clipboard};
      return null;
    });
  }

  final WidgetTester t;
  final CountingCodec codec = CountingCodec();
  late final CollectionModule module;
  late final CanvasController c;
  late final String id;
  final GlobalKey<PageCanvasState> canvas = GlobalKey();
  String? clipboard;

  /// What the box takes for the time, and how often it looked.
  DateTime time = now;
  int clockReads = 0;

  /// The web addresses opened.
  final List<String> opened = [];

  Future<void> pump({
    Size window = const Size(1400, 900),
    Brightness brightness = Brightness.light,
    bool field = true,
    bool touch = false,
    double text = 1,
  }) async {
    t.view.physicalSize = window;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: notedThemeData(brightness, touch: touch),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(text)),
          child: child!,
        ),
        home: Scaffold(
          body: Column(
            children: [
              if (field) const SizedBox(height: 40, child: TextField(key: outsideKey)),
              Expanded(
                child: ListenableBuilder(
                  listenable: c,
                  builder: (_, _) => PageCanvas(
                    key: canvas,
                    controller: c,
                    disallowedTypes: c.disallowedTypes,
                    toolbar: contextualToolbarLayout,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await t.pump();
    await t.pump();
  }

  CollectionBoxViewState get state => t.state(find.byType(CollectionBoxView));
  CollectionEditor get editor => state.editor;
  RecordTableState get table => state.table;
  RecordCardsState get cards => state.cards;
  BoxRecord get record => c.page.node(id)! as BoxRecord;
  CollectionData get saved => const CollectionCodec().decode(record.data!.decode(), 1);
  CommandRegistry get commands => canvas.currentState!.commands;

  /// The saved value's text.
  String cell(String record, String field) => textAt(saved, record, field);

  List<String> get order => idsOf(saved);

  /// The active cell as `record.field`.
  String get active => '${editor.activeRecord}.${editor.activeField?.id}';

  TableSelection get selection => editor.selection;
  CollectionDraft? get draft => editor.draft;
  String? get notice => editor.notice?.text;

  Offset _global(Offset local) => (t.renderObject(find.byKey(recordTableKey)) as RenderBox).localToGlobal(local);

  /// The middle of a cell.
  Offset place(String record, String field) =>
      _global(table.window.cellRect(editor.rowOf(record), editor.columnOf(field)).center);

  /// The middle of a cell's checkbox.
  Offset check(String record, String field) =>
      _global(table.window.cellRect(editor.rowOf(record), editor.columnOf(field)).centerLeft + const Offset(14, 0));

  Offset heading(String field) {
    final w = table.window, at = editor.columnOf(field);
    return _global(Offset(w.x(at) + 20, w.sizes.row / 2));
  }

  /// The right border of a heading.
  Offset border(String field) {
    final w = table.window, at = editor.columnOf(field);
    return _global(Offset(w.x(at) + w.geometry.widthOf(at) - 1, w.sizes.row / 2));
  }

  Offset rowHeading(String record) =>
      _global(Offset(10, table.window.y(editor.rowOf(record)) + table.window.sizes.row / 2));

  int _pointer = 100;

  // With the time, so two clicks on a cell are a double click only when they are quick.
  Future<void> _press(Offset at, int buttons) async {
    final pointer = TestPointer(_pointer++, PointerDeviceKind.mouse, null, buttons);
    final time = Duration(microseconds: t.binding.clock.now().microsecondsSinceEpoch);
    await t.sendEventToBinding(pointer.down(at, timeStamp: time));
    await t.sendEventToBinding(pointer.up(timeStamp: time));
  }

  Future<void> clickAt(Offset at, {int buttons = kPrimaryButton}) async {
    await _press(at, buttons);
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
  }

  Future<void> click(String record, String field) => clickAt(place(record, field));

  Future<void> doubleClick(String record, String field) async {
    final at = place(record, field);
    await _press(at, kPrimaryButton);
    await t.pump(const Duration(milliseconds: 60));
    await _press(at, kPrimaryButton);
    await settle();
  }

  Future<void> drag(Offset from, Offset to) async {
    final g = await t.startGesture(from, kind: PointerDeviceKind.mouse);
    await t.pump();
    await g.moveTo(Offset.lerp(from, to, 0.5)!);
    await t.pump();
    await g.moveTo(to);
    await t.pump();
    await g.up();
    await t.pump(const Duration(milliseconds: 400));
  }

  Future<void> wheel(Offset at, Offset delta) async {
    final mouse = TestPointer(1, PointerDeviceKind.mouse)..hover(at);
    await t.sendEventToBinding(mouse.scroll(delta));
    await t.pump();
  }

  Future<void> settle() async {
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    await t.pump();
  }

  Future<void> key(
    LogicalKeyboardKey key, {
    bool shift = false,
    bool ctrl = false,
    bool alt = false,
    bool meta = false,
    String? character,
  }) async {
    final held = [
      if (meta) LogicalKeyboardKey.metaLeft,
      if (shift) LogicalKeyboardKey.shiftLeft,
      if (ctrl) LogicalKeyboardKey.controlLeft,
      if (alt) LogicalKeyboardKey.altLeft,
    ];
    for (final k in held) {
      await t.sendKeyDownEvent(k);
    }
    await t.sendKeyEvent(key, character: character);
    for (final k in held.reversed) {
      await t.sendKeyUpEvent(k);
    }
    await t.pump();
    await t.pump();
  }

  Future<void> enter() => key(LogicalKeyboardKey.enter);

  /// Begins a draft by typing, and leaves it open with [text].
  Future<void> type(String text) async {
    await key(LogicalKeyboardKey.keyA, character: text.isEmpty ? 'a' : text[0]);
    await retype(text);
  }

  /// Puts [text] in the open draft.
  Future<void> retype(String text) async {
    await t.enterText(find.byKey(collectionCellEditorKey), text);
    await t.pump();
  }

  String get draftText => t.widget<TextField>(find.byKey(collectionCellEditorKey)).controller!.text;

  Future<void> run(CollectionTool tool) async {
    commands[tool.id]!.run();
    await settle();
  }

  bool enabled(CollectionTool tool) => commands[tool.id]!.enabled;

  /// Opens the context menu with its key and chooses [label] with the arrows.
  Future<void> chooseByKeys(String label) async {
    await key(LogicalKeyboardKey.contextMenu);
    await settle();
    final at = find.descendant(of: find.byKey(const ValueKey('context-focus')), matching: find.text(label));
    for (var i = 0; at.evaluate().isEmpty; i++) {
      if (i == 60) fail('The menu has no "$label" that is on.');
      await key(LogicalKeyboardKey.arrowDown);
    }
    await enter();
    await settle();
  }

  /// Gives the page [data] for the box, as sync does.
  void outside(CollectionData data) => c.applyExternal(
    c.page.replaceNode(commitBox(record, const CollectionCodec(), data, device: 'other', at: 1900000000000)),
    save: false,
  );

  /// Runs an edit on the saved data on another device.
  void outsideEdit(CollectionOutcome Function(CollectionCommands c) change) => outside(changed(change(on(saved))).data);

  Future<void> leaveBox() async {
    await t.tap(find.byKey(outsideKey), kind: PointerDeviceKind.mouse);
    await t.pump();
    await t.pump();
  }
}
