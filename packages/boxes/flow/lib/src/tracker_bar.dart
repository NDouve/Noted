// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'timeline_painter.dart';
import 'tracker_support.dart';

/// The height of the tracker bar's controls row.
const double flowTrackerBarHeight = 32;

/// The height of the checks strip under it.
const double flowTrackerStripHeight = 24;

/// The extra header height a tracker has: the controls row, and the strip
/// when there is anything to say in it.
double flowTrackerExtraHeight(FlowData data, {required bool strip}) =>
    data.isTracker ? flowTrackerBarHeight + (strip ? flowTrackerStripHeight : 0) : 0;

/// The tracker's row under the flow header: filter and sort by Type and
/// Priority, edit the selected item, the proposals count and the Review
/// button; under it the checks strip. Only a tracker has one. Everything
/// that changes the box is off while [offReason] is set, with the reason in
/// the strip and in each tooltip.
class FlowTrackerBar extends StatelessWidget {
  const FlowTrackerBar({
    super.key,
    required this.palette,
    required this.view,
    required this.onView,
    required this.checks,
    required this.offReason,
    required this.canEditItem,
    required this.onEditItem,
    required this.pending,
    required this.reviewOpen,
    required this.onReview,
    this.ordinary = false,
  });

  final FlowPalette palette;
  final FlowTrackerView view;
  final ValueChanged<FlowTrackerView> onView;
  final List<FlowTrackerCheck> checks;

  /// Why the tracker's controls are off, or null.
  final String? offReason;

  /// Exactly one item is selected.
  final bool canEditItem;
  final VoidCallback onEditItem;

  /// Proposals that wait for the user (open or out of date).
  final int pending;
  final bool reviewOpen;
  final VoidCallback onReview;

  /// An ordinary flow box with a proposal that makes it a tracker: only the
  /// proposals count and Review, no filter, sort or Edit item.
  final bool ordinary;

  /// Whether the strip under the controls shows anything.
  static bool hasStrip(List<FlowTrackerCheck> checks, String? offReason) => checks.isNotEmpty || offReason != null;

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(fontSize: 12, color: palette.text);
    final strip = hasStrip(checks, offReason);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: flowTrackerBarHeight,
          child: Row(
            children: [
              const SizedBox(width: 8),
              if (ordinary) const Spacer() else Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      _MenuChip<String>(
                        key: const ValueKey('flow-filter-type'),
                        label: view.type == null ? 'Type' : 'Type: ${flowTypeTitles[view.type]}',
                        tooltip: 'Show only one Type',
                        selected: view.type != null,
                        palette: palette,
                        current: view.type ?? '',
                        entries: [('', 'All types'), for (final e in flowTypeTitles.entries) (e.key, e.value)],
                        onPick: (v) => onView(view.withType(v.isEmpty ? null : v)),
                      ),
                      _MenuChip<String>(
                        key: const ValueKey('flow-filter-priority'),
                        label: view.priority == null ? 'Priority' : 'Priority: ${flowPriorityLabels[view.priority]}',
                        tooltip: 'Show only one Priority',
                        selected: view.priority != null,
                        palette: palette,
                        current: view.priority ?? '',
                        entries: [('', 'All priorities'), for (final e in flowPriorityTitles.entries) (e.key, e.value)],
                        onPick: (v) => onView(view.withPriority(v.isEmpty ? null : v)),
                      ),
                      _MenuChip<FlowTrackerSort>(
                        key: const ValueKey('flow-sort'),
                        label: switch (view.sort) {
                          FlowTrackerSort.stored => 'Sort',
                          FlowTrackerSort.type => 'Sort: Type',
                          FlowTrackerSort.priority => 'Sort: Priority',
                        },
                        tooltip: 'Sort the items under each parent',
                        selected: view.sort != FlowTrackerSort.stored,
                        palette: palette,
                        current: view.sort,
                        entries: const [
                          (FlowTrackerSort.stored, 'Stored order'),
                          (FlowTrackerSort.type, 'By Type'),
                          (FlowTrackerSort.priority, 'By Priority'),
                        ],
                        onPick: (v) => onView(view.withSort(v)),
                      ),
                      _Button(
                        key: const ValueKey('flow-edit-item'),
                        icon: Icons.edit_outlined,
                        label: 'Edit item',
                        tooltip: offReason ?? (canEditItem ? 'Edit the selected item: Type, Priority and more' : 'Select one item to edit its Type and Priority'),
                        palette: palette,
                        onTap: offReason == null && canEditItem ? onEditItem : null,
                      ),
                    ],
                  ),
                ),
              ),
              if (pending > 0)
                Padding(
                  padding: const EdgeInsets.only(right: 2),
                  child: _Button(
                    key: const ValueKey('flow-proposal-count'),
                    icon: Icons.inbox_outlined,
                    label: '$pending ${pending == 1 ? 'proposal' : 'proposals'}',
                    tooltip: 'Proposals wait for you in the Review panel',
                    palette: palette,
                    accent: true,
                    onTap: onReview,
                  ),
                ),
              _Button(
                key: const ValueKey('flow-review'),
                icon: Icons.fact_check_outlined,
                label: 'Review',
                tooltip: reviewOpen ? 'Close the Review panel' : 'Open the Review panel',
                palette: palette,
                selected: reviewOpen,
                onTap: onReview,
              ),
              const SizedBox(width: 4),
            ],
          ),
        ),
        if (strip)
          SizedBox(
            key: const ValueKey('flow-checks-strip'),
            height: flowTrackerStripHeight,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  const SizedBox(width: 8),
                  if (offReason != null)
                    Padding(
                      padding: const EdgeInsets.only(right: 12),
                      child: Text(offReason!, key: const ValueKey('flow-tracker-off'), style: style.copyWith(color: palette.warning, fontWeight: FontWeight.w600)),
                    ),
                  for (final (n, c) in checks.indexed)
                    Padding(
                      padding: const EdgeInsets.only(right: 12),
                      child: NotedTooltip(
                        message: c.message,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 260),
                          child: Text(c.message, key: ValueKey('flow-check-$n'), maxLines: 1, overflow: TextOverflow.ellipsis, style: style.copyWith(color: palette.mutedText)),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

class _Button extends StatelessWidget {
  const _Button({super.key, required this.icon, required this.label, required this.tooltip, required this.palette, this.onTap, this.selected = false, this.accent = false});

  final IconData icon;
  final String label;
  final String tooltip;
  final FlowPalette palette;
  final VoidCallback? onTap;
  final bool selected;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    final on = onTap != null;
    final color = !on ? palette.mutedText.withValues(alpha: 0.4) : (selected || accent ? palette.accent : palette.mutedText);
    return NotedTooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(6),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 16, color: color),
              const SizedBox(width: 4),
              Text(label, style: TextStyle(fontSize: 12, color: color, fontWeight: selected || accent ? FontWeight.w600 : null)),
            ],
          ),
        ),
      ),
    );
  }
}

class _MenuChip<T> extends StatelessWidget {
  const _MenuChip({
    super.key,
    required this.label,
    required this.tooltip,
    required this.selected,
    required this.palette,
    required this.current,
    required this.entries,
    required this.onPick,
  });

  final String label;
  final String tooltip;
  final bool selected;
  final FlowPalette palette;
  final T current;
  final List<(T, String)> entries;
  final ValueChanged<T> onPick;

  @override
  Widget build(BuildContext context) => TooltipAnchor(
    child: PopupMenuButton<T>(
      tooltip: tooltip,
      padding: EdgeInsets.zero,
      onSelected: onPick,
      itemBuilder: (_) => [
        for (final (v, text) in entries)
          NotedMenuItem<T>(key: ValueKey('${(key! as ValueKey<String>).value}-$v'), value: v, label: text, leading: MenuCheckMark(checked: v == current)),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(label, style: TextStyle(fontSize: 12, color: selected ? palette.accent : palette.mutedText, fontWeight: selected ? FontWeight.w600 : null)),
            Icon(Icons.arrow_drop_down, size: 16, color: palette.mutedText),
          ],
        ),
      ),
    ),
  );
}
