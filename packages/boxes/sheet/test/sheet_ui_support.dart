// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_sheet/noted_box_sheet.dart';
import 'package:noted_box_sheet/src/ui/sheet_box_view.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'model_test_support.dart' show at;

export 'package:noted_box_sheet/src/ui/sheet_box_view.dart';

/// The Sheet codec, which counts what the page does with it.
final class CountingCodec extends BoxCodec<SheetData> {
  static const SheetCodec _codec = SheetCodec();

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
  SheetData create() => _codec.create();
  @override
  SheetData decode(Object? json, int storedVersion) {
    decodes++;
    return _codec.decode(json, storedVersion);
  }

  @override
  Object? encode(SheetData data) {
    encodes++;
    return _codec.encode(data);
  }

  @override
  String snapshotText(SheetData data) => _codec.snapshotText(data);
  @override
  bool isEmpty(SheetData data) => _codec.isEmpty(data);
  @override
  AiExposure aiExposure(SheetData data) => _codec.aiExposure(data);
}

const Key outsideKey = ValueKey('outside');

/// A page with one Sheet box, `s`, and a text field beside the canvas.
final class SheetWorld {
  SheetWorld(this.t, SheetData data, {Size size = const Size(640, 360), DateTime Function()? clock}) {
    module = SheetModule(clock: clock ?? () => DateTime(2024, 2, 29, 12), codec: codec);
    final box = commitBox(createBox(codec, Bounds(20, 20, size.width, size.height)), codec, data);
    id = box.id;
    c = CanvasController(
      NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(box),
      ModuleRegistry()..register(module, isDefault: true),
    );
    addTearDown(c.dispose);
    SheetClipboard.changeCount = () async => clipboardIsOurs ? clipboardChanges : null;
    addTearDown(() {
      SheetClipboard.changeCount = null;
      SheetClipboard.readHtml = () async => null;
    });
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        await clipboardWait?.future;
        if (clipboardFails) throw PlatformException(code: 'Clipboard error');
        if (!clipboardIgnores) {
          clipboard = (call.arguments as Map)['text'] as String?;
          clipboardChanges++;
          clipboardIsOurs = true;
        }
      }
      if (call.method == 'Clipboard.getData') {
        clipboardReads++;
        await clipboardReadWait?.future;
        if (clipboardReadFails) throw PlatformException(code: 'Clipboard error');
        return {'text': clipboard};
      }
      return null;
    });
  }

  final WidgetTester t;
  final CountingCodec codec = CountingCodec();
  late final SheetModule module;
  late final CanvasController c;

  /// The box the helpers are about; a test with two sets it to the other.
  late String id;
  final GlobalKey<PageCanvasState> canvas = GlobalKey();
  String? clipboard;

  /// How often it changed.
  int clipboardChanges = 0;

  /// False while another program owns it: Windows then gives no number.
  bool clipboardIsOurs = true;

  /// Whether a write to the clipboard fails, and what it waits for.
  bool clipboardFails = false;
  Completer<void>? clipboardWait;

  /// Whether a write says that it is done and isn't, as Flutter's on macOS.
  bool clipboardIgnores = false;

  /// What a read of the clipboard waits for, whether it fails, and how many
  /// there were.
  Completer<void>? clipboardReadWait;
  bool clipboardReadFails = false;
  int clipboardReads = 0;

  Future<void> pump({
    Size window = const Size(1400, 900),
    Brightness brightness = Brightness.light,
    bool field = true,
    bool touch = false,
    ToolbarArrangement toolbar = contextualToolbarLayout,
  }) async {
    t.view.physicalSize = window;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: notedThemeData(brightness, touch: touch),
        home: Scaffold(
          body: Column(
            children: [
              if (field) const SizedBox(height: 40, child: TextField(key: outsideKey)),
              Expanded(
                child: ListenableBuilder(
                  listenable: c,
                  builder: (_, _) =>
                      PageCanvas(key: canvas, controller: c, disallowedTypes: c.disallowedTypes, toolbar: toolbar),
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

  Finder get _view => find.byWidgetPredicate((widget) => widget is SheetBoxView && widget.box.boxId == id);
  Finder get grid => find.descendant(of: _view, matching: find.byKey(sheetGridKey));
  SheetBoxViewState get state => t.state(_view);
  BoxRecord get record => c.page.node(id)! as BoxRecord;
  SheetData get saved => const SheetCodec().decode(record.data!.decode(), 1);
  CommandRegistry get commands => canvas.currentState!.commands;

  /// The stored content of a cell, as `editTextOf` gives it.
  String cell(String name) => editTextOf(saved.cell(at(saved, name)));

  /// What the grid shows in a cell.
  String shown(String name) {
    final a = at(state.data, name);
    return ShownValues(state.data, state.calculator!.results).textAt(a.sheet, a.row, a.column);
  }

  /// The selection as a name such as `B2:C4`, the active cell first.
  String get selected {
    final s = state.selection;
    String name(int row, int column) => '${columnLetters(column)}${row + 1}';
    return s.isOne ? name(s.row, s.column) : '${name(s.row, s.column)}:${name(s.toRow, s.toColumn)}';
  }

  Offset _global(Offset local) => (t.renderObject(grid) as RenderBox).localToGlobal(local);

  Offset place(String name) {
    final a = at(state.data, name);
    return _global(state.window.rectOf(a.row, a.column, a.row, a.column).center);
  }

  Offset local(double x, double y) => _global(Offset(x, y));

  Future<void> clickAt(Offset at, {int buttons = kPrimaryButton}) async {
    await t.tapAt(at, kind: PointerDeviceKind.mouse, buttons: buttons);
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
  }

  Future<void> click(String name) => clickAt(place(name));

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

  Future<void> key(
    LogicalKeyboardKey key, {
    bool shift = false,
    bool ctrl = false,
    bool alt = false,
    String? character,
  }) async {
    final held = [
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

  /// Begins a draft by typing, and leaves it open with [text].
  Future<void> type(String text) async {
    await key(LogicalKeyboardKey.keyA, character: text.isEmpty ? 'a' : text[0]);
    await t.enterText(find.byKey(sheetCellEditorKey), text);
    await t.pump();
  }

  String get draftText => t.widget<TextField>(find.byKey(sheetCellEditorKey)).controller!.text;

  Future<void> run(String id) async {
    commands[id]!.run();
    await t.pump();
    await t.pump();
  }

  bool enabled(String id) => commands[id]!.enabled;

  /// Gives the page [data] for the box, as sync does.
  void outside(SheetData data) => c.applyExternal(
    c.page.replaceNode(commitBox(record, const SheetCodec(), data, device: 'other', at: 1900000000000)),
    save: false,
  );

  String get json => jsonEncode(record.data!.decode());
}

bool get hasNotice => find.byKey(sheetNoticeKey).evaluate().isNotEmpty;
