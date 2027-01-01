// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../sheet_model.dart';
import 'sheet_geometry.dart';
import 'sheet_selection.dart';

/// Laid-out texts by what they say and how they look: the [limit] used last.
final class CellTexts {
  static const int limit = 2000;

  /// How many texts were laid out, in all grids together, for the tests that
  /// count.
  static int layouts = 0;

  final LinkedHashMap<(String, TextStyle, TextScaler), TextPainter> _kept = LinkedHashMap();

  int get length => _kept.length;

  @visibleForTesting
  bool holds(String text) => _kept.keys.any((key) => key.$1 == text);

  TextPainter of(String text, TextStyle style, TextScaler scaler) {
    final key = (text, style, scaler);
    var painter = _kept.remove(key);
    if (painter == null) {
      layouts++;
      painter = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: TextDirection.ltr,
        textScaler: scaler,
        maxLines: 1,
      )..layout();
      if (_kept.length >= limit) _kept.remove(_kept.keys.first)!.dispose();
    }
    return _kept[key] = painter;
  }

  void dispose() {
    for (final painter in _kept.values) {
      painter.dispose();
    }
    _kept.clear();
  }
}

/// The colours and text styles of a grid.
@immutable
final class GridLook {
  const GridLook({
    required this.text,
    required this.bold,
    required this.error,
    required this.heading,
    required this.headingOn,
    required this.surface,
    required this.band,
    required this.header,
    required this.line,
    required this.accent,
    required this.scaler,
  });

  factory GridLook.of(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final type = NotedTypography.of(context);
    final numeric = type.numeric.copyWith(color: scheme.onSurface);
    return GridLook(
      text: numeric,
      bold: numeric.copyWith(fontWeight: FontWeight.w600),
      error: numeric.copyWith(color: scheme.error),
      heading: type.small.copyWith(color: scheme.onSurfaceVariant),
      headingOn: type.small.copyWith(color: scheme.primary, fontWeight: FontWeight.w600),
      surface: scheme.surface,
      band: scheme.surfaceContainerLow,
      header: scheme.surfaceContainerHighest,
      line: scheme.outlineVariant,
      accent: scheme.primary,
      // A row has one height, so its text can only grow so far.
      scaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.25),
    );
  }

  final TextStyle text;
  final TextStyle bold;
  final TextStyle error;
  final TextStyle heading;
  final TextStyle headingOn;
  final Color surface;

  /// Behind the headings, and behind the header row.
  final Color band;
  final Color header;
  final Color line;
  final Color accent;
  final TextScaler scaler;
}

/// The space at both sides of a cell's text.
const double sheetCellPadding = 6;

/// Paints the cells a [window] shows, the headings and the header row, and
/// gives each visible cell its semantics.
final class SheetGridPainter extends CustomPainter {
  SheetGridPainter({
    required this.window,
    required this.shown,
    required this.sheet,
    required this.look,
    required this.texts,
    this.selection,
    this.onSelect,
  });

  /// How many cells the last frame painted, for the tests that count.
  static int painted = 0;

  final GridWindow window;
  final ShownValues shown;

  /// The sheet's place in the box.
  final int sheet;
  final GridLook look;
  final CellTexts texts;

  /// Null while the box isn't worked in.
  final SheetSelection? selection;

  /// Selects a cell, for assistive technology; null in a read-only view.
  final void Function(int row, int column)? onSelect;

  Worksheet get _sheet => shown.data.sheets[sheet];

  @override
  void paint(Canvas canvas, Size size) {
    painted = 0;
    canvas.drawRect(Offset.zero & size, Paint()..color = look.surface);
    final w = window;
    canvas.save();
    canvas.clipRect(w.cells);
    _rows(canvas, w.firstRow, w.lastRow, w.cells);
    canvas.restore();
    if (w.geometry.frozen > 0) {
      final band = Rect.fromLTRB(w.heading, sheetRowHeight, size.width, w.pinned);
      canvas.save();
      canvas.clipRect(band);
      canvas.drawRect(band, Paint()..color = look.header);
      _rows(canvas, 0, 0, band, header: true);
      canvas.restore();
    }
    _headings(canvas, size);
  }

  void _rows(Canvas canvas, int first, int last, Rect area, {bool header = false}) {
    final w = window, sheet = _sheet;
    for (var row = first; row <= last; row++) {
      final cells = sheet.rowAt(row);
      if (cells == null) continue;
      for (var i = cells.firstAt(w.firstColumn); i < cells.length && cells.columnAt(i) <= w.lastColumn; i++) {
        final column = cells.columnAt(i);
        _cell(canvas, cells.cells[i], row, column, header: header);
      }
    }
    // The lines after the text, and only the ones between the cells.
    final line = Paint()
      ..color = look.line
      ..strokeWidth = 1;
    for (var row = first; row <= last; row++) {
      final y = w.y(row) + sheetRowHeight - 0.5;
      canvas.drawLine(Offset(area.left, y), Offset(area.right, y), line);
    }
    for (var column = w.firstColumn; column <= w.lastColumn; column++) {
      final x = w.x(column) + w.geometry.width(column) - 0.5;
      canvas.drawLine(Offset(x, area.top), Offset(x, area.bottom), line);
    }
    _selection(canvas, area);
  }

  void _cell(Canvas canvas, SheetCell cell, int row, int column, {required bool header}) {
    painted++;
    final full = shown.textOf(cell, sheet, row, column);
    if (full.isEmpty) return;
    final width = window.geometry.width(column) - 2 * sheetCellPadding;
    if (width <= 0) return;
    final value = shown.valueAt(sheet, row, column);
    final numeric = value is NumberValue || value is DateValue;
    final style = value is ErrorValue
        ? look.error
        : header || (cell.style?.bold ?? false)
        ? look.bold
        : look.text;
    // No character is under 2 units wide, but a few that show nothing.
    final most = width ~/ 2 + 8;
    final text = full.length <= most ? full : full.substring(0, most);
    var painter = texts.of(text.replaceAll(_breaks, ' '), style, look.scaler);
    if (numeric && painter.width > width) {
      final hash = texts.of('#', style, look.scaler);
      painter = texts.of('#' * math.max(1, width ~/ hash.width), style, look.scaler);
    }
    final free = width - painter.width;
    final align =
        cell.style?.alignment ??
        switch (value) {
          NumberValue() || DateValue() => SheetAlignment.right,
          BooleanValue() || ErrorValue() => SheetAlignment.center,
          _ => SheetAlignment.left,
        };
    final x =
        window.x(column) +
        sheetCellPadding +
        switch (align) {
          _ when free <= 0 => 0,
          SheetAlignment.left => 0,
          SheetAlignment.center => free / 2,
          SheetAlignment.right => free,
        };
    final at = Offset(x, window.y(row) + (sheetRowHeight - painter.height) / 2);
    if (free >= 0) {
      painter.paint(canvas, at);
    } else {
      canvas.save();
      canvas.clipRect(Rect.fromLTWH(window.x(column) + sheetCellPadding, window.y(row), width, sheetRowHeight));
      painter.paint(canvas, at);
      canvas.restore();
    }
  }

  static final RegExp _breaks = RegExp(r'[\r\n\t]+');

  void _selection(Canvas canvas, Rect area) {
    final s = selection;
    if (s == null) return;
    final w = window;
    // The edges past the view are kept near it: a whole column is millions of
    // units high.
    final top = math.max(s.top, 0), bottom = math.min(s.bottom, w.rows);
    final left = math.max(s.left, 0), right = math.min(s.right, w.columns);
    final rect = w.rectOf(top, left, bottom, right);
    if (!s.isOne) {
      final active = w.rectOf(s.row, s.column, s.row, s.column);
      final fill = Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(rect.intersect(area.inflate(4)).isEmpty ? Rect.zero : rect.intersect(area.inflate(4)))
        ..addRect(active);
      if (rect.overlaps(area)) canvas.drawPath(fill, Paint()..color = look.accent.withValues(alpha: 0.12));
    }
    if (!rect.overlaps(area.inflate(2))) return;
    canvas.drawRect(
      rect.deflate(0.5).intersect(area.inflate(4)),
      Paint()
        ..color = look.accent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
  }

  void _headings(Canvas canvas, Size size) {
    final w = window, s = selection;
    final line = Paint()
      ..color = look.line
      ..strokeWidth = 1;
    final band = Paint()..color = look.band;
    void label(String text, Rect rect, bool on) {
      final painter = texts.of(text, on ? look.headingOn : look.heading, look.scaler);
      painter.paint(canvas, rect.center - Offset(painter.width / 2, painter.height / 2));
    }

    canvas.save();
    canvas.clipRect(Rect.fromLTRB(w.heading, 0, size.width, sheetRowHeight));
    canvas.drawRect(Rect.fromLTRB(w.heading, 0, size.width, sheetRowHeight), band);
    for (var column = w.firstColumn; column <= w.lastColumn; column++) {
      final rect = Rect.fromLTWH(w.x(column), 0, w.geometry.width(column), sheetRowHeight);
      if (rect.width >= 8) label(columnLetters(column), rect, s != null && column >= s.left && column <= s.right);
      canvas.drawLine(rect.topRight - const Offset(0.5, 0), rect.bottomRight - const Offset(0.5, 0), line);
    }
    canvas.restore();

    void rows(int first, int last, double top, double bottom) {
      final area = Rect.fromLTRB(0, top, w.heading, bottom);
      canvas.save();
      canvas.clipRect(area);
      canvas.drawRect(area, band);
      for (var row = first; row <= last; row++) {
        final rect = Rect.fromLTWH(0, w.y(row), w.heading, sheetRowHeight);
        label('${row + 1}', rect, s != null && row >= s.top && row <= s.bottom);
        canvas.drawLine(rect.bottomLeft - const Offset(0, 0.5), rect.bottomRight - const Offset(0, 0.5), line);
      }
      canvas.restore();
    }

    rows(w.firstRow, w.lastRow, w.pinned, size.height);
    if (w.geometry.frozen > 0) rows(0, 0, sheetRowHeight, w.pinned);
    canvas.drawRect(Rect.fromLTWH(0, 0, w.heading, sheetRowHeight), band);
    canvas.drawLine(Offset(0, sheetRowHeight - 0.5), Offset(size.width, sheetRowHeight - 0.5), line);
    canvas.drawLine(Offset(w.heading - 0.5, 0), Offset(w.heading - 0.5, size.height), line);
  }

  @override
  bool shouldRepaint(SheetGridPainter oldDelegate) => true;

  @override
  bool shouldRebuildSemantics(SheetGridPainter oldDelegate) => true;

  @override
  SemanticsBuilderCallback get semanticsBuilder => (size) {
    final w = window;
    final nodes = <CustomPainterSemantics>[];
    void row(int row, Rect area) {
      for (var column = w.firstColumn; column <= w.lastColumn; column++) {
        final rect = w.rectOf(row, column, row, column).intersect(area);
        if (rect.isEmpty) continue;
        nodes.add(
          CustomPainterSemantics(
            key: ValueKey((row, column)),
            rect: rect,
            properties: SemanticsProperties(
              label: cellLabel(shown, sheet, row, column),
              selected: selection?.contains(row, column) ?? false,
              textDirection: TextDirection.ltr,
              onTap: onSelect == null ? null : () => onSelect!(row, column),
            ),
          ),
        );
      }
    }

    if (w.geometry.frozen > 0) row(0, Rect.fromLTRB(w.heading, sheetRowHeight, size.width, w.pinned));
    for (var at = w.firstRow; at <= w.lastRow; at++) {
      row(at, w.cells);
    }
    return nodes;
  };
}

/// The most characters of a cell assistive technology reads.
const int _labelLength = 500;

/// What assistive technology says for a cell: `B3, 12.50`.
String cellLabel(ShownValues shown, int sheet, int row, int column) {
  final name = '${columnLetters(column)}${row + 1}';
  final text = shown.textAt(sheet, row, column);
  if (text.isEmpty) return '$name, blank';
  return '$name, ${text.length <= _labelLength ? text : '${text.substring(0, _labelLength)}…'}';
}
