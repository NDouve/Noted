// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async' show scheduleMicrotask;
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../photos_model.dart';
import 'active_photos.dart';
import 'photo_pane.dart';
import 'photos_line_up.dart';
import 'photos_look.dart';
import 'photos_overlay.dart' show paintCrosshair;
import 'photos_session.dart';

/// The key of the plate that names a photo of a comparison.
Key photosSideKey(PhotoSide side) => ValueKey('photos-side-${side.name}');

const Key photosDividerKey = ValueKey('photos-divider');
const Key photosStrengthKey = ValueKey('photos-strength');
const Key photosLineUpBarKey = ValueKey('photos-line-up');
const Key photosLineUpFinishKey = ValueKey('photos-line-up-finish');
const Key photosLineUpCancelKey = ValueKey('photos-line-up-cancel');

/// `50 %`.
String percentText(double share) => '${(share * 100).round()} %';

/// The line between two photos.
const double photosGap = 2;

/// Whether two photos in [size] are below each other: the view is taller than
/// wide.
bool isStackedIn(Size size) => size.height > size.width;

/// Where the two photos of a comparison are side by side in [size]: beside each
/// other, or when [isStacked] below each other, each under a name as high as
/// [name].
({Rect before, Rect after}) sideBySideAreas(Size size, {required bool isStacked, double name = 0}) {
  const gap = photosGap;
  if (isStacked) {
    final high = math.max(0.0, (size.height - gap) / 2 - name);
    return (
      before: Rect.fromLTWH(0, name, size.width, high),
      after: Rect.fromLTWH(0, 2 * name + high + gap, size.width, high),
    );
  }
  final wide = math.max(0.0, (size.width - gap) / 2);
  return (before: Rect.fromLTWH(0, 0, wide, size.height), after: Rect.fromLTWH(wide + gap, 0, wide, size.height));
}

/// Says above a photo which one of the comparison it is, and when it was taken. A
/// press works on that one from then on.
class PhotosSideLabel extends StatelessWidget {
  PhotosSideLabel({required this.side, required this.photo, required this.isChosen, required this.onTap})
    : super(key: photosSideKey(side));

  final PhotoSide side;
  final Photo photo;

  /// It is the one that is worked on.
  final bool isChosen;

  /// Null while there is nothing to choose.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), colors = Theme.of(context).colorScheme;
    final text = '${side.label} · ${photo.date?.text ?? noDateText}';
    final color = isChosen ? colors.primary : colors.onSurface;
    return IgnorePointer(
      ignoring: onTap == null,
      child: Semantics(
        button: onTap != null,
        selected: isChosen,
        label: text,
        onTap: onTap,
        excludeSemantics: true,
        child: Tooltip(
          message: isChosen ? '$text: this one is worked on' : 'Work on $text',
          excludeFromSemantics: true,
          child: TextButton(
            onPressed: onTap,
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 28),
              // A finger has more than what shows of it.
              tapTargetSize: metrics.touch ? MaterialTapTargetSize.padded : MaterialTapTargetSize.shrinkWrap,
              visualDensity: VisualDensity.standard,
              padding: EdgeInsets.symmetric(horizontal: metrics.space2, vertical: metrics.space1),
              backgroundColor: isChosen ? Color.alphaBlend(colors.primaryContainer, colors.surface) : colors.surface,
              foregroundColor: color,
              disabledForegroundColor: color,
              textStyle: NotedTypography.of(context).small.copyWith(fontWeight: isChosen ? FontWeight.w600 : null),
              shape: RoundedRectangleBorder(
                borderRadius: metrics.borderMd,
                side: BorderSide(color: isChosen ? colors.primary : NotedColors.of(context).outlineControl),
              ),
            ),
            child: Text(text, maxLines: 3, overflow: TextOverflow.ellipsis),
          ),
        ),
      ),
    );
  }
}

/// Cuts what is left or right of the divider away. A move of the divider draws
/// neither photo again.
final class PhotosDividerClip extends CustomClipper<Rect> {
  PhotosDividerClip(this.divider, this.side) : super(reclip: divider);

  final ValueNotifier<double> divider;
  final PhotoSide side;

  @override
  Rect getClip(Size size) {
    final at = size.width * divider.value;
    return side == PhotoSide.before
        ? Rect.fromLTRB(0, 0, at, size.height)
        : Rect.fromLTRB(at, 0, size.width, size.height);
  }

  @override
  bool shouldReclip(PhotosDividerClip oldClipper) => oldClipper.divider != divider || oldClipper.side != side;
}

/// The divider of the slider: dragged, or moved by the arrow keys while it has
/// the keyboard.
class PhotosDivider extends StatefulWidget {
  const PhotosDivider({super.key = photosDividerKey, required this.divider});

  /// Where it is, as a share of the width.
  final ValueNotifier<double> divider;

  @override
  State<PhotosDivider> createState() => _PhotosDividerState();
}

class _PhotosDividerState extends State<PhotosDivider> {
  final FocusNode _focus = FocusNode(debugLabel: 'Photos divider');
  bool _hasFocus = false;

  double get _at => widget.divider.value;
  static double _within(double at) => at.clamp(0.0, 1.0);
  void _moveTo(double at) => widget.divider.value = _within(at);

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final keys = HardwareKeyboard.instance;
    if (event is KeyUpEvent || keys.isControlPressed || keys.isMetaPressed || keys.isAltPressed) {
      return KeyEventResult.ignored;
    }
    final step = keys.isShiftPressed ? 0.1 : 0.01;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowLeft || LogicalKeyboardKey.arrowDown:
        _moveTo(_at - step);
      case LogicalKeyboardKey.arrowRight || LogicalKeyboardKey.arrowUp:
        _moveTo(_at + step);
      case LogicalKeyboardKey.home:
        _moveTo(0);
      case LogicalKeyboardKey.end:
        _moveTo(1);
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), colors = Theme.of(context).colorScheme;
    const step = 0.05;
    final grip = metrics.controlSize;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final handle = Focus(
          focusNode: _focus,
          onKeyEvent: _onKey,
          onFocusChange: (hasFocus) => setState(() => _hasFocus = hasFocus),
          child: MouseRegion(
            cursor: SystemMouseCursors.resizeLeftRight,
            child: _TakesFocus(
              node: _focus,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                excludeFromSemantics: true,
                dragStartBehavior: DragStartBehavior.down,
                onHorizontalDragUpdate: (details) => _moveTo(_at + details.delta.dx / math.max(1, width)),
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Container(width: 4, color: colors.surface),
                    Container(width: 2, color: colors.primary),
                    Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        color: colors.surface,
                        shape: BoxShape.circle,
                        border: Border.all(color: colors.primary, width: _hasFocus ? 3 : 1.5),
                      ),
                      child: Icon(Icons.code_rounded, size: 18, color: colors.primary),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        return ValueListenableBuilder(
          valueListenable: widget.divider,
          builder: (context, at, child) => Stack(
            children: [
              Positioned(
                left: at * width - grip / 2,
                top: 0,
                bottom: 0,
                width: grip,
                child: Semantics(
                  container: true,
                  slider: true,
                  label: 'Divider between Before and After',
                  value: percentText(at),
                  increasedValue: percentText(_within(at + step)),
                  decreasedValue: percentText(_within(at - step)),
                  onIncrease: () => _moveTo(at + step),
                  onDecrease: () => _moveTo(at - step),
                  child: child,
                ),
              ),
            ],
          ),
          child: handle,
        );
      },
    );
  }
}

/// Gives [node] the keyboard at a press, so that the arrow keys go on with what
/// the press began.
class _TakesFocus extends StatelessWidget {
  const _TakesFocus({required this.node, required this.child});

  final FocusNode node;
  final Widget child;

  @override
  Widget build(BuildContext context) => Listener(
    // After the press was told to all, as for the photo.
    onPointerDown: (_) => scheduleMicrotask(() {
      if (node.context?.mounted ?? false) node.requestFocus();
    }),
    child: child,
  );
}

/// How much of After there is over Before.
class PhotosStrengthBar extends StatefulWidget {
  const PhotosStrengthBar({super.key, required this.strength});

  final ValueNotifier<double> strength;

  @override
  State<PhotosStrengthBar> createState() => _PhotosStrengthBarState();
}

class _PhotosStrengthBarState extends State<PhotosStrengthBar> {
  final FocusNode _focus = FocusNode(debugLabel: 'Photos strength');

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strength = widget.strength;
    final metrics = NotedMetrics.of(context), colors = Theme.of(context).colorScheme;
    final style = NotedTypography.of(context).small.copyWith(color: colors.onSurface);
    Widget end(PhotoSide side) => ExcludeSemantics(child: Text(side.label, style: style));
    return Material(
      color: colors.surface,
      shape: Border(top: BorderSide(color: colors.outlineVariant)),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: metrics.space3),
        child: Row(
          children: [
            end(PhotoSide.before),
            Expanded(
              child: ValueListenableBuilder(
                valueListenable: strength,
                builder: (context, value, _) => MergeSemantics(
                  child: Semantics(
                    label: 'How much of After shows',
                    child: _TakesFocus(
                      node: _focus,
                      child: Slider(
                        key: photosStrengthKey,
                        focusNode: _focus,
                        value: value,
                        semanticFormatterCallback: percentText,
                        onChanged: (value) => strength.value = value,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            end(PhotoSide.after),
            SizedBox(width: metrics.space3),
            ValueListenableBuilder(
              valueListenable: strength,
              builder: (context, value, _) => ExcludeSemantics(
                child: Stack(
                  alignment: AlignmentDirectional.centerEnd,
                  children: [
                    // Its place is that of the longest.
                    Visibility.maintain(visible: false, child: Text(percentText(1), style: style)),
                    Text(percentText(value), style: style),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// What a line-up under way asks for, and the buttons that end it.
class PhotosLineUpBar extends StatelessWidget {
  const PhotosLineUpBar({super.key = photosLineUpBarKey, required this.box});

  final ActivePhotos box;

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), colors = Theme.of(context).colorScheme;
    final type = NotedTypography.of(context);
    return Material(
      color: colors.surface,
      shape: Border(bottom: BorderSide(color: colors.outlineVariant)),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: metrics.space3, vertical: metrics.space2),
        child: ListenableBuilder(
          listenable: box.input,
          builder: (context, _) {
            final lineUp = box.input.lineUp;
            if (lineUp == null) return const SizedBox.shrink();
            final refusal = box.lineUpRefusal, step = lineUp.textFor(isTouch: box.isTouch);
            // What is wrong is said first, and then what to do about it, where the
            // points can mend it.
            final fit = switch (refusal?.reason) {
              null => box.lineUpText,
              PhotosRefusalReason.pointsTooClose ||
              PhotosRefusalReason.scaleOutOfRange ||
              PhotosRefusalReason.outsideFrame => 'Drag a point to move it.',
              _ => null,
            };
            final words = Semantics(
              liveRegion: true,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    refusal?.message ?? step,
                    style: type.bodyStrong.copyWith(color: refusal == null ? colors.onSurface : colors.error),
                  ),
                  if (fit != null) Text(fit, style: type.small.copyWith(color: colors.onSurfaceVariant)),
                ],
              ),
            );
            final buttons = Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextButton(
                  key: photosLineUpCancelKey,
                  onPressed: box.cancelLineUp,
                  style: TextButton.styleFrom(minimumSize: Size(0, metrics.controlSize)),
                  child: const Text('Cancel'),
                ),
                SizedBox(width: metrics.space2),
                FilledButton(
                  key: photosLineUpFinishKey,
                  onPressed: lineUp.pairs < 2 || refusal != null ? null : box.finishLineUp,
                  style: FilledButton.styleFrom(minimumSize: Size(0, metrics.controlSize)),
                  child: const Text('Finish'),
                ),
              ],
            );
            return LayoutBuilder(
              builder: (context, constraints) => constraints.maxWidth < MediaQuery.textScalerOf(context).scale(480)
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Align(alignment: AlignmentDirectional.centerStart, child: words),
                        SizedBox(height: metrics.space1),
                        buttons,
                      ],
                    )
                  : Row(
                      children: [
                        Expanded(child: words),
                        SizedBox(width: metrics.space3),
                        buttons,
                      ],
                    ),
            );
          },
        ),
      ),
    );
  }
}

/// Draws on one photo the points of a line-up under way, and around one that is
/// dragged a magnifier.
final class PhotosLineUpPainter extends CustomPainter {
  PhotosLineUpPainter(this.box, this.pane, this.side, this.picture) : super(repaint: box.input);

  final ActivePhotos box;
  final PhotoPane pane;
  final PhotoSide side;
  final PhotoPictureOf picture;

  /// The colors of the pairs, in order. They are on a photo, as those of the
  /// marks are.
  static const List<MarkColor> colors = [MarkColor.blue, MarkColor.orange, MarkColor.green];

  static const double _ring = 9;
  static const double _loupe = 60;
  static const double _loupeZoom = 3;

  /// Where the points of [side] are drawn: a dragged one where it is now.
  static List<PhotoPoint> placesOf(ActivePhotos box, PhotoSide side) {
    final lineUp = box.input.lineUp, drag = box.input.draggedLineUpPoint;
    return [
      for (final (index, point) in (lineUp?.of(side) ?? const <PhotoPoint>[]).indexed)
        drag != null && drag.side == side && drag.index == index ? drag.to : point,
    ];
  }

  @override
  void paint(Canvas canvas, Size size) {
    final input = box.input, lineUp = input.lineUp, look = pane.look;
    if (lineUp == null) return;
    canvas
      ..save()
      ..clipRect(Offset.zero & size);
    final chosen = input.draggedLineUpPoint == null ? input.lineUpPoint : null;
    for (final (index, point) in placesOf(box, side).indexed) {
      _point(canvas, look, pane.toScreen(point), index, isChosen: chosen == (side: side, index: index));
    }
    if (lineUp.next == side) {
      if (input.lineUpCrosshair case final point?) paintCrosshair(canvas, look, pane.toScreen(point));
    }
    if (input.draggedLineUpPoint case (side: final on, :final index, :final to) when on == side) {
      _magnify(canvas, size, pane.toScreen(to), colors[index]);
    }
    canvas.restore();
  }

  // The spot itself stays free: a ring around it, and its number beside that.
  void _point(Canvas canvas, PhotosLook look, Offset at, int index, {required bool isChosen}) {
    final color = colors[index % PhotosLineUp.most];
    final text = pane.texts.of(look, '${index + 1}', color.edge, 100);
    final badge = math.max(9.0, math.max(text.width, text.height) / 2 + 1), middle = at + Offset(0, -_ring - badge - 1);
    void ring(double radius, double width, Color color) => canvas.drawCircle(
      at,
      radius,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = width,
    );
    if (isChosen) ring(_ring, 12, look.accent);
    ring(_ring, 5.5, color.edge);
    ring(_ring, 2.5, color.fill);
    canvas
      ..drawCircle(at, 2.5, Paint()..color = color.edge)
      ..drawCircle(at, 1.5, Paint()..color = color.fill)
      ..drawCircle(middle, badge + 1.5, Paint()..color = color.edge)
      ..drawCircle(middle, badge, Paint()..color = color.fill);
    text.paint(canvas, middle - Offset(text.width / 2, text.height / 2));
  }

  // In the corner that is farthest from it.
  void _magnify(Canvas canvas, Size size, Offset at, MarkColor color) {
    final radius = math.min(_loupe, size.shortestSide / 4), space = radius + 8;
    final middle = Offset(
      at.dx > size.width / 2 ? space : size.width - space,
      at.dy > size.height / 2 ? space : size.height - space,
    );
    canvas
      ..save()
      ..clipPath(Path()..addOval(Rect.fromCircle(center: middle, radius: radius)))
      ..drawColor(pane.look.background, BlendMode.src)
      ..save()
      ..translate(middle.dx, middle.dy)
      ..scale(_loupeZoom)
      ..translate(-at.dx, -at.dy);
    paintPhoto(canvas, pane, picture(pane.photo.id));
    canvas.restore();
    for (final (paint, width) in [(color.edge, 3.0), (color.fill, 1.5)]) {
      final line = Paint()
        ..color = paint
        ..strokeWidth = width;
      // Open in the middle, where the spot is.
      for (final way in const [Offset(1, 0), Offset(-1, 0), Offset(0, 1), Offset(0, -1)]) {
        canvas.drawLine(middle + way * 5, middle + way * 18, line);
      }
    }
    canvas
      ..restore()
      ..drawCircle(
        middle,
        radius,
        Paint()
          ..color = pane.look.accent
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
  }

  @override
  bool shouldRepaint(PhotosLineUpPainter oldDelegate) => true;

  @override
  bool? hitTest(Offset position) => null;
}
