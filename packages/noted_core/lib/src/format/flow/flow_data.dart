// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'flow_dates.dart';

/// The flow box's type id (`noted.flow`). The module's codec declares the
/// same literal.
const String flowTypeId = 'noted.flow';

/// The top-level key of a flow box's settings object (the host's box
/// settings, 0239): kept, merged by rule and never shown.
const String flowSettingsKey = 'settings';

/// The flow box's data version.
const int flowDataVersion = 1;

/// How much a flow box may hold. Only the editor, `applyFlowOps` and the
/// importers refuse to go past a limit; decode never enforces them, so a box
/// over one (foreign data) opens normally.
abstract final class FlowLimits {
  static const int items = 2000;
  static const int links = 4000;
  static const int statuses = 64;
  static const int groups = 200;
  static const int title = 500;
  static const int owner = 500;
  static const int label = 500;
  static const int notes = 20000;

  /// The encoded data, in UTF-8 bytes (1 MiB).
  static const int bytes = 1024 * 1024;
}

/// The four kinds of object a flow holds, each kept as a list under its key.
enum FlowKind {
  status('statuses'),
  group('groups'),
  item('items'),
  link('links');

  const FlowKind(this.key);

  /// The list's key in the box's data.
  final String key;
}

/// The view a flow box shows, stored as `timeline`, `flow`, `org` or
/// `roadmap`. A build without a value reads it as the timeline ([FlowData.view])
/// and keeps the stored value.
enum FlowView {
  timeline('timeline'),
  flowchart('flow'),
  orgChart('org'),
  roadmap('roadmap');

  const FlowView(this.value);

  final String value;
}

/// The timeline's zoom: how much time one screen holds.
enum FlowZoom {
  day('day'),
  week('week'),
  month('month'),
  quarter('quarter');

  const FlowZoom(this.value);

  final String value;
}

/// How a flow box's Flowchart is placed (stored as top-level `layout`).
/// Absent reads as [manual], so a box from before the key doesn't move.
enum FlowLayoutMode {
  auto('auto'),
  manual('manual');

  const FlowLayoutMode(this.value);

  final String value;
}

/// The Flowchart's direction (stored as top-level `direction`). Absent reads
/// as [auto]: left to right when the chart has more layers than its widest
/// layer, else top down.
enum FlowDirection {
  auto('auto'),
  lr('lr'),
  tb('tb');

  const FlowDirection(this.value);

  final String value;
}

/// The link kinds a flow knows. A stored link of another kind is kept and
/// drawn as [depends].
abstract final class FlowLinkKind {
  static const String depends = 'depends';
  static const String leads = 'leads';
  static const String reports = 'reports';
  static const String label = 'label';

  static const Set<String> all = {depends, leads, reports, label};
}

/// The item shapes a flow knows (Flowchart).
abstract final class FlowShape {
  static const Set<String> all = {'box', 'decision', 'terminal', 'note'};
}

final RegExp _idPattern = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

/// Whether [id] is a valid flow object id: 1 to 64 characters from
/// `[A-Za-z0-9_-]`.
bool isValidFlowId(String id) => _idPattern.hasMatch(id);

final RegExp _colorPattern = RegExp(r'^#[0-9A-Fa-f]{8}$');

/// Parses a stored colour `#AARRGGBB`, or null if [value] isn't one.
int? parseFlowColor(Object? value) {
  if (value is! String || !_colorPattern.hasMatch(value)) return null;
  return int.parse(value.substring(1), radix: 16);
}

/// Writes [argb] as `#AARRGGBB` (lowercase).
String formatFlowColor(int argb) => '#${argb.toRadixString(16).padLeft(8, '0')}';

/// Whether two decoded JSON values are equal: maps by key (in any order),
/// lists item by item, numbers by value.
bool flowJsonEquals(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final e in a.entries) {
      if (!b.containsKey(e.key) || !flowJsonEquals(e.value, b[e.key])) return false;
    }
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!flowJsonEquals(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}

/// A read-only copy of a decoded JSON value: maps and lists are made
/// unmodifiable all the way down, with map order kept.
Object? flowFreeze(Object? value) {
  if (value is Map) {
    return Map<String, Object?>.unmodifiable(<String, Object?>{
      for (final e in value.entries) '${e.key}': flowFreeze(e.value),
    });
  }
  if (value is List) return List<Object?>.unmodifiable([for (final v in value) flowFreeze(v)]);
  return value;
}

/// One object of a flow: a status, a group, an item or a link.
///
/// It holds its fields as decoded JSON, in their stored order, unknown keys
/// and unknown values included, so decode, edit and encode never lose them.
/// The getters read the known fields and fall back where a value has an
/// unexpected type; the stored value is kept as it is.
sealed class FlowRecord {
  FlowRecord(Map<String, Object?> fields) : fields = flowFreeze(fields)! as Map<String, Object?> {
    if (this.fields['id'] is! String) throw const FormatException('a flow object has no id');
  }

  /// Every field, in stored order. Unmodifiable.
  final Map<String, Object?> fields;

  FlowKind get kind;

  /// The known keys, in the order the canonical encoding writes them.
  List<String> get knownKeys;

  String get id => fields['id']! as String;

  /// The sort key (a fractional base-36 string); '' when missing.
  String get order => _string('order') ?? '';

  /// The fields whose key this version doesn't know, in stored order.
  Iterable<MapEntry<String, Object?>> get unknownFields =>
      fields.entries.where((e) => !knownKeys.contains(e.key));

  /// This object with [changes] applied: a null value removes the key. A new
  /// key is added at the end; an existing one keeps its place.
  FlowRecord withFields(Map<String, Object?> changes) {
    final next = <String, Object?>{...fields};
    changes.forEach((k, v) {
      if (v == null) {
        next.remove(k);
      } else {
        next[k] = v;
      }
    });
    return flowRecord(kind, next);
  }

  /// The canonical encoding: known keys in [knownKeys] order, then unknown
  /// keys in stored order.
  Map<String, Object?> toJson() => {
    for (final k in knownKeys)
      if (fields.containsKey(k)) k: fields[k],
    for (final e in unknownFields) e.key: e.value,
  };

  String? _string(String key) {
    final v = fields[key];
    return v is String ? v : null;
  }

  @override
  bool operator ==(Object other) =>
      other is FlowRecord && other.kind == kind && flowJsonEquals(other.fields, fields);

  @override
  int get hashCode => Object.hash(kind, id);
}

/// Makes a record of [kind] from [fields]. Throws [FormatException] when
/// there is no string id.
FlowRecord flowRecord(FlowKind kind, Map<String, Object?> fields) => switch (kind) {
  FlowKind.status => FlowStatus(fields),
  FlowKind.group => FlowGroup(fields),
  FlowKind.item => FlowItem(fields),
  FlowKind.link => FlowLink(fields),
};

/// A status: `{id, label, color?, done?, order}`.
final class FlowStatus extends FlowRecord {
  FlowStatus(super.fields);

  static const List<String> keys = ['id', 'label', 'color', 'done', 'order'];

  @override
  FlowKind get kind => FlowKind.status;

  @override
  List<String> get knownKeys => keys;

  String get label => _string('label') ?? id;

  /// The stored colour (0xAARRGGBB), or null for the default.
  int? get color => parseFlowColor(fields['color']);

  bool get done => fields['done'] == true;
}

/// A group, shown as a lane: `{id, name, order}`.
final class FlowGroup extends FlowRecord {
  FlowGroup(super.fields);

  static const List<String> keys = ['id', 'name', 'order'];

  @override
  FlowKind get kind => FlowKind.group;

  @override
  List<String> get knownKeys => keys;

  String get name => _string('name') ?? '';
}

/// An item: `{id, title, notes?, status, owner?, start?, end?, progress?,
/// parent?, group?, color?, shape?, order, pos?, pin?}`.
final class FlowItem extends FlowRecord {
  FlowItem(super.fields);

  static const List<String> keys = [
    'id',
    'title',
    'notes',
    'status',
    'owner',
    'start',
    'end',
    'progress',
    'parent',
    'group',
    'color',
    'shape',
    'order',
    'pos',
    'pin',
    // The development tracker's fields (flow_tracker.dart), last: an older
    // build keeps them as unknown keys after the known ones, in stored order,
    // so it writes the same bytes.
    'kind',
    'state',
    'exit',
    'exitConfirmed',
    'cap',
    'type',
    'priority',
    'suggestedPhase',
    'brief',
  ];

  @override
  FlowKind get kind => FlowKind.item;

  @override
  List<String> get knownKeys => keys;

  String get title => _string('title') ?? '';
  String? get notes => _string('notes');

  /// The status id as stored (it may name no status).
  String? get status => _string('status');
  String? get owner => _string('owner');

  /// The dates as stored (`yyyy-mm-dd`).
  String? get start => _string('start');
  String? get end => _string('end');

  /// The dates as day numbers, or null when missing or not a valid date.
  int? get startDay => start == null ? null : parseFlowDate(start!);
  int? get endDay => end == null ? null : parseFlowDate(end!);

  /// Stored with `start` after `end`. Drawn from the earlier to the later
  /// date with a "Dates reversed" badge; the data is left as stored.
  bool get datesReversed {
    final s = startDay, e = endDay;
    return s != null && e != null && s > e;
  }

  /// 0 to 100, or null.
  int? get progress {
    final v = fields['progress'];
    return v is int ? v : null;
  }

  String? get parent => _string('parent');
  String? get group => _string('group');
  int? get color => parseFlowColor(fields['color']);
  String? get shape => _string('shape');

  /// The Flowchart position, or null when the layout places the item.
  (int, int)? get pos {
    final v = fields['pos'];
    if (v is List && v.length == 2 && v[0] is int && v[1] is int) return (v[0] as int, v[1] as int);
    return null;
  }

  /// The user pinned it: Auto-arrange leaves its `pos` alone.
  bool get pinned => fields['pin'] == true;
}

/// A link between two items: `{id, from, to, kind, label?}`.
final class FlowLink extends FlowRecord {
  FlowLink(super.fields);

  static const List<String> keys = ['id', 'from', 'to', 'kind', 'label'];

  @override
  FlowKind get kind => FlowKind.link;

  @override
  List<String> get knownKeys => keys;

  String? get from => _string('from');
  String? get to => _string('to');

  /// The kind as stored (it may be one this version doesn't know).
  String? get linkKind => _string('kind');

  /// The kind it is drawn as: [linkKind] when known, else `depends`.
  String get shownKind {
    final k = linkKind;
    return k != null && FlowLinkKind.all.contains(k) ? k : FlowLinkKind.depends;
  }

  String? get label => _string('label');
}

int _byOrder(FlowRecord a, FlowRecord b) {
  final c = a.order.compareTo(b.order);
  return c != 0 ? c : a.id.compareTo(b.id);
}

/// A flow box's content: statuses, groups (lanes), items and links, plus the
/// view, the zoom and any unknown top-level keys.
///
/// Statuses, groups and items are kept sorted by `order`, then id; links by
/// id. The encoding is canonical: a box this version wrote encodes to the
/// same bytes after decode.
final class FlowData {
  FlowData({
    Map<String, Object?> top = const {},
    Iterable<FlowStatus> statuses = const [],
    Iterable<FlowGroup> groups = const [],
    Iterable<FlowItem> items = const [],
    Iterable<FlowLink> links = const [],
  }) : top = flowFreeze({
         for (final e in top.entries)
           if (!_collectionKeys.contains(e.key)) e.key: e.value,
       })! as Map<String, Object?>,
       statuses = List.unmodifiable(statuses.toList()..sort(_byOrder)),
       groups = List.unmodifiable(groups.toList()..sort(_byOrder)),
       items = List.unmodifiable(items.toList()..sort(_byOrder)),
       links = List.unmodifiable(links.toList()..sort((a, b) => a.id.compareTo(b.id)));

  static final Set<String> _collectionKeys = {for (final k in FlowKind.values) k.key};

  /// The default statuses of a new flow.
  static List<FlowStatus> defaultStatuses() => [
    FlowStatus(const {'id': 'todo', 'label': 'Not started', 'order': 'a'}),
    FlowStatus(const {'id': 'doing', 'label': 'In progress', 'order': 'b'}),
    FlowStatus(const {'id': 'blocked', 'label': 'Blocked', 'order': 'c'}),
    FlowStatus(const {'id': 'done', 'label': 'Done', 'done': true, 'order': 'd'}),
  ];

  /// A new, empty flow: the timeline at week zoom, with the default statuses,
  /// laid out automatically.
  factory FlowData.empty() => FlowData(
    top: {'view': FlowView.timeline.value, 'zoom': FlowZoom.week.value, 'layout': FlowLayoutMode.auto.value},
    statuses: defaultStatuses(),
  );

  /// Reads stored data. Throws [FormatException] when it isn't a flow: not
  /// an object, a list that isn't a list of objects, an object without a
  /// string id, or an id used twice in one list. Unknown keys and values are
  /// kept; limits are not checked.
  factory FlowData.fromJson(Object? json) {
    if (json is! Map) throw const FormatException('not a flow');
    List<T> read<T extends FlowRecord>(FlowKind kind) {
      final raw = json[kind.key];
      if (raw == null) return <T>[];
      if (raw is! List) throw FormatException('${kind.key} is not a list');
      final seen = <String>{};
      final out = <T>[];
      for (final o in raw) {
        if (o is! Map) throw FormatException('an entry of ${kind.key} is not an object');
        final r = flowRecord(kind, {for (final e in o.entries) '${e.key}': e.value}) as T;
        if (!seen.add(r.id)) throw FormatException('${kind.key} uses the id "${r.id}" twice');
        out.add(r);
      }
      return out;
    }

    return FlowData(
      top: {for (final e in json.entries) '${e.key}': e.value},
      statuses: read<FlowStatus>(FlowKind.status),
      groups: read<FlowGroup>(FlowKind.group),
      items: read<FlowItem>(FlowKind.item),
      links: read<FlowLink>(FlowKind.link),
    );
  }

  /// `view`, `zoom` and unknown top-level keys, in stored order. Never the
  /// four lists.
  final Map<String, Object?> top;

  final List<FlowStatus> statuses;
  final List<FlowGroup> groups;
  final List<FlowItem> items;
  final List<FlowLink> links;

  late final Map<String, FlowStatus> statusesById = {for (final s in statuses) s.id: s};
  late final Map<String, FlowGroup> groupsById = {for (final g in groups) g.id: g};
  late final Map<String, FlowItem> itemsById = {for (final i in items) i.id: i};
  late final Map<String, FlowLink> linksById = {for (final l in links) l.id: l};

  /// The objects of [kind], in their sorted order.
  List<FlowRecord> records(FlowKind kind) => switch (kind) {
    FlowKind.status => statuses,
    FlowKind.group => groups,
    FlowKind.item => items,
    FlowKind.link => links,
  };

  /// The object of [kind] with [id], or null.
  FlowRecord? record(FlowKind kind, String id) => switch (kind) {
    FlowKind.status => statusesById[id],
    FlowKind.group => groupsById[id],
    FlowKind.item => itemsById[id],
    FlowKind.link => linksById[id],
  };

  /// This flow with the objects of [kind] replaced by [records].
  FlowData withRecords(FlowKind kind, Iterable<FlowRecord> records) => FlowData(
    top: top,
    statuses: kind == FlowKind.status ? records.cast<FlowStatus>() : statuses,
    groups: kind == FlowKind.group ? records.cast<FlowGroup>() : groups,
    items: kind == FlowKind.item ? records.cast<FlowItem>() : items,
    links: kind == FlowKind.link ? records.cast<FlowLink>() : links,
  );

  /// This flow with the top-level [changes] applied: a null value removes
  /// the key.
  FlowData withTop(Map<String, Object?> changes) {
    final next = <String, Object?>{...top};
    changes.forEach((k, v) {
      if (v == null) {
        next.remove(k);
      } else {
        next[k] = v;
      }
    });
    return FlowData(top: next, statuses: statuses, groups: groups, items: items, links: links);
  }

  /// The view shown: the stored one, or the timeline.
  FlowView get view {
    final v = top['view'];
    for (final f in FlowView.values) {
      if (f.value == v) return f;
    }
    return FlowView.timeline;
  }

  /// The timeline zoom: the stored one, or week.
  FlowZoom get zoom {
    final v = top['zoom'];
    for (final z in FlowZoom.values) {
      if (z.value == v) return z;
    }
    return FlowZoom.week;
  }

  /// The Flowchart's layout mode: the stored one, or manual.
  FlowLayoutMode get layoutMode =>
      top['layout'] == FlowLayoutMode.auto.value ? FlowLayoutMode.auto : FlowLayoutMode.manual;

  /// The Flowchart's direction: the stored one, or auto.
  FlowDirection get direction {
    final v = top['direction'];
    for (final d in FlowDirection.values) {
      if (d.value == v) return d;
    }
    return FlowDirection.auto;
  }

  /// The status [item] is shown with: the one it names, or else the first
  /// status (an unknown status id is drawn as the default). Null only when
  /// the flow has no statuses.
  FlowStatus? statusOf(FlowItem item) =>
      statusesById[item.status] ?? (statuses.isEmpty ? null : statuses.first);

  /// The canonical encoding: `view`, `zoom`, the four lists, then unknown
  /// top-level keys in stored order.
  Map<String, Object?> toJson() => {
    if (top.containsKey('view')) 'view': top['view'],
    if (top.containsKey('zoom')) 'zoom': top['zoom'],
    for (final k in FlowKind.values) k.key: [for (final r in records(k)) r.toJson()],
    for (final e in top.entries)
      if (e.key != 'view' && e.key != 'zoom') e.key: e.value,
  };

  /// The size of the encoded data in UTF-8 bytes.
  int get encodedBytes => _encodedBytes ??= utf8.encode(jsonEncode(toJson())).length;

  int? _encodedBytes;

  @override
  bool operator ==(Object other) =>
      other is FlowData && flowJsonEquals(other.toJson(), toJson());

  @override
  int get hashCode => Object.hash(items.length, links.length, statuses.length, groups.length);
}
