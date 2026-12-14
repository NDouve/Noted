// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// CSV export and import of a flow. CSV is lossy: it carries only
// [flowCsvColumns]. Notes, colours, shapes, positions, leads, reports and
// label links, link labels, status colours and `done`, and unknown keys are
// not carried. The `.noted-flow.json` file (flow_file.dart) is the faithful
// round trip.

import '../../model/ids.dart';
import 'flow_data.dart';
import 'flow_dates.dart';
import 'flow_tree.dart';

/// The columns a CSV export writes, in order.
const List<String> flowCsvColumns = [
  'id', 'name', 'status', 'owner', 'start', 'end', 'progress', 'group', 'parent', 'depends_on', //
];

/// The rows a CSV import reads, header included.
const int flowCsvMaxRows = FlowLimits.items + 1;

/// What makes a spreadsheet read a cell as a formula, and the guard itself.
const Set<String> _formulaStarts = {'=', '+', '-', '@', '\t', '\r', "'"};

/// [cell] as an export writes it: a `'` before a cell that starts with `=`,
/// `+`, `-`, `@`, tab, CR or `'`, so a spreadsheet doesn't run it.
String flowCsvGuard(String cell) => cell.isNotEmpty && _formulaStarts.contains(cell[0]) ? "'$cell" : cell;

/// [cell] as an import reads it: one leading `'` is removed only when the
/// next character is one [flowCsvGuard] guards, so a title that really
/// starts with `'` (exported as `''…`) comes back, and `'twas` stays.
String flowCsvUnguard(String cell) =>
    cell.length > 1 && cell[0] == "'" && _formulaStarts.contains(cell[1]) ? cell.substring(1) : cell;

String _quote(String cell) {
  final guarded = flowCsvGuard(cell);
  if (guarded.contains(',') || guarded.contains('"') || guarded.contains('\n') || guarded.contains('\r')) {
    return '"${guarded.replaceAll('"', '""')}"';
  }
  return guarded;
}

/// The CSV export of [data]: [flowCsvColumns], one row per item in
/// [flowTree] order, RFC 4180 quoting, CRLF line ends. `status` and `group`
/// are written by label and name, `parent` and `depends_on` by id
/// (`depends_on` lists the items a depends link leads from, joined by `;`).
String flowToCsv(FlowData data) {
  final before = <String, List<String>>{};
  for (final l in data.links) {
    if (l.shownKind != FlowLinkKind.depends || l.from == null || l.to == null) continue;
    (before[l.to!] ??= []).add(l.from!);
  }
  final b = StringBuffer(flowCsvColumns.join(','));
  for (final row in flowTreeRows(data)) {
    final i = row.item;
    final status = data.statusesById[i.status]?.label ?? i.status ?? '';
    final group = i.group == null ? '' : (data.groupsById[i.group]?.name ?? '');
    final cells = [
      i.id,
      i.title,
      status,
      i.owner ?? '',
      i.start ?? '',
      i.end ?? '',
      i.progress?.toString() ?? '',
      group,
      i.parent ?? '',
      (before[i.id] ?? const []).join(';'),
    ];
    b.write('\r\n');
    b.write(cells.map(_quote).join(','));
  }
  b.write('\r\n');
  return b.toString();
}

/// Whether a CSV header (its first row) can be imported as a flow: it has a
/// `name` or `title` column and a `start` or `end` column, in any case and
/// order.
bool flowCsvHeaderFits(List<String> header) {
  final h = {for (final c in header) flowCsvUnguard(c).trim().toLowerCase()};
  return (h.contains('name') || h.contains('title')) && (h.contains('start') || h.contains('end'));
}

/// What [flowFromCsvRows] made: the flow, or why it couldn't, and what the
/// one notice names.
final class FlowCsvImport {
  const FlowCsvImport({
    this.data,
    this.error,
    this.badDates = 0,
    this.badProgress = 0,
    this.unresolved = 0,
    this.createdStatuses = const [],
    this.rowsCut = false,
    this.shortened = false,
  });

  final FlowData? data;

  /// Why nothing was made; it follows the file's name.
  final String? error;

  /// Cells that held no ISO date (`yyyy-mm-dd`), or an end before the start.
  final int badDates;
  final int badProgress;

  /// `parent` and `depends_on` references that named no single row.
  final int unresolved;

  /// The labels of the statuses the import created.
  final List<String> createdStatuses;

  /// Rows past the limit were left out.
  final bool rowsCut;

  /// Titles or owners over 500 characters were shortened.
  final bool shortened;

  /// The one notice for the file [name], or null when there is nothing to
  /// say.
  String? notice(String name) {
    final parts = [
      if (badDates > 0) '$badDates ${badDates == 1 ? 'date was' : 'dates were'} not yyyy-mm-dd and left out',
      if (badProgress > 0) '$badProgress progress ${badProgress == 1 ? 'value was' : 'values were'} left out',
      if (unresolved > 0) '$unresolved ${unresolved == 1 ? 'reference' : 'references'} matched no single row',
      if (createdStatuses.isNotEmpty) 'new statuses: ${createdStatuses.join(', ')}',
      if (rowsCut) 'rows past ${FlowLimits.items} were left out',
      if (shortened) 'long names were shortened',
    ];
    return parts.isEmpty ? null : '"$name": ${parts.join('; ')}.';
  }
}

const String _digits = '0123456789abcdefghijklmnopqrstuvwxyz';

/// [n] evenly spaced `order` keys in increasing order, all of one length
/// (trailing zeros dropped), so a long import doesn't grow its keys.
List<String> flowOrderKeys(int n) {
  var width = 1;
  var space = 36;
  while (space <= n + 1) {
    width++;
    space *= 36;
  }
  final step = space ~/ (n + 1);
  return [
    for (var i = 1; i <= n; i++) _key(i * step, width),
  ];
}

String _key(int value, int width) {
  final chars = List.filled(width, '0');
  var v = value;
  for (var p = width - 1; p >= 0; p--) {
    chars[p] = _digits[v % 36];
    v ~/= 36;
  }
  var s = chars.join();
  while (s.endsWith('0')) {
    s = s.substring(0, s.length - 1);
  }
  return s;
}

/// Maps the cells of a CSV (or TSV) to a flow: the first row is the header
/// (see [flowCsvHeaderFits]), each other non-empty row an item.
///
/// - `id`: kept when it is a valid id not used by an earlier row, else a new
///   one.
/// - `name` (or `title`), `owner`: text, cut to 500 characters.
/// - `status`: matched by label or id, ignoring case; an unmatched label
///   creates a status (up to 64), an empty one is the first status.
/// - `start`, `end`: ISO dates only; an end before the start is left out.
/// - `progress`: a whole number from 0 to 100, `%` allowed.
/// - `group`: a lane by name, created when new (up to 200).
/// - `parent`, and `depends_on` split on `;`: resolved in order to an `id`
///   value, a name held by exactly one row, or a 1-based data-row number.
///   Anything else, and a parent that would make a loop, is unresolved.
///
/// Rows past [FlowLimits.items] are left out. The result over 1 MiB is
/// refused. Every cell is read through [flowCsvUnguard].
FlowCsvImport flowFromCsvRows(List<List<String>> sheet, {bool rowsCut = false}) {
  if (sheet.isEmpty) return const FlowCsvImport(error: 'has nothing to import');
  final header = [for (final c in sheet.first) flowCsvUnguard(c).trim().toLowerCase()];
  if (!flowCsvHeaderFits(header)) {
    return const FlowCsvImport(error: 'has no name and start or end columns');
  }
  int col(List<String> names) {
    for (final n in names) {
      final i = header.indexOf(n);
      if (i >= 0) return i;
    }
    return -1;
  }

  final cId = col(['id']);
  final cName = col(['name', 'title']);
  final cStatus = col(['status']);
  final cOwner = col(['owner']);
  final cStart = col(['start']);
  final cEnd = col(['end']);
  final cProgress = col(['progress']);
  final cGroup = col(['group', 'lane']);
  final cParent = col(['parent']);
  final cDepends = col(['depends_on', 'depends on', 'depends']);

  var rows = [
    for (final r in sheet.skip(1))
      if (r.any((c) => c.trim().isNotEmpty)) [for (final c in r) flowCsvUnguard(c)],
  ];
  if (rows.length > FlowLimits.items) {
    rows = rows.sublist(0, FlowLimits.items);
    rowsCut = true;
  }
  String cell(List<String> r, int c) => c < 0 || c >= r.length ? '' : r[c].trim();

  var shortened = false;
  String cut(String s, int max) {
    if (s.length <= max) return s;
    shortened = true;
    return s.substring(0, max);
  }

  // Ids first, so references can name any row.
  final ids = <String>[];
  final idCells = <String, int>{};
  final taken = <String>{};
  for (final (n, r) in rows.indexed) {
    final want = cell(r, cId);
    var id = want;
    if (!isValidFlowId(id) || taken.contains(id)) {
      do {
        id = newId();
      } while (taken.contains(id));
    }
    taken.add(id);
    ids.add(id);
    if (want.isNotEmpty) idCells.putIfAbsent(want, () => n);
  }
  final names = <String, List<int>>{};
  for (final (n, r) in rows.indexed) {
    (names[cell(r, cName)] ??= []).add(n);
  }

  var unresolved = 0;
  int? resolve(String ref) {
    final byId = idCells[ref];
    if (byId != null) return byId;
    final byName = names[ref];
    if (byName != null) return byName.length == 1 ? byName.single : null;
    final n = int.tryParse(ref);
    if (n != null && n >= 1 && n <= rows.length) return n - 1;
    return null;
  }

  // Statuses: the defaults, then each new label in the order met.
  final statuses = FlowData.defaultStatuses();
  final created = <String>[];
  final statusIds = <String, String>{
    for (final s in statuses) s.label.toLowerCase(): s.id,
    for (final s in statuses) s.id.toLowerCase(): s.id,
  };
  final groups = <FlowGroup>[];
  final groupIds = <String, String>{};
  var groupsFull = false;

  var badDates = 0, badProgress = 0;
  final fields = <Map<String, Object?>>[];
  final keys = flowOrderKeys(rows.length);
  for (final (n, r) in rows.indexed) {
    final f = <String, Object?>{'id': ids[n], 'title': cut(cell(r, cName), FlowLimits.title)};
    final label = cell(r, cStatus);
    var status = statuses.first.id;
    if (label.isNotEmpty) {
      final known = statusIds[label.toLowerCase()];
      if (known != null) {
        status = known;
      } else if (statuses.length < FlowLimits.statuses) {
        final s = FlowStatus({
          'id': newId(),
          'label': cut(label, FlowLimits.label),
          // After the defaults (`a` to `d`), in the order met.
          'order': 'd${_key(created.length + 1, 2)}',
        });
        statuses.add(s);
        created.add(s.label);
        statusIds[label.toLowerCase()] = s.id;
        status = s.id;
      }
    }
    f['status'] = status;
    final owner = cell(r, cOwner);
    if (owner.isNotEmpty) f['owner'] = cut(owner, FlowLimits.owner);
    int? day(int c) {
      final t = cell(r, c);
      if (t.isEmpty) return null;
      final d = parseFlowDate(t);
      if (d == null) badDates++;
      return d;
    }

    final s = day(cStart);
    var e = day(cEnd);
    if (s != null && e != null && e < s) {
      badDates++;
      e = null;
    }
    if (s != null) f['start'] = formatFlowDate(s);
    if (e != null) f['end'] = formatFlowDate(e);
    final p = cell(r, cProgress);
    if (p.isNotEmpty) {
      final v = int.tryParse(p.endsWith('%') ? p.substring(0, p.length - 1).trim() : p);
      if (v != null && v >= 0 && v <= 100) {
        f['progress'] = v;
      } else {
        badProgress++;
      }
    }
    final g = cut(cell(r, cGroup), FlowLimits.title);
    if (g.isNotEmpty) {
      var gid = groupIds[g];
      if (gid == null && groups.length < FlowLimits.groups) {
        gid = newId();
        groupIds[g] = gid;
        groups.add(FlowGroup({'id': gid, 'name': g, 'order': ''}));
      } else if (gid == null) {
        groupsFull = true;
      }
      if (gid != null) f['group'] = gid;
    }
    f['order'] = keys[n];
    fields.add(f);
  }

  // Parents, in row order; one that would close a loop is unresolved.
  final parentOf = <int, int>{};
  bool loops(int child, int parent) {
    var p = parent;
    final seen = <int>{};
    while (seen.add(p)) {
      if (p == child) return true;
      final next = parentOf[p];
      if (next == null) return false;
      p = next;
    }
    return true;
  }

  for (final (n, r) in rows.indexed) {
    final ref = cell(r, cParent);
    if (ref.isEmpty) continue;
    final p = resolve(ref);
    if (p == null || loops(n, p)) {
      unresolved++;
      continue;
    }
    parentOf[n] = p;
    fields[n]['parent'] = ids[p];
  }

  final links = <FlowLink>[];
  final seenLinks = <(int, int)>{};
  for (final (n, r) in rows.indexed) {
    final refs = cell(r, cDepends);
    if (refs.isEmpty) continue;
    for (final raw in refs.split(';')) {
      final ref = raw.trim();
      if (ref.isEmpty) continue;
      final from = resolve(ref);
      if (from == null || from == n) {
        unresolved++;
        continue;
      }
      if (!seenLinks.add((from, n))) continue;
      if (links.length >= FlowLimits.links) {
        unresolved++;
        continue;
      }
      links.add(FlowLink({'id': newId(), 'from': ids[from], 'to': ids[n], 'kind': FlowLinkKind.depends}));
    }
  }

  final groupKeys = flowOrderKeys(groups.length);
  final data = FlowData(
    top: {'view': FlowView.timeline.value, 'zoom': FlowZoom.week.value, 'layout': FlowLayoutMode.auto.value},
    statuses: statuses,
    groups: [for (final (i, g) in groups.indexed) g.withFields({'order': groupKeys[i]}) as FlowGroup],
    items: [for (final f in fields) FlowItem(f)],
    links: links,
  );
  if (data.encodedBytes > FlowLimits.bytes) return const FlowCsvImport(error: 'is over the 1 MiB a flow holds');
  return FlowCsvImport(
    data: data,
    badDates: badDates,
    badProgress: badProgress,
    unresolved: unresolved,
    createdStatuses: created,
    rowsCut: rowsCut,
    shortened: shortened || groupsFull,
  );
}
