// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:noted_canvas/noted_canvas.dart';

import '../../collection_model.dart';
import 'card_geometry.dart';
import 'collection_cell_view.dart';
import 'collection_editor.dart';
import 'record_actions.dart';
import 'table_selection.dart';
import 'taken_press.dart';

/// The key of the cards of a view.
const Key recordCardsKey = ValueKey('collection-cards');

/// What cards ask of their box.
abstract interface class CardActions implements RecordActions {
  /// Shows a record as a form, over the cards.
  void openRecord(String record);
}

/// The heights and widths of cards with [fields] fields under the name, for
/// the text size [scaler].
CardSizes cardSizes(int fields, {TextScaler scaler = TextScaler.noScaling, double target = 0}) {
  final name = scaler.scale(18) + 6, line = scaler.scale(18) + 4;
  return (
    least: collectionCardWidth * (scaler.scale(100) / 100).clamp(1, 1.5),
    // The border is 2 wide on the active card.
    card: math.max(target, 2 * (collectionCardPadding + 2) + name + fields * line).ceilToDouble(),
    line: math.max(target, scaler.scale(18) + 14).ceilToDouble(),
  );
}

/// How many fields the cards of a view with [shown] fields have under the name.
int cardFieldCount(int shown, {required bool isGrouped}) =>
    (shown - 1 - (isGrouped ? 1 : 0)).clamp(0, collectionCardFields);

/// The records of a view as cards, under the headings of their groups. Only the
/// ones that can be seen are built. A card can't be edited: it opens its record.
class RecordCards extends StatefulWidget {
  const RecordCards({
    super.key,
    required this.editor,
    required this.actions,
    required this.isEditing,
    required this.isActive,
    required this.grid,
  });

  final CollectionEditor editor;
  final CardActions actions;

  /// Whether the records can be changed here.
  final bool isEditing;

  /// Whether the box is worked in, so the active card shows.
  final bool isActive;

  /// The focus of the cards.
  final FocusNode grid;

  @override
  State<RecordCards> createState() => RecordCardsState();
}

class RecordCardsState extends State<RecordCards> {
  ScrollController? _scroll;
  late int _reveals;
  double _view = 0;
  String? _shown;

  /// How many cards were built, all boxes together, for the tests that count
  /// work.
  @visibleForTesting
  static int built = 0;

  CollectionEditor get _editor => widget.editor;

  // Where the cards are, worked out again when one of these changes.
  (List<String>, bool, double, CardSizes)? _madeFor;
  late CardGeometry _geometry;

  /// Where the cards are now.
  CardGeometry get geometry => _geometry;

  /// How many lines of cards fit.
  int get pageLines => _geometry.linesIn(_view);

  @override
  void dispose() {
    _scroll?.dispose();
    super.dispose();
  }

  void _lay(BuildContext context, BoxConstraints box) {
    final metrics = NotedMetrics.of(context);
    final groups = _editor.groups;
    final sizes = cardSizes(
      cardFieldCount(_editor.fields.length, isGrouped: groups != null),
      scaler: MediaQuery.textScalerOf(context),
      target: metrics.touch ? metrics.touchTarget : 0,
    );
    _view = box.maxHeight;
    // Every query makes a new list of records.
    final by = (_editor.records, widget.isEditing, box.maxWidth, sizes);
    if (by == _madeFor) return;
    _madeFor = by;
    _geometry = CardGeometry(
      groups: groups == null ? [_editor.records.length] : [for (final group in groups) group.records.length],
      hasHeadings: groups != null,
      width: box.maxWidth,
      sizes: sizes,
      isNoMatch: _editor.records.isEmpty && _editor.data.records.isNotEmpty,
      canAdd: widget.isEditing,
    );
  }

  ScrollController _controller(String view) {
    final row = _editor.selection.row;
    if (_scroll case final scroll? when view != _shown) {
      // Its list goes with this frame.
      WidgetsBinding.instance.addPostFrameCallback((_) => scroll.dispose());
      _scroll = null;
    }
    _shown = view;
    if (_scroll case final scroll?) {
      if (_reveals != _editor.reveals) {
        _reveals = _editor.reveals;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !scroll.hasClients) return;
          final to = _geometry.showing(_editor.selection.row, scroll.offset, _view);
          if (to != scroll.offset) scroll.jumpTo(to);
        });
      }
      return scroll;
    }
    _reveals = _editor.reveals;
    final start = _editor.scrolls[view]?.dy ?? 0;
    final made = ScrollController(
      initialScrollOffset: widget.isActive ? _geometry.showing(row, start, _view) : _geometry.clamp(start, _view),
    );
    made.addListener(() => _editor.scrolls[view] = Offset(0, made.offset));
    return _scroll = made;
  }

  // The context menu acts on the card under the pointer.
  void _onDown(PointerDownEvent event, String record) {
    if (!widget.isEditing || event.kind != PointerDeviceKind.mouse || event.buttons != kSecondaryMouseButton) return;
    if (!_editor.select(TableSelection(_editor.rowOf(record), 0), show: false)) return takePress(event);
    widget.grid.requestFocus();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      _lay(context, box);
      final view = _editor.view!;
      return Semantics(
        container: true,
        explicitChildNodes: true,
        label: 'Cards ${view.name}',
        child: BoxScrollScope(
          key: recordCardsKey,
          child: ListView.builder(
            // Each view has its own place.
            key: ValueKey(view.id),
            controller: _controller(view.id),
            scrollCacheExtent: const ScrollCacheExtent.pixels(0),
            padding: const EdgeInsets.symmetric(vertical: collectionCardGap),
            itemCount: _geometry.lines.length,
            itemExtentBuilder: (line, _) => line < _geometry.lines.length ? _geometry.extentOf(line) : null,
            itemBuilder: (context, line) => switch (_geometry.lines[line]) {
              GroupLine(:final group) => _heading(context, group),
              CardsLine(:final first, :final count) => _cards(context, first, count),
              NoMatchLine() => _note(context, 'No records match.'),
              AddLine() => _addRecord(context),
            },
          ),
        ),
      );
    },
  );

  Widget _heading(BuildContext context, int group) {
    final scheme = Theme.of(context).colorScheme, metrics = NotedMetrics.of(context);
    final type = NotedTypography.of(context);
    final (:choice, :records) = _editor.groups![group];
    final name = choice?.name ?? 'No value', count = records.length;
    return Semantics(
      container: true,
      header: true,
      label: '$name, ${count == 1 ? '1 record' : '$count records'}',
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: collectionCardGap),
        child: Row(
          key: ValueKey('collection-group-${choice?.id ?? ''}'),
          children: [
            Flexible(
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: type.bodyStrong.copyWith(color: choice == null ? scheme.onSurfaceVariant : scheme.onSurface),
              ),
            ),
            SizedBox(width: metrics.space2),
            Text('$count', style: type.small.copyWith(color: scheme.onSurfaceVariant)),
          ],
        ),
      ),
    );
  }

  Widget _note(BuildContext context, String text) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: collectionCardGap),
    child: Align(
      alignment: Alignment.centerLeft,
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: NotedTypography.of(context).small.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
      ),
    ),
  );

  Widget _addRecord(BuildContext context) => Semantics(
    container: true,
    button: true,
    label: 'Add record',
    onTap: widget.actions.addRecord,
    excludeSemantics: true,
    child: InkWell(
      key: const ValueKey('collection-add-record'),
      canRequestFocus: false,
      onTap: widget.actions.addRecord,
      child: Row(
        children: [
          const SizedBox(width: collectionCardGap),
          Icon(Icons.add_rounded, size: 16, color: Theme.of(context).colorScheme.onSurfaceVariant),
          Flexible(child: _note(context, 'Add record')),
        ],
      ),
    ),
  );

  Widget _cards(BuildContext context, int first, int count) => Padding(
    padding: const EdgeInsets.only(left: collectionCardGap, bottom: collectionCardGap),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var row = first; row < first + count; row++)
          Padding(
            key: ValueKey(_editor.records[row]),
            padding: const EdgeInsets.only(right: collectionCardGap),
            child: SizedBox(width: _geometry.cardWidth, child: _card(context, row)),
          ),
      ],
    ),
  );

  Widget _card(BuildContext context, int row) {
    built++;
    final scheme = Theme.of(context).colorScheme, metrics = NotedMetrics.of(context);
    final type = NotedTypography.of(context);
    final id = _editor.records[row], record = _editor.data.record(id)!;
    final (:title, :values) = cardContent(_editor, record);
    final isSelected = widget.isEditing && widget.isActive && row == _editor.selection.row;
    final lineHeight = MediaQuery.textScalerOf(context).scale(18) + 4;
    final style = collectionCellStyle(context);
    final (nameField, nameCell) = title;
    final hasName = nameCell is! BlankCell;
    void open() => widget.actions.openRecord(id);
    return Listener(
      onPointerDown: (event) => _onDown(event, id),
      child: Semantics(
        container: true,
        button: true,
        selected: isSelected,
        label: cardLabel(_editor, row),
        onTap: open,
        onTapHint: 'open',
        excludeSemantics: true,
        child: Material(
          color: scheme.surface,
          shape: RoundedRectangleBorder(
            borderRadius: metrics.borderMd,
            side: isSelected
                ? BorderSide(color: scheme.primary, width: 2)
                : BorderSide(color: NotedColors.of(context).outlineControl),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: ValueKey('collection-card-$id'),
            canRequestFocus: false,
            onTap: open,
            child: Padding(
              padding: const EdgeInsets.all(collectionCardPadding),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    height: lineHeight + 2,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: nameCell is TextCell || !hasName
                          ? Text(
                              hasName ? oneLineOf(nameCell.text) : unnamedRecord,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: type.bodyStrong.copyWith(
                                color: hasName ? scheme.onSurface : scheme.onSurfaceVariant,
                              ),
                            )
                          : Row(
                              children: [
                                Flexible(
                                  child: CollectionValue(field: nameField, cell: nameCell),
                                ),
                              ],
                            ),
                    ),
                  ),
                  for (final (field, cell) in values)
                    SizedBox(
                      height: lineHeight,
                      child: Row(
                        children: [
                          SizedBox(
                            width: (_geometry.cardWidth - 2 * collectionCardPadding) * 0.4,
                            // The heading may be cut.
                            child: Tooltip(
                              message: field.heading,
                              triggerMode: TooltipTriggerMode.manual,
                              child: Text(
                                field.heading,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: type.small.copyWith(color: scheme.onSurfaceVariant),
                              ),
                            ),
                          ),
                          SizedBox(width: metrics.space1),
                          Flexible(
                            child: DefaultTextStyle.merge(
                              style: style,
                              child: CollectionValue(field: field, cell: cell),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// What a card without a name says.
const String unnamedRecord = 'No name';

/// What the card of [record] shows: its name, then the first fields of the view
/// that have a value. A view that hides the name's field begins with the first
/// one it shows, and the heading of a group stands for the value it has.
({(CollectionField, CollectionCell) title, List<(CollectionField, CollectionCell)> values}) cardContent(
  CollectionEditor editor,
  CollectionRecord record,
) {
  final fields = editor.fields, grouped = editor.groups == null ? null : editor.view?.group;
  final name = editor.data.fields.first.id;
  final title = fields.firstWhere((at) => at.$1.id == name, orElse: () => fields.first).$1;
  final most = cardFieldCount(fields.length, isGrouped: grouped != null);
  final values = <(CollectionField, CollectionCell)>[];
  for (final (field, _) in fields) {
    if (values.length == most) break;
    if (field.id == title.id) continue;
    final cell = cellOf(field, record);
    // A text that isn't a choice is under "No value", so the card says it.
    if (cell is BlankCell || (field.id == grouped && cell is ChoicesCell)) continue;
    values.add((field, cell));
  }
  return (title: (title, cellOf(title, record)), values: values);
}

/// What a screen reader says of the card at [row].
String cardLabel(CollectionEditor editor, int row) {
  final (:title, :values) = cardContent(editor, editor.data.record(editor.records[row])!);
  final (field, cell) = title;
  return [
    cell is BlankCell ? unnamedRecord : valueLabel(field, cell),
    'record ${row + 1}',
    for (final (field, cell) in values) '${field.heading} ${valueLabel(field, cell)}',
  ].join(', ');
}
