// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../collection_model.dart';
import 'cell_editor.dart';
import 'collection_cell_view.dart';
import 'collection_editor.dart';
import 'collection_tools.dart';
import 'record_actions.dart';
import 'table_selection.dart';
import 'taken_press.dart';

/// The key of a form.
const Key recordFormKey = ValueKey('collection-form');

/// What a form asks of its box.
abstract interface class FormActions implements RecordActions {
  /// Shows the record [step] places on.
  void goToRecord(int step);
  void deleteRecord();

  /// Goes back to the view the record was opened from.
  void closeRecord();
  void clearFilter();
  void clearSearch();
}

/// The active record as a form: a label over each shown field's value, and the
/// way to the other records. It is the look of a form view, and lies over
/// another view when a record is opened there. Only this record is built.
class RecordForm extends StatefulWidget {
  const RecordForm({
    super.key,
    required this.editor,
    required this.actions,
    required this.isEditing,
    required this.isActive,
    required this.isPicture,
    required this.grid,
    required this.cellField,
    required this.highlight,
    required this.canPickPage,
  });

  final CollectionEditor editor;
  final FormActions actions;

  /// Whether the record can be changed here.
  final bool isEditing;

  /// Whether the box is worked in, so the active field shows.
  final bool isActive;

  /// Drawn for an image: without buttons.
  final bool isPicture;

  /// The focus of the form, and that of the open editor.
  final FocusNode grid;
  final FocusNode cellField;

  /// The place in the list of choices that Enter takes.
  final ValueNotifier<int> highlight;
  final bool canPickPage;

  @override
  State<RecordForm> createState() => RecordFormState();
}

class RecordFormState extends State<RecordForm> {
  final ScrollController _scroll = ScrollController();

  // The open editor keeps its text and caret when its record goes and it moves
  // out of the fields.
  final GlobalKey _draftKey = GlobalKey();
  final Map<String, GlobalKey> _places = {};
  int? _reveals;

  /// How many fields were built, all boxes together, for the tests that count
  /// work.
  @visibleForTesting
  static int built = 0;

  CollectionEditor get _editor => widget.editor;
  FormActions get _actions => widget.actions;

  // The draft's cell is the one that shows, in its field.
  bool get _isDraftHere =>
      _editor.draft?.record == _editor.activeRecord && _editor.columnOf(_editor.draft?.field ?? '') >= 0;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _reveal() {
    if (_reveals == _editor.reveals) return;
    _reveals = _editor.reveals;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final at = mounted ? _places[_editor.activeField?.id]?.currentContext : null;
      if (at == null || !at.mounted) return;
      // The end first, so that a field higher than the form shows its start.
      Scrollable.ensureVisible(at, alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd);
      Scrollable.ensureVisible(at, alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart);
    });
  }

  // A click or a tap on a field's value.
  void _tap(CollectionField field, {bool onCheck = true}) {
    final record = _editor.activeRecord, column = _editor.columnOf(field.id);
    if (record == null || column < 0) return;
    if (!widget.isEditing) return _actions.openLink(record, field.id);
    final hadDraft = _editor.draft != null;
    // The write of the draft may stop here, or take another record's place.
    if (!_editor.select(TableSelection(_editor.selection.row, column))) return;
    widget.grid.requestFocus();
    if (_editor.activeRecord != record || _editor.activeField?.id != field.id) return;
    if (field.type == CollectionFieldType.checkbox && !onCheck) return;
    if (!hadDraft) return _actions.edit();
    // The open editor gives the keyboard back first.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _editor.draft != null) return;
      if (_editor.activeRecord == record && _editor.activeField?.id == field.id) _actions.edit();
    });
  }

  // The context menu acts on the field under the pointer.
  void _onDown(PointerDownEvent event, CollectionField field) {
    if (!widget.isEditing || event.kind != PointerDeviceKind.mouse || event.buttons != kSecondaryMouseButton) return;
    final column = _editor.columnOf(field.id);
    if (_isDraftHere && _editor.draft!.field == field.id) return;
    if (!_editor.select(TableSelection(_editor.selection.row, column))) return takePress(event);
    widget.grid.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    _reveal();
    final id = _editor.activeRecord, record = id == null ? null : _editor.data.record(id);
    final metrics = NotedMetrics.of(context);
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: 'Form ${_editor.view?.name ?? ''}',
      child: Column(
        key: recordFormKey,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _bar(context, record),
          if (_editor.draft != null && !_isDraftHere)
            Flexible(
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(metrics.space3, metrics.space2, metrics.space3, 0),
                child: _labelled(context, _editor.draftField!, _box(context, _draftEditor(context), isActive: true)),
              ),
            ),
          Expanded(
            child: record == null
                ? _empty(context)
                : BoxScrollScope(
                    child: SingleChildScrollView(
                      controller: _scroll,
                      padding: EdgeInsets.all(metrics.space3),
                      child: Align(
                        alignment: Alignment.topLeft,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 640),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              for (final (i, (field, _)) in _editor.fields.indexed) _field(context, record, field, i),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  // Bar ------------------------------------------------------------------------------

  Widget _bar(BuildContext context, CollectionRecord? record) {
    final scheme = Theme.of(context).colorScheme, metrics = NotedMetrics.of(context);
    final row = _editor.selection.row, count = _editor.records.length;
    final place = record == null ? 'No records' : '${row + 1} of $count';
    Widget button(String id, String label, IconData icon, VoidCallback? onTap, {String? keys, bool isError = false}) =>
        Tooltip(
          message: keys == null ? label : '$label ($keys)',
          excludeFromSemantics: true,
          child: Semantics(
            container: true,
            button: true,
            enabled: onTap != null,
            label: label,
            child: InkWell(
              key: ValueKey('collection-$id'),
              canRequestFocus: false,
              onTap: onTap,
              child: SizedBox.square(
                dimension: metrics.touch ? metrics.touchTarget : 28,
                child: Icon(
                  icon,
                  size: 16,
                  color: onTap == null ? NotedColors.of(context).textDisabled : scheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
        );
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: scheme.outlineVariant)),
      ),
      child: Row(
        children: [
          if (!widget.isPicture && _editor.isRecordOpen)
            button('close-record', 'Back to the view', Icons.arrow_back_rounded, _actions.closeRecord, keys: 'Esc'),
          if (!widget.isPicture)
            button(
              'previous-record',
              'Previous record',
              Icons.keyboard_arrow_up_rounded,
              record == null || row == 0 ? null : () => _actions.goToRecord(-1),
              keys: 'Page Up',
            ),
          Flexible(
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: metrics.space1, vertical: metrics.space1),
              child: Semantics(
                container: true,
                liveRegion: true,
                label: record == null ? place : 'Record $place',
                excludeSemantics: true,
                child: Text(
                  place,
                  key: const ValueKey('collection-place'),
                  style: NotedTypography.of(context).small.copyWith(color: scheme.onSurfaceVariant),
                ),
              ),
            ),
          ),
          if (!widget.isPicture)
            button(
              'next-record',
              'Next record',
              Icons.keyboard_arrow_down_rounded,
              record == null || row >= count - 1 ? null : () => _actions.goToRecord(1),
              keys: 'Page Down',
            ),
          if (widget.isEditing) ...[
            const Spacer(),
            button(
              'form-add-record',
              'Add record',
              Icons.add_rounded,
              _actions.addRecord,
              keys: CollectionTool.addRecord.keys,
            ),
            button(
              'delete-record',
              'Delete record',
              Icons.delete_outline_rounded,
              record == null ? null : _actions.deleteRecord,
            ),
          ],
        ],
      ),
    );
  }

  Widget _empty(BuildContext context) {
    final metrics = NotedMetrics.of(context);
    final hasFilter = _editor.view?.filter?.rules.isNotEmpty ?? false;
    return SingleChildScrollView(
      padding: EdgeInsets.all(metrics.space4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _editor.data.records.isEmpty ? 'No records yet.' : 'No records match.',
            style: NotedTypography.of(context).body,
          ),
          SizedBox(height: metrics.space3),
          Wrap(
            spacing: metrics.space2,
            runSpacing: metrics.space2,
            children: [
              if (widget.isEditing)
                OutlinedButton(
                  key: const ValueKey('collection-empty-add'),
                  onPressed: _actions.addRecord,
                  child: const Text('Add record'),
                ),
              if (widget.isEditing && hasFilter)
                OutlinedButton(
                  key: const ValueKey('collection-clear-filter'),
                  onPressed: _actions.clearFilter,
                  child: const Text('Clear filter'),
                ),
              if (_editor.search.isNotEmpty)
                OutlinedButton(
                  key: const ValueKey('collection-empty-clear-search'),
                  onPressed: _actions.clearSearch,
                  child: const Text('Clear search'),
                ),
            ],
          ),
        ],
      ),
    );
  }

  // Fields ---------------------------------------------------------------------------

  Widget _field(BuildContext context, CollectionRecord record, CollectionField field, int column) {
    built++;
    final cell = cellOf(field, record);
    final isActive = widget.isEditing && widget.isActive && column == _editor.selection.column;
    final isOpen = _isDraftHere && _editor.draft!.field == field.id;
    return KeyedSubtree(
      key: _places[field.id] ??= GlobalKey(),
      child: Listener(
        onPointerDown: (event) => _onDown(event, field),
        child: _labelled(
          context,
          field,
          isOpen
              ? _box(context, _draftEditor(context), isActive: true)
              : _value(context, record, field, cell, isActive: isActive),
          isActive: isActive,
        ),
      ),
    );
  }

  Widget _labelled(BuildContext context, CollectionField field, Widget child, {bool isActive = false}) {
    final scheme = Theme.of(context).colorScheme, metrics = NotedMetrics.of(context);
    final color = isActive ? scheme.primary : scheme.onSurfaceVariant;
    return Padding(
      padding: EdgeInsets.only(bottom: metrics.space3),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Its value's node says the name.
          ExcludeSemantics(
            child: Row(
              children: [
                Icon(fieldTypeIcon(field.type), size: 14, color: color),
                SizedBox(width: metrics.space1),
                Expanded(
                  child: Text(
                    field.heading,
                    style: NotedTypography.of(context).small.copyWith(color: color, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ),
          SizedBox(height: metrics.space1),
          child,
        ],
      ),
    );
  }

  Widget _box(BuildContext context, Widget child, {required bool isActive}) {
    final metrics = NotedMetrics.of(context), scheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: metrics.borderSm,
        border: Border.all(
          color: isActive
              ? scheme.primary
              : widget.isEditing
              ? NotedColors.of(context).outlineControl
              : scheme.outlineVariant,
          width: isActive ? 2 : 1,
        ),
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: metrics.touch ? metrics.touchTarget : 30),
        child: Padding(padding: const EdgeInsets.all(2), child: child),
      ),
    );
  }

  Widget _value(
    BuildContext context,
    CollectionRecord record,
    CollectionField field,
    CollectionCell cell, {
    required bool isActive,
  }) {
    final metrics = NotedMetrics.of(context);
    final canOpen = _actions.canOpenLink(record.id, field.id);
    final onTap = widget.isEditing || canOpen ? () => _tap(field) : null;
    final value = Semantics(
      container: true,
      label: '${field.heading}, ${valueLabel(field, cell)}',
      checked: cell is CheckboxCell ? cell.isOn : null,
      selected: isActive,
      onTap: onTap,
      onTapHint: onTap == null
          ? null
          : widget.isEditing
          ? 'edit'
          : 'open',
      excludeSemantics: true,
      child: MouseRegion(
        cursor: onTap == null
            ? MouseCursor.defer
            : widget.isEditing && field.type != CollectionFieldType.checkbox
            ? SystemMouseCursors.text
            : SystemMouseCursors.click,
        child: GestureDetector(
          key: ValueKey('collection-form-${field.id}'),
          behavior: HitTestBehavior.opaque,
          onTapUp: onTap == null
              ? null
              // Beside the checkbox a click only selects.
              : (details) => _tap(field, onCheck: details.localPosition.dx < math.max(28, metrics.touchTarget)),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: collectionCellPadding, vertical: 5),
            child: Align(
              alignment: Alignment.topLeft,
              heightFactor: 1,
              child: CollectionValue(field: field, cell: cell, isWhole: true),
            ),
          ),
        ),
      ),
    );
    return _box(
      context,
      canOpen && !widget.isPicture
          ? Row(
              children: [
                Expanded(child: value),
                Tooltip(
                  message: 'Open link',
                  child: InkWell(
                    key: ValueKey('collection-form-open-${field.id}'),
                    canRequestFocus: false,
                    onTap: () => _actions.openLink(record.id, field.id),
                    child: SizedBox.square(
                      dimension: metrics.touch ? metrics.touchTarget : 24,
                      child: Icon(Icons.open_in_new_rounded, size: 14, color: Theme.of(context).colorScheme.primary),
                    ),
                  ),
                ),
              ],
            )
          : value,
      isActive: isActive,
    );
  }

  // The open editor, with the choices under it.
  Widget _draftEditor(BuildContext context) {
    final field = _editor.draftField!;
    final input = CollectionValueEditor(
      field: field,
      text: _editor.text,
      focus: widget.cellField,
      readOnly: !widget.isEditing,
      isMultiline: field.type == CollectionFieldType.longText,
      onDone: _actions.draftDone,
      onPickDate: _actions.pickDate,
      onPickPage: widget.canPickPage ? _actions.pickPage : null,
    );
    final hasChoices = field.type?.hasChoices ?? false;
    return Column(
      key: _draftKey,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        input,
        if (hasChoices) ...[
          Divider(height: 1, thickness: 1, color: Theme.of(context).colorScheme.outlineVariant),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 220),
            child: ChoiceList(
              field: field,
              text: _editor.text,
              highlight: widget.highlight,
              chosen: _editor.draftChoices,
              onPick: _actions.pickChoice,
              onCreate: _actions.createChoice,
            ),
          ),
        ],
      ],
    );
  }
}
