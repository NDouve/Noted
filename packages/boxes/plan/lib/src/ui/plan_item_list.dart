// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../plan_model.dart';
import '../model/plan_limits.dart' show groupedCount;
import 'active_plan.dart';
import 'plan_pins.dart';
import 'plan_summary.dart';

/// The key of the list of all items.
const Key planItemListKey = ValueKey('plan-items');

/// The key of the row of the entry at [place].
Key planItemRowKey(PlanPlace place) => ValueKey(('plan-item', place));

const Map<PlanList, String> _headings = {
  PlanList.walls: 'Walls',
  PlanList.openings: 'Doors and windows',
  PlanList.rooms: 'Rooms',
  PlanList.symbols: 'Symbols',
  PlanList.pins: 'Pins',
};

/// Every item of the plan, the ones the drawing hides too: what it is, its
/// size, and whether it is locked, hidden or needs repair. Only the rows in view
/// are made.
///
/// It is one stop for Tab. The arrows go from row to row, and Enter or Space
/// selects the row on the plan.
class PlanItemList extends StatefulWidget {
  const PlanItemList({super.key, required this.plan});

  final ActivePlan plan;

  /// How many rows were made, for the tests that count work.
  @visibleForTesting
  static int rowsMade = 0;

  @override
  State<PlanItemList> createState() => _PlanItemListState();
}

class _PlanItemListState extends State<PlanItemList> with PinPageTitles {
  final ScrollController _scroll = ScrollController();
  final FocusNode _focus = FocusNode(debugLabel: 'Plan items');
  PlanPlace? _cursor;
  double _extent = 1;
  PlanData? _titled;

  ActivePlan get _plan => widget.plan;

  @override
  void initState() {
    super.initState();
    _readTitles();
  }

  @override
  void didUpdateWidget(PlanItemList oldWidget) {
    super.didUpdateWidget(oldWidget);
    _readTitles();
  }

  // Once for each change of the plan, not for each row.
  void _readTitles() {
    final data = _plan.data;
    if (identical(data, _titled)) return;
    _titled = data;
    if (data.pins.isNotEmpty) readTitles();
  }

  @override
  void dispose() {
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  Iterable<PlanList> get _lists => PlanList.values.where((list) => _plan.data.itemsOf(list).isNotEmpty);

  /// How many rows there are, a heading for each list with something in it.
  int get _count => _lists.fold(0, (count, list) => count + 1 + _plan.data.itemsOf(list).length);

  /// What row [index] is; the index is -1 for a heading.
  PlanPlace _at(int index) {
    for (final list in _lists) {
      final length = _plan.data.itemsOf(list).length;
      if (index <= length) return (list: list, index: index - 1);
      index -= length + 1;
    }
    throw RangeError.index(index, this);
  }

  int _rowOf(PlanPlace place) {
    var row = 0;
    for (final list in _lists) {
      if (list == place.list) return row + 1 + place.index;
      row += 1 + _plan.data.itemsOf(list).length;
    }
    return row;
  }

  bool _isThere(PlanPlace place) => place.index < _plan.data.itemsOf(place.list).length;

  bool _isSelected(PlanPlace place) => switch (_plan.data.itemsOf(place.list)[place.index]) {
    UsableItem(:final id) => _plan.selection.selected.contains(id),
    UnusableItem() => _plan.selection.places.contains(place),
  };

  void _pick(PlanPlace place) {
    setState(() => _cursor = place);
    final keys = HardwareKeyboard.instance;
    final toggles = _plan.adds || keys.isShiftPressed || keys.isControlPressed || keys.isMetaPressed;
    switch (_plan.data.itemsOf(place.list)[place.index]) {
      case UsableItem(:final id):
        _plan.pick(id: id, toggles: toggles);
      case UnusableItem():
        _plan.pick(place: place, toggles: toggles);
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent || _count == 0) return KeyEventResult.ignored;
    final key = event.logicalKey, cursor = _cursor;
    final row = cursor != null && _isThere(cursor) ? _rowOf(cursor) : null;
    if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter || key == LogicalKeyboardKey.space) {
      if (event is KeyDownEvent && row != null) _pick(cursor!);
      return KeyEventResult.handled;
    }
    final last = _count - 1, page = _scroll.hasClients ? _scroll.position.viewportDimension ~/ _extent : 1;
    final int next;
    switch (key) {
      case LogicalKeyboardKey.arrowDown:
        next = (row ?? 0) + 1;
      case LogicalKeyboardKey.arrowUp:
        next = (row ?? 2) - 1;
      case LogicalKeyboardKey.pageDown:
        next = (row ?? 0) + page;
      case LogicalKeyboardKey.pageUp:
        next = (row ?? 0) - page;
      case LogicalKeyboardKey.home:
        next = 1;
      case LogicalKeyboardKey.end:
        next = last;
      default:
        return KeyEventResult.ignored;
    }
    final isBack = next < (row ?? 0);
    var to = next.clamp(1, last);
    // Past a heading.
    if (_at(to).index < 0) to += isBack ? -1 : 1;
    _go(_at(to), to);
    return KeyEventResult.handled;
  }

  void _go(PlanPlace place, int row) {
    if (place == _cursor) return;
    setState(() => _cursor = place);
    _plan.announce(_entry(place).words);
    if (!_scroll.hasClients) return;
    final position = _scroll.position, top = row * _extent;
    if (top < position.pixels + _extent) {
      position.jumpTo((top - _extent).clamp(0, position.maxScrollExtent));
    } else if (top + _extent > position.pixels + position.viewportDimension) {
      position.jumpTo((top + _extent - position.viewportDimension).clamp(0, position.maxScrollExtent));
    }
  }

  _Entry _entry(PlanPlace place) {
    final data = _plan.data, item = data.itemsOf(place.list)[place.index];
    final layer = layerOf(item, place.list);
    final state = layer == null ? null : data.layer(layer);
    return _Entry(
      title: [itemTitle(item, data), if (item is PlanPin) titleOf(item)].where((part) => part.isNotEmpty).join(', '),
      measure: itemMeasure(item, data),
      icon: switch (item) {
        PlanWall() => Icons.horizontal_rule_rounded,
        PlanOpening(:final kind) => kind == OpeningKind.door ? Icons.sensor_door_outlined : Icons.window_outlined,
        PlanRoom() => Icons.label_outline_rounded,
        PlanSymbol() => Icons.chair_outlined,
        PlanPin() => Icons.push_pin_outlined,
        UnusableItem() => Icons.help_outline_rounded,
      },
      isLocked: state?.locked ?? false,
      isHidden: !(state?.visible ?? true),
      needsRepair: item is! UsableItem || _plan.scene.repairs.contains(item.id),
    );
  }

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), type = NotedTypography.of(context);
    final line = MediaQuery.textScalerOf(context).scale(type.body.fontSize!) * type.body.height!;
    _extent = (line + 2 * metrics.space1).clamp(metrics.touch ? metrics.controlSize : metrics.rowSize, 200);
    final count = _count;
    if (count == 0) {
      return Padding(
        padding: EdgeInsets.all(metrics.space3),
        child: Text('Nothing is drawn yet.', style: type.small),
      );
    }
    return Focus(
      focusNode: _focus,
      onKeyEvent: _onKey,
      onFocusChange: (has) => setState(() {
        final cursor = _cursor;
        if (has && (cursor == null || !_isThere(cursor))) _cursor = _at(1);
      }),
      child: Semantics(
        container: true,
        label: 'Items of the plan',
        explicitChildNodes: true,
        child: Scrollbar(
          controller: _scroll,
          child: ListView.builder(
            key: planItemListKey,
            controller: _scroll,
            padding: EdgeInsets.zero,
            itemExtent: _extent,
            itemCount: count,
            itemBuilder: (context, index) {
              final place = _at(index);
              if (place.index < 0) {
                return _Heading('${_headings[place.list]} (${groupedCount(_plan.data.itemsOf(place.list).length)})');
              }
              PlanItemList.rowsMade++;
              return _Row(
                key: planItemRowKey(place),
                entry: _entry(place),
                isSelected: _isSelected(place),
                isCurrent: _focus.hasFocus && place == _cursor,
                onTap: () {
                  _focus.requestFocus();
                  _pick(place);
                },
              );
            },
          ),
        ),
      ),
    );
  }
}

/// What a row says.
final class _Entry {
  const _Entry({
    required this.title,
    required this.measure,
    required this.icon,
    required this.isLocked,
    required this.isHidden,
    required this.needsRepair,
  });

  final String title;
  final String? measure;
  final IconData icon;
  final bool isLocked;
  final bool isHidden;
  final bool needsRepair;

  String get words =>
      [title, ?measure, if (isLocked) 'locked', if (isHidden) 'hidden', if (needsRepair) 'needs repair'].join(', ');
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Container(
    alignment: AlignmentDirectional.centerStart,
    padding: EdgeInsets.symmetric(horizontal: NotedMetrics.of(context).space3),
    child: Semantics(
      header: true,
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: NotedTypography.of(context).small
            .copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant, fontWeight: FontWeight.w600),
      ),
    ),
  );
}

class _Row extends StatelessWidget {
  const _Row({super.key, required this.entry, required this.isSelected, required this.isCurrent, required this.onTap});

  final _Entry entry;
  final bool isSelected;
  final bool isCurrent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), colors = Theme.of(context).colorScheme;
    final type = NotedTypography.of(context);
    final muted = colors.onSurfaceVariant;
    final color = isSelected
        ? colors.primary
        : entry.isHidden
        ? muted
        : colors.onSurface;
    Widget sign(IconData icon, [Color? color]) => Padding(
      padding: EdgeInsetsDirectional.only(start: metrics.space1),
      child: Icon(icon, size: metrics.icon, color: color ?? muted),
    );
    return Semantics(
      container: true,
      button: true,
      selected: isSelected,
      label: entry.words,
      onTap: onTap,
      excludeSemantics: true,
      child: InkWell(
        // The list has the focus, not a row.
        canRequestFocus: false,
        onTap: onTap,
        child: Container(
          padding: EdgeInsets.symmetric(horizontal: metrics.space3),
          foregroundDecoration: isCurrent
              ? BoxDecoration(
                  border: Border.all(color: colors.primary, width: 2),
                  borderRadius: metrics.borderMd,
                )
              : null,
          color: isSelected ? colors.primaryContainer : null,
          child: Row(
            children: [
              Icon(entry.icon, size: metrics.icon, color: isSelected ? colors.primary : muted),
              SizedBox(width: metrics.space2),
              Expanded(
                child: Text(
                  entry.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: type.body.copyWith(color: color),
                ),
              ),
              if (entry.measure case final measure?) ...[
                SizedBox(width: metrics.space2),
                Text(measure, maxLines: 1, style: type.numeric.copyWith(color: isSelected ? colors.primary : muted)),
              ],
              if (entry.isLocked) sign(Icons.lock_outline_rounded),
              if (entry.isHidden) sign(Icons.visibility_off_outlined),
              if (entry.needsRepair) sign(Icons.warning_rounded, colors.error),
            ],
          ),
        ),
      ),
    );
  }
}
