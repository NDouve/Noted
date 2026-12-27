// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';

/// A value of a Slicer's list.
typedef SlicerRow = ({Object? value, String label, bool isPicked, bool isMissing});

/// The height of a row of the list: 44 px on touch, and room for large text.
double slicerRowHeight(BuildContext context) {
  final metrics = NotedMetrics.of(context);
  final body = NotedTypography.of(context).body;
  final text = MediaQuery.textScalerOf(context).scale(body.fontSize!) * (body.height ?? 1.4);
  return math.max(metrics.touch ? metrics.touchTarget : metrics.row, (text + metrics.space2).ceilToDouble());
}

/// The values of a field with their checkboxes, as a sliver that builds what is
/// seen. The list is one stop of the Tab key: arrows, Home and End move in it,
/// Space toggles.
class SlicerList extends StatefulWidget {
  const SlicerList({
    super.key,
    required this.rows,
    required this.focusNode,
    required this.scroll,
    required this.enabled,
    required this.onToggle,
  });

  final List<SlicerRow> rows;
  final FocusNode focusNode;

  /// The view the list scrolls in.
  final ScrollController scroll;

  /// Whether a value can be picked.
  final bool enabled;
  final void Function(SlicerRow row) onToggle;

  @override
  State<SlicerList> createState() => _SlicerListState();
}

/// How the values of a list are written in a width: on one line or on two, and
/// where a cut one is cut.
final class _Labels {
  _Labels(this.rows, this.width, this.style, this.scaler, this.direction, _Labels? before)
    : _widths = before != null && before.style == style && before.scaler == scaler ? before._widths : {} {
    final keys = <String, Set<String>>{};
    for (final row in rows) {
      final (:isLong, :start) = _measure(row.label);
      longs.add(isLong);
      if (start != null) (keys[start] ??= {}).add(row.label);
    }
    for (final labels in keys.values) {
      if (labels.length > 1) _alike.addAll(labels);
    }
  }

  final List<SlicerRow> rows;
  final double width;
  final TextStyle style;
  final TextScaler scaler;
  final TextDirection direction;

  /// Whether each row takes two lines.
  final List<bool> longs = [];

  /// The values that would read the same if their ends were cut.
  final Set<String> _alike = {};

  // Added up from the widths of characters: laying out every value of a long
  // list takes too long. It is a little more than what a text takes.
  final Map<int, double> _widths;

  // What surely shows of a text that may be cut: a line breaks between words.
  late final double _sure = width * 1.6;

  ({bool isLong, String? start}) _measure(String label) {
    var sum = 0.0, at = 0;
    for (final rune in label.runes) {
      sum += _widths[rune] ??= _layOut(String.fromCharCode(rune), null).width;
      if (sum > _sure) return (isLong: true, start: label.substring(0, at));
      at += rune > 0xffff ? 2 : 1;
    }
    return (isLong: sum > width || label.contains('\n'), start: null);
  }

  ({double width, bool isCut}) _layOut(String text, double? width) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: direction,
      textScaler: scaler,
      maxLines: 2,
    )..layout(maxWidth: width ?? double.infinity);
    final result = (width: painter.width, isCut: painter.didExceedMaxLines);
    painter.dispose();
    return result;
  }

  /// What a row shows of [label], and whether that isn't all of it.
  ({String text, bool isCut}) shown(String label) {
    if (!_layOut(label, width).isCut) return (text: label, isCut: false);
    // One that is cut for a long word was compared with none: it loses its middle,
    // which is little.
    if (_measure(label).start != null && !_alike.contains(label)) return (text: label, isCut: true);
    // The most of the start and the end that two lines have room for.
    final parts = label.characters;
    String cut(int kept) => '${parts.take(kept - kept ~/ 2)}…${parts.takeLast(kept ~/ 2)}';
    var low = 0, high = math.min(parts.length - 1, 400);
    while (low < high) {
      final middle = (low + high + 1) ~/ 2;
      _layOut(cut(middle), width).isCut ? high = middle - 1 : low = middle;
    }
    final start = '${parts.take(low - low ~/ 2)}', end = '${parts.takeLast(low ~/ 2)}';
    final twins = {
      for (final row in rows)
        if (row.label != label && row.label.startsWith(start) && row.label.endsWith(end)) row.label,
    };
    return (text: twins.isEmpty ? cut(low) : _cutToTell(label, twins), isCut: true);
  }

  /// [label] cut to its start and the parts where it differs from [twins], which
  /// have the same start and the same end.
  String _cutToTell(String label, Set<String> twins) {
    final parts = label.characters.toList(), ends = <int>[];
    var length = 0;
    for (final part in parts) {
      ends.add(length += part.length);
    }
    final places = <int>{};
    for (final twin in twins) {
      var at = 0;
      while (at < label.length && at < twin.length && label.codeUnitAt(at) == twin.codeUnitAt(at)) {
        at++;
      }
      places.add(math.min(at, label.length - 1));
    }
    final differing = [
      for (final place in (places.toList()..sort()).take(_mostParts)) ends.indexWhere((end) => end > place),
    ];
    String cut(int kept) {
      // A quarter for the start, and a little of what is before each part.
      final each = math.max(1, (kept - kept ~/ 4) ~/ differing.length);
      final text = StringBuffer();
      var shown = 0;
      void add(int from, int to) {
        if (from > shown) text.write('…');
        for (var i = math.max(from, shown); i < to; i++) {
          text.write(parts[i]);
        }
        shown = math.max(shown, to);
      }

      add(0, kept ~/ 4);
      for (final place in differing) {
        final from = math.max(0, place - each ~/ 4);
        add(from, math.min(from + each, parts.length));
      }
      if (shown < parts.length) text.write('…');
      return '$text';
    }

    var low = 0, high = math.min(parts.length - 1, 400);
    while (low < high) {
      final middle = (low + high + 1) ~/ 2;
      _layOut(cut(middle), width).isCut ? high = middle - 1 : low = middle;
    }
    return cut(low);
  }

  /// Two lines have room for so many parts of a text.
  static const int _mostParts = 5;

  bool isFor(List<SlicerRow> rows, double width, TextStyle style, TextScaler scaler) =>
      identical(rows, this.rows) && width == this.width && style == this.style && scaler == this.scaler;
}

class _SlicerListState extends State<SlicerList> {
  int _cursor = 0;
  RenderSliver? _sliver;
  _Labels? _labels;
  final Map<int, GlobalKey<TooltipState>> _tips = {};

  int get _at => _cursor.clamp(0, math.max(0, widget.rows.length - 1));

  void _move(int to) {
    if (widget.rows.isEmpty) return;
    setState(() => _cursor = to.clamp(0, widget.rows.length - 1));
    _reveal();
    _showTip();
  }

  // The keyboard has no pointer to rest on a value that is cut.
  void _showTip() {
    Tooltip.dismissAllToolTips();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.focusNode.hasFocus) _tips[_at]?.currentState?.ensureTooltipVisible();
    });
  }

  double _extent(int index) {
    final isLong = _labels?.longs.elementAtOrNull(index) ?? false;
    return slicerRowHeight(context) +
        (isLong ? _lineHeight(context, NotedTypography.of(context).body) : 0) +
        (widget.rows[index].isMissing ? _lineHeight(context, NotedTypography.of(context).small) : 0);
  }

  // Scrolls so that the row of the cursor is seen.
  void _reveal() {
    final sliver = _sliver, scroll = widget.scroll;
    if (sliver == null || !sliver.attached || !scroll.hasClients) return;
    var top = sliver.constraints.precedingScrollExtent;
    for (var i = 0; i < _cursor; i++) {
      top += _extent(i);
    }
    final position = scroll.position;
    final bottom = top + _extent(_cursor);
    final to = position.pixels.clamp(math.min(top, bottom - position.viewportDimension), top).toDouble();
    // The most it scrolls is an estimate while rows differ, and can be too little.
    if (to != position.pixels) scroll.jumpTo(math.max(0, to));
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowDown) {
      _move(_at + 1);
    } else if (key == LogicalKeyboardKey.arrowUp) {
      _move(_at - 1);
    } else if (key == LogicalKeyboardKey.home) {
      _move(0);
    } else if (key == LogicalKeyboardKey.end) {
      _move(widget.rows.length - 1);
    } else if (key == LogicalKeyboardKey.space) {
      if (event is KeyDownEvent && widget.enabled && widget.rows.isNotEmpty) widget.onToggle(widget.rows[_at]);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), scaler = MediaQuery.textScalerOf(context);
    final style = DefaultTextStyle.of(context).style.merge(NotedTypography.of(context).body);
    final direction = Directionality.of(context), beside = 2 * metrics.space1 + metrics.icon + metrics.space2;
    return Focus(
      focusNode: widget.focusNode,
      onKeyEvent: _onKey,
      onFocusChange: (hasFocus) {
        setState(() {});
        // A press shows it as any other tooltip.
        if (!hasFocus) {
          Tooltip.dismissAllToolTips();
        } else if (FocusManager.instance.highlightMode == FocusHighlightMode.traditional) {
          _showTip();
        }
      },
      // A sliver can't hold a semantics node of its own.
      includeSemantics: false,
      child: SliverLayoutBuilder(
        builder: (context, constraints) {
          final rows = widget.rows, width = math.max(1.0, constraints.crossAxisExtent - beside);
          var labels = _labels;
          if (labels == null || !labels.isFor(rows, width, style, scaler)) {
            labels = _labels = _Labels(rows, width, style, scaler, direction, labels);
          }
          return SliverVariedExtentList.builder(
            itemExtentBuilder: (index, _) => index < rows.length ? _extent(index) : null,
            itemCount: rows.length,
            itemBuilder: (context, index) {
              _sliver = context.findAncestorRenderObjectOfType<RenderSliver>();
              return _row(context, index);
            },
          );
        },
      ),
    );
  }

  // What another line of [style] adds to a row.
  static double _lineHeight(BuildContext context, TextStyle style) =>
      (MediaQuery.textScalerOf(context).scale(style.fontSize!) * (style.height ?? 1.4)).ceilToDouble();

  // The whole of a value that is cut; the row says it in its semantics.
  Widget _tip(int index, String? full, {required Widget child}) => full == null
      ? child
      : Tooltip(key: _tips[index] ??= GlobalKey(), message: full, excludeFromSemantics: true, child: child);

  Widget _row(BuildContext context, int index) {
    final row = widget.rows[index];
    final metrics = NotedMetrics.of(context);
    final scheme = Theme.of(context).colorScheme;
    final colors = NotedColors.of(context);
    final type = NotedTypography.of(context);
    final isCursor = widget.focusNode.hasFocus && index == _at;
    final text = widget.enabled ? scheme.onSurface : scheme.onSurfaceVariant;
    final label = _labels!.shown(row.label);
    void toggle() {
      widget.focusNode.requestFocus();
      setState(() => _cursor = index);
      if (widget.enabled) widget.onToggle(row);
    }

    return Semantics(
      container: true,
      checked: row.isPicked,
      enabled: widget.enabled,
      focusable: true,
      focused: isCursor,
      label: row.isMissing ? '${row.label}, not in the data' : row.label,
      onTap: widget.enabled ? toggle : null,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: toggle,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: isCursor ? colors.surfaceHover : null,
            borderRadius: metrics.borderMd,
            border: Border.all(color: isCursor ? scheme.primary : Colors.transparent),
          ),
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: metrics.space1),
            child: Row(
              children: [
                Icon(
                  row.isPicked ? Icons.check_box_rounded : Icons.check_box_outline_blank_rounded,
                  size: metrics.icon,
                  color: !widget.enabled
                      ? colors.textDisabled
                      : row.isPicked
                      ? scheme.primary
                      : scheme.onSurfaceVariant,
                ),
                SizedBox(width: metrics.space2),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _tip(
                        index,
                        label.isCut ? row.label : null,
                        child: Text(
                          label.text,
                          maxLines: _labels!.longs[index] ? 2 : 1,
                          overflow: TextOverflow.ellipsis,
                          style: type.body.copyWith(color: text),
                        ),
                      ),
                      // Under the value, so that neither cuts the other short.
                      if (row.isMissing)
                        Text(
                          'not in the data',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: type.small.copyWith(color: scheme.onSurfaceVariant),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
