// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import '../binder/binder.dart';
import '../json/raw_json.dart';

// The binder inbox's state (design 2026-12-17-01-t4-inbox-part1): the binder
// file's top-level member `inboxState`, synced with it.
//
// ```
// "inboxState":{"format":1,"created","identified":{"at","by":"header"|"adopted"},
//   "entries":{"<H>":{"filedN","filedAt","filed":[{"page","box"}],
//                     "dismissedN","dismissedAt"}}}
// ```
//
// Each count is how many occurrences of the entry that disposition covers;
// absent is 0. No record is the only copy of anything: the entry's text stays
// in Inbox.md, so losing a record can only reopen an entry.
//
// Read leniently: a wrong type reads as absent, and keys this build doesn't
// know (`route`, `deferUntil`, `pending`, `cleaning`, `filing`, ...) are kept
// and written back (0050). Pure functions: no file access, no clock.

/// The binder file's member that holds the inbox state.
const String inboxStateKey = 'inboxState';

/// The state format this build reads and writes. A newer one is read-only.
const int inboxStateFormat = 1;

Map<String, Object?> _map(Object? v) => v is Map ? {for (final e in v.entries) '${e.key}': e.value} : <String, Object?>{};

int _count(Object? v) => v is int && v >= 0 ? v : 0;

String? _str(Object? v) => v is String ? v : null;

// JSON with every object's keys sorted, for comparing two values.
String _canonical(Object? v) {
  Object? sort(Object? x) {
    if (x is Map) {
      final keys = x.keys.map((k) => '$k').toList()..sort();
      return {for (final k in keys) k: sort(x[k])};
    }
    if (x is List) return [for (final e in x) sort(e)];
    return x;
  }

  return jsonEncode(sort(v));
}

// The union of two maps of unknown keys; on a key both hold, the smaller
// canonical JSON, so the order of the two doesn't matter.
Map<String, Object?> _unionExtra(Map<String, Object?> a, Map<String, Object?> b) {
  final out = <String, Object?>{...b, ...a};
  for (final k in a.keys) {
    if (b.containsKey(k) && _canonical(b[k]).compareTo(_canonical(a[k])) < 0) out[k] = b[k];
  }
  return out;
}

String? _earlier(String? a, String? b) => a == null ? b : (b == null ? a : (a.compareTo(b) <= 0 ? a : b));

/// A page and, when known, the box an entry was filed into.
final class InboxTarget {
  const InboxTarget(this.page, this.box, {this.extra = const {}});

  final String page;
  final String? box;

  /// Keys this build doesn't know (not part of the target's identity).
  final Map<String, Object?> extra;

  static InboxTarget? tryRead(Object? v) {
    if (v is! Map || v['page'] is! String) return null;
    // A present, wrongly typed box makes the target unreadable: it is kept as
    // written, never rewritten from a guess.
    if (v['box'] != null && v['box'] is! String) return null;
    final m = _map(v);
    return InboxTarget(
      m['page']! as String,
      _str(m['box']),
      extra: {for (final e in m.entries) if (!const {'page', 'box'}.contains(e.key)) e.key: e.value},
    );
  }

  /// This target and [other] (equal by page and box) as one: the union of the
  /// keys they don't know, the smaller canonical JSON on a key both hold.
  InboxTarget mergedWith(InboxTarget other) => InboxTarget(page, box, extra: _unionExtra(extra, other.extra));

  /// [first] then [second], targets equal by page and box merged into one at
  /// the first's position.
  static List<InboxTarget> mergeLists(Iterable<InboxTarget> first, Iterable<InboxTarget> second) {
    final out = dedupe(first);
    for (final t in dedupe(second)) {
      final i = out.indexOf(t);
      if (i < 0) {
        out.add(t);
      } else {
        out[i] = out[i].mergedWith(t);
      }
    }
    return out;
  }

  /// [targets] with those equal by page and box merged, in first-seen order.
  static List<InboxTarget> dedupe(Iterable<InboxTarget> targets) {
    final out = <InboxTarget>[];
    for (final t in targets) {
      final i = out.indexOf(t);
      if (i < 0) {
        out.add(t);
      } else {
        out[i] = out[i].mergedWith(t);
      }
    }
    return out;
  }

  Map<String, Object?> toJson() => {...extra, 'page': page, if (box != null) 'box': box};

  @override
  bool operator ==(Object other) => other is InboxTarget && other.page == page && other.box == box;

  @override
  int get hashCode => Object.hash(page, box);
}

/// What the binder records about one entry hash: how many occurrences were
/// filed (and where) and how many were dismissed.
final class InboxRecord {
  const InboxRecord({
    this.filedN = 0,
    this.filedAt,
    this.filed = const [],
    this.dismissedN = 0,
    this.dismissedAt,
    this.extra = const {},
  });

  /// The occurrences that were filed.
  final int filedN;

  /// When the first filing was recorded, ISO 8601 (Noted's clock).
  final String? filedAt;

  /// Where it was filed, merged per target.
  final List<InboxTarget> filed;

  /// The occurrences that were dismissed.
  final int dismissedN;
  final String? dismissedAt;

  /// Keys this build doesn't know (`route`, `deferUntil`, ...).
  final Map<String, Object?> extra;

  static const _known = {'filedN', 'filedAt', 'filed', 'dismissedN', 'dismissedAt'};

  static InboxRecord? tryRead(Object? v) {
    if (v is! Map) return null;
    final m = _map(v);
    // A wrong-typed field makes the record unreadable: it is kept as written
    // (see [InboxState.unreadable]) and never rewritten from a guess.
    bool bad(String k, bool Function(Object?) ok) => m[k] != null && !ok(m[k]);
    bool isCount(Object? x) => x is int && x >= 0;
    if (bad('filedN', isCount) || bad('dismissedN', isCount) || bad('filedAt', (x) => x is String) || bad('dismissedAt', (x) => x is String)) return null;
    if (bad('filed', (x) => x is List && x.every((t) => InboxTarget.tryRead(t) != null))) return null;
    final filed = <InboxTarget>[];
    final f = m['filed'];
    if (f is List) {
      for (final t in f) {
        final r = InboxTarget.tryRead(t);
        if (r != null) filed.add(r);
      }
    }
    return InboxRecord(
      filedN: _count(m['filedN']),
      filedAt: _str(m['filedAt']),
      filed: InboxTarget.dedupe(filed),
      dismissedN: _count(m['dismissedN']),
      dismissedAt: _str(m['dismissedAt']),
      extra: {for (final e in m.entries) if (!_known.contains(e.key)) e.key: e.value},
    );
  }

  /// This record as raw text, over [existing] (the record's raw text on disk, if
  /// any): only the fields that differ from [was] are set, every other field and
  /// every filed target already there keeps its bytes.
  RawJson _spliceInto(RawJson? existing, InboxRecord? was) {
    var obj = existing != null && existing.isObject ? RawObject.parse(existing.text) : RawObject.empty;
    if (filedN != (was?.filedN ?? 0)) obj = obj.set('filedN', RawJson.encode(filedN));
    if (filedAt != was?.filedAt && filedAt != null) obj = obj.set('filedAt', RawJson.encode(filedAt));
    if (dismissedN != (was?.dismissedN ?? 0)) obj = obj.set('dismissedN', RawJson.encode(dismissedN));
    if (dismissedAt != was?.dismissedAt && dismissedAt != null) obj = obj.set('dismissedAt', RawJson.encode(dismissedAt));
    if (_canonical([for (final t in filed) t.toJson()]) != _canonical([for (final t in was?.filed ?? const <InboxTarget>[]) t.toJson()])) {
      final old = obj['filed'];
      final oldRaw = <(InboxTarget, RawJson)>[];
      if (old != null && old.isArray) {
        for (final r in JsonSpanReader.readArray(old.text)) {
          final t = InboxTarget.tryRead(r.decode());
          if (t != null) oldRaw.add((t, r));
        }
      }
      final parts = <String>[];
      for (final t in filed) {
        final hit = oldRaw.where((o) => o.$1 == t && _canonical(o.$1.toJson()) == _canonical(t.toJson())).firstOrNull;
        parts.add(hit != null ? hit.$2.text : jsonEncode(t.toJson()));
      }
      obj = obj.set('filed', RawJson.trusted('[${parts.join(',')}]'));
    }
    return obj.toRaw();
  }

  Map<String, Object?> toJson() => {
    ...extra,
    if (filedN > 0) 'filedN': filedN,
    if (filedAt != null) 'filedAt': filedAt,
    if (filed.isNotEmpty) 'filed': [for (final t in filed) t.toJson()],
    if (dismissedN > 0) 'dismissedN': dismissedN,
    if (dismissedAt != null) 'dismissedAt': dismissedAt,
  };

  /// This record with File's write applied: `filedN = max(filedN, c)`, `filedAt`
  /// set if unset (to [at]), and [target] added to `filed`.
  InboxRecord withFiled(int c, String at, InboxTarget target) => InboxRecord(
    filedN: c > filedN ? c : filedN,
    filedAt: filedAt ?? at,
    filed: InboxTarget.mergeLists(filed, [target]),
    dismissedN: dismissedN,
    dismissedAt: dismissedAt,
    extra: extra,
  );

  /// This record with Dismiss's write applied: `dismissedN = max(dismissedN,
  /// c)` and `dismissedAt` set if unset (to [at]).
  InboxRecord withDismissed(int c, String at) => InboxRecord(
    filedN: filedN,
    filedAt: filedAt,
    filed: filed,
    dismissedN: c > dismissedN ? c : dismissedN,
    dismissedAt: dismissedAt ?? at,
    extra: extra,
  );

  /// The union of two records of one hash: each count the maximum, each `...At`
  /// the earlier value, `filed` merged per target and unknown keys united.
  InboxRecord merge(InboxRecord o) => InboxRecord(
    filedN: filedN > o.filedN ? filedN : o.filedN,
    filedAt: _earlier(filedAt, o.filedAt),
    filed: InboxTarget.mergeLists(filed, o.filed),
    dismissedN: dismissedN > o.dismissedN ? dismissedN : o.dismissedN,
    dismissedAt: _earlier(dismissedAt, o.dismissedAt),
    extra: _unionExtra(extra, o.extra),
  );

  @override
  bool operator ==(Object other) => other is InboxRecord && _canonical(toJson()) == _canonical(other.toJson());

  @override
  int get hashCode => _canonical(toJson()).hashCode;
}

/// How many of an entry's [count] occurrences [record] covers: `max(dismissedN,
/// held ? filedN : 0)`, at most [count]. [held] says a filed box is there (or
/// can't be judged now); a filed box that is gone covers nothing, so only the
/// user's own Dismiss hides those occurrences. The one rule behind the Inbox
/// page's list, its count and its total. Task 4's "deferred until a future time"
/// joins here.
int inboxCovered(InboxRecord? record, int count, bool held) {
  if (record == null) return 0;
  final c = record.dismissedN > (held ? record.filedN : 0) ? record.dismissedN : (held ? record.filedN : 0);
  return c > count ? count : c;
}

/// The `inboxState` member as read.
final class InboxState {
  const InboxState({
    this.format = inboxStateFormat,
    this.created,
    this.identifiedAt,
    this.identifiedBy,
    this.identifiedExtra = const {},
    this.entries = const {},
    this.unreadable = const {},
    this.extra = const {},
  });

  /// No state.
  static const InboxState empty = InboxState();

  /// Reads the decoded member, leniently. Null or a non-object is [empty].
  factory InboxState.read(Object? json) {
    if (json is! Map) return empty;
    final m = _map(json);
    final id = m['identified'];
    final entries = <String, InboxRecord>{};
    final unreadable = <String, Object?>{};
    for (final e in _map(m['entries']).entries) {
      final r = InboxRecord.tryRead(e.value);
      if (r != null) {
        entries[e.key] = r;
      } else {
        unreadable[e.key] = e.value;
      }
    }
    return InboxState(
      format: m['format'] is int && (m['format'] as int) >= 0 ? m['format']! as int : inboxStateFormat,
      created: _str(m['created']),
      identifiedAt: id is Map ? _str(id['at']) : null,
      identifiedBy: id is Map ? _str(id['by']) : null,
      identifiedExtra: id is Map ? {for (final e in _map(id).entries) if (!const {'at', 'by'}.contains(e.key)) e.key: e.value} : const {},
      entries: entries,
      unreadable: unreadable,
      extra: {for (final e in m.entries) if (!_known.contains(e.key)) e.key: e.value},
    );
  }

  static const _known = {'format', 'created', 'identified', 'entries'};

  /// Whether the top-level parts of the decoded member have the type they are
  /// read as. A member that isn't (a wrong-typed `entries`, `identified`,
  /// `created` or `format`) is kept as written and refuses every write, like a
  /// member that isn't an object. A wrong-typed record is not checked here: it
  /// sits in [unreadable] and only a write to its own key refuses.
  static bool wellTyped(Object? json) {
    if (json is! Map) return false;
    final m = _map(json);
    final fmt = m['format'];
    if (fmt != null && !(fmt is int && fmt >= 0)) return false;
    if (m['created'] != null && m['created'] is! String) return false;
    final id = m['identified'];
    if (id != null) {
      if (id is! Map) return false;
      if ((id['at'] != null && id['at'] is! String) || (id['by'] != null && id['by'] is! String)) return false;
    }
    final entries = m['entries'];
    // A wrong-typed record is not a reason to refuse every write: it sits in
    // [unreadable] and only a write to its own key refuses.
    if (entries != null && entries is! Map) return false;
    return true;
  }

  final int format;

  /// When Noted created Inbox.md (ISO 8601).
  final String? created;

  /// When and how the file was identified as the inbox: `header` or `adopted`
  /// (another value is kept as written and counts as neither).
  final String? identifiedAt;
  final String? identifiedBy;
  final Map<String, Object?> identifiedExtra;

  /// Records that couldn't be read, by entry key, written back as they were.
  final Map<String, Object?> unreadable;

  final Map<String, InboxRecord> entries;
  final Map<String, Object?> extra;

  /// A newer format: read, never written ("Update Noted").
  bool get newerFormat => format > inboxStateFormat;

  /// This state with the given parts replaced.
  InboxState copyWith({String? created, String? identifiedAt, String? identifiedBy, Map<String, InboxRecord>? entries}) => InboxState(
    format: format,
    created: created ?? this.created,
    identifiedAt: identifiedAt ?? this.identifiedAt,
    identifiedBy: identifiedBy ?? this.identifiedBy,
    identifiedExtra: identifiedExtra,
    entries: entries ?? this.entries,
    unreadable: unreadable,
    extra: extra,
  );

  /// The inbox was adopted though line 1 has no header.
  bool get adopted => identifiedBy == 'adopted';

  InboxRecord? record(String hash) => entries[hash];

  Map<String, Object?> toJson() => {
    ...extra,
    'format': format,
    if (created != null) 'created': created,
    if (identifiedBy != null || identifiedAt != null || identifiedExtra.isNotEmpty)
      'identified': {...identifiedExtra, if (identifiedAt != null) 'at': identifiedAt, if (identifiedBy != null) 'by': identifiedBy},
    'entries': {
      for (final e in entries.entries) e.key: e.value.toJson(),
      for (final e in unreadable.entries)
        if (!entries.containsKey(e.key)) e.key: e.value,
    },
  };

  /// The member's raw text with this state's changes against [before] applied
  /// and nothing else: every value this write doesn't touch (unknown keys,
  /// unreadable records, other entries, the spelling of numbers and escapes)
  /// keeps its exact bytes (0050). [member] is the member as on disk, or null.
  RawJson spliceInto(RawJson? member, InboxState before) {
    var obj = member == null ? RawObject.empty : RawObject.parse(member.text);
    if (!obj.containsKey('format')) obj = obj.set('format', RawJson.encode(format));
    if (created != null && created != before.created) obj = obj.set('created', RawJson.encode(created));
    if (identifiedAt != before.identifiedAt || identifiedBy != before.identifiedBy) {
      final cur = obj['identified'];
      var id = cur != null && cur.isObject ? RawObject.parse(cur.text) : RawObject.empty;
      if (identifiedAt != null) id = id.set('at', RawJson.encode(identifiedAt));
      if (identifiedBy != null) id = id.set('by', RawJson.encode(identifiedBy));
      obj = obj.set('identified', id.toRaw());
    }
    final curEntries = obj['entries'];
    var entriesRaw = curEntries != null && curEntries.isObject ? RawObject.parse(curEntries.text) : RawObject.empty;
    var changed = curEntries == null;
    for (final e in entries.entries) {
      final was = before.entries[e.key];
      if (was != null && _canonical(was.toJson()) == _canonical(e.value.toJson())) continue;
      entriesRaw = entriesRaw.set(e.key, e.value._spliceInto(entriesRaw[e.key], was));
      changed = true;
    }
    if (changed) obj = obj.set('entries', entriesRaw.toRaw());
    return obj.toRaw();
  }

  /// The union of two states (a binder file and a copy of it), for display.
  InboxState merge(InboxState o) {
    final entries = <String, InboxRecord>{...this.entries};
    for (final e in o.entries.entries) {
      final mine = entries[e.key];
      entries[e.key] = mine == null ? e.value : mine.merge(e.value);
    }
    // An explicit adoption (the user's choice) outranks an identification of any
    // other kind in any copy, so a stale copy never undoes it; otherwise, and
    // between two of a kind, the earlier stamp.
    final mineRank = adopted ? 0 : 1, theirRank = o.adopted ? 0 : 1;
    final idFirst = identifiedAt != null && (o.identifiedAt == null || (mineRank != theirRank ? mineRank < theirRank : identifiedAt!.compareTo(o.identifiedAt!) <= 0));
    return InboxState(
      format: format > o.format ? format : o.format,
      created: _earlier(created, o.created),
      identifiedAt: idFirst ? identifiedAt : (o.identifiedAt ?? identifiedAt),
      identifiedBy: idFirst ? identifiedBy : (o.identifiedBy ?? identifiedBy),
      identifiedExtra: {...o.identifiedExtra, ...identifiedExtra},
      // An unreadable value never stands beside a readable one of its key.
      unreadable: {
        for (final e in {...o.unreadable, ...unreadable}.entries)
          if (!entries.containsKey(e.key)) e.key: e.value,
      },
      entries: entries,
      extra: _unionExtra(extra, o.extra),
    );
  }

  /// The union of [states] (the binder file first).
  static InboxState union(Iterable<InboxState> states) {
    var out = empty;
    var first = true;
    for (final s in states) {
      out = first ? s : out.merge(s);
      first = false;
    }
    return out;
  }
}

/// The `inboxState` member of a binder file.
extension BinderInboxState on Binder {
  /// Whether the file has the member.
  bool get hasInboxState => fields.containsKey(inboxStateKey);

  /// The member as read (empty when absent or unreadable).
  InboxState get inboxState {
    final raw = fields[inboxStateKey];
    if (raw == null) return InboxState.empty;
    try {
      return InboxState.read(raw.decode());
    } on FormatException {
      return InboxState.empty;
    }
  }

  /// Whether the member is there but not a JSON object, doesn't parse, or has a
  /// key twice (in the member, in `entries` or in a record: a read takes the
  /// last, a splice edits the first, so a write could land unseen): the write
  /// refuses it ("can't be read") and never replaces it.
  bool get inboxStateUnreadable {
    final raw = fields[inboxStateKey];
    if (raw == null) return false;
    try {
      return !InboxState.wellTyped(raw.decode()) || _hasDuplicateKeys(raw.text);
    } on FormatException {
      return true;
    }
  }

  static bool _hasDuplicateKeys(String member) {
    bool dup(String objectText) {
      final keys = JsonSpanReader.objectMemberSpans(objectText).map((m) => m.$1).toList();
      return keys.length != keys.toSet().length;
    }

    if (dup(member)) return true;
    // `identified` is spliced into as well.
    final id = RawObject.parse(member)['identified'];
    if (id != null && id.isObject && dup(id.text)) return true;
    final o = RawObject.parse(member);
    final es = o['entries'];
    if (es == null || !es.isObject) return false;
    if (dup(es.text)) return true;
    for (final (_, r) in RawObject.parse(es.text).entries) {
      if (r.isObject && dup(r.text)) return true;
    }
    return false;
  }

  /// A copy whose member is the on-disk member with [after]'s changes spliced in
  /// ([InboxState.spliceInto]): untouched values keep their bytes.
  Binder withInboxStateChange(InboxState after) =>
      Binder.tryRead(fields.set(inboxStateKey, after.spliceInto(fields[inboxStateKey], inboxState)))!;

  /// A copy whose member is [state] re-encoded whole (tests, a new member).
  Binder withInboxState(InboxState state) =>
      Binder.tryRead(fields.set(inboxStateKey, RawJson.encode(state.toJson())))!;

  /// A copy without the member.
  Binder withoutInboxState() => hasInboxState ? Binder.tryRead(fields.remove(inboxStateKey))! : this;
}
