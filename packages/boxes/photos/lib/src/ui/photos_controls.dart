// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../model/photos_text.dart' show controlCharacters, cutText;
import 'active_photos.dart';
import 'photo_pane.dart';

/// The key of the field over the photo.
const Key photosTextKey = ValueKey('photos-text');

/// The key of the card with a notice.
const Key photosNoticeKey = ValueKey('photos-notice');
const Key photosNoticeActionKey = ValueKey('photos-notice-action');
const Key photosNoticeCloseKey = ValueKey('photos-notice-close');

/// The field that is open over the photo, at the mark it is for.
class PhotosTextField extends StatelessWidget {
  const PhotosTextField({super.key, required this.box, required this.entry, required this.pane, required this.focus});

  static const double _width = 220;

  final ActivePhotos box;
  final PhotosTextEntry entry;
  final PhotoPane pane;
  final FocusNode focus;

  Offset get _place => switch (entry.target) {
    NewMarkText(:final at) => pane.toScreen(at),
    LabelText(:final mark) => switch (pane.laid.where((laid) => laid.mark!.id == mark).firstOrNull) {
      final laid? => laid.tagArea?.center ?? laid.bounds.center,
      null => Offset.zero,
    },
    // In the panel.
    _ => Offset.zero,
  };

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), size = pane.viewport.size, look = pane.look;
    final width = math.min(_width, math.max(0.0, size.width - 16)), at = _place;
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
            key: photosTextKey,
            controller: entry.controller,
            focusNode: focus,
            // What was typed before it had the keyboard stays unselected.
            selectAllOnFocus: false,
            inputFormatters: [PhotosOneLine(entry.target.most)],
            textInputAction: TextInputAction.done,
            style: NotedTypography.of(context).body,
            decoration: photosFieldDecoration(context).copyWith(
              hintText: entry.target is NewMarkText ? 'Text' : 'Label',
              // For assistive technology when a text hides the hint.
              semanticCounterText: '',
            ),
            // A press on the photo ends it when it is no pinch.
            onTapOutside: (_) {},
            onEditingComplete: box.commitText,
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
    if (event is KeyDownEvent) key == LogicalKeyboardKey.escape ? box.escape() : box.commitText();
    return KeyEventResult.handled;
  }
}

/// How a field looks, over the photo and in the details panel.
InputDecoration photosFieldDecoration(BuildContext context, {bool isProblem = false}) {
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

/// Something that floats over the box.
class PhotosPopover extends StatelessWidget {
  const PhotosPopover({super.key, required this.child, this.outline});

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

/// Keeps a text on one line and as short as the box takes.
final class PhotosOneLine extends TextInputFormatter {
  const PhotosOneLine(this.most);

  final int most;

  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    final text = cutText(newValue.text.replaceAll(controlCharacters, ' '), most);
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

/// What the user is told, over the bottom of the photo.
class PhotosNoticeCard extends StatelessWidget {
  const PhotosNoticeCard({super.key, required this.box, required this.notice});

  final ActivePhotos box;
  final PhotosNotice notice;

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
          child: PhotosPopover(
            key: photosNoticeKey,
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
                      key: photosNoticeActionKey,
                      style: TextButton.styleFrom(minimumSize: Size(0, metrics.controlSize), textStyle: style),
                      onPressed: notice.action,
                      child: Text(label),
                    ),
                  IconButton(
                    key: photosNoticeCloseKey,
                    tooltip: 'Close',
                    iconSize: metrics.icon,
                    constraints: BoxConstraints.tightFor(width: metrics.controlSize, height: metrics.controlSize),
                    padding: EdgeInsets.zero,
                    icon: const Icon(Icons.close_rounded),
                    onPressed: box.closeNotice,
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
