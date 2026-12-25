// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A page with one note on a real canvas, and a stand-in for the platform's
// text input that reads what the editor sends it late.

import 'dart:async';
import 'dart:convert';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

const _codec = NoteCodec();

/// The tests that need the desktop keys and gestures run as on Windows.
final TargetPlatformVariant onWindows = TargetPlatformVariant.only(TargetPlatform.windows);

Map<String, Object?> block(String type, {String? text, List<Object?>? children, Map<String, Object?>? data}) => {
  'type': type,
  'data': {
    if (text != null)
      'delta': [
        if (text.isNotEmpty) {'insert': text},
      ],
    ...?data,
  },
  'children': ?children,
};

/// A table block with [rows] of cell texts, not measured yet.
Map<String, Object?> tableBlock(List<List<String>> rows) => block(
  'table',
  data: {
    'colsLen': rows.first.length,
    'rowsLen': rows.length,
    'colDefaultWidth': 160.0,
    'rowDefaultHeight': 40.0,
    'colMinimumWidth': 40.0,
  },
  children: [
    for (var col = 0; col < rows.first.length; col++)
      for (var row = 0; row < rows.length; row++)
        block(
          'table/cell',
          data: {'colPosition': col, 'rowPosition': row},
          children: [block('paragraph', text: rows[row][col])],
        ),
  ],
);

/// A page with the note `n`, shown and driven.
class NotePage {
  NotePage(this.t);

  final WidgetTester t;
  late CanvasController c;

  Future<void> frames([int n = 6]) async {
    for (var i = 0; i < n; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> pumpLines(List<String> lines) => pump([for (final l in lines) block('paragraph', text: l)]);

  Future<void> pump(List<Object?> blocks, {bool snapshot = true}) async {
    t.view.physicalSize = const Size(1200, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final modules = ModuleRegistry()..register(const NoteModule(), alwaysOn: true, isDefault: true);
    final data = NoteData({
      'document': {'type': 'page', 'children': blocks},
    });
    c = CanvasController(
      NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(
        BoxRecord.create(
          id: 'n',
          typeId: NoteCodec.id,
          dataVersion: 1,
          bounds: Bounds(100, 100, 400, 40),
          data: RawJson.encode(_codec.encode(data)),
          snapshotText: _codec.snapshotText(data),
          rev: 'r',
        ),
      ),
      modules,
    );
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: noteLocalizationsDelegates,
        home: Scaffold(body: PageCanvas(controller: c)),
      ),
    );
    await t.pumpAndSettle();
  }

  /// The screen point at ([dx], [dy]) in the note.
  Offset at(double dx, double dy) {
    final b = c.page.node('n')!.bounds!;
    final canvas = t.state<PageCanvasState>(find.byType(PageCanvas));
    return canvas.view!.toScreen(Offset(b.x + dx, b.y + dy)) + const Offset(0, CommandToolbar.height);
  }

  EditorState get editor => t.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editorState;

  List<Node> get blocks => editor.document.root.children;

  /// Clicks into the note's first line, then puts the caret at [offset] in
  /// the block [path].
  Future<EditorState> edit([List<int> path = const [0], int offset = 0]) async {
    await t.tapAt(at(380, 14));
    await frames();
    expect(c.editingId, 'n');
    await caret(path, offset);
    return editor;
  }

  Future<void> caret(List<int> path, int offset) async {
    editor.selection = Selection.collapsed(Position(path: path, offset: offset));
    await frames();
  }

  Future<void> key(LogicalKeyboardKey k, {bool ctrl = false, bool shift = false}) async {
    if (ctrl) await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    if (shift) await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyEvent(k);
    if (shift) await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    if (ctrl) await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await frames();
  }

  /// Ctrl+V with [text] on the clipboard.
  Future<void> paste(String text) async {
    AppFlowyClipboard.mockSetData(AppFlowyClipboardData(text: text));
    addTearDown(() => AppFlowyClipboard.mockSetData(null));
    await key(LogicalKeyboardKey.keyV, ctrl: true);
  }

  /// Runs the command [id], as the toolbar does.
  Future<void> command(String id) async {
    unawaited(t.state<PageCanvasState>(find.byType(PageCanvas)).commands.invoke(id));
    await frames();
  }

  /// The note's text as saved, a line per block.
  String get text => (c.page.node('n')! as BoxRecord).snapshotText;

  /// The note's data as saved.
  String get stored => jsonEncode(_codec.encode(_codec.decode((c.page.node('n')! as BoxRecord).data!.decode(), 1)));
}

/// The platform's text input: its own copy of the line, changed by the keys
/// and by what the editor sends, which it reads only after [lag] more keys.
class LateEngine {
  LateEngine(this.t, {this.lag = 0, this.phone = false}) {
    _read = 0;
    _take();
    _readDue(all: true);
  }

  final WidgetTester t;
  int lag;

  /// Given another text for its composition, a phone's keyboard is done with it
  /// and starts a new one with the letters that come next.
  final bool phone;
  String _composed = '';
  String _done = '';

  TextEditingValue value = TextEditingValue.empty;
  late int _read;
  int _keys = 0;
  final List<(int due, TextEditingValue value)> _inbox = [];

  void _take() {
    final log = t.testTextInput.log;
    for (; _read < log.length; _read++) {
      if (log[_read].method != 'TextInput.setEditingState') continue;
      final json = (log[_read].arguments as Map).cast<String, dynamic>();
      _inbox.add((_keys + lag, TextEditingValue.fromJSON(json)));
    }
  }

  void _readDue({bool all = false}) {
    while (_inbox.isNotEmpty && (all || _inbox.first.$1 <= _keys)) {
      final next = _inbox.removeAt(0).$2;
      String composing(TextEditingValue v) => v.composing.isValid ? v.composing.textInside(v.text) : '';
      if (phone && composing(next) != composing(value)) {
        value = next.copyWith(composing: TextRange.empty);
        _done = _composed;
      } else {
        value = next;
      }
    }
  }

  Future<void> _sendValue() async {
    t.testTextInput.updateEditingValue(value);
    await t.idle();
    _take();
  }

  /// Types [text], a key per character; `\n` is Enter.
  Future<void> type(String text) async {
    for (final ch in text.split('')) {
      _readDue();
      _keys++;
      final s = value.selection;
      value = TextEditingValue(
        text: value.text.replaceRange(s.start, s.end, ch),
        selection: TextSelection.collapsed(offset: s.start + 1),
      );
      await _sendValue();
    }
  }

  /// Backspace as a phone's keyboard does it, in its own copy: at the start of a
  /// line it takes the space that is before every line.
  /// False if there is nothing before the caret for it to take.
  Future<bool> backspace() async {
    _readDue();
    _keys++;
    final s = value.selection;
    if (s.end == 0) return false;
    final from = s.isCollapsed ? s.start - 1 : s.start;
    value = TextEditingValue(
      text: value.text.replaceRange(from, s.end, ''),
      selection: TextSelection.collapsed(offset: from),
    );
    await _sendValue();
    return true;
  }

  /// The keyboard's own cursor keys.
  Future<void> moveCaret(int offset) async {
    _readDue();
    value = value.copyWith(selection: TextSelection.collapsed(offset: offset), composing: TextRange.empty);
    await _sendValue();
  }

  /// A key the editor handles itself: with nothing late, its answer is read.
  void read() {
    _take();
    if (lag == 0) _readDue(all: true);
  }

  /// A key the editor handles itself, for an engine that is behind: it also is
  /// one key nearer to reading.
  void pass() {
    _take();
    _keys++;
    _readDue(all: lag == 0);
  }

  /// Replaces the composition (or starts one at the caret) with [text]; it is
  /// over when [commit].
  Future<void> compose(String text, {bool commit = false}) async {
    _readDue();
    _keys++;
    final word = text;
    if (phone && text.startsWith(_done)) text = text.substring(_done.length);
    _composed = commit ? '' : word;
    if (commit) _done = '';
    final c = value.composing;
    final composing = c.isValid && !c.isCollapsed;
    // All of it was put in already: there is nothing left to do.
    if (text.isEmpty && !composing) return _sendValue();
    final range = composing ? c : value.selection;
    final end = range.start + text.length;
    value = TextEditingValue(
      text: value.text.replaceRange(range.start, range.end, text),
      selection: TextSelection.collapsed(offset: end),
      composing: commit || text.isEmpty ? TextRange.empty : TextRange(start: range.start, end: end),
    );
    await _sendValue();
  }

  /// Lets everything in flight arrive.
  Future<void> settle() async {
    await t.pump(const Duration(milliseconds: 50));
    _take();
    _readDue(all: true);
  }
}
