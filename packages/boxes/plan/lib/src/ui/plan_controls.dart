// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../plan_model.dart';
import '../model/json_value.dart' show cutText;
import '../model/plan_snapshot.dart' show controlCharacters;
import 'active_plan.dart';
import 'plan_frame.dart';
import 'plan_keys.dart';

/// The key of the field for a name, a label or a length.
const Key planTextKey = ValueKey('plan-text');

/// The key of the card with a notice.
const Key planNoticeKey = ValueKey('plan-notice');
const Key planNoticeActionKey = ValueKey('plan-notice-action');
const Key planNoticeCloseKey = ValueKey('plan-notice-close');

/// The open field, at the item it is for.
class PlanTextField extends StatelessWidget {
  const PlanTextField({super.key, required this.plan, required this.entry, required this.frame, required this.focus});

  static const double _width = 220;

  final ActivePlan plan;
  final PlanTextEntry entry;
  final PlanFrame frame;
  final FocusNode focus;

  PlanPoint get _place {
    final data = plan.data;
    return switch (entry.target) {
      NewRoomName(:final inside) => plan.scene.faceAt(inside)?.labelPoint ?? inside,
      RoomName(:final id) => data.analysis.faceOfRoom[id]?.labelPoint ?? _itemAt(data[id]),
      SymbolLabel(:final id) || WallLength(:final id) => _itemAt(data[id]),
      // In the panel.
      ItemNumber() || SelectionNumber() || ImageNumber() || ScaleLength() => const PlanPoint(0, 0),
    };
  }

  static PlanPoint _itemAt(PlanItem? item) => switch (item) {
    PlanRoom(:final at) || PlanSymbol(:final at) => at,
    PlanWall() => item.pointAt(item.length / 2),
    _ => const PlanPoint(0, 0),
  };

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), size = frame.viewport.size, look = frame.look;
    final width = math.min(_width, math.max(0.0, size.width - 16)), at = frame.viewport.toScreen(_place);
    final body = NotedTypography.of(context).body;
    final height = math.max(metrics.controlSize, look.scaler.scale(body.fontSize!) * body.height! + 2 * metrics.space2);
    return Positioned(
      left: (at.dx - width / 2).clamp(8.0, math.max(8.0, size.width - width - 8)),
      top: (at.dy - height / 2).clamp(8.0, math.max(8.0, size.height - height - 8)),
      width: width,
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: _onKey,
        child: _Floating(
          radius: metrics.borderMd,
          child: TextField(
            key: planTextKey,
            controller: entry.controller,
            focusNode: focus,
            // What was typed before it had the keyboard stays unselected.
            selectAllOnFocus: false,
            inputFormatters: [PlanTypedInTurn(() => entry.waiting), const PlanOneLine()],
            textInputAction: TextInputAction.done,
            style: NotedTypography.of(context).body,
            decoration: planFieldDecoration(context).copyWith(
              hintText: entry.label,
              // For assistive technology when a text hides the hint.
              semanticCounterText: '',
            ),
            // A press on the plan ends it when it is no pinch.
            onTapOutside: (_) {},
            onEditingComplete: () => entry.waiting == null ? plan.commitText() : entry.waiting!.submit(plan.commitText),
          ),
        ),
      ),
    );
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    if (key != LogicalKeyboardKey.escape && key != LogicalKeyboardKey.tab) return KeyEventResult.ignored;
    // It ends or changes what an input method composes, and nothing else.
    final value = entry.controller.value;
    if (value.isComposingRangeValid && !value.composing.isCollapsed) return KeyEventResult.skipRemainingHandlers;
    if (event is KeyDownEvent) key == LogicalKeyboardKey.escape ? plan.escape() : plan.commitText();
    return KeyEventResult.handled;
  }
}

/// How a field of the plan looks, over the drawing and in the details panel.
InputDecoration planFieldDecoration(BuildContext context, {bool isProblem = false}) {
  final metrics = NotedMetrics.of(context), scheme = Theme.of(context).colorScheme;
  final style = NotedTypography.of(context).body;
  OutlineInputBorder border(Color color, [double width = 1]) => OutlineInputBorder(
    borderRadius: metrics.borderMd,
    borderSide: BorderSide(color: color, width: width),
  );
  return InputDecoration(
    isDense: true,
    contentPadding: EdgeInsets.symmetric(
      horizontal: metrics.space2,
      vertical: (metrics.controlSize - style.fontSize! * style.height!) / 2,
    ),
    enabledBorder: border(isProblem ? scheme.error : NotedColors.of(context).outlineControl),
    focusedBorder: border(isProblem ? scheme.error : scheme.primary, 2),
  );
}

/// A backplate for a field, which has its own outline.
class _Floating extends StatelessWidget {
  const _Floating({required this.radius, required this.child});

  final BorderRadius radius;
  final Widget child;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surface,
      borderRadius: radius,
      boxShadow: NotedMetrics.of(context).shadowPopover,
    ),
    child: Material(type: MaterialType.transparency, child: child),
  );
}

/// Something that floats over the plan.
class PlanPopover extends StatelessWidget {
  const PlanPopover({super.key, required this.child, this.outline});

  final Widget child;
  final Color? outline;

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), colors = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border.all(color: outline ?? colors.outline),
        borderRadius: metrics.borderLg,
        boxShadow: metrics.shadowPopover,
      ),
      child: Material(type: MaterialType.transparency, child: child),
    );
  }
}

/// Keeps a text on one line and as short as the plan's data allows.
final class PlanOneLine extends TextInputFormatter {
  const PlanOneLine();

  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    final text = cutText(newValue.text.replaceAll(controlCharacters, ' '), PlanLimits.textLength);
    if (text == newValue.text) return newValue;
    int within(int offset) => math.min(offset, text.length);
    final composing = newValue.composing;
    return TextEditingValue(
      text: text,
      selection: newValue.selection.copyWith(
        baseOffset: within(newValue.selection.baseOffset),
        extentOffset: within(newValue.selection.extentOffset),
      ),
      composing: composing.isValid && composing.end <= text.length ? composing : TextRange.empty,
    );
  }
}

/// What the plan tells the user, over the bottom of the drawing.
class PlanNoticeCard extends StatelessWidget {
  const PlanNoticeCard({super.key, required this.plan, required this.notice});

  final ActivePlan plan;
  final PlanNotice notice;

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), colors = Theme.of(context).colorScheme;
    final style = NotedTypography.of(context).small.copyWith(color: colors.onSurface);
    return Align(
      alignment: Alignment.bottomCenter,
      child: Padding(
        padding: EdgeInsets.all(metrics.space2),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: PlanPopover(
            key: planNoticeKey,
            outline: notice.isProblem ? colors.error : null,
            child: Padding(
              padding: EdgeInsets.only(left: metrics.space3),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    notice.isProblem ? Icons.warning_rounded : Icons.info_outline_rounded,
                    size: metrics.icon,
                    color: notice.isProblem ? colors.error : colors.onSurfaceVariant,
                  ),
                  SizedBox(width: metrics.space2),
                  Flexible(
                    child: Padding(
                      padding: EdgeInsets.symmetric(vertical: metrics.space2),
                      child: Text(notice.text, style: style),
                    ),
                  ),
                  if (notice.actionLabel case final label?)
                    TextButton(
                      key: planNoticeActionKey,
                      style: TextButton.styleFrom(minimumSize: Size(0, metrics.controlSize), textStyle: style),
                      onPressed: notice.action,
                      child: Text(label),
                    ),
                  IconButton(
                    key: planNoticeCloseKey,
                    tooltip: 'Close',
                    iconSize: metrics.icon,
                    constraints: BoxConstraints.tightFor(width: metrics.controlSize, height: metrics.controlSize),
                    padding: EdgeInsets.zero,
                    icon: const Icon(Icons.close_rounded),
                    onPressed: plan.closeNotice,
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
