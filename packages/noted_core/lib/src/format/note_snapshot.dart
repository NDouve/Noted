// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The note box's text snapshot (0035), in pure Dart, for writers that can't
// load the note module: the MCP server's steward writes give the same `text`
// as the note codec (a test in the note package keeps the two equal).

/// The text snapshot of a note box whose data is [data]
/// (`{"document": {...}}`): one line per block, a table one line per row with
/// its cells joined by ` | `, equations as `$$latex$$` and `$latex$`, a formula
/// cell as its value.
String noteSnapshotText(Map<String, Object?> data) {
  final lines = <String>[];
  _collect(data['document'], lines);
  return lines.join('\n');
}

String? _textOf(Map<String, Object?> node) {
  final data = node['data'];
  if (data is! Map<String, Object?>) return null;
  if (node['type'] == 'math_equation') {
    final formula = data['formula'];
    return formula is String ? '\$\$$formula\$\$' : '\$\$\$\$';
  }
  if (data['delta'] is! List) return null;
  final value = data['formulaValue'];
  final b = StringBuffer();
  for (final op in data['delta']! as List) {
    if (op is! Map || op['insert'] is! String) continue;
    final attributes = op['attributes'];
    final formula = attributes is Map ? attributes['formula'] : null;
    if (formula is String) {
      b.write('\$$formula\$');
    } else {
      b.write(op['insert']);
    }
  }
  final text = b.toString();
  if (value is String && text.startsWith('=')) return value;
  return text;
}

void _collect(Object? node, List<String> lines) {
  if (node is! Map<String, Object?>) return;
  if (node['type'] == 'table') {
    lines.addAll(_tableRows(node));
    return;
  }
  final text = _textOf(node);
  if (text != null) lines.add(text);
  final children = node['children'];
  if (children is List) {
    for (final c in children) {
      _collect(c, lines);
    }
  }
}

List<String> _tableRows(Map<String, Object?> table) {
  final cells = <(int, int, String)>[];
  final children = table['children'];
  if (children is! List) return const [];
  for (final cell in children) {
    if (cell is! Map<String, Object?>) continue;
    final data = cell['data'];
    final row = data is Map ? data['rowPosition'] : null;
    final col = data is Map ? data['colPosition'] : null;
    if (row is! int || col is! int) continue;
    final lines = <String>[];
    _collect(cell, lines);
    cells.add((row, col, lines.join(' ')));
  }
  cells.sort((a, b) => a.$1 != b.$1 ? a.$1 - b.$1 : a.$2 - b.$2);
  final rows = <int, List<String>>{};
  for (final (row, _, text) in cells) {
    (rows[row] ??= []).add(text);
  }
  return [for (final r in rows.values) r.join(' | ')];
}
