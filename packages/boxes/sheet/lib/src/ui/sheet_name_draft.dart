// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

part of 'sheet_box_view.dart';

/// A typed name the host or sync closed the field of, that can't be used.
const String sheetNameKeptNotice = 'That name can\'t be used. Your text is in a new box below.';

/// What a box made to keep a text says when the box it was typed in has no view
/// to say it.
const String sheetKeptNotice = 'This text was kept: it couldn\'t go in its own box.';
const String sheetKeptGoneNotice = 'This text was kept: its box was deleted.';
const String sheetKeptNameNotice = 'This text was kept: that name can\'t be used.';

/// The name of a sheet while it is typed in its tab.
final class _SheetNameDraft {
  _SheetNameDraft(this._view);

  final SheetBoxViewState _view;

  /// The id of the sheet whose name is being changed.
  String? sheet;

  // The name the user last saw the sheet have, and the text typed for it.
  String _was = '';
  final TextEditingController text = TextEditingController();

  /// Whether the field is about to get the keyboard, so the grid's keys are
  /// its.
  bool coming = false;

  /// Whether sync or the host closed the field and that isn't drawn yet: the
  /// keys the user presses are for the name, so the cells don't get them.
  bool shut = false;

  // What a refused Enter said, until Escape.
  String? _refusal;

  // Which rename waits for the keyboard.
  int _renames = 0;

  /// The tap region of the grid, shared with the field.
  final Object region = Object();

  bool get _untouched => text.text == _was;

  void begin(String id) {
    if (!_view._canEdit) return;
    end();
    // The page can have another version that isn't shown yet: its name is the
    // one to change.
    catchUp();
    final now = _view._data.indexOf(id);
    if (now < 0) return;
    _view._showSheet(now);
    if (_view._draft != null) return;
    sheet = id;
    shut = false;
    _refusal = null;
    _take(_view._shownSheet.name);
    _view._canvas!.addEditorCommit(end, boxId: _view._id, beforeExternal: _beforeExternal);
    coming = true;
    _await(++_renames, 4);
    _view._update();
  }

  // The field shows [name], all of it selected unless the user moved the caret.
  void _take(String name, {bool all = true}) {
    _was = name;
    text.value = TextEditingValue(
      text: name,
      selection: TextSelection(baseOffset: all ? 0 : name.length, extentOffset: name.length),
    );
  }

  bool get _allSelected => text.selection.start == 0 && text.selection.end == text.text.length;

  // A field that hasn't got the keyboard after [frames] isn't going to.
  void _await(int rename, int frames) => _view._afterFrame(() {
    if (rename != _renames || !coming) return;
    frames > 1 ? _await(rename, frames - 1) : end();
  });

  /// As leaving the field does. Undo asks for it too.
  void end() => done(write: true);

  /// The typed name ends: it is written, or left with Escape. Returns false
  /// when it stays open: [entered] with Enter, and not taken.
  bool done({required bool write, bool entered = false}) {
    // A field that goes away with its box says so while the tree is locked.
    if (!_view.mounted || sheet == null) return true;
    if (!entered) {
      final change = _change;
      _close();
      if (write) {
        _view._write(change, oneCell: true);
      } else if (_refusal != null && _view._notice == _refusal) {
        _view._notice = null;
      }
    } else if (!_rename()) {
      _refusal = _view._notice;
      return false;
    }
    _left();
    return true;
  }

  // Writes the name while the field is open. False when it isn't taken.
  bool _rename() => switch (_view._write(_change, oneCell: true)) {
    null || SheetRefused() => false,
    SheetChanged() || SheetUnchanged() => true,
  };

  /// Writes the name as it is typed now to the sheet that has it.
  SheetOutcome Function(SheetCommands commands) get _change {
    final id = sheet!, was = _was, name = text.text;
    return (commands) => _renameIn(commands, id, was, name);
  }

  // Nothing when the sheet is gone or has the name, or when the field still has
  // the one it opened with: sync may have renamed the sheet since.
  static SheetOutcome _renameIn(SheetCommands commands, String id, String was, String name) {
    if (name == was) return const SheetUnchanged();
    final sheet = commands.data.indexOf(id);
    return sheet < 0 ? const SheetUnchanged() : commands.renameSheet(sheet, name);
  }

  void _close() {
    sheet = null;
    coming = false;
    _view._canvas?.removeEditorCommit(end);
  }

  // Closed: the grid gets the keyboard back.
  void _left() {
    _close();
    _view._update();
    if (_view._root.hasFocus) _view._grid.requestFocus();
  }

  // Not by the user.
  void _shutNow() {
    shut = true;
    _left();
  }

  // Sync and the host ------------------------------------------------------

  // The typed name goes in the page before a version without its sheet, or
  // with another name for it, replaces the box, and when the host closes the
  // field. Any other change leaves the field open.
  VoidCallback? _beforeExternal(BoxRecord current, BoxRecord? incoming) {
    final id = sheet;
    if (id == null) return null;
    if (incoming == null) return _force;
    if (_untouched) return null;
    final theirs = _view._live.read(incoming);
    // The box stays as sync brought it, and the text goes below it.
    if (theirs == null) return _aside;
    final at = theirs.indexOf(id);
    if (at < 0) return _force;
    final name = theirs.sheets[at].name;
    if (name == text.text) return null;
    final ours = _view._live.read(current);
    final was = ours == null ? -1 : ours.indexOf(id);
    return was >= 0 && ours!.sheets[was].name == name ? null : _force;
  }

  void _force() {
    if (sheet == null) return;
    if (!_untouched && !_rename()) _aside();
    if (sheet != null) _shutNow();
  }

  // The name can't be used: its text is kept, as it was typed, in a new box.
  void _aside() {
    if (sheet == null) return;
    if (text.text.isNotEmpty) {
      final kept = _view._keepBeside(_view._canvas!, _view._id, text.text);
      if (kept == null) return;
      _view._notice = sheetNameKeptNotice;
      // This view may go with its box: then the new box says it.
      final view = _view, module = view.widget.module, canvas = view._canvas!, id = view._id;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (!view.mounted) module.tell(kept, canvas.page.node(id) == null ? sheetKeptGoneNotice : sheetKeptNotice);
      });
    }
    _shutNow();
  }

  /// Shows what the page has for the box at once: after sync, a key can come
  /// before the next build.
  void catchUp() {
    final canvas = _view._canvas;
    if (canvas == null || _view._writing) return;
    final node = canvas.page.node(_view._id);
    if (node is! BoxRecord || identical(node.data, _view._live.own)) return;
    if (_view._live.check(canvas, _view._id, _view._data) != LiveState.changed) return;
    _view._load(_view._live.outside!);
    _view._update();
  }

  /// Follows the sheet in the data that shows now: a name nobody typed in
  /// takes the sheet's new one. One that sync gave the sheet too is done.
  void follow() {
    final id = sheet;
    if (id == null) return;
    final at = _view._data.indexOf(id);
    if (at < 0) {
      shut = true;
      return _close();
    }
    final name = _view._data.sheets[at].name;
    if (name == _was) return;
    if (_untouched) {
      _take(name, all: _allSelected);
    } else if (name == text.text && !_view._writing) {
      _shutNow();
    }
  }

  // Keys -------------------------------------------------------------------

  /// A key for the field that the grid still gets. Tab leaves the field, which
  /// writes the name.
  KeyEventResult key(KeyEvent event, HardwareKeyboard keys) {
    final key = event.logicalKey;
    // Enter and the arrows are the input method's while it composes.
    if (text.value.composing.isValid) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.escape) {
      done(write: false);
    } else if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter) {
      done(write: true, entered: true);
    } else if (key == LogicalKeyboardKey.tab) {
      end();
    } else {
      return _view._editEarly(text, event, keys);
    }
    return KeyEventResult.handled;
  }
}

/// The text of an open editor whose box can't take it.
extension _KeptText on SheetBoxViewState {
  // Writes a draft or a name whose view is gone.
  void _writeLeft(
    CanvasController canvas,
    String id,
    SheetData data,
    SheetOutcome Function(SheetCommands commands) change, {
    required String typed,
  }) {
    final now = switch (_live.check(canvas, id, data)) {
      LiveState.blocked => null,
      LiveState.changed => _live.outside!,
      LiveState.same => data,
    };
    final outcome = now == null ? null : change(SheetCommands(now));
    if (outcome case SheetChanged(:final data, :final undo)) {
      canvas.editBox(id, data, undo: undo);
    } else if ((outcome == null || outcome is SheetRefused) && typed.isNotEmpty) {
      // The box can't take it, or refuses the name.
      final notice = canvas.page.node(id) == null
          ? sheetKeptGoneNotice
          : outcome != null && _draft == null
          ? sheetKeptNameNotice
          : sheetKeptNotice;
      final kept = _keepBeside(canvas, id, typed, gone: widget.box.bounds.topLeft);
      if (kept != null) widget.module.tell(kept, notice);
    }
  }

  // Sync brought a box this version can't read, or not write, over the one with
  // the open text, or a sheet's typed name can't be used: that box stays as it
  // is, and the text goes to a new one below it. A text over a cell's limit
  // goes to several. A box that was deleted has it where it was, [gone].
  // Returns the id of the first, or null when none was made.
  String? _keepBeside(CanvasController canvas, String id, String typed, {Offset? gone}) {
    final codec = widget.module.codec, box = canvas.page.node(id);
    if (canvas.readOnly || canvas.disallowedTypes.contains(codec.typeId)) return null;
    if (!canvas.modules.codecs.isEnabled(codec.typeId)) return null;
    final Offset from;
    if (box is BoxRecord && !box.isSealed && box.typeId == codec.typeId) {
      from = Offset(box.bounds.x, box.bounds.bottom + 16);
    } else if (box == null && gone != null) {
      from = gone;
    } else {
      return null;
    }
    var y = from.dy;
    final added = <BoxRecord>[];
    for (final part in _cellTexts(typed)) {
      final data = SheetDraft.recovered(codec.create(), part);
      final place = Bounds(from.dx, y, newSheetBoxSize.width, newSheetBoxSize.height);
      added.add(
        BoxRecord.create(
          id: newId(),
          typeId: codec.typeId,
          dataVersion: codec.dataVersion,
          bounds: place,
          data: RawJson.encode(codec.encode(data)),
          snapshotText: codec.snapshotText(data),
          rev: newId(),
          device: canvas.deviceName,
        ),
      );
      y = place.bottom + 16;
    }
    // One box leaves Focus view as it is.
    added.length == 1 ? canvas.insertBox(added.single) : canvas.insertBoxes(added);
    return added.first.id;
  }

  // Says what this box was made for, if it was.
  void _takeNotice() {
    final notice = widget.module.told(_id);
    if (notice != null) _update(() => _notice = notice);
  }

  // [text] in parts a cell can hold, never cut between the halves of a
  // character.
  static final int _cellText = const SheetLimits().textLength;
  static Iterable<String> _cellTexts(String text) sync* {
    var from = 0;
    while (text.length - from > _cellText) {
      var to = from + _cellText;
      if (text.codeUnitAt(to - 1) & 0xFC00 == 0xD800) to--;
      yield text.substring(from, to);
      from = to;
    }
    yield text.substring(from);
  }
}
