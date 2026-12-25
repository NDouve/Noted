// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../collection_model.dart';
import 'collection_cell_view.dart';

/// A dialog about a view or a field: a title, content that scrolls, a problem
/// under it, and buttons. It fits a phone and text at 200 %.
class CollectionDialog extends StatelessWidget {
  const CollectionDialog({
    super.key,
    required this.title,
    required this.slivers,
    required this.actions,
    this.problem,
  });

  final String title;

  /// The content, in slivers, so that a long list builds what shows.
  final List<Widget> slivers;
  final List<Widget> actions;

  /// Why nothing was changed, or null.
  final String? problem;

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), side = metrics.space4;
    return Dialog(
      insetPadding: EdgeInsets.all(metrics.space4),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(side, side, side, metrics.space3),
              child: Semantics(
                header: true,
                namesRoute: true,
                child: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: NotedTypography.of(context).boxTitle),
              ),
            ),
            Flexible(
              child: CustomScrollView(
                shrinkWrap: true,
                slivers: [
                  for (final sliver in slivers)
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(side, 0, side, metrics.space3),
                      sliver: sliver,
                    ),
                ],
              ),
            ),
            if (problem case final problem?)
              Padding(
                padding: EdgeInsets.symmetric(horizontal: side),
                child: DialogNote(problem, key: const ValueKey('collection-dialog-problem'), isProblem: true),
              ),
            Padding(
              padding: EdgeInsets.fromLTRB(side, metrics.space2, side, side),
              child: OverflowBar(
                alignment: MainAxisAlignment.end,
                overflowAlignment: OverflowBarAlignment.end,
                spacing: metrics.space2,
                overflowSpacing: metrics.space2,
                children: actions,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Builds a dialog again when the [listenable] box changes. The box can change
/// while the page is built, which is too late for that frame's dialog.
class BoxListener extends StatefulWidget {
  const BoxListener({super.key, required this.listenable, required this.builder});

  final Listenable listenable;
  final WidgetBuilder builder;

  @override
  State<BoxListener> createState() => _BoxListenerState();
}

class _BoxListenerState extends State<BoxListener> {
  @override
  void initState() {
    super.initState();
    widget.listenable.addListener(_changed);
  }

  @override
  void dispose() {
    widget.listenable.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (SchedulerBinding.instance.schedulerPhase != SchedulerPhase.persistentCallbacks) return setState(() {});
    SchedulerBinding.instance
      ..addPostFrameCallback((_) {
        if (mounted) setState(() {});
      })
      ..scheduleFrame();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context);
}

/// A line that says something about what is above it.
class DialogNote extends StatelessWidget {
  const DialogNote(this.text, {super.key, this.isProblem = false});

  final String text;
  final bool isProblem;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = isProblem ? scheme.error : scheme.onSurfaceVariant;
    return Semantics(
      liveRegion: true,
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: NotedMetrics.of(context).space1),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(isProblem ? Icons.error_outline_rounded : Icons.info_outline_rounded, size: 16, color: color),
            const SizedBox(width: 4),
            Expanded(
              child: Text(text, style: NotedTypography.of(context).small.copyWith(color: color)),
            ),
          ],
        ),
      ),
    );
  }
}

/// A list to pick one value from. It shows [value], whatever was picked.
class PickField<T extends Object> extends StatelessWidget {
  const PickField({
    super.key,
    required this.label,
    required this.value,
    required this.items,
    required this.onPicked,
    this.hint,
  });

  final String label;

  /// The value that shows; null for none of [items].
  final T? value;
  final List<({T value, String label, IconData? icon})> items;

  /// Null when nothing can be picked.
  final ValueChanged<T>? onPicked;

  /// What shows without a value.
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), body = NotedTypography.of(context).body;
    // The whole height of the field can be tapped.
    Widget row(String label, IconData? icon) => ConstrainedBox(
      constraints: BoxConstraints(minHeight: metrics.touch ? metrics.touchTarget : 32),
      child: Row(
        children: [
          if (icon != null) ...[Icon(icon, size: metrics.icon), SizedBox(width: metrics.space2)],
          Expanded(
            child: Text(label, style: body, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
        ],
      ),
    );
    return MergeSemantics(
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          enabled: onPicked != null,
          contentPadding: EdgeInsets.only(top: metrics.space2),
        ),
        // It turns nothing, and hides the baseline: an icon's or another font's
        // would move the line, and it can't be asked for while the items change.
        child: RotatedBox(
          quarterTurns: 0,
          child: DropdownButtonHideUnderline(
            child: DropdownButton<T>(
              value: value,
              // It takes a menu item's height also when it doesn't show.
              hint: hint == null || value != null ? null : row(hint!, null),
              disabledHint: value == null ? null : row(items.firstWhere((item) => item.value == value).label, null),
              isExpanded: true,
              itemHeight: null,
              items: [
                for (final item in items) DropdownMenuItem(value: item.value, child: row(item.label, item.icon)),
              ],
              selectedItemBuilder: (_) => [for (final item in items) row(item.label, item.icon)],
              onChanged: onPicked == null ? null : (picked) => picked == null ? null : onPicked!(picked),
            ),
          ),
        ),
      ),
    );
  }
}

/// The types a field can have, for a [PickField].
final List<({CollectionFieldType value, String label, IconData? icon})> fieldTypeItems = [
  for (final type in CollectionFieldType.values) (value: type, label: type.label, icon: fieldTypeIcon(type)),
];

/// One row of [OrderedRows].
final class OrderedRow {
  const OrderedRow({
    required this.id,
    required this.label,
    required this.onTap,
    this.icon,
    this.isOn,
    this.more = const [],
  });

  final String id;
  final String label;
  final IconData? icon;

  /// Whether its box is ticked; null for a row without one.
  final bool? isOn;

  /// Turns [isOn] over, or edits the row.
  final VoidCallback onTap;

  /// What its menu has besides the moves.
  final List<({String id, String label, IconData icon, bool isDestructive, VoidCallback run})> more;
}

/// A list whose rows move: by a drag of their handle, with Alt and the arrows,
/// from their menu, and by a screen reader's actions. A sliver.
class OrderedRows extends StatefulWidget {
  const OrderedRows({super.key, required this.rows, required this.onMove});

  final List<OrderedRow> rows;

  /// Moves the row [id] right before or after another.
  final void Function(String id, {String? before, String? after}) onMove;

  @override
  State<OrderedRows> createState() => _OrderedRowsState();
}

class _OrderedRowsState extends State<OrderedRows> {
  // A moved row is built again, and gets the keyboard back.
  final Map<String, FocusNode> _focus = {};

  @override
  void dispose() {
    for (final node in _focus.values) {
      node.dispose();
    }
    super.dispose();
  }

  void _move(int from, int to) {
    final rows = widget.rows;
    if (to < 0 || to >= rows.length || to == from) return;
    final id = rows[from].id;
    to < from ? widget.onMove(id, before: rows[to].id) : widget.onMove(id, after: rows[to].id);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && (_focus[id]?.context?.mounted ?? false)) _focus[id]!.requestFocus();
    });
  }

  @override
  Widget build(BuildContext context) => SliverReorderableList(
    itemCount: widget.rows.length,
    onReorderItem: _move,
    proxyDecorator: (child, _, _) => Material(color: NotedColors.of(context).surfaceHover, child: child),
    itemBuilder: (context, i) => KeyedSubtree(
      key: ValueKey(widget.rows[i].id),
      child: _row(context, widget.rows[i], i),
    ),
  );

  Widget _row(BuildContext context, OrderedRow row, int i) {
    final metrics = NotedMetrics.of(context), scheme = Theme.of(context).colorScheme;
    final body = NotedTypography.of(context).body, target = metrics.touch ? metrics.touchTarget : 28.0;
    final on = row.isOn;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowUp, alt: true): () => _move(i, i - 1),
        const SingleActivator(LogicalKeyboardKey.arrowDown, alt: true): () => _move(i, i + 1),
      },
      child: Material(
        type: MaterialType.transparency,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: math.max(metrics.rowSize, target)),
          child: Row(
            children: [
              Expanded(
                child: Semantics(
                  container: true,
                  button: on == null,
                  checked: on,
                  label: row.label,
                  excludeSemantics: true,
                  onTap: row.onTap,
                  child: InkWell(
                    key: ValueKey('collection-row-${row.id}'),
                    focusNode: _focus[row.id] ??= FocusNode(debugLabel: row.label),
                    borderRadius: metrics.borderMd,
                    onTap: row.onTap,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(minHeight: math.max(metrics.rowSize, target)),
                      child: Row(
                        children: [
                          SizedBox(width: metrics.space1),
                          if (on != null) ...[
                            Icon(
                              on ? Icons.check_box_rounded : Icons.check_box_outline_blank_rounded,
                              size: metrics.icon,
                              color: on ? scheme.primary : scheme.onSurfaceVariant,
                            ),
                            SizedBox(width: metrics.space2),
                          ],
                          if (row.icon != null) ...[
                            Icon(row.icon, size: 16, color: scheme.onSurfaceVariant),
                            SizedBox(width: metrics.space2),
                          ],
                          Expanded(
                            child: Text(row.label, style: body, maxLines: 2, overflow: TextOverflow.ellipsis),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              _menu(context, row, i, target),
              ReorderableDragStartListener(
                index: i,
                child: MouseRegion(
                  cursor: SystemMouseCursors.grab,
                  child: SizedBox(
                    key: ValueKey('collection-handle-${row.id}'),
                    width: target,
                    height: target,
                    child: Icon(Icons.drag_indicator_rounded, size: 16, color: scheme.onSurfaceVariant),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _menu(BuildContext context, OrderedRow row, int i, double target) => PopupMenuButton<VoidCallback>(
    key: ValueKey('collection-row-menu-${row.id}'),
    tooltip: 'Menu of "${row.label}"',
    padding: EdgeInsets.zero,
    style: IconButton.styleFrom(
      minimumSize: Size.square(target),
      maximumSize: Size.square(target),
      fixedSize: Size.square(target),
    ),
    icon: const Icon(Icons.more_vert_rounded, size: 16),
    onSelected: (run) => run(),
    itemBuilder: (_) => [
      for (final item in row.more.where((item) => !item.isDestructive))
        NotedMenuItem(value: item.run, label: item.label, icon: item.icon),
      NotedMenuItem(
        value: () => _move(i, i - 1),
        label: 'Move up',
        icon: Icons.arrow_upward_rounded,
        shortcut: 'Alt+Up',
        enabled: i > 0,
      ),
      NotedMenuItem(
        value: () => _move(i, i + 1),
        label: 'Move down',
        icon: Icons.arrow_downward_rounded,
        shortcut: 'Alt+Down',
        enabled: i < widget.rows.length - 1,
      ),
      for (final item in row.more.where((item) => item.isDestructive))
        NotedMenuItem(value: item.run, label: item.label, icon: item.icon, destructive: true),
    ],
  );
}
