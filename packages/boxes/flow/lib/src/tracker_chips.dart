// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart' show NotedTooltip;
import 'package:noted_core/noted_core.dart';

import 'timeline_painter.dart';
import 'tracker_support.dart';

const double _padX = 5;
const double _gap = 3;

TextPainter _chipText(String t, Color color, double size, [TextStyle? base]) => TextPainter(
  text: TextSpan(text: t, style: (base ?? const TextStyle()).copyWith(color: color, fontSize: size, fontWeight: FontWeight.w600)),
  textDirection: TextDirection.ltr,
  maxLines: 1,
)..layout();

/// The width [paintFlowChips] needs for [item] (0 when it has no chips), the
/// gap before them included.
double flowChipsWidth(FlowData data, FlowItem item, {double size = 10}) {
  final chips = flowChipsOf(data, item);
  if (chips.isEmpty) return 0;
  var w = 4.0;
  for (final (text, _) in chips) {
    w += _chipText(text, Colors.black, size).width + 2 * _padX + _gap;
  }
  return w;
}

/// Paints [item]'s Type and Priority chips ending at [right], centred on
/// [centreY]; returns the width used, as [flowChipsWidth] says. A P0 chip is
/// drawn in the warning colour; the text always says what it is, so colour
/// is never the only cue.
double paintFlowChips(Canvas canvas, FlowData data, FlowItem item, FlowPalette palette, {required double right, required double centreY, double size = 10, double alpha = 1}) {
  final chips = flowChipsOf(data, item);
  if (chips.isEmpty) return 0;
  var x = right;
  for (final (text, _) in chips.reversed) {
    final urgent = text == flowPriorityLabels['p0'];
    final color = (urgent ? palette.warning : palette.mutedText).withValues(alpha: alpha);
    final tp = _chipText(text, color, size);
    final w = tp.width + 2 * _padX;
    final r = Rect.fromLTWH(x - w, centreY - (tp.height + 2) / 2, w, tp.height + 2);
    canvas.drawRRect(RRect.fromRectAndRadius(r, const Radius.circular(8)), Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = (urgent ? palette.warning : palette.grid).withValues(alpha: alpha));
    tp.paint(canvas, Offset(r.left + _padX, r.top + 1));
    x -= w + _gap;
  }
  return right - x + 4;
}

/// The list's Type chip text: the narrow column has no room for "Flaky test"
/// or "Cleanup" beside a title (the tooltip and the editor give the full word).
const Map<String, String> flowTypeListLabels = {'Feature': 'Feat', 'Cleanup': 'Tidy', 'Flaky test': 'Flaky'};

/// The chips of [item] as widgets for the list: each one's [title] in a
/// tooltip, the text its own label. They keep their own size, and the title
/// comes first: [room] is the width the title and the chips share, at text
/// scale 1. Both chips show when the title keeps [flowTitleRoomForType] of it,
/// else the Priority alone when the title keeps [flowTitleRoomForPriority],
/// else none (the tooltip and the item editor still say). [room] null shows all.
List<Widget> flowChipWidgets(FlowData data, FlowItem item, FlowPalette palette, {double? room, TextStyle? base}) {
  var chips = flowChipsOf(data, item);
  if (room != null) {
    double width(List<(String, String)> cs) => cs.fold(0.0, (w, c) => w + _chipText(flowTypeListLabels[c.$1] ?? c.$1, Colors.black, flowListChipSize, base).width + 2 * 4 + 2 + 3);
    final priority = chips.where((c) => c.$1 == flowPriorityLabels[item.priority]).toList();
    final hasType = chips.length > priority.length;
    if (room - width(chips) < (hasType ? flowTitleRoomForType : flowTitleRoomForPriority)) {
      chips = priority.isNotEmpty && room - width(priority) >= flowTitleRoomForPriority ? priority : const [];
    }
  }
  return [
    for (final (text, title) in chips)
      Padding(
        padding: const EdgeInsets.only(left: 3),
        child: NotedTooltip(
          message: title,
          child: Container(
            key: ValueKey('flow-chip-${item.id}-$text'),
            padding: const EdgeInsets.symmetric(horizontal: 4),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: text == flowPriorityLabels['p0'] ? palette.warning : palette.grid),
            ),
            child: Text(flowTypeListLabels[text] ?? text, style: TextStyle(fontSize: flowListChipSize, fontWeight: FontWeight.w600, color: text == flowPriorityLabels['p0'] ? palette.warning : palette.mutedText)),
          ),
        ),
      ),
  ];
}

/// The chips' text size in the list (never scaled down).
const double flowListChipSize = 9;

/// The width the title keeps (at text scale 1, scaled with the text) for the
/// Type chip to show next to it, and for the Priority chip.
const double flowTitleRoomForType = 36;
const double flowTitleRoomForPriority = 28;
