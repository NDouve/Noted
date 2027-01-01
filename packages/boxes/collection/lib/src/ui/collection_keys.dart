// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

part of 'collection_box_view.dart';

/// The keys of the records, and of a draft that is typed in them.
extension _Keys on CollectionBoxViewState {
  void _go(int row, int column, {required bool extend}) {
    final to = _placeAt(row, column);
    _editor.select(extend ? _editor.selection.to(to.row, to.column) : to);
  }

  static final Map<LogicalKeyboardKey, (int, int)> _arrows = {
    LogicalKeyboardKey.arrowUp: (-1, 0),
    LogicalKeyboardKey.arrowDown: (1, 0),
    LogicalKeyboardKey.arrowLeft: (0, -1),
    LogicalKeyboardKey.arrowRight: (0, 1),
  };

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent || !widget.editable) return KeyEventResult.ignored;
    final keys = HardwareKeyboard.instance;
    if (_cellField.hasPrimaryFocus) return _draftKey(event, keys);
    // A new box's starting points are ordinary buttons.
    if (!_grid.hasPrimaryFocus || _editor.view == null) return KeyEventResult.ignored;
    // The search and a cell's field have the keyboard only some time after they
    // are asked for.
    if (_headerKey.currentState case final header? when header.isOpening) return header.earlyKey(event, keys);
    if (_editor.draft != null) return _earlyKey(event, keys);
    final command = isApple ? keys.isMetaPressed : keys.isControlPressed;
    final isDone = _editor.isForm
        ? _formKey(event.logicalKey, keys, command)
        : _editor.isCards
        ? _cardKey(event.logicalKey, keys, command)
        : _gridKey(event.logicalKey, keys, command);
    if (isDone || _anyKey(event.logicalKey, keys, command)) return KeyEventResult.handled;
    final typed = characterOf(event, keys);
    if (typed == null || !_canEdit) return KeyEventResult.ignored;
    if (_editor.isCards) {
      if (typed == ' ') edit();
      return KeyEventResult.handled;
    }
    final type = _editor.activeField?.type;
    if (typed == ' ' && type == CollectionFieldType.checkbox) {
      edit();
    } else if (_editor.isForm && type == CollectionFieldType.longText) {
      // All of it shows there, so typing goes on from its end.
      _beginDraft(typed: '${_editor.activeCell?.plainText ?? ''}$typed');
    } else {
      _beginDraft(typed: typed);
    }
    return KeyEventResult.handled;
  }

  // A key for the draft that the records still get: it does what it does in the
  // cell's field.
  KeyEventResult _earlyKey(KeyEvent event, HardwareKeyboard keys) {
    if (_draftKey(event, keys) == KeyEventResult.handled) return KeyEventResult.handled;
    return editEarly(_editor.text, event, keys) ? KeyEventResult.handled : KeyEventResult.ignored;
  }

  KeyEventResult _draftKey(KeyEvent event, HardwareKeyboard keys) {
    final text = _editor.text;
    // Enter and the arrows are the input method's while it composes.
    if (text.value.composing.isValid) return KeyEventResult.ignored;
    final key = event.logicalKey, shift = keys.isShiftPressed;
    final isPlain = !shift && !keys.isControlPressed && !keys.isMetaPressed && !keys.isAltPressed;
    final isMultiline = _editor.isForm && _editor.draftField?.type == CollectionFieldType.longText;
    switch (key) {
      // Open record's; it writes the draft first.
      case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter
          when !_editor.isForm && (isApple ? keys.isMetaPressed : keys.isControlPressed):
        run(CollectionTool.openRecord);
      case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter
          when keys.isAltPressed || (isMultiline && isPlain):
        final value = text.value;
        final at = value.selection.isValid ? value.selection : TextSelection.collapsed(offset: value.text.length);
        text.value = TextEditingValue(
          text: value.text.replaceRange(at.start, at.end, '\n'),
          selection: TextSelection.collapsed(offset: at.start + 1),
        );
      case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter:
        _goOn(shift ? -1 : 1, isTab: false);
      case LogicalKeyboardKey.tab:
        _goOn(shift ? -1 : 1, isTab: true);
      case LogicalKeyboardKey.escape:
        _editor.dropDraft();
        _grid.requestFocus();
      case LogicalKeyboardKey.f2:
        _editor.isTyping = false;
      case LogicalKeyboardKey.arrowUp || LogicalKeyboardKey.arrowDown when isPlain && _isChoosing:
        final field = _editor.data.field(_editor.draft!.field)!;
        final last = ChoiceOptions(field, text.text).length - 1;
        _highlight.value = (_highlight.value + (key == LogicalKeyboardKey.arrowDown ? 1 : -1)).clamp(
          math.min(0, last),
          math.max(-1, last),
        );
      case _ when _editor.isTyping && isPlain && _arrows.containsKey(key):
        final (rows, columns) = _arrows[key]!;
        _commitAndMove(rows, columns);
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  // A key of a form's fields.
  bool _formKey(LogicalKeyboardKey key, HardwareKeyboard keys, bool command) {
    final shift = keys.isShiftPressed, s = _editor.selection;
    if (keys.isAltPressed) return false;
    switch (key) {
      case LogicalKeyboardKey.arrowUp || LogicalKeyboardKey.arrowDown:
        _go(s.row, s.column + (key == LogicalKeyboardKey.arrowUp ? -1 : 1), extend: false);
      case LogicalKeyboardKey.arrowLeft || LogicalKeyboardKey.arrowRight:
        // Not the canvas's, which would move the box.
        break;
      case LogicalKeyboardKey.tab when !command:
        _go(s.row, s.column + (shift ? -1 : 1), extend: false);
      case LogicalKeyboardKey.home:
        _go(command ? 0 : s.row, 0, extend: false);
      case LogicalKeyboardKey.end:
        _go(command ? _editor.records.length : s.row, _editor.fields.length, extend: false);
      case LogicalKeyboardKey.pageUp when !command:
        goToRecord(-1);
      case LogicalKeyboardKey.pageDown when !command:
        goToRecord(1);
      case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter when !command:
        edit();
      case LogicalKeyboardKey.escape when _editor.isRecordOpen:
        _editor.closeRecord();
      default:
        return false;
    }
    return true;
  }

  // A key of a view's cards.
  bool _cardKey(LogicalKeyboardKey key, HardwareKeyboard keys, bool command) {
    final row = _editor.selection.row, cards = _cards.currentState;
    if (keys.isAltPressed) return false;
    void beside(int lines) => _go(cards?.geometry.beside(row, lines) ?? row, 0, extend: false);
    switch (key) {
      case LogicalKeyboardKey.arrowUp || LogicalKeyboardKey.arrowDown:
        beside(key == LogicalKeyboardKey.arrowUp ? -1 : 1);
      case LogicalKeyboardKey.arrowLeft || LogicalKeyboardKey.arrowRight:
        _go(row + (key == LogicalKeyboardKey.arrowLeft ? -1 : 1), 0, extend: false);
      case LogicalKeyboardKey.home:
        _go(0, 0, extend: false);
      case LogicalKeyboardKey.end:
        _go(_editor.records.length, 0, extend: false);
      case LogicalKeyboardKey.pageUp || LogicalKeyboardKey.pageDown when !command:
        beside((key == LogicalKeyboardKey.pageUp ? -1 : 1) * (cards?.pageLines ?? 1));
      case LogicalKeyboardKey.tab when !command:
        _go(row + (keys.isShiftPressed ? -1 : 1), 0, extend: false);
      case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter when !command:
        run(CollectionTool.openRecord);
      case LogicalKeyboardKey.delete when !command:
        run(CollectionTool.deleteRecords);
      case LogicalKeyboardKey.backspace when !command:
        // Too near to typing to delete a record.
        break;
      case LogicalKeyboardKey.keyA when command:
        // Not the canvas's, which would select the boxes.
        break;
      default:
        return false;
    }
    return true;
  }

  // A key of a table's cells.
  bool _gridKey(LogicalKeyboardKey key, HardwareKeyboard keys, bool command) {
    final shift = keys.isShiftPressed, s = _editor.selection;
    final records = _editor.records, fields = _editor.fields;
    // Where an extended selection goes on from.
    final row = shift ? s.toRow : s.row, column = shift ? s.toColumn : s.column;
    if (_arrows[key] case (final rows, final columns) when !keys.isAltPressed) {
      if (!command) {
        _go(row + rows, column + columns, extend: shift);
      } else {
        bool isFilled(int row, int column) =>
            cellOf(fields[column].$1, _editor.data.record(records[row])!) is! BlankCell;
        if (records.isEmpty || fields.isEmpty) return true;
        rows != 0
            ? _go(dataEdge(row, rows, records.length, (at) => isFilled(at, column)), column, extend: shift)
            : _go(row, dataEdge(column, columns, fields.length, (at) => isFilled(row, at)), extend: shift);
      }
      return true;
    }
    final page = _table.currentState?.pageRows ?? 1;
    switch (key) {
      case LogicalKeyboardKey.home:
        _go(command ? 0 : row, 0, extend: shift);
      case LogicalKeyboardKey.end:
        _go(command ? records.length : row, fields.length, extend: shift);
      case LogicalKeyboardKey.pageUp when !command:
        _go(row - page, column, extend: shift);
      case LogicalKeyboardKey.pageDown when !command:
        _go(row + page, column, extend: shift);
      case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter when !command:
        _go(s.row + (shift ? -1 : 1), s.column, extend: false);
      case LogicalKeyboardKey.tab when !command:
        _go(s.row, s.column + (shift ? -1 : 1), extend: false);
      case LogicalKeyboardKey.keyA when command && !shift:
        _editor.select(
          TableSelection.range(0, 0, math.max(0, records.length - 1), math.max(0, fields.length - 1)),
          show: false,
        );
      default:
        return false;
    }
    return true;
  }

  // A key that every kind of view has.
  bool _anyKey(LogicalKeyboardKey key, HardwareKeyboard keys, bool command) {
    final shift = keys.isShiftPressed;
    switch (key) {
      case LogicalKeyboardKey.arrowUp || LogicalKeyboardKey.arrowDown when keys.isAltPressed && !shift && !command:
        final tool = key == LogicalKeyboardKey.arrowUp ? CollectionTool.moveRecordUp : CollectionTool.moveRecordDown;
        if (reasonAgainst(tool) case final problem?) _editor.say(problem);
        run(tool);
      case LogicalKeyboardKey.pageUp when command:
        _showViewBeside(-1);
      case LogicalKeyboardKey.pageDown when command:
        _showViewBeside(1);
      case LogicalKeyboardKey.f2:
        edit();
      case LogicalKeyboardKey.delete || LogicalKeyboardKey.backspace when !command:
        run(CollectionTool.clearCells);
      case LogicalKeyboardKey.keyC when command && !shift:
        run(CollectionTool.copyCells);
      case LogicalKeyboardKey.keyX when command && !shift:
        run(CollectionTool.cut);
      case LogicalKeyboardKey.keyV when command && !shift:
        run(CollectionTool.paste);
      // The canvas leaves these to the box that has the keyboard.
      case LogicalKeyboardKey.keyZ when command:
        shift ? _canvas?.redo() : _canvas?.undo();
      case LogicalKeyboardKey.keyY when command && !shift:
        _canvas?.redo();
      default:
        return false;
    }
    return true;
  }

  void _showViewBeside(int step) {
    final views = _editor.data.shownViews;
    final at = views.indexWhere((view) => view.id == _editor.view?.id) + step;
    if (at >= 0 && at < views.length) _editor.showView(views[at].id);
  }
}
