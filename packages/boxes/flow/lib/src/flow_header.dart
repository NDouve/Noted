// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'timeline_painter.dart';
import 'tracker_support.dart';

/// The height of the header above the list and the timeline.
const double flowHeaderHeight = 36;

/// The header of a flow box: the status summary line, where tapping a count
/// shows only items of that status, the view switch and the timeline zoom.
class FlowHeader extends StatelessWidget {
  const FlowHeader({
    super.key,
    required this.data,
    required this.palette,
    required this.filter,
    required this.onFilter,
    required this.onZoom,
    this.onView,
    this.onLayout,
    this.onDirection,
    this.onArrange,
    this.arrangeBlocked,
    this.scope,
    this.scopeLinks = 0,
    this.onClearScope,
    this.total,
    this.tracker = false,
  });

  /// The data whose counts are summarised: the drill-down's subtree while
  /// one is shown (what the view shows, so a count filters what it counts).
  final FlowData data;

  /// The items in the whole box while [data] is a drill-down's subtree
  /// ("5 of 14 items"), else null.
  final int? total;

  /// A tracker: the Inbox, Triage, phases and briefs are not counted as items.
  final bool tracker;
  final FlowPalette palette;

  /// The status id shown alone, or null for all.
  final String? filter;

  /// Null where the box takes no input (the read view).
  final ValueChanged<String?>? onFilter;
  final ValueChanged<FlowZoom>? onZoom;
  final ValueChanged<FlowView>? onView;

  /// The Flowchart's layout mode toggle, its direction menu and Auto-arrange
  /// (shown on the Flowchart where the box takes input). [arrangeBlocked] is
  /// why Auto-arrange is off, or null.
  final ValueChanged<FlowLayoutMode>? onLayout;
  final ValueChanged<FlowDirection>? onDirection;
  final VoidCallback? onArrange;
  final String? arrangeBlocked;

  /// The title of the phase a drill-down shows, or null.
  final String? scope;

  /// The links with one end outside the drill-down (not drawn).
  final int scopeLinks;

  /// Ends the drill-down (the chip's ×); null in the read view.
  final VoidCallback? onClearScope;

  /// What the view switch calls each view.
  static String viewLabel(FlowView v) => switch (v) {
    FlowView.timeline => 'Timeline',
    FlowView.flowchart => 'Flowchart',
    FlowView.orgChart => 'Org chart',
    FlowView.roadmap => 'Roadmap',
  };

  /// The view switch's icon for each view.
  static IconData viewIcon(FlowView v) => switch (v) {
    FlowView.timeline => Icons.view_timeline_outlined,
    FlowView.flowchart => Icons.schema_outlined,
    FlowView.orgChart => Icons.account_tree_outlined,
    FlowView.roadmap => Icons.view_week_outlined,
  };

  @override
  Widget build(BuildContext context) {
    final counts = tracker ? _trackerCounts(data) : flowStatusCounts(data);
    final n = tracker ? trackerItemCount(data) : data.items.length;
    final style = TextStyle(fontSize: 12, color: palette.text);
    final ordered = [
      for (final s in data.statuses)
        if (s.done) s,
      for (final s in data.statuses)
        if (!s.done) s,
    ];
    final chips = <Widget>[
      for (final s in ordered)
        if (counts[s.id]! > 0)
          _Count(
            key: ValueKey('flow-count-${s.id}'),
            label: '${counts[s.id]} ${s.label.toLowerCase()}',
            color: palette.statusColor(data, s),
            selected: filter == s.id,
            style: style,
            onTap: onFilter == null ? null : () => onFilter!(filter == s.id ? null : s.id),
          ),
    ];
    return SizedBox(
      height: flowHeaderHeight,
      child: Row(
        children: [
          const SizedBox(width: 8),
          Text(
            '${total == null ? '$n' : '$n of $total'} ${(total ?? n) == 1 ? 'item' : 'items'}${chips.isEmpty ? '' : ':'}',
            style: style.copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  if (scope != null)
                    _ScopeChip(
                      key: const ValueKey('flow-scope'),
                      label: 'Phase: ${flowOneLine(scope!)}',
                      detail: scopeLinks == 0
                          ? null
                          : '$scopeLinks ${scopeLinks == 1 ? 'link' : 'links'} to other phases (not drawn)',
                      palette: palette,
                      onClear: onClearScope,
                    ),
                  ...chips,
                ],
              ),
            ),
          ),
          // The view switch as icons, each named by its label (a tooltip
          // where the box takes input), so the counts keep their room.
          for (final v in FlowView.values)
            _ViewButton(
              key: ValueKey('flow-view-${v.value}'),
              label: viewLabel(v),
              icon: viewIcon(v),
              selected: data.view == v,
              palette: palette,
              onTap: onView == null ? null : () => onView!(v),
            ),
          if (data.view == FlowView.flowchart && onLayout != null) ...[
            VerticalDivider(width: 9, indent: 8, endIndent: 8, color: palette.grid),
            _LayoutToggle(
              key: const ValueKey('flow-layout-toggle'),
              mode: data.layoutMode,
              palette: palette,
              onTap: () => onLayout!(data.layoutMode == FlowLayoutMode.auto ? FlowLayoutMode.manual : FlowLayoutMode.auto),
            ),
            _DirectionMenu(key: const ValueKey('flow-direction'), direction: data.direction, palette: palette, onPick: onDirection),
            NotedTooltip(
              message: arrangeBlocked ?? 'Auto-arrange',
              child: Semantics(
                label: arrangeBlocked ?? 'Auto-arrange',
                button: true,
                enabled: arrangeBlocked == null,
                child: GestureDetector(
                  key: const ValueKey('flow-arrange'),
                  onTap: arrangeBlocked == null ? onArrange : null,
                  behavior: HitTestBehavior.opaque,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                    child: Icon(
                      Icons.auto_fix_high_outlined,
                      size: 18,
                      color: arrangeBlocked == null ? palette.mutedText : palette.mutedText.withValues(alpha: 0.35),
                    ),
                  ),
                ),
              ),
            ),
          ],
          if (data.view == FlowView.timeline) ...[
            VerticalDivider(width: 9, indent: 8, endIndent: 8, color: palette.grid),
            for (final z in FlowZoom.values)
              _ZoomButton(
              key: ValueKey('flow-zoom-${z.value}'),
              label: switch (z) {
                FlowZoom.day => 'Day',
                FlowZoom.week => 'Week',
                FlowZoom.month => 'Month',
                FlowZoom.quarter => 'Quarter',
              },
              selected: data.zoom == z,
              palette: palette,
              onTap: onZoom == null ? null : () => onZoom!(z),
            ),
          ],
          const SizedBox(width: 4),
        ],
      ),
    );
  }
}

/// "Auto layout" or "Manual layout": a tap switches to the other.
class _LayoutToggle extends StatelessWidget {
  const _LayoutToggle({super.key, required this.mode, required this.palette, required this.onTap});

  final FlowLayoutMode mode;
  final FlowPalette palette;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final auto = mode == FlowLayoutMode.auto;
    return NotedTooltip(
      message: auto ? 'Noted places the items. Drag one to place them yourself.' : 'You place the items. Tap for automatic layout.',
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          child: Center(
            child: Text(
              auto ? 'Auto layout' : 'Manual layout',
              style: TextStyle(fontSize: 12, color: auto ? palette.accent : palette.mutedText, fontWeight: auto ? FontWeight.w600 : FontWeight.w400),
            ),
          ),
        ),
      ),
    );
  }
}

/// The Flowchart's direction: Auto, Left to right or Top down.
class _DirectionMenu extends StatelessWidget {
  const _DirectionMenu({super.key, required this.direction, required this.palette, required this.onPick});

  final FlowDirection direction;
  final FlowPalette palette;
  final ValueChanged<FlowDirection>? onPick;

  static String label(FlowDirection d) => switch (d) {
    FlowDirection.auto => 'Auto direction',
    FlowDirection.lr => 'Left to right',
    FlowDirection.tb => 'Top down',
  };

  @override
  Widget build(BuildContext context) => TooltipAnchor(
    child: PopupMenuButton<FlowDirection>(
      tooltip: 'Direction: ${label(direction)}',
      enabled: onPick != null,
      padding: EdgeInsets.zero,
      onSelected: onPick,
      itemBuilder: (_) => [
        for (final d in FlowDirection.values)
          NotedMenuItem<FlowDirection>(
            key: ValueKey('flow-direction-${d.value}'),
            value: d,
            label: label(d),
            leading: MenuCheckMark(checked: d == direction),
          ),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
        child: Icon(
          switch (direction) {
            FlowDirection.auto => Icons.compare_arrows,
            FlowDirection.lr => Icons.arrow_right_alt,
            FlowDirection.tb => Icons.south,
          },
          size: 18,
          color: palette.mutedText,
        ),
      ),
    ),
  );
}

class _Count extends StatelessWidget {
  const _Count({super.key, required this.label, required this.color, required this.selected, required this.style, this.onTap});

  final String label;
  final Color color;
  final bool selected;
  final TextStyle style;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 2),
    child: GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: selected ? color : Colors.transparent),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(width: 8, height: 8, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
            const SizedBox(width: 4),
            Text(label, style: style),
          ],
        ),
      ),
    ),
  );
}

class _ZoomButton extends StatelessWidget {
  const _ZoomButton({super.key, required this.label, required this.selected, required this.palette, this.onTap});

  final String label;
  final bool selected;
  final FlowPalette palette;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: onTap,
    behavior: HitTestBehavior.opaque,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          color: selected ? palette.accent : palette.mutedText,
          fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
        ),
      ),
    ),
  );
}

/// The drill-down chip: the phase name (its [detail] in a tooltip) and a
/// clear button a control high (`touch-target` wide on touch). The outline is
/// drawn inside the header's height, so the button's target is not clipped.
class _ScopeChip extends StatelessWidget {
  const _ScopeChip({super.key, required this.label, this.detail, required this.palette, this.onClear});

  final String label;
  final String? detail;
  final FlowPalette palette;
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) {
    Widget text = ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 160),
      child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: palette.text)),
    );
    if (detail != null) text = NotedTooltip(message: detail!, child: text);
    final m = NotedMetrics.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned.fill(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: palette.accent),
                ),
              ),
            ),
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(width: 8),
              text,
              if (onClear == null)
                const SizedBox(width: 8)
              else
                NotedTooltip(
                  message: 'Clear filter',
                  child: Semantics(
                    button: true,
                    label: 'Clear filter',
                    child: GestureDetector(
                      key: const ValueKey('flow-scope-clear'),
                      onTap: onClear,
                      behavior: HitTestBehavior.opaque,
                      child: SizedBox(
                        width: m.controlSize,
                        height: flowHeaderHeight,
                        child: Icon(Icons.close, size: 14, color: palette.mutedText),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ViewButton extends StatelessWidget {
  const _ViewButton({
    super.key,
    required this.label,
    required this.icon,
    required this.selected,
    required this.palette,
    this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final FlowPalette palette;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    Widget button = Semantics(
      label: label,
      button: onTap != null,
      selected: selected,
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
          child: Icon(icon, size: 18, color: selected ? palette.accent : palette.mutedText),
        ),
      ),
    );
    // The read view (also drawn offscreen for an export) has no tooltip.
    if (onTap != null) button = NotedTooltip(message: label, child: button);
    return button;
  }
}

/// The status colour as a dot, before a status's label in a menu.
class FlowStatusDot extends StatelessWidget {
  const FlowStatusDot(this.color, {super.key});

  final Color color;

  @override
  Widget build(BuildContext context) =>
      Container(width: 10, height: 10, decoration: BoxDecoration(color: color, shape: BoxShape.circle));
}

Map<String, int> _trackerCounts(FlowData data) {
  final counts = <String, int>{for (final s in data.statuses) s.id: 0};
  for (final i in data.items.where(trackerCountsAsItem)) {
    final s = data.statusOf(i);
    if (s != null) counts[s.id] = counts[s.id]! + 1;
  }
  return counts;
}
