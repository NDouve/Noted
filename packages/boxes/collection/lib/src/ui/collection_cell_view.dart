// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../collection_model.dart';

/// The icon of a field's type; also what its heading shows.
IconData fieldTypeIcon(CollectionFieldType? type) => switch (type) {
  CollectionFieldType.text => Icons.short_text_rounded,
  CollectionFieldType.longText => Icons.notes_rounded,
  CollectionFieldType.number => Icons.tag_rounded,
  CollectionFieldType.date => Icons.calendar_today_rounded,
  CollectionFieldType.checkbox => Icons.check_box_outlined,
  CollectionFieldType.choice => Icons.arrow_drop_down_circle_outlined,
  CollectionFieldType.choices => Icons.checklist_rounded,
  CollectionFieldType.url => Icons.link_rounded,
  CollectionFieldType.page => Icons.description_outlined,
  null => Icons.help_outline_rounded,
};

/// The space at the sides of a cell.
const double collectionCellPadding = 6;

/// The style of a cell's text.
TextStyle collectionCellStyle(BuildContext context) =>
    NotedTypography.of(context).numeric.copyWith(color: Theme.of(context).colorScheme.onSurface);

/// [text] on one line, for a cell. More of a long one can't be seen there, and
/// would be laid out.
String oneLineOf(String text) => (text.length > 300 ? text.substring(0, 300) : text).replaceAll(RegExp(r'[\r\n]+'), ' ');

/// What a cell shows, without its place. Forms and cards can show it too.
class CollectionValue extends StatelessWidget {
  const CollectionValue({super.key, required this.field, required this.cell, this.isWhole = false});

  final CollectionField field;
  final CollectionCell cell;

  /// Whether all of it shows, on as many lines as it takes, as in a form.
  final bool isWhole;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final metrics = NotedMetrics.of(context);
    final style = collectionCellStyle(context);
    Widget line(String text, {TextStyle? as, TextAlign? align}) => isWhole
        ? Text(text, style: as ?? style)
        : Text(oneLineOf(text), maxLines: 1, overflow: TextOverflow.ellipsis, style: as ?? style, textAlign: align);
    Widget marked(IconData icon, Color color, Widget child) => Row(
      crossAxisAlignment: isWhole ? CrossAxisAlignment.start : CrossAxisAlignment.center,
      children: [
        Padding(
          padding: EdgeInsets.only(top: isWhole ? 2 : 0),
          child: Icon(icon, size: 14, color: color),
        ),
        SizedBox(width: metrics.space1),
        Expanded(child: child),
      ],
    );
    return switch (cell) {
      BlankCell() when field.type == CollectionFieldType.checkbox => _check(context, isOn: false, isSet: false),
      BlankCell() => const SizedBox.shrink(),
      // The sign says that the text doesn't fit, not the colour alone.
      KeptCell(:final text) => marked(Icons.error_outline_rounded, scheme.error, line(text)),
      UnreadableCell() => line('?', as: style.copyWith(color: scheme.onSurfaceVariant)),
      NumberCell(:final text) => line(text, align: TextAlign.end),
      CheckboxCell(:final isOn) => _check(context, isOn: isOn, isSet: true),
      ChoicesCell(:final choices) when isWhole => Wrap(
        spacing: metrics.space1,
        runSpacing: metrics.space1,
        children: [for (final choice in choices) _Chip(choice.name, style: style)],
      ),
      ChoicesCell(:final choices) => ClipRect(
        child: OverflowBox(
          alignment: Alignment.centerLeft,
          minWidth: 0,
          maxWidth: double.infinity,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              // More than these don't fit in the widest column.
              for (final choice in choices.take(40)) ...[
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 240),
                  child: _Chip(choice.name, style: style),
                ),
                SizedBox(width: metrics.space1),
              ],
            ],
          ),
        ),
      ),
      PageCell(:final text) => marked(
        Icons.description_outlined,
        scheme.onSurfaceVariant,
        line(text, as: style.copyWith(color: scheme.primary)),
      ),
      TextCell(:final text) when field.type == CollectionFieldType.url => line(
        text,
        as: style.copyWith(color: scheme.primary, decoration: TextDecoration.underline),
      ),
      _ => line(cell.text),
    };
  }

  static Widget _check(BuildContext context, {required bool isOn, required bool isSet}) {
    final scheme = Theme.of(context).colorScheme;
    return Align(
      alignment: Alignment.centerLeft,
      child: Icon(
        isOn ? Icons.check_box_rounded : Icons.check_box_outline_blank_rounded,
        size: NotedMetrics.of(context).icon,
        color: isOn
            ? scheme.primary
            : isSet
            ? scheme.onSurfaceVariant
            // It can be turned on, so it isn't in the colour of what is off.
            : NotedColors.of(context).outlineControl,
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip(this.text, {required this.style});

  final String text;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), scheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        border: Border.all(color: scheme.outlineVariant),
        borderRadius: metrics.borderSm,
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: metrics.space1),
        child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: style),
      ),
    );
  }
}

/// What a screen reader says of a value.
String valueLabel(CollectionField field, CollectionCell cell) => switch (cell) {
  BlankCell() => field.type == CollectionFieldType.checkbox ? 'No' : 'Blank',
  KeptCell(:final text) => "${oneLineOf(text)}, doesn't fit the field",
  UnreadableCell() => 'From a newer version of Noted',
  _ => oneLineOf(cell.text),
};

/// One cell of a table.
class CollectionCellView extends StatelessWidget {
  const CollectionCellView({
    super.key,
    required this.field,
    required this.record,
    required this.row,
    required this.isActive,
    required this.hasOpen,
    this.onTap,
    this.tapHint,
  });

  final CollectionField field;
  final CollectionRecord record;

  /// Its record's place among the shown ones.
  final int row;
  final bool isActive;

  /// Whether it shows the button that opens its address or page.
  final bool hasOpen;

  /// What a screen reader's tap does, and what it is told of that; null for
  /// nothing.
  final VoidCallback? onTap;
  final String? tapHint;

  /// How many cells were built, all boxes together, for the tests that count
  /// work.
  @visibleForTesting
  static int built = 0;

  @override
  Widget build(BuildContext context) {
    built++;
    final scheme = Theme.of(context).colorScheme;
    final cell = cellOf(field, record);
    final line = BorderSide(color: scheme.outlineVariant);
    return Semantics(
      container: true,
      label: '${field.heading}, record ${row + 1}, ${valueLabel(field, cell)}',
      checked: cell is CheckboxCell ? cell.isOn : null,
      selected: isActive,
      onTap: onTap,
      onTapHint: onTap == null ? null : tapHint,
      excludeSemantics: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(right: line, bottom: line),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: collectionCellPadding),
          child: Row(
            children: [
              Expanded(
                child: CollectionValue(field: field, cell: cell),
              ),
              if (hasOpen) Icon(Icons.open_in_new_rounded, size: 14, color: scheme.primary),
            ],
          ),
        ),
      ),
    );
  }
}

/// The heading of a table's column: its type's icon, its name and unit, and
/// how the view sorts by it.
class CollectionHeadingView extends StatelessWidget {
  const CollectionHeadingView({
    super.key,
    required this.field,
    required this.isSelected,
    required this.sort,
    required this.menuWidth,
    required this.hasIcon,
    this.onSelect,
    this.onMenu,
  });

  final CollectionField field;
  final bool isSelected;
  final CollectionSort? sort;

  /// The width of the menu button; 0 for none.
  final double menuWidth;

  /// Whether there is room for the icon of the field's type.
  final bool hasIcon;
  final VoidCallback? onSelect;
  final VoidCallback? onMenu;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final type = NotedTypography.of(context);
    final color = isSelected ? scheme.primary : scheme.onSurfaceVariant;
    final sorted = sort;
    return Semantics(
      container: true,
      explicitChildNodes: true,
      header: true,
      selected: isSelected,
      label:
          '${field.heading}, ${field.type?.label ?? 'Unknown type'}'
          '${sorted == null
              ? ''
              : sorted.descending
              ? ', sorted descending'
              : ', sorted ascending'}',
      onTap: onSelect,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(
            right: BorderSide(color: scheme.outlineVariant),
            bottom: BorderSide(color: scheme.outlineVariant),
          ),
        ),
        child: Row(
          children: [
            const SizedBox(width: collectionCellPadding),
            Expanded(
              child: ExcludeSemantics(
                child: Row(
                  children: [
                    if (hasIcon) ...[Icon(fieldTypeIcon(field.type), size: 14, color: color), const SizedBox(width: 4)],
                    Flexible(
                      child: Text(
                        field.heading,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: type.small.copyWith(color: color, fontWeight: FontWeight.w600),
                      ),
                    ),
                    if (sorted != null)
                      Icon(
                        sorted.descending ? Icons.arrow_downward_rounded : Icons.arrow_upward_rounded,
                        size: 14,
                        color: color,
                      ),
                  ],
                ),
              ),
            ),
            if (menuWidth > 0)
              Semantics(
                container: true,
                button: true,
                label: '${field.name} menu',
                onTap: onMenu,
                child: SizedBox(
                  width: menuWidth,
                  child: Center(child: Icon(Icons.expand_more_rounded, size: 16, color: color)),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
