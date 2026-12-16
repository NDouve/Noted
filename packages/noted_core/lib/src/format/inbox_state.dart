// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import '../binder/binder.dart';
import '../json/raw_json.dart';

// The binder inbox's state (design 2026-12-15-01-t5-binder-inbox): the binder
// file's top-level member `inboxState`, synced with it.
//
// ```
// "inboxState":{"format":1,"created","identified":{"at","by":"header"|"adopted"},
//   "entries":{"<H>":{"status":"filed"|"dismissed","at","n","removed",
//                     "filed":[{"page","box"}],"filing":{"page","box","by"}}},
//   "pending":{"<H>:<device>":{"text","n","at"}}}
// ```
//
// Read leniently: a wrong type reads as absent, and keys this build doesn't
// know are kept and written back (0050). Pure functions: no file access, no
// clock.

/// The binder file's member that holds the inbox state.
const String inboxStateKey = 'inboxState';

/// The state format this build reads and writes. A newer one is read-only.
const int inboxStateFormat = 1;

Map<String, Object?> _map(Object? v) => v is Map ? {for (final e in v.entries) '${e.key}': e.value} : <String, Object?>{};

// Whether the unreadable key [k] (`entries/<key>` or `pending/<key>`) has a
// readable record or pending append.
bool _hasReadable(
  String k,
  Map<String, InboxRecord> entries,
  Map<String, InboxPending> pending,
  Map<String, InboxCleaning> cleaning,
) {
  final key = k.substring(k.indexOf('/') + 1);
  return k.startsWith('entries/')
      ? entries.containsKey(key)
      : (k.startsWith('cleaning/') ? cleaning.containsKey(key) : pending.containsKey(key));
}

int _count(Object? v, int fallback) => v is int && v >= 0 ? v : fallback;

String? _str(Object? v) => v is String ? v : null;

// JSON with every object's keys sorted, for comparing two records.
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

/// A page and, when known, the box an entry was filed into.
final class InboxTarget {
  const InboxTarget(this.page, this.box, {this.extra = const {}});

  final String page;
  final String? box;

  /// Keys this build doesn't know (not part of the target's identity).
  final Map<String, Object?> extra;

  static InboxTarget? tryRead(Object? v) {
    if (v is! Map || v['page'] is! String) return null;
    final m = _map(v);
    return InboxTarget(
      m['page']! as String,
      _str(m['box']),
      extra: {for (final e in m.entries) if (!const {'page', 'box'}.contains(e.key)) e.key: e.value},
    );
  }

  /// This target and [other] (equal by page and box) as one: the union of the
  /// keys they don't know. On a key both hold, [preferThis] says whose value
  /// wins; null takes the smaller canonical JSON.
  InboxTarget mergedWith(InboxTarget other, {bool? preferThis}) {
    final out = <String, Object?>{...other.extra, ...extra};
    for (final k in extra.keys) {
      if (!other.extra.containsKey(k)) continue;
      final mine = preferThis ?? _canonical(extra[k]).compareTo(_canonical(other.extra[k])) <= 0;
      out[k] = mine ? extra[k] : other.extra[k];
    }
    return InboxTarget(page, box, extra: out);
  }

  /// [first] then [second], targets equal by page and box merged into one at
  /// the first's position. [firstWins]: see [mergedWith].
  static List<InboxTarget> mergeLists(Iterable<InboxTarget> first, Iterable<InboxTarget> second, {bool? firstWins}) {
    final out = dedupe(first);
    for (final t in dedupe(second)) {
      final i = out.indexOf(t);
      if (i < 0) {
        out.add(t);
      } else {
        out[i] = out[i].mergedWith(t, preferThis: firstWins);
      }
    }
    return out;
  }

  /// [targets] with those equal by page and box merged (the smaller canonical
  /// JSON on a clash), in first-seen order.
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

/// A File in progress: the page and the box id it finishes into, and who is
/// filing (`user`; only a user's filing is resumed).
final class InboxFiling {
  const InboxFiling(this.page, this.box, {this.by, this.c, this.r, this.extra = const {}});

  final String page;
  final String box;
  final String? by;

  /// The union count of the entry's occurrences and its `removed`, read when
  /// the user acted: the filing ends with `n = max(n, r + c)` (design R-5).
  final int? c;
  final int? r;
  final Map<String, Object?> extra;

  bool get byUser => by == 'user';

  InboxTarget get target => InboxTarget(page, box);

  static InboxFiling? tryRead(Object? v) {
    if (v is! Map || v['page'] is! String || v['box'] is! String) return null;
    final m = _map(v);
    return InboxFiling(
      m['page']! as String,
      m['box']! as String,
      by: _str(m['by']),
      c: _count(m['c'], -1) < 0 ? null : m['c']! as int,
      r: _count(m['r'], -1) < 0 ? null : m['r']! as int,
      extra: {for (final e in m.entries) if (!const {'page', 'box', 'by', 'c', 'r'}.contains(e.key)) e.key: e.value},
    );
  }

  Map<String, Object?> toJson() => {
    ...extra,
    'page': page,
    'box': box,
    if (by != null) 'by': by,
    if (c != null) 'c': c,
    if (r != null) 'r': r,
  };
}

Map<String, int> _counts(Object? v) => {
  for (final e in _map(v).entries)
    if (e.value is int && (e.value as int) >= 0) e.key: e.value as int,
};

/// A cleanup this device started and hasn't settled (design C): the `Inbox.md`
/// it started from and meant to publish (by `H32`), and per hash how many
/// occurrences it cuts (`k`) and the `removed` that gives (`removedTo`).
final class InboxCleaning {
  const InboxCleaning({
    required this.from,
    required this.to,
    this.k = const {},
    this.removedTo = const {},
    this.at,
    this.extra = const {},
  });

  final String from;
  final String to;
  final Map<String, int> k;
  final Map<String, int> removedTo;
  final String? at;
  final Map<String, Object?> extra;

  static InboxCleaning? tryRead(Object? v) {
    if (v is! Map || v['from'] is! String || v['to'] is! String) return null;
    final m = _map(v);
    return InboxCleaning(
      from: m['from']! as String,
      to: m['to']! as String,
      k: _counts(m['k']),
      removedTo: _counts(m['removedTo']),
      at: _str(m['at']),
      extra: {for (final e in m.entries) if (!const {'from', 'to', 'k', 'removedTo', 'at'}.contains(e.key)) e.key: e.value},
    );
  }

  Map<String, Object?> toJson() => {
    ...extra,
    'from': from,
    'to': to,
    'k': k,
    'removedTo': removedTo,
    if (at != null) 'at': at,
  };

  /// The earlier `at`, then the smaller canonical JSON.
  InboxCleaning merge(InboxCleaning o) {
    if (at != o.at) {
      final first = at == null ? false : (o.at == null || at!.compareTo(o.at!) < 0);
      return first ? this : o;
    }
    return _canonical(toJson()).compareTo(_canonical(o.toJson())) <= 0 ? this : o;
  }
}

/// What the binder records about one entry hash.
final class InboxRecord {
  const InboxRecord({
    this.status,
    this.at,
    this.n = 0,
    this.removed = 0,
    this.filed = const [],
    this.filing,
    this.extra = const {},
  });

  /// `filed`, `dismissed`, null (a filing in progress only), or a value this
  /// build doesn't know, kept as written ([knownStatus] is then null).
  final String? status;

  /// [status] when this build knows it.
  String? get knownStatus => status == 'filed' || status == 'dismissed' ? status : null;

  /// When the status was set, ISO 8601 (Noted's clock).
  final String? at;

  /// The occurrences of the hash that are filed or dismissed.
  final int n;

  /// The occurrences cleanup took out of Inbox.md.
  final int removed;

  /// Where it was filed, merged per target.
  final List<InboxTarget> filed;

  final InboxFiling? filing;

  /// Keys this build doesn't know.
  final Map<String, Object?> extra;

  static const _known = {'status', 'at', 'n', 'removed', 'filed', 'filing'};

  static InboxRecord? tryRead(Object? v) {
    if (v is! Map) return null;
    final m = _map(v);
    final status = _str(m['status']);
    final filed = <InboxTarget>[];
    final f = m['filed'];
    if (f is List) {
      for (final t in f) {
        final r = InboxTarget.tryRead(t);
        if (r != null) filed.add(r);
      }
    }
    final merged = InboxTarget.dedupe(filed);
    return InboxRecord(
      status: status,
      at: _str(m['at']),
      n: _count(m['n'], status == null ? 0 : 1),
      removed: _count(m['removed'], 0),
      filed: merged,
      filing: InboxFiling.tryRead(m['filing']),
      extra: {for (final e in m.entries) if (!_known.contains(e.key)) e.key: e.value},
    );
  }

  Map<String, Object?> toJson() => {
    ...extra,
    if (status != null) 'status': status,
    if (at != null) 'at': at,
    'n': n,
    if (removed > 0) 'removed': removed,
    if (filed.isNotEmpty) 'filed': [for (final t in filed) t.toJson()],
    if (filing != null) 'filing': filing!.toJson(),
  };

  /// This record with the given parts changed; [clearFiling] drops the filing.
  InboxRecord copyWith({
    String? status,
    String? at,
    int? n,
    int? removed,
    List<InboxTarget>? filed,
    InboxFiling? filing,
    bool clearFiling = false,
  }) => InboxRecord(
    status: status ?? this.status,
    at: at ?? this.at,
    n: n ?? this.n,
    removed: removed ?? this.removed,
    filed: filed ?? this.filed,
    filing: clearFiling ? null : (filing ?? this.filing),
    extra: extra,
  );

  /// filed 3, dismissed 2, a filing alone 1.
  int get rank => status == 'filed' ? 3 : (status == 'dismissed' ? 2 : (filing != null ? 1 : 0));

  /// The occurrences still held filed or dismissed in Inbox.md: `n - removed`.
  int get held => knownStatus != null && n > removed ? n - removed : 0;

  /// The union of two records of one hash (as 0262): the higher rank wins
  /// (filed over dismissed over a filing alone), then the earlier `at`, then
  /// the smaller canonical JSON; `n` and `removed` the larger; `filed` merged
  /// per target.
  InboxRecord merge(InboxRecord other) {
    final InboxRecord win, lose;
    if (rank != other.rank) {
      (win, lose) = rank > other.rank ? (this, other) : (other, this);
    } else if (at != other.at) {
      final first = at == null ? false : (other.at == null || at!.compareTo(other.at!) < 0);
      (win, lose) = first ? (this, other) : (other, this);
    } else {
      (win, lose) = _canonical(toJson()).compareTo(_canonical(other.toJson())) <= 0 ? (this, other) : (other, this);
    }
    final filed = InboxTarget.mergeLists(win.filed, lose.filed, firstWins: true);
    InboxFiling? filing;
    for (final f in [win.filing, lose.filing]) {
      if (f != null && !filed.contains(f.target)) {
        filing = f;
        break;
      }
    }
    return InboxRecord(
      status: win.status,
      at: win.at,
      n: n > other.n ? n : other.n,
      removed: removed > other.removed ? removed : other.removed,
      filed: filed,
      filing: filing,
      extra: {...lose.extra, ...win.extra},
    );
  }

  @override
  bool operator ==(Object other) => other is InboxRecord && _canonical(toJson()) == _canonical(other.toJson());

  @override
  int get hashCode => _canonical(toJson()).hashCode;
}

/// A Noted append that landed (or may not have) and is protected until its
/// device removes it.
final class InboxPending {
  const InboxPending({required this.text, this.n = 1, this.at, this.extra = const {}});

  /// The entry's exact text, to append again if it went missing.
  final String text;
  final int n;
  final String? at;
  final Map<String, Object?> extra;

  static InboxPending? tryRead(Object? v) {
    if (v is! Map || v['text'] is! String) return null;
    final m = _map(v);
    return InboxPending(
      text: m['text']! as String,
      n: _count(m['n'], 1),
      at: _str(m['at']),
      extra: {for (final e in m.entries) if (!const {'text', 'n', 'at'}.contains(e.key)) e.key: e.value},
    );
  }

  Map<String, Object?> toJson() => {...extra, 'text': text, 'n': n, if (at != null) 'at': at};

  InboxPending merge(InboxPending o) {
    final first = at != null && (o.at == null || at!.compareTo(o.at!) <= 0);
    final base = first ? this : o;
    return InboxPending(text: base.text, n: n > o.n ? n : o.n, at: base.at, extra: {...o.extra, ...extra});
  }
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
    this.pending = const {},
    this.cleaning = const {},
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
        unreadable['entries/${e.key}'] = e.value;
      }
    }
    final pending = <String, InboxPending>{};
    for (final e in _map(m['pending']).entries) {
      final p = InboxPending.tryRead(e.value);
      if (p != null) {
        pending[e.key] = p;
      } else {
        unreadable['pending/${e.key}'] = e.value;
      }
    }
    final cleaning = <String, InboxCleaning>{};
    for (final e in _map(m['cleaning']).entries) {
      final c = InboxCleaning.tryRead(e.value);
      if (c != null) {
        cleaning[e.key] = c;
      } else {
        unreadable['cleaning/${e.key}'] = e.value;
      }
    }
    return InboxState(
      format: _count(m['format'], inboxStateFormat),
      created: _str(m['created']),
      identifiedAt: id is Map ? _str(id['at']) : null,
      identifiedBy: id is Map ? _str(id['by']) : null,
      identifiedExtra: id is Map ? {for (final e in _map(id).entries) if (!const {'at', 'by'}.contains(e.key)) e.key: e.value} : const {},
      entries: entries,
      pending: pending,
      cleaning: cleaning,
      unreadable: unreadable,
      extra: {for (final e in m.entries) if (!_known.contains(e.key)) e.key: e.value},
    );
  }

  static const _known = {'format', 'created', 'identified', 'entries', 'pending', 'cleaning'};

  final int format;

  /// When Noted created Inbox.md (ISO 8601): it is not recreated unless the
  /// provider reports it absent.
  final String? created;

  /// When and how the file was identified as the inbox: `header` or `adopted`.
  /// (another value is kept as written and counts as neither).
  final String? identifiedAt;
  final String? identifiedBy;
  final Map<String, Object?> identifiedExtra;

  /// Records and pending appends that couldn't be read, by `entries/<key>` or
  /// `pending/<key>`, written back as they were.
  final Map<String, Object?> unreadable;

  final Map<String, InboxRecord> entries;
  final Map<String, InboxPending> pending;

  /// Cleanups not yet settled, by device.
  final Map<String, InboxCleaning> cleaning;
  final Map<String, Object?> extra;

  /// A newer format: read, never written ("Update Noted").
  bool get newerFormat => format > inboxStateFormat;

  /// This state with the given parts replaced (the maps whole).
  InboxState copyWith({
    String? created,
    String? identifiedAt,
    String? identifiedBy,
    Map<String, InboxRecord>? entries,
    Map<String, InboxPending>? pending,
    Map<String, InboxCleaning>? cleaning,
  }) => InboxState(
    format: format,
    created: created ?? this.created,
    identifiedAt: identifiedAt ?? this.identifiedAt,
    identifiedBy: identifiedBy ?? this.identifiedBy,
    identifiedExtra: identifiedExtra,
    entries: entries ?? this.entries,
    pending: pending ?? this.pending,
    cleaning: cleaning ?? this.cleaning,
    unreadable: unreadable,
    extra: extra,
  );

  /// The inbox was adopted though line 1 has no header.
  bool get adopted => identifiedBy == 'adopted';

  InboxRecord? record(String hash) => entries[hash];

  /// The occurrences of [hash] that are unfiled when Inbox.md holds [count] of
  /// them: `max(0, count - (n - removed))`.
  int unfiled(String hash, int count) {
    final held = entries[hash]?.held ?? 0;
    return count > held ? count - held : 0;
  }

  Map<String, Object?> toJson() => {
    ...extra,
    'format': format,
    if (created != null) 'created': created,
    if (identifiedBy != null || identifiedAt != null || identifiedExtra.isNotEmpty)
      'identified': {...identifiedExtra, if (identifiedAt != null) 'at': identifiedAt, if (identifiedBy != null) 'by': identifiedBy},
    'entries': {
      for (final e in entries.entries) e.key: e.value.toJson(),
      for (final e in unreadable.entries)
        if (e.key.startsWith('entries/') && !entries.containsKey(e.key.substring(8))) e.key.substring(8): e.value,
    },
    if (pending.isNotEmpty || unreadable.keys.any((k) => k.startsWith('pending/')))
      'pending': {
        for (final e in pending.entries) e.key: e.value.toJson(),
        for (final e in unreadable.entries)
          if (e.key.startsWith('pending/') && !pending.containsKey(e.key.substring(8))) e.key.substring(8): e.value,
      },
    if (cleaning.isNotEmpty || unreadable.keys.any((k) => k.startsWith('cleaning/')))
      'cleaning': {
        for (final e in cleaning.entries) e.key: e.value.toJson(),
        for (final e in unreadable.entries)
          if (e.key.startsWith('cleaning/') && !cleaning.containsKey(e.key.substring(9))) e.key.substring(9): e.value,
      },
  };

  /// Whether this state holds everything [o] holds: folding [o] in (the union)
  /// changes nothing. The check before a binder temp or copy carrying inbox
  /// state may go: every `pending` key with its text and an `n` at least as
  /// high, every record's `n`, `removed`, status and targets, `filing`,
  /// `cleaning` and `identified`.
  bool covers(InboxState o) => _canonical(merge(o).toJson()) == _canonical(toJson());

  /// The union of two states (a binder file and a copy of it).
  InboxState merge(InboxState o) {
    final entries = <String, InboxRecord>{...this.entries};
    for (final e in o.entries.entries) {
      final mine = entries[e.key];
      entries[e.key] = mine == null ? e.value : mine.merge(e.value);
    }
    final pending = <String, InboxPending>{...this.pending};
    for (final e in o.pending.entries) {
      final mine = pending[e.key];
      pending[e.key] = mine == null ? e.value : mine.merge(e.value);
    }
    final cleaning = <String, InboxCleaning>{...this.cleaning};
    for (final e in o.cleaning.entries) {
      final mine = cleaning[e.key];
      cleaning[e.key] = mine == null ? e.value : mine.merge(e.value);
    }
    String? earlier(String? a, String? b) => a == null ? b : (b == null ? a : (a.compareTo(b) <= 0 ? a : b));
    final idFirst = identifiedAt != null && (o.identifiedAt == null || identifiedAt!.compareTo(o.identifiedAt!) <= 0);
    return InboxState(
      format: format > o.format ? format : o.format,
      created: earlier(created, o.created),
      identifiedAt: idFirst ? identifiedAt : (o.identifiedAt ?? identifiedAt),
      identifiedBy: idFirst ? identifiedBy : (o.identifiedBy ?? identifiedBy),
      identifiedExtra: {...o.identifiedExtra, ...identifiedExtra},
      // An unreadable value never stands beside a readable one of its key.
      unreadable: {
        for (final e in {...o.unreadable, ...unreadable}.entries)
          if (!_hasReadable(e.key, entries, pending, cleaning)) e.key: e.value,
      },
      entries: entries,
      pending: pending,
      cleaning: cleaning,
      extra: {...o.extra, ...extra},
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

/// The unfiled occurrences of [hash] across Inbox.md and its copies (R-1):
/// `max(0, main + extra - held)`, where `extra` is the most any copy holds
/// beyond `main + removed` (`max over copies of max(0, copyCount - main -
/// removed)`, what D would append) and `held` is `n - removed` of its filed or
/// dismissed record. [mainCount] is its occurrences in the inbox file (0 when none) and
/// [copyCounts] those in each identified copy. The same rule decides what D
/// appends from a copy.
///
/// [ignoreFiled]: the record's filed box is gone (the filed-box check), so it
/// covers nothing and every occurrence is open.
int inboxUnfiledOccurrences(
  InboxState state,
  String hash,
  int mainCount,
  Iterable<int> copyCounts, {
  bool ignoreFiled = false,
}) {
  final removed = state.record(hash)?.removed ?? 0;
  var extra = 0;
  for (final c in copyCounts) {
    final e = c - mainCount - removed;
    if (e > extra) extra = e;
  }
  // Inbox.md after D's merge holds main + extra; `held` of those are filed or
  // dismissed.
  final open = mainCount + extra - (ignoreFiled ? 0 : (state.record(hash)?.held ?? 0));
  return open > 0 ? open : 0;
}

/// Which occurrences of each hash of a copy [copy] Inbox.md is missing:
/// `count in copy - (count in main + removed)` where that is positive. A copy
/// is redundant (its Delete may pass) exactly when the result is empty.
Map<String, int> inboxMissingOccurrences(Map<String, int> copy, Map<String, int> main, InboxState state) {
  final out = <String, int>{};
  for (final e in copy.entries) {
    final have = (main[e.key] ?? 0) + (state.record(e.key)?.removed ?? 0);
    if (e.value > have) out[e.key] = e.value - have;
  }
  return out;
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

  /// A copy whose member is [state]; the file's other members keep their bytes.
  Binder withInboxState(InboxState state) =>
      Binder.tryRead(fields.set(inboxStateKey, RawJson.encode(state.toJson())))!;

  /// A copy without the member.
  Binder withoutInboxState() => hasInboxState ? Binder.tryRead(fields.remove(inboxStateKey))! : this;
}
