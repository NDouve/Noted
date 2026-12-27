// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:math' show max;

import '../ai/ai_access.dart';
import '../box_api/codec_registry.dart';
import '../format/page_format.dart';
import '../json/raw_json.dart';
import '../model/box_types.dart';
import '../model/page.dart';
import 'conflict_copy.dart';
import 'conflict_records.dart';
import 'merge_rules.dart';
import 'page_merge.dart';

/// What this device knows of the order of one page's box versions (0315), so a
/// file that brings an older one back (a sync client puts an older file in place
/// of a newer one) doesn't take the newer text away, and a box is merged from the
/// newest version both sides come from.
///
/// For each box of a page saved here it holds a line: the newest version and the
/// ones known to come before it. It has no clock and touches no file: times are
/// passed in, in ms since the epoch.
///
/// - A changed page file: [merge] it into the page on screen, or ask [repair]
///   for a page that isn't open. Once the result stands, [took] it.
/// - A save: [saved] for the open page, [wrote] for a closed one.
/// - The store: [toJson], [tryRead], [prune], [expired].
///
/// Box data is only ever compared and kept as stored, never decoded here (the
/// merge of two changes is [mergePage]'s).
final class PageLine {
  /// Knows nothing: [merge] is [mergePage] until the first [saved].
  PageLine();

  /// How long a version is kept after it was replaced, and a page after its last
  /// save here.
  static const Duration keepFor = Duration(days: 30);

  /// The most versions remembered for a box, and the most of them with their
  /// bytes; the oldest go first.
  static const int versionLimit = 1000;
  static const int bytesLimit = 8;

  /// The most bytes of earlier versions held for the page.
  static const int pageBytesLimit = 1 << 20;

  /// The most nodes and headers of the page's files remembered.
  static const int seenLimit = 5000;

  /// The format [toJson] writes.
  static const int format = 1;

  // An unknown version this much older than the newest one replaces it, but the
  // newest is recorded.
  static const int _surelyOlder = 2 * 60 * 1000;

  final Map<String, _Line> _lines = {};

  // The nodes and headers this page's file has held, by hash, in order.
  final Set<String> _seen = {};

  // Since a write made from a file without the newest versions, or without what
  // is recorded in them ([wrote]), until a merge of that file stands: the versions
  // it left, by box id, and the boxes that file lacked.
  final Map<String, String> _behind = {};
  final Set<String> _lacked = {};

  // By box id, the oldest first: versions held here that are nowhere else any
  // more ([setAside]). No rule reads it: it says nothing about any order.
  final Map<String, List<_Version>> _aside = {};

  NotedPage? _newest;
  int _savedAt = 0;

  /// The page in its newest versions, or null while nothing was saved here.
  NotedPage? get newest => _newest;

  /// When this device last saved the page.
  int get savedAt => _savedAt;

  /// The versions this device held that are neither on the page, nor recorded in a
  /// box of it, nor known to come before what is there: a recorded one that went
  /// with an arriving file, one the file replaced with another it wasn't made
  /// from. Kept so that no text goes without a trace, within the same limits; no
  /// merge reads them. By box, the oldest first.
  List<SetAsideVersion> get setAside => List.unmodifiable([
    for (final MapEntry(key: id, value: list) in _aside.entries)
      for (final x in list) SetAsideVersion._(id, x),
  ]);

  /// Whether the page's last save here is longer ago than [keepFor] at [now].
  bool expired(int now) => now - _savedAt > keepFor.inMilliseconds;

  // ---------------------------------------------------------------------------
  // A file that arrives.

  /// Merges [theirs], the page file saved at [theirsTime], into [mine], the page
  /// on screen; [base] is the file as last read or written. As [mergePage], but
  /// each box is merged from the newest version both sides are known to come
  /// from, and of a file of before (nothing in it is new here, and a box goes back)
  /// the header and the order say nothing either. Changes nothing here: see [took].
  LineMerge merge(NotedPage base, NotedPage mine, NotedPage theirs, CodecRegistry codecs, {required int theirsTime}) {
    final merged = _merge(base, mine, theirs, codecs, theirsTime);
    return LineMerge._(merged.page, merged.conflictedIds, base, merged.base, mine, theirs, merged.theirs, codecs, theirsTime);
  }

  /// What a page that isn't open should hold now that its file is [file], saved
  /// at [fileTime]; null while nothing was saved here. When the result
  /// [LineMerge.differs] from the file, it is to be written over it.
  LineMerge? repair(NotedPage file, CodecRegistry codecs, {required int fileTime}) {
    final page = _newest;
    return page == null ? null : merge(page, page, file, codecs, theirsTime: fileTime);
  }

  /// The file of [merge] was taken in. [written]: this app also wrote the merged
  /// page to the file (a repair, the sync engine's merge). Whether bytes were
  /// forgotten that must not stay in the store either: write it at once.
  bool took(LineMerge merge, {required int at, bool written = false}) {
    final before = _newest;
    if (before == null) return false;
    final theirs = merge.theirs;
    final held = _held([before, merge.mine]);
    // A box on screen that isn't made from the newest version here: the file it
    // is in was taken without telling this line.
    final untold = <String, BoxRecord>{};
    final fileBefore = _byId(merge.fileBefore);
    for (final m in merge.mine.nodes) {
      final now = _lines[m.id]?.now;
      if (now == null || m is! BoxRecord || !_untold(now, fileBefore[m.id], m)) continue;
      untold[m.id] = m;
      _take(m.id, _Version.of(m)!, at);
    }
    final newest = _replaced(before, untold);
    _holdLines(held);
    // Without what is typed and not saved.
    final page = _samePage(merge.mine, newest)
        ? merge.page
        : _merge(merge.fileBefore, newest, theirs, merge._codecs, merge.theirsTime).page;
    var forgot = false;
    final inFile = _byId(merge._read);
    for (final r in page.nodes) {
      if (r is! BoxRecord) continue;
      final v = _Version.of(r);
      final line = _lines[r.id];
      if (v == null) {
        forgot = _lines.remove(r.id) != null || forgot;
        continue;
      }
      final now = line?.now;
      final t = inFile[r.id];
      if (now == null) {
        // Deleted here before: its text is forgotten, but its versions stay known.
        final back = _lines[r.id] ??= _Line(null);
        for (final x in back.past) {
          x.apart = true;
        }
        back.newest(v);
      } else if (now.key == v.key) {
        line!.now = v;
      } else if (t is BoxRecord && _keyOf(t) == v.key) {
        _take(r.id, v, at);
      } else {
        line!.join(now, at);
        final other = t is BoxRecord ? _Version.of(t) : null;
        if (other != null && !_recorded(r).contains(other.key)) line.join(other, at);
        line.newest(v);
      }
    }
    _see(theirs);
    if (written) {
      _see(page);
      _savedAt = at;
    }
    _behind.clear();
    _lacked.clear();
    return _settle(page, at, held) || forgot;
  }

  // [v] was taken from the file: the newest one here joins the versions before it
  // when [v] is made from one of them or is the later one. Else nothing says which
  // of the two comes first; those before it stay known.
  void _take(String id, _Version v, int at) {
    final line = _lines[id]!;
    final now = line.now!;
    final all = [...line.past, now];
    final known = line.parentsOf(v).isNotEmpty;
    final later =
        v.editedAt != null &&
        now.editedAt != null &&
        v.editedAt! > now.editedAt! &&
        !all.any((x) => x.ancestor == v.rev);
    if (known || later) {
      // The same content under another revision has no order known: another device
      // may have them the other way round, and neither would give way.
      if (v.hash != now.hash || v.isFrom(now)) line.join(now, at);
      // Only the later one: its text wasn't made from any of these.
      if (!known) {
        for (final x in line.past) {
          x.apart = true;
        }
      }
      if (!(v.node?.isSealed ?? false)) line.forgetMadeFrom(v);
      line.newest(v);
    } else {
      for (final x in line.past) {
        x.apart = true;
      }
      line.newest(v);
    }
  }

  // Whether [m], the box on screen, is the file's [b] as it was, in a version that
  // isn't the newest here.
  static bool _untold(_Version now, CanvasNode? b, BoxRecord m) {
    final key = _keyOf(m);
    return key != null && key != now.key && b is BoxRecord && _keyOf(b) == key;
  }

  ({NotedPage page, NotedPage base, NotedPage theirs, Set<String> conflictedIds}) _merge(
    NotedPage base,
    NotedPage mine,
    NotedPage file,
    CodecRegistry codecs,
    int theirsTime,
  ) {
    final from = <String, CanvasNode?>{};
    final finish = <String, BoxRecord Function(BoxRecord r)>{};
    final before = _byId(base), here = _byId(mine);
    _shareKnown([here, before], file);
    final theirs = _stamped(file, here), there = _byId(theirs);
    final old = _isOld(file, theirs);
    for (final t in theirs.nodes) {
      final m = here[t.id];
      if (t is! BoxRecord || m is! BoxRecord) continue;
      final b = before[t.id];
      if (m.toRaw() == t.toRaw()) continue;
      final way = _wayOf(b, m, t, codecs, old: old, theirsTime: theirsTime);
      if (way == null) continue;
      if (way.from != null) from[t.id] = way.from;
      finish[t.id] = way.finish;
    }
    // A box the file never had to lose isn't deleted there.
    final kept = <String>{};
    final behind = _behindOurs(theirs);
    // One that is new as a whole was written by a device that deleted what it lacks.
    final isWhole = old && _seen.contains(_pageHash(file));
    for (final m in mine.nodes) {
      if (m is! BoxRecord || there[m.id] != null) continue;
      if (isWhole ? before[m.id] == null && _lines[m.id]?.now == null : !_lacked.contains(m.id)) {
        if (_isCopyOf(m, behind)) from[m.id] = null;
        continue;
      }
      from[m.id] = null;
      if (!m.conflicts.any((c) => c.deleted)) kept.add(m.id);
    }
    final used = from.isEmpty ? base : _withNodes(base, from, mine);
    final merged = mergePage(used, mine, old ? _headedAs(theirs, used) : _withHeader(theirs, used, mine), codecs, theirsTime: theirsTime);
    final conflicted = {...merged.conflictedIds};
    final changed = <String, BoxRecord>{};
    late final time = _timeOf(theirs) ?? theirsTime;
    for (final r in merged.page.nodes) {
      if (r is! BoxRecord) continue;
      final m = here[r.id], t = there[r.id];
      var now = finish[r.id]?.call(r) ?? r;
      if (m is BoxRecord && t is BoxRecord) now = _metEncrypted(now, m, t, theirsTime);
      if (kept.contains(r.id)) now = now.withConflict(BoxConflict.deleted(at: time));
      if (identical(now, r)) continue;
      changed[r.id] = now;
      if (now.conflicts.length > r.conflicts.length) conflicted.add(r.id);
    }
    return (page: _replaced(merged.page, changed), base: used, theirs: theirs, conflictedIds: conflicted);
  }

  // Most of a page is as it was: what is known of that needs no hashing.
  static void _shareKnown(List<Map<String, CanvasNode>> known, NotedPage page) {
    for (final n in page.nodes) {
      for (final nodes in known) {
        final x = nodes[n.id];
        if (x != null && !identical(x, n) && x.toRaw() == n.toRaw()) shareHashes(x, n);
      }
    }
  }

  // [file] with a revision for each box that another program edited without one: its
  // revision is known here with other content only. From here on that is an edit
  // like any other, made from the version of that revision. Never a sealed box.
  NotedPage _stamped(NotedPage file, Map<String, CanvasNode> here) {
    final edits = <String, BoxRecord>{};
    for (final t in file.nodes) {
      final line = t is BoxRecord ? _lines[t.id] : null;
      final now = line?.now, m = here[t.id];
      if (now == null || t is! BoxRecord || t.isSealed || (m is BoxRecord && m.isSealed)) continue;
      if (t.rev != now.rev && !line!.past.any((x) => x.rev == t.rev)) continue;
      final v = _Version.of(t);
      if (v == null || line!.find(v.key) != null || !conflictsAllReadable(t)) continue;
      if (m is BoxRecord && (_keyOf(m) == v.key || _recorded(m).contains(v.key))) continue;
      edits[t.id] = withStamps(t, rev: unstampedRev(v.rev, v.hash), baseRev: v.rev, device: t.device, at: t.editedAt);
    }
    return _replaced(file, edits);
  }

  // [file], in which something is new, as far as its header says anything. One this
  // page had before says nothing when a box is of an earlier version too, or made
  // from one: its device didn't have the newest header. Nor does, in another header,
  // an AI access of before that is looser than the one of [mine].
  NotedPage _withHeader(NotedPage file, NotedPage base, NotedPage mine) {
    bool isBehind(CanvasNode n) {
      final line = _lines[n.id], now = line?.now;
      final v = n is BoxRecord ? _Version.of(n) : null;
      if (now == null || v == null || v.key == now.key) return false;
      if (line!.find(v.key) != null) return true;
      final from = line.parentsOf(v);
      // Not an earlier text chosen again: that may have been done to the newest.
      return from.isNotEmpty && from.last.key != now.key && !line.past.any((x) => x.hash == v.hash);
    }

    int rank(NotedPage p) => aiAccessRank(p.meta, topOfChain: false);
    final known = _seen.contains(_headerHash(file));
    final looser = rank(file) < rank(mine) && _seen.contains(_accessOf(file));
    if (!known && !looser || !file.nodes.any(isBehind)) return file;
    if (known) return NotedPage.fromParts(base.top, _strictest(base, file), file.nodes);
    return file.withMeta(stricterAiAccess(file.meta, base.meta, topOfChain: false));
  }

  // The old [file] with the header, the other fields and the order of [base]: what a
  // file of before says of the page itself is no change either.
  static NotedPage _headedAs(NotedPage file, NotedPage base) {
    final nodes = [...file.nodes];
    final common = {
      for (final n in base.nodes)
        if (file.node(n.id) != null) n.id,
    };
    reorderLike(nodes, common, [
      for (final n in base.nodes)
        if (common.contains(n.id)) n.id,
    ]);
    return NotedPage.fromParts(base.top, _strictest(base, file), nodes);
  }

  // The header of [base], with the AI access of [file] if that is stricter: it may
  // have been set back there, which reads as a header of before.
  static PageMeta _strictest(NotedPage base, NotedPage file) => stricterAiAccess(base.meta, file.meta, topOfChain: false);

  // How [t], in the file, is merged into [m]: the version to merge from in place
  // of [b] (null: [b]) and what is left to do to the result. Null: as [mergePage]
  // does it. The first case that fits decides.
  ({CanvasNode? from, BoxRecord Function(BoxRecord r) finish})? _wayOf(
    CanvasNode? b,
    BoxRecord m,
    BoxRecord t,
    CodecRegistry codecs, {
    required bool old,
    required int theirsTime,
  }) {
    final line = _lines[t.id];
    final now = line?.now;
    final v = _Version.of(t), mv = _keyOf(m);
    if (line == null || now == null || v == null || mv == null) return null;
    if (b is BoxRecord ? _keyOf(b) == null || !conflictsAllReadable(b) : b != null) return null;
    if (!conflictsAllReadable(m) || !conflictsAllReadable(t)) return null;
    final box = b as BoxRecord?;
    final bv = box == null ? null : _keyOf(box);
    if (_untold(now, b, m)) return null;
    // Written by this app over a file without the records of the box here: their
    // absence settles nothing.
    final unsettled = _behind[t.id] == v.key;
    // The version the file had.
    if (v.key == bv) return unsettled ? (from: box!.withoutConflicts(), finish: (r) => r) : null;
    // Its device saw ours: its choice counts, or two devices would swap their
    // versions without end.
    final seenThere = _recorded(t);
    if (seenThere.contains(mv) || seenThere.contains(bv)) return null;
    // Two merges of the same two versions, in another order: every device keeps
    // the same one. Recorded if those two can't give its text: its device had other
    // text, by another program, under one of the two revisions.
    if (mv == now.key && v.key != mv && line.madeOfSame(v, now) && v.rev.compareTo(now.rev) > 0) {
      final other = _isMergeHere(line, v, codecs) ? const <BoxRecord>[] : [t];
      return (from: _placedAs(t, box), finish: (r) => _record(r, other, theirsTime, also: t.conflicts));
    }
    final inLine = line.find(v.key);
    // Recorded here, and never the newest: it was shown there all along. A choice has
    // a revision of its own.
    final isUnchanged = box != null && mv == bv && _sameRecords(m, box) && line.parentsOf(v).isEmpty;
    if (inLine == null && (old || isUnchanged) && _recorded(m).contains(v.key)) {
      final news = [
        for (final c in t.conflicts)
          if (!c.deleted && _isNews(line, c)) c,
      ];
      return (from: _placedAs(t, box), finish: (r) => _record(r, const [], theirsTime, also: news));
    }
    // Recorded here, and now shown there: someone's choice.
    if (box != null && !old && inLine != null && mv == bv && _sameRecords(m, box) && _recorded(box).contains(v.key)) {
      return (from: null, finish: (r) => _record(r, [m, ..._boxesIn(m)], theirsTime, except: v.key, also: m.conflicts));
    }
    // The newest text here under a revision made from the newest one: taken, whatever
    // the file was before and also when the line has it as an earlier one, or two
    // devices would put back each other's revision for ever.
    if (mv == now.key && v.key != mv && v.hash == now.hash && v.isFrom(now) && now.node != null) {
      // One the line has was there before, and one by another program is no choice:
      // neither settles anything recorded here.
      final open = [
        for (final c in m.conflicts)
          if ((inLine != null || isUnstampedEdit(t)) && !c.deleted) c,
      ];
      // What was recorded only here, since that file, it can't have settled.
      return (from: bv == mv ? box : now.node, finish: (r) => _record(r, const [], theirsTime, also: open));
    }
    if (inLine != null) {
      final isNow = v.key == now.key;
      final from = _seen.contains(nodeHash(t)) ? t : _placedAs(t, isNow ? now.node : box);
      final List<BoxConflict> records;
      if (isNow) {
        records = t.conflicts.toSet().containsAll(m.conflicts)
            ? t.conflicts
            : [
                ...m.conflicts,
                for (final c in t.conflicts)
                  if (!holdsRecord(m.conflicts, c)) c,
              ];
      } else {
        // Its own records stay too when this device never had them (0120: each is
        // kept until someone settles it).
        records = [
          ...m.conflicts,
          for (final c in t.conflicts)
            if (!c.deleted && _isNews(line, c) && !holdsRecord(m.conflicts, c)) c,
        ];
      }
      return (
        from: from,
        finish: (r) {
          final kept = [
            for (final c in records)
              if (c.deleted || !_holds(c, r)) c,
          ];
          final out = _sameList(kept, r.conflicts) ? r : r.withConflicts(flatRecords(r, kept));
          return old && !isNow ? _record(out, [t], theirsTime) : out;
        },
      );
    }
    final ancestors = line.parentsOf(v);
    // The content here under another revision: as the file has it. But made from an
    // earlier version than the newest one, it settles nothing recorded here, unless
    // it is an earlier text chosen again or made from one recorded here: that may
    // be a choice in this conflict.
    if (sameBoxContent(t, m)) {
      final open = [
        for (final c in m.conflicts)
          if (!c.deleted) c,
      ];
      if (open.isEmpty ||
          ancestors.isEmpty ||
          ancestors.last.key == now.key ||
          line.past.any((x) => x.hash == v.hash) ||
          _boxesIn(m).any((x) => x.rev != null && v.isFromRev(x.rev!))) {
        return null;
      }
      return (from: box, finish: (r) => _record(r, const [], theirsTime, also: open));
    }
    final byOther = isUnstampedEdit(t);
    // Two contents that other programs gave one revision: nothing says which came
    // first, and each device may have the other one.
    if (byOther && isUnstampedEdit(m) && t.baseRev == m.baseRev) {
      return (from: _placedAs(t, box), finish: (r) => _record(r, [t], theirsTime, also: t.conflicts));
    }
    final at = v.editedAt, newestAt = now.editedAt;
    // An earlier text chosen again, with one of the two versions of that choice not
    // known here: as late as ours, so it may well have been made after it.
    if (ancestors.isNotEmpty &&
        ancestors.last.key != now.key &&
        {for (final x in ancestors) x.rev}.length < 2 &&
        line.past.any((x) => x.hash == v.hash) &&
        !byOther &&
        at != null &&
        at >= (newestAt ?? 0)) {
      return null;
    }
    // Two contents of one revision, here or recorded here: nothing says which of
    // them it was made from, so both sides are kept, unless its text is one known
    // here, chosen again. A merge has two revisions: it is merged from the merge
    // made here of the same two, else from the later one.
    final isOne =
        ancestors.map((x) => x.rev).toSet().length == ancestors.length &&
        // One that is recorded there too was seen as it was made.
        !_boxesIn(m).any(
          (x) => !_recorded(t).contains(_keyOf(x)) && ancestors.any((y) => x.rev == y.rev && contentHash(x) != y.hash),
        );
    final isCertain =
        isOne ||
        ancestors.last.key == now.key && (line.past.any((x) => x.hash == v.hash) || _boxesIn(m).any((x) => sameBoxContent(x, t)));
    if (ancestors.isNotEmpty && isCertain) {
      final a = [
        ancestors.last,
        if (ancestors.length > 1)
          for (final x in [...line.past, now])
            if (ancestors.every(x.isFrom)) x,
      ].last;
      if (a.key == bv) return (from: unsettled ? box!.withoutConflicts() : null, finish: (r) => r);
      final node = a.key == now.key
          ? now.node
          : a.apart
          ? null
          : a.node;
      if (node != null) {
        final placed = a.key == now.key || box == null ? node : _placedAs(node, box);
        // Records settled since that version say nothing about the ones there.
        final earlier = bv != null && line.isBefore(bv, a.key);
        return (from: placed.withConflicts(earlier ? box!.conflicts : const []), finish: (r) => r);
      }
    }
    if (ancestors.isNotEmpty || unsettled) {
      return (
        from: _placedAs(t, box),
        finish: (r) => _record(r, [t], theirsTime, also: t.conflicts),
      );
    }
    if (mv == now.key && at != null && newestAt != null && at < newestAt - _surelyOlder) {
      return (from: null, finish: (r) => sameBoxContent(r, t) ? _record(r, [m], theirsTime) : r);
    }
    return null;
  }

  // Whether merging two versions of [line] that [v] is made from gives its text.
  static bool _isMergeHere(_Line line, _Version v, CodecRegistry codecs) {
    NotedPage alone(BoxRecord b) => NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(b);
    final held = [
      for (final x in [...line.past, ?line.now]) ?x.node,
    ];
    final parents = [
      for (final x in line.parentsOf(v)) ?x.node,
    ];
    for (final a in parents) {
      for (final b in parents) {
        if (a.rev == b.rev) continue;
        for (final base in held) {
          final m = mergePage(alone(base), alone(a), alone(b), codecs, theirsTime: 0);
          final box = m.page.node(a.id);
          if (m.conflictedIds.isEmpty && box is BoxRecord && contentHash(box) == v.hash) return true;
        }
      }
    }
    return false;
  }

  // Whether [line] doesn't know the version [c] records.
  static bool _isNews(_Line line, BoxConflict c) {
    final box = _boxIn(c);
    final key = box == null ? null : _keyOf(box);
    return key == null || line.find(key) == null;
  }

  // Whether nothing in [file] is new here and a box in it goes back to an earlier
  // version: a file of before, and not a change made to one. [read] is [file] as
  // [_stamped] reads it.
  bool _isOld(NotedPage file, NotedPage read) {
    bool isEarlier(CanvasNode n) {
      final line = _lines[n.id];
      final key = n is BoxRecord ? _keyOf(n) : null;
      if (line?.now == null || key == null || key == line!.now!.key) return false;
      if (line.find(key) != null) return true;
      // Recorded here since. No choice: that has a revision of its own.
      if (_Version.of(n as BoxRecord)!.isFrom(line.now!)) return false;
      final newest = _newest?.node(n.id);
      return newest is BoxRecord && _recorded(newest).contains(key);
    }

    return read.nodes.any(isEarlier) && _hashesOf(file).every(_seen.contains);
  }

  // Of each box that [file] has in an earlier version than here, or in one made from
  // an earlier one: that version, and those known to come after it. What was made of
  // those isn't in that file.
  ({Set<String> shown, List<_Version> after}) _behindOurs(NotedPage file) {
    final shown = <String>{};
    final after = <_Version>[];
    for (final t in file.nodes) {
      final line = t is BoxRecord ? _lines[t.id] : null;
      final now = line?.now;
      final v = now == null ? null : _Version.of(t as BoxRecord);
      if (v == null || v.key == now!.key) continue;
      final past = line!.past;
      var i = past.indexWhere((x) => x.key == v.key);
      if (i < 0) {
        final parents = line.parentsOf(v);
        if (parents.isEmpty || parents.last.key == now.key) continue;
        i = past.lastIndexOf(parents.last);
      }
      shown.add(past[i].rev);
      after.addAll([...past.skip(max(i + 1, past.length - bytesLimit)), now]);
    }
    return (shown: shown, after: after);
  }

  // Whether the box [m] began as a copy of a version that Place both put beside the
  // one kept, in one of the versions after those [shown].
  bool _isCopyOf(BoxRecord m, ({Set<String> shown, List<_Version> after}) file) {
    if (file.after.isEmpty) return false;
    final line = _lines[m.id];
    final revs = {
      for (final x in [...?line?.past.take(bytesLimit), ?line?.now, ?_Version.of(m)]) ...[x.rev, ?x.ancestor],
    };
    return revs.any(file.shown.contains) || file.after.any((x) => revs.any(x.isFromRev));
  }

  // ---------------------------------------------------------------------------
  // A save by this app.

  /// The open page was saved as [page] over [base], its file before (null: none).
  /// What is on screen always comes from the newest version here. Returns what
  /// [took] does. A save that gave no answer is told here as well: it may have
  /// landed, and a file that comes back with it, or without it, is merged as from
  /// this device then ([mergeBaseInDoubt] stays the base of [merge]).
  bool saved(NotedPage? base, NotedPage page, {required int at}) {
    final held = _held([?_newest]);
    if (base != null) _shareKnown([_byId(_newest)], base);
    _shareKnown([_byId(_newest), _byId(base)], page);
    var forgot = false;
    final before = _byId(base == null ? null : _stamped(base, const {})), newest = _byId(_newest);
    for (final n in page.nodes) {
      if (n is BoxRecord) forgot = _saveBox(n, before[n.id], newest[n.id], at) || forgot;
    }
    if (_seen.isEmpty && base != null) _see(base);
    _see(page);
    _savedAt = at;
    _behind.clear();
    _lacked.clear();
    return _settle(page, at, held) || forgot;
  }

  // [n] was saved over [b]; [was] is the box in its newest version until now.
  bool _saveBox(BoxRecord n, CanvasNode? b, CanvasNode? was, int at) {
    final v = _Version.of(n);
    if (v == null) return _lines.remove(n.id) != null;
    final line = _lines[n.id] ??= _Line(null);
    final still = _recorded(n)..add(v.key);
    final before = <_Version>[
      // Versions of a conflict settled since.
      for (final x in [was, b])
        if (x is BoxRecord)
          for (final r in _boxesIn(x)) ?_Version.of(r),
      if (b is BoxRecord) ?_Version.of(b),
    ];
    for (final x in before) {
      if (!still.contains(x.key) && x.key != line.now?.key && line.find(x.key) == null) line.join(x, at);
    }
    final now = line.now;
    if (now != null && !still.contains(now.key)) line.join(now, at);
    // An earlier version back on screen, after the newest one was deleted there. A
    // choice has a revision of its own, but for a sealed box.
    if (!n.isSealed) line.forgetMadeFrom(v);
    line.newest(v);
    return false;
  }

  /// This app wrote [to] to the file of a page that isn't open, made from the file
  /// [from]. A box that wasn't there as it is here never takes the
  /// newest one's place: it stays for [repair] to merge, and a box [from] lacked
  /// isn't deleted by that write. Returns what [took] does.
  bool wrote(NotedPage from, NotedPage to, {required int at}) {
    final newest = _newest;
    if (newest == null) return saved(from, to, at: at);
    final made = _byId(from), had = _byId(newest), written = _byId(to);
    _shareKnown([had], from);
    _shareKnown([had, made], to);
    bool isNewest(String id) {
      final now = _lines[id]?.now;
      if (now == null) return true;
      final f = made[id], n = had[id];
      return f is BoxRecord && _keyOf(f) == now.key && n is BoxRecord && _sameRecords(f, n);
    }

    final late = {
      for (final id in {for (final n in newest.nodes) n.id, for (final n in to.nodes) n.id})
        if (!isNewest(id)) id,
    };
    if (late.isEmpty && _behind.isEmpty && _lacked.isEmpty) return saved(from, to, at: at);
    final held = _held([newest]);
    var page = newest.withMeta(mergePage(from, newest, to, CodecRegistry(), theirsTime: at).page.meta);
    var forgot = false;
    for (final n in to.nodes) {
      final f = made[n.id], was = had[n.id];
      if (late.contains(n.id)) {
        if (n is BoxRecord) {
          if (_keyOf(n) case final key?) _behind[n.id] = key;
        }
        continue;
      }
      // One deleted here that the older file still had: the repair decides.
      if (was == null && f != null) continue;
      if (n is! BoxRecord && f?.toRaw() != was?.toRaw()) continue;
      if (n is BoxRecord) forgot = _saveBox(n, f, was, at) || forgot;
      page = was == null ? page.insertNode(n) : page.replaceNode(n);
    }
    for (final n in newest.nodes) {
      if (written[n.id] != null) continue;
      if (made[n.id] == null) {
        _lacked.add(n.id);
      } else if (!late.contains(n.id)) {
        page = page.removeNode(n.id);
      }
    }
    // Not [to]: the repair has yet to take it in, as a file with something new.
    _see(from);
    _savedAt = at;
    return _settle(page, at, held) || forgot;
  }

  // ---------------------------------------------------------------------------
  // What is kept.

  // The versions held here, by box id and key: those of the lines, and those
  // recorded in the boxes of [pages].
  Map<String, Map<String, _Version>> _held(List<NotedPage> pages) {
    final held = <String, Map<String, _Version>>{};
    for (final p in pages) {
      for (final n in p.nodes) {
        if (n is! BoxRecord || !n.isConflicted) continue;
        for (final r in _boxesIn(n)) {
          final v = _Version.any(r);
          (held[n.id] ??= {})[v.key] = v;
        }
      }
    }
    _holdLines(held);
    return held;
  }

  void _holdLines(Map<String, Map<String, _Version>> held) {
    for (final MapEntry(key: id, value: line) in _lines.entries) {
      for (final x in [...line.past, ?line.now]) {
        if (x.node != null) (held[id] ??= {})[x.key] = x;
      }
    }
  }

  /// The file of a page that isn't open is [file] now, which isn't merged yet: the
  /// versions in it that are known nowhere here are [setAside], as another file may
  /// take its place first. The rest stays as it is, and no merge changes. Null when
  /// that changes nothing, else what [took] returns.
  bool? passing(NotedPage file, {required int at}) {
    final newest = _newest;
    if (newest == null) return null;
    final here = _byId(newest);
    bool? forgot;
    for (final n in file.nodes) {
      if (n is! BoxRecord) continue;
      final box = here[n.id], line = _lines[n.id];
      // Deleted here, sealed or without a revision: nothing of it stays.
      if (line == null ? box != null : line.now == null) continue;
      final had = _aside[n.id] ?? const <_Version>[];
      // Never the text of a box that is encrypted by now.
      final encrypted = isEncryptedBox(n) || box is BoxRecord && isEncryptedBox(box);
      final list = [
        for (final x in had)
          if (!encrypted || isEncryptedBox(x.node!)) x,
      ];
      if (list.length < had.length) forgot = true;
      final there = {
        for (final x in list) x.key,
        if (box is BoxRecord) ...{
          _Version.any(box).key,
          for (final r in _boxesIn(box)) _Version.any(r).key,
        },
      };
      for (final b in [n, ..._boxesIn(n)]) {
        if (encrypted && !isEncryptedBox(b)) continue;
        final v = _Version.any(b);
        if (line?.find(v.key) != null || !there.add(v.key)) continue;
        list.add(v.setAsideAt(at));
        forgot ??= false;
      }
      list.isEmpty ? _aside.remove(n.id) : _aside[n.id] = list;
    }
    if (forgot != null) prune(at);
    return forgot;
  }

  // Sets aside what is left of [held] now that the lines are up to date and [page]
  // is the page. Whether bytes went that may not stay, as in [_settle].
  bool _putAside(NotedPage page, Map<String, Map<String, _Version>> held, int at) {
    var forgot = false;
    final nodes = _byId(page);
    for (final id in {..._aside.keys, ...held.keys}) {
      final box = nodes[id], line = _lines[id];
      final had = _aside.remove(id) ?? const <_Version>[];
      final there = {
        if (box is BoxRecord) ...{
          _Version.any(box).key,
          for (final r in _boxesIn(box)) _Version.any(r).key,
        },
        for (final x in line?.past ?? const <_Version>[])
          if (x.node != null) x.key,
      };
      // Of a box that was never on the page here ([passing]).
      if (box == null && line == null && had.isNotEmpty) {
        _aside[id] = had;
        continue;
      }
      // Deleted, sealed or without a revision: as the line, nothing stays.
      if (box is! BoxRecord || line?.now == null) {
        forgot = forgot || had.isNotEmpty || (held[id]?.keys.any((k) => !there.contains(k)) ?? false);
        continue;
      }
      final list = <_Version>[];
      for (final x in [...had, ...?held[id]?.values]) {
        // Its bytes went with the line's.
        if (x.node == null || !there.add(x.key)) continue;
        if (isEncryptedBox(box) && !isEncryptedBox(x.node!)) {
          forgot = true;
          continue;
        }
        list.add(x.setAsideAt(x.replacedAt == 0 ? at : x.replacedAt));
      }
      if (list.isNotEmpty) _aside[id] = list;
    }
    return forgot;
  }

  // [page] is the page in its newest versions now; [held] is what was held before.
  // Whether bytes went that may not stay: those of a box deleted, or of one
  // encrypted since.
  bool _settle(NotedPage page, int at, Map<String, Map<String, _Version>> held) {
    _newest = page;
    var forgot = false;
    final nodes = _byId(page);
    for (final MapEntry(key: id, value: line) in _lines.entries) {
      final now = line.now;
      if (now != null && nodes[id] is! BoxRecord) {
        line
          ..join(now, at)
          ..now = null;
        forgot = true;
      }
      final newest = line.now?.node;
      if (newest != null && !isEncryptedBox(newest)) continue;
      for (final x in line.past) {
        final node = x.node;
        if (node == null || (newest != null && isEncryptedBox(node))) continue;
        x.node = null;
        forgot = true;
      }
    }
    forgot = _putAside(page, held, at) || forgot;
    prune(at);
    return forgot;
  }

  /// Drops what is past the limits at [now].
  void prune(int now) {
    final oldest = now - keepFor.inMilliseconds;
    final held = <_Version>[];
    for (final line in _lines.values) {
      final past = line.past..removeWhere((x) => x.replacedAt < oldest);
      if (past.length > versionLimit) past.removeRange(0, past.length - versionLimit);
      for (var i = 0; i < past.length - bytesLimit; i++) {
        past[i].node = null;
      }
      held.addAll(past.where((x) => x.node != null));
    }
    _lines.removeWhere((_, line) => line.now == null && line.past.isEmpty);
    // Those set aside have their own count, and go before any of a line's.
    final aside = <_Version>[];
    for (final MapEntry(key: id, value: list) in _aside.entries) {
      final kept = _byAge(list.where((x) => x.replacedAt >= oldest));
      _aside[id] = kept.sublist(kept.length > bytesLimit ? kept.length - bytesLimit : 0);
      aside.addAll(_aside[id]!);
    }
    var bytes = 0;
    for (final x in [...held, ...aside]) {
      bytes += x.bytes;
    }
    for (final x in [..._byAge(aside), ..._byAge(held)]) {
      if (bytes <= pageBytesLimit) break;
      bytes -= x.bytes;
      x.node = null;
    }
    _aside.removeWhere((_, list) => (list..removeWhere((x) => x.node == null)).isEmpty);
    while (_seen.length > seenLimit) {
      _seen.remove(_seen.first);
    }
  }

  // The oldest first; of one time, in the order given.
  static List<_Version> _byAge(Iterable<_Version> versions) =>
      ([for (final (i, x) in versions.indexed) (i, x)]..sort((a, b) {
            final c = a.$2.replacedAt.compareTo(b.$2.replacedAt);
            return c != 0 ? c : a.$1.compareTo(b.$1);
          }))
          .map((e) => e.$2)
          .toList();

  void _see(NotedPage file) {
    for (final h in [..._hashesOf(file), _accessOf(file), _pageHash(file)]) {
      _seen
        ..remove(h)
        ..add(h);
    }
  }

  // ---------------------------------------------------------------------------
  // The store.

  /// This line as JSON, the newest page's text included; null while nothing was
  /// saved here.
  Map<String, Object?>? toJson() {
    final page = _newest;
    if (page == null) return null;
    return {
      'format': format,
      'savedAt': _savedAt,
      'page': writePage(page),
      'boxes': {
        for (final MapEntry(key: id, value: line) in _lines.entries)
          id: {
            if (line.now case final now?) 'now': now.key,
            'past': [
              for (final x in line.past)
                {
                  'rev': x.rev,
                  'hash': x.hash,
                  'base': ?x.ancestor,
                  'at': ?x.editedAt,
                  'replaced': x.replacedAt,
                  if (x.apart) 'apart': true,
                  'node': ?x.node?.toRaw().text,
                },
            ],
          },
      },
      'seen': [..._seen],
      if (_behind.isNotEmpty) 'behind': {..._behind},
      if (_lacked.isNotEmpty) 'lacked': [..._lacked],
      if (_aside.isNotEmpty)
        'aside': {
          for (final MapEntry(key: id, value: list) in _aside.entries)
            id: [
              for (final x in list)
                {
                  'rev': x.rev,
                  'hash': x.hash,
                  'at': ?x.editedAt,
                  'replaced': x.replacedAt,
                  'node': x.node!.toRaw().text,
                },
            ],
        },
    };
  }

  /// Reads what [toJson] gave, or returns null for anything else: damaged, or of
  /// another format.
  static PageLine? tryRead(Object? json) {
    try {
      final o = json! as Map<String, Object?>;
      if (o['format'] != format) return null;
      final page = readPage(o['page']! as String);
      final nodes = _byId(page);
      final line = PageLine()
        .._newest = page
        .._savedAt = o['savedAt']! as int;
      for (final MapEntry(key: id, :value) in (o['boxes']! as Map<String, Object?>).entries) {
        final box = value! as Map<String, Object?>;
        final node = nodes[id];
        final now = node is BoxRecord ? _Version.of(node) : null;
        if (box['now'] != now?.key) return null;
        final l = line._lines[id] = _Line(now);
        for (final p in box['past']! as List<Object?>) {
          final x = _Version._read(p! as Map<String, Object?>, id);
          if (x == null || l.find(x.key) != null) return null;
          l.past.add(x);
        }
      }
      line._seen.addAll((o['seen']! as List<Object?>).cast<String>());
      line._behind.addAll((o['behind'] as Map<String, Object?>? ?? const {}).cast<String, String>());
      line._lacked.addAll((o['lacked'] as List<Object?>? ?? const []).cast<String>());
      for (final MapEntry(key: id, :value) in (o['aside'] as Map<String, Object?>? ?? const {}).entries) {
        final list = line._aside[id] = [];
        for (final p in value! as List<Object?>) {
          final x = _Version._readAside(p! as Map<String, Object?>);
          if (x == null || list.any((y) => y.key == x.key)) return null;
          list.add(x);
        }
      }
      return line;
    } on Object {
      // Any shape a damaged file can have: nothing is known then.
      return null;
    }
  }

  // ---------------------------------------------------------------------------

  static String? _keyOf(BoxRecord b) => _Version.of(b)?.key;

  static BoxRecord? _boxIn(BoxConflict c) {
    final node = c.node;
    final box = node == null ? null : readNode(node, fallbackId: '');
    return box is BoxRecord ? box : null;
  }

  // Read once for a box, so that each is hashed once.
  static List<BoxRecord> _boxesIn(BoxRecord b) => _inBox[b] ??= [for (final c in b.conflicts) ?_boxIn(c)];
  static final Expando<List<BoxRecord>> _inBox = Expando('recorded boxes');

  // The versions recorded in [b].
  static Set<String?> _recorded(BoxRecord b) => {for (final r in _boxesIn(b)) ?_keyOf(r)};

  static bool _holds(BoxConflict c, BoxRecord b) {
    final box = _boxIn(c);
    return box != null && sameBoxVersion(box, b);
  }

  static bool _sameRecords(BoxRecord a, BoxRecord b) => a.noted['conflicts']?.text == b.noted['conflicts']?.text;

  static bool _sameList(List<BoxConflict> a, List<BoxConflict> b) =>
      a.length == b.length && Iterable<int>.generate(a.length).every((i) => a[i] == b[i]);

  // [box] with the place, size, layout, label and landed marker of [place].
  static BoxRecord _placedAs(BoxRecord box, BoxRecord? place) {
    if (place == null) return box;
    final out = box
        .withBounds(place.bounds)
        .withFixedHeight(place.fixedHeight)
        .withRawLayout(place.rawLayout)
        .withRawLabel(place.rawLabel);
    final landed = place.landed;
    return landed == null ? out.withoutLanded() : out.withLanded(landed);
  }

  // [r] with each of [versions] recorded, after the records of [also]: only those
  // it doesn't have, never its own content, nor the version [except].
  static BoxRecord _record(
    BoxRecord r,
    List<BoxRecord> versions,
    int at, {
    List<BoxConflict> also = const [],
    String? except,
  }) {
    final all = [...r.conflicts];
    for (final c in also) {
      final box = _boxIn(c);
      if (holdsRecord(all, c) || (box != null && (sameBoxVersion(box, r) || _keyOf(box) == except))) continue;
      all.add(c);
    }
    for (final v in versions) {
      if (_keyOf(v) == except || sameBoxContent(v, r)) continue;
      // Not by content: when one of two that read alike is settled, the other isn't.
      if (all.any((c) => _boxIn(c) != null && sameBoxVersion(_boxIn(c)!, v))) continue;
      all.add(BoxConflict.other(node: v.withoutConflicts().toRaw(), at: v.editedAt ?? at, device: v.device));
    }
    return all.length == r.conflicts.length ? r : r.withConflicts(flatRecords(r, all));
  }

  // [r], what the merge made of [m] and [t], when one of them is encrypted and the
  // other plain. No plain text goes under an encrypted box: a version known to come
  // before what is here is dropped. One that isn't known here is an edit made
  // without knowing of the encryption (as is the one on screen, when an encrypted
  // version arrives beside it): it is shown, and the encrypted one recorded in it.
  BoxRecord _metEncrypted(BoxRecord r, BoxRecord m, BoxRecord t, int at) {
    if (isEncryptedBox(m) == isEncryptedBox(t)) return r;
    final line = _lines[r.id];
    final (cipher, plain) = isEncryptedBox(m) ? (m, t) : (t, m);
    final p = _Version.of(plain), c = _Version.of(cipher);
    if (line == null || p == null || c == null) return r;
    if (!conflictsAllReadable(m) || !conflictsAllReadable(t)) return r;
    bool isPlain(BoxConflict x) => _boxIn(x) != null && sameBoxVersion(_boxIn(x)!, plain);
    final isNews =
        identical(plain, m) ||
        !(line.past.any((x) => x.hash == p.hash) || _boxesIn(m).any((x) => sameBoxContent(x, plain)));
    // By content: a layout from one side gives the merged box a revision of its own.
    if (sameBoxContent(r, cipher)) {
      if ([...m.conflicts, ...t.conflicts].any(isPlain) || !r.conflicts.any(isPlain)) return r;
      final others = [
        for (final x in r.conflicts)
          if (!isPlain(x)) x,
      ];
      // Known text comes before the encrypted version, unless it was replaced by one
      // that isn't made from it: then only the version itself does, in an older file.
      final isApart = line.find(p.key) == null && line.past.any((x) => x.hash == p.hash && x.apart);
      return isNews || isApart ? _record(_placedAs(plain, r).withConflicts(others), [cipher], at) : r.withConflicts(others);
    }
    final takesIt = sameBoxContent(r, plain) && identical(plain, t) && isNews;
    return takesIt && !p.isFrom(c) ? _record(r, [cipher], at) : r;
  }

  // When the newest box of [file] was written.
  static int? _timeOf(NotedPage file) {
    int? at;
    for (final n in file.nodes) {
      final e = n is BoxRecord ? n.editedAt : null;
      if (e != null && (at == null || e > at)) at = e;
    }
    return at;
  }

  // [base] with the nodes of [from] in place of its own (null: without it). One
  // it lacks goes where [like] has it, so that no order changes.
  static NotedPage _withNodes(NotedPage base, Map<String, CanvasNode?> from, NotedPage like) {
    final had = {for (final n in base.nodes) n.id};
    final nodes = [
      for (final n in base.nodes)
        if (!from.containsKey(n.id)) n else ?from[n.id],
    ];
    for (final (i, m) in like.nodes.indexed) {
      final add = from[m.id];
      if (add == null || had.contains(m.id)) continue;
      var at = 0;
      for (var j = i - 1; j >= 0 && at == 0; j--) {
        at = nodes.indexWhere((n) => n.id == like.nodes[j].id) + 1;
      }
      nodes.insert(at, add);
    }
    return NotedPage.fromParts(base.top, base.meta, nodes);
  }

  static Map<String, CanvasNode> _byId(NotedPage? page) => {for (final n in page?.nodes ?? const <CanvasNode>[]) n.id: n};

  static NotedPage _replaced(NotedPage page, Map<String, BoxRecord> boxes) => boxes.isEmpty
      ? page
      : NotedPage.fromParts(page.top, page.meta, [for (final n in page.nodes) boxes[n.id] ?? n]);

  static bool _samePage(NotedPage a, NotedPage b) {
    if (identical(a, b)) return true;
    if (a.nodes.length != b.nodes.length) return false;
    for (final (i, n) in a.nodes.indexed) {
      if (!identical(n, b.nodes[i]) && n.toRaw() != b.nodes[i].toRaw()) return false;
    }
    NotedPage bare(NotedPage p) => NotedPage.fromParts(p.top, p.meta, const []);
    return writePage(bare(a)) == writePage(bare(b));
  }

  static Iterable<String> _hashesOf(NotedPage file) sync* {
    yield* file.nodes.map(nodeHash);
    yield _headerHash(file);
  }

  // The boxes of [file] together, in any order.
  static String _pageHash(NotedPage file) => 'page ${hash128(jsonEncode([...file.nodes.map(nodeHash)]..sort()))}';

  static String _headerHash(NotedPage file) => hash128(
    jsonEncode([
      file.meta.fields.toRaw().text,
      for (final (k, v) in file.top.entries)
        if (k != 'nodes' && k != 'noted') [k, v.text],
    ]),
  );

  // The page's own AI access, as it is remembered beside the hashes.
  static String _accessOf(NotedPage file) => 'ai ${file.meta.rawAiAccess?.text}';
}

/// What [PageLine.merge] and [PageLine.repair] make of a page.
final class LineMerge {
  const LineMerge._(
    this.page,
    this.conflictedIds,
    this.fileBefore,
    this.base,
    this.mine,
    this.theirs,
    this._read,
    this._codecs,
    this.theirsTime,
  );

  /// The merged page.
  final NotedPage page;

  /// Boxes that this merge marked conflicted, as in [PageMerge].
  final Set<String> conflictedIds;

  /// The file as it was known before.
  final NotedPage fileBefore;

  /// The page this was merged from, box by box: the base to ask
  /// [mergeLosesRecord] with ([lost]).
  final NotedPage base;

  final NotedPage mine;
  final NotedPage theirs;
  final int theirsTime;

  // [theirs] as it was merged: what another program edited has a revision.
  final NotedPage _read;
  final CodecRegistry _codecs;

  /// [mergeLosesRecord] of this merge.
  String? get lost => mergeLosesRecord(base: base, mine: mine, theirs: _read, merged: page);

  /// Whether the merged page isn't what the file holds.
  bool get differs => writePage(page) != writePage(theirs);
}

/// A version of a box that [PageLine.setAside] keeps.
final class SetAsideVersion {
  SetAsideVersion._(this.boxId, _Version x) : node = x.node!, replacedAt = x.replacedAt;

  final String boxId;

  /// The version as stored, without what was recorded in it.
  final BoxRecord node;

  /// When it was replaced on the page, in ms since the epoch.
  final int replacedAt;

  String? get rev => node.rev;

  /// When and on which device it was written.
  int? get editedAt => node.editedAt;
  String? get device => node.device;
}

// One version of a box.
final class _Version {
  _Version(this.rev, this.hash, this.ancestor, this.editedAt, this.node, this.replacedAt);

  // Null for a box without a revision and for a sealed one.
  static _Version? of(BoxRecord b) {
    final rev = b.rev;
    if (rev == null || b.isSealed) return null;
    return _Version(rev, contentHash(b), b.ancestorRev, b.editedAt, b, 0);
  }

  // Of any box, also one [of] has no version for: to tell what is set aside apart,
  // never for a line.
  static _Version any(BoxRecord b) => _Version(b.rev ?? '', contentHash(b), b.ancestorRev, b.editedAt, b, 0);

  static _Version? _readAside(Map<String, Object?> o) {
    final node = readNode(RawJson.parse(o['node']! as String), fallbackId: '');
    if (node is! BoxRecord) return null;
    final v = any(node);
    return v.rev == o['rev'] && v.hash == o['hash'] ? (v..replacedAt = o['replaced']! as int) : null;
  }

  _Version setAsideAt(int at) => _Version(rev, hash, ancestor, editedAt, node!.withoutConflicts(), at);

  static _Version? _read(Map<String, Object?> o, String id) {
    final rev = o['rev']! as String, hash = o['hash']! as String;
    final text = o['node'] as String?;
    final v = _Version(rev, hash, o['base'] as String?, o['at'] as int?, null, o['replaced']! as int)
      ..apart = o['apart'] as bool? ?? false;
    if (text == null) return v;
    // Never a node that isn't the version it says.
    final parsed = readNode(RawJson.parse(text), fallbackId: id);
    if (parsed is! BoxRecord || parsed.id != id || of(parsed)?.key != v.key) return null;
    return v..node = parsed;
  }

  final String rev;

  final String hash; // [contentHash]
  final String? ancestor;
  final int? editedAt;

  // The box in this version, for the newest always; without its records for one
  // before it.
  BoxRecord? node;
  int replacedAt;

  // Seen before the newest one, which wasn't made from it: no version to merge
  // from.
  bool apart = false;

  // Whether this version was made from [x]: by an edit, by a merge or by a choice
  // in a conflict.
  bool isFrom(_Version x) => isFromRev(x.rev);
  bool isFromRev(String x) => ancestor != null && (x == ancestor || mergedRev(ancestor, x, hash) == rev);

  late final String key = '$rev $hash';
  late final int bytes = utf8.encode(node?.toRaw().text ?? '').length;
}

final class _Line {
  _Line(this.now);

  // The newest version; null once the box was deleted.
  _Version? now;

  // Those before it, the oldest first.
  final List<_Version> past = [];

  _Version? find(String key) {
    if (now?.key == key) return now;
    for (final x in past) {
      if (x.key == key) return x;
    }
    return null;
  }

  // Whether [a] is known to come before [b], both in the line.
  bool isBefore(String a, String b) {
    int at(String key) => key == now?.key ? past.length : past.indexWhere((x) => x.key == key);
    final i = at(a);
    return i >= 0 && i < at(b);
  }

  // The versions here that [v] was made from, the oldest first. That a merge was
  // made from one takes a hash to tell: asked of the last ones only. None when it
  // was made from an earlier one here and a later one that isn't known here: that
  // one may well come from ours, so the earlier one says nothing.
  List<_Version> parentsOf(_Version v) {
    final parents = [
      for (final (i, x) in past.indexed)
        if (i < past.length - PageLine.bytesLimit ? x.rev == v.ancestor : v.isFrom(x)) x,
      if (now case final x? when v.isFrom(x)) x,
    ];
    return parents.any((x) => x.rev == v.ancestor || x.key == now?.key) ? parents : const [];
  }

  // Whether [a] and [b] are merges of the same two versions, both in the line. Not
  // when one of them is one of the two, chosen in a conflict: that is no merge.
  bool madeOfSame(_Version a, _Version b) {
    final of = [
      for (final x in parentsOf(a))
        if (b.isFrom(x)) x,
    ];
    return {for (final x in of) x.rev}.length > 1 && !of.any((x) => x.hash == a.hash || x.hash == b.hash);
  }

  void join(_Version v, int at) {
    past
      ..removeWhere((x) => x.key == v.key)
      ..add(_Version(v.rev, v.hash, v.ancestor, v.editedAt, v.node?.withoutConflicts(), at));
  }

  // [v], an earlier one here, is the newest again: those made from it don't come
  // before it, or two devices would each take the other's for an older one.
  void forgetMadeFrom(_Version v) {
    final i = past.indexWhere((x) => x.key == v.key);
    if (i < 0) return;
    final made = [v];
    for (final x in past.sublist(i + 1)) {
      if (!made.any(x.isFrom)) continue;
      made.add(x);
      past.remove(x);
    }
  }

  void newest(_Version v) {
    past.removeWhere((x) => x.key == v.key);
    now = v;
  }
}
