// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

part of 'collection_box_view.dart';

/// Cut, copy and paste, and a new box made from copied rows.
extension _ClipboardActions on CollectionBoxViewState {
  // Whether the clipboard has [text] now.
  Future<bool> _copy(String text) async {
    try {
      await Clipboard.setData(ClipboardData(text: text));
    } on Exception {
      if (mounted) _editor.say('The clipboard didn\'t take the text. Try again.');
      return false;
    }
    return true;
  }

  // Clears the cells once the clipboard has them, if they are still what was
  // copied. Else they are only copied.
  Future<void> _cut(List<String> records, List<String> fields) async {
    final copied = copyValues(_editor.data, records, fields);
    // Paste wouldn't take it back.
    if (copied.length > widget.module.limits.encodedBytes) {
      return _editor.say('That is too much to cut at once. Select less.');
    }
    if (!await _copy(copied) || !mounted || !_canEdit) return;
    if (_editor.draft != null || copyValues(_editor.data, records, fields) != copied) {
      return _editor.say('The collection changed. Try again.');
    }
    _editor.write((commands) => commands.cut(records, fields));
  }

  // A copied text that no box holds is refused before it is parsed.
  bool _isTooLong(String text) {
    final limits = widget.module.limits;
    if (text.length <= limits.encodedBytes) return false;
    if (mounted) _editor.say(collectionRefusalMessage(CollectionRefusalReason.tooLarge, limits));
    return true;
  }

  Future<void> _paste() async {
    final s = _editor.selection, view = _editor.view!.id;
    final record = s.top < _editor.records.length ? _editor.records[s.top] : null;
    final field = _editor.fields[s.left].$1.id;
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    if (text == null || text.isEmpty || _isTooLong(text)) return;
    if (text.contains('noted:')) await _editor.loadTitles();
    if (!mounted || !_canEdit || _editor.draft != null || _editor.view?.id != view) return;
    final rows = parseTabbedText(text);
    // The rows and fields as they are when it is written.
    (List<String>, List<String>)? at() {
      final row = record == null ? 0 : _editor.rowOf(record), column = _editor.columnOf(field);
      if (row < 0 || column < 0) return null;
      final shown = _editor.records;
      return (
        shown.sublist(math.min(row, shown.length), math.min(row + rows.length, shown.length)),
        [for (final (each, _) in _editor.fields.skip(column)) each.id],
      );
    }

    var target = at();
    if (target == null) return;
    final extra = CollectionCommands.extraColumns(rows, target.$2);
    PasteColumns? more;
    if (extra > 0) {
      more = await _ask((context) => askExtraColumns(context, extra));
      if (more == null || !mounted || !_canEdit || _editor.draft != null || _editor.view?.id != view) return;
      target = at();
      if (target == null) {
        return _editor.say(collectionRefusalMessage(CollectionRefusalReason.gone, widget.module.limits));
      }
    }
    final (records, fields) = target;
    final outcome = _editor.write((commands) => commands.paste(rows, records: records, fields: fields, more: more));
    if (outcome case CollectionChanged(records: final ids) when ids.isNotEmpty) {
      final left = _editor.columnOf(field);
      final width = rows.fold(1, (most, row) => math.max(most, row.length));
      _selectRecords(ids, left: left, right: math.min(left + width, _editor.fields.length) - 1);
    }
  }

  // A form shows one record, so the copied text goes into an editor there, to be
  // seen before it is written, and never over records that don't show.
  Future<void> _pasteInField() async {
    final record = _editor.activeRecord, field = _editor.activeField?.id;
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    if (text == null || text.isEmpty || !mounted || !_canEdit || _isTooLong(text)) return;
    if (_editor.draft != null || _editor.activeRecord != record || _editor.activeField?.id != field) return;
    final rows = parseTabbedText(text);
    _beginDraft(
      typed: rows.length == 1 && rows.single.length == 1
          ? flowCsvUnguard(rows.single.single)
          : text.replaceFirst(RegExp(r'\r?\n$'), ''),
    );
  }

  Future<void> _startFromClipboard() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';
    if (!mounted || !_canEdit || _isTooLong(text)) return;
    const nothing = 'Copy rows first, from a spreadsheet or a table.';
    if (text.trim().isEmpty) return _editor.say(nothing);
    final builder = CollectionBuilder(limits: widget.module.limits, clock: widget.module.clock);
    parseTabbedText(text).every(builder.addRow);
    switch (builder.finish()) {
      case CollectionBuilt(:final data) when data.fields.isEmpty:
        _editor.say(nothing);
      case CollectionBuilt(:final data, :final notes):
        if (_start(data) && notes.isNotEmpty) _editor.say(notes.join(' '), isProblem: false, isOfWrite: true);
      case CollectionBuildRefused(:final message):
        _editor.say('The copied text $message${message.endsWith('.') ? '' : '.'}');
    }
  }
}
