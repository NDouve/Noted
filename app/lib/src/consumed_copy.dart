// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The mark of a conflict copy that a merge consumed, and what it makes of the
// user's own changes since: pure, apart from the timer it holds for `Notebook`.

import 'dart:async';

import 'package:noted_core/noted_core.dart';
// ignore: implementation_imports -- the guarded ancestry rule of the merge
import 'package:noted_core/src/merge/merge_rules.dart' show directlyDescends;

import 'recovery_store.dart';

/// Whether a box holds a version, as far as its content shows.
enum _Holds { yes, maybe, no }

/// A recorded version that *Place both* put in a box of its own (decided from
/// the pages: it left its box in a change that added a box of its type).
class _Placed {
  _Placed(this.version, this.at, {this.guess = false});

  final BoxConflict version;

  /// The boxes it may have been put in, by id: more than one only when none of
  /// them can be shown to come from it.
  final Set<String> at;

  /// Those of [at] the user deleted since.
  final Set<String> deleted = {};

  /// Whether [at] only might hold it: read from a page after a restart, or
  /// deleted when that was all to say of it. It then neither holds nor settles
  /// the version.
  bool guess;

  /// What each of [at] became through the user's own edits here, by id, from the
  /// box the page's file has on ([follow]): of one that held the version, and of
  /// one that didn't. A box is believed for being one of these, not for its id.
  final Map<String, List<BoxRecord>> held = {}, lost = {};

  bool get allDeleted => at.length == deleted.length;

  /// Whether the version is still owed when none of [at] is on the page.
  bool get isOpen => guess || !allDeleted;

  /// Adds [next], the box [id] as the user left it, to [boxes]. [saved] is the
  /// one the page's file has.
  static void follow(Map<String, List<BoxRecord>> boxes, String id, CanvasNode? saved, CanvasNode? next) {
    if (next is! BoxRecord) return;
    final list = boxes[id] ??= [];
    if (saved is BoxRecord) {
      final i = list.indexWhere((x) => sameBoxVersion(x, saved));
      if (i > 0) list.removeRange(0, i);
    }
    if (list.isEmpty || !sameBoxVersion(list.last, next)) list.add(next);
  }

  static bool isIn(Map<String, List<BoxRecord>> boxes, BoxRecord x) => boxes[x.id]?.any((b) => sameBoxVersion(b, x)) ?? false;
}

/// A conflict copy that a merge consumed and that is kept as recovery entry
/// [gen] until a read of its page file shows the merge holds (copy retire).
class ConsumedCopy {
  ConsumedCopy(this.gen, NotedPage copy, this.copyTime, this.mergedAt, this.since)
    : pageId = copy.id,
      copyAi = copy.meta.rawAiAccess,
      _copyIds = {for (final n in copy.nodes) n.id},
      _versions = {
        for (final n in copy.nodes)
          if (n is BoxRecord) n.id: _versionsOf(n),
      },
      _deletions = {
        for (final n in copy.nodes)
          if (n is BoxRecord) n.id: [for (final k in n.conflicts) if (k.node == null) k],
      };

  String gen; // moves with the entry when a move re-keys it
  final String pageId;
  final RawJson? copyAi; // the copy's own `ai` field, as written
  final int copyTime; // the copy's time, for the conflicts a redo records
  final DateTime mergedAt; // when the copy was merged: the entry's time
  DateTime since; // the merge or the last redo: due [copyRetireAfter] after
  int rounds = 0; // redos made
  bool parked = false; // no timer: sync kept putting an older file back, or [waiting]
  bool unparked = false; // a change of the file took it out of parked once
  // Parked because the entry and the page can't tell whether a version was
  // placed and edited, or lost (only after a restart). Nothing is merged, asked
  // or listed; any change of the page's file, and any own change of the page,
  // has it looked at again.
  bool waiting = false;
  bool deleting = true; // the copy file is still to be deleted
  bool failed = false; // the last redo or read failed: retried at the backoff
  bool decideNow = false; // due at once: a delete of the page was let go, or confirmed
  // This app's own changes of the page since the merge: the ids of nodes it
  // deleted, and the AI access the user chose ([userAi], raw; null: none, the
  // page follows its parent). A redo leaves them as they are.
  final Set<String> touched = {};
  bool headerTouched = false;
  RawJson? userAi;
  // The issues the user settled since the merge (0120), by box id: recorded
  // versions they resolved away, and landed markers they dismissed. A redo
  // and "held" leave them out, as for [touched].
  final Map<String, Set<BoxConflict>> resolved = {};
  final Set<String> dismissed = {};
  // The box each of [resolved] was settled on, as this app last had it: its own
  // restrictions must outlive a revert too. Not saved with the entry: unknown
  // after a restart, when the settled versions alone say what must hold.
  final Map<String, BoxRecord> settledOn = {};
  Timer? timer;
  // This process changed [touched] and the rest itself (a process without the
  // recovery lock then keeps them when it reads the entry again).
  bool changedHere = false;

  final Set<String> _copyIds;
  // Every version of the copy's boxes, by box id: its own, and those recorded on
  // it at any depth.
  final Map<String, List<BoxConflict>> _versions;
  // The deletions recorded on the copy's boxes themselves, by box id.
  final Map<String, List<BoxConflict>> _deletions;
  // The versions placed since the merge, by the box they left. Memory only:
  // after a restart ([_fromEntry]) the page's boxes are asked instead.
  final Map<String, List<_Placed>> _placed = {};
  bool _fromEntry = false;
  // After a restart ([_readAt]), by id, whether a box that looks like one a
  // version was put in ([_mayHold]) does so only for what the user did here
  // since: no earlier *Place both* made it, so it holds none. The first answer
  // stands. Memory only.
  final Map<String, bool> _ownBoxes = {};
  // The boxes the entry names as deleted that the copy doesn't have: of those
  // only the id is known. One deleted in this process is in [_placed].
  final Set<String> _goneBefore = {};
  // The versions that none of [_goneBefore] held, by box id: the first page read
  // after the restart still had them ([_noteFirstRead]). [_firstRead]: the copy's
  // boxes that was looked at for. Memory only.
  final Map<String, Set<BoxConflict>> _notGone = {};
  final Set<String> _firstRead = {};
  // The copy's boxes the user deleted here, as they were then: when a box showed
  // another version than the copy's, this says in the entry that the box itself
  // was deleted ([_isDeletedInEntry]).
  final Map<String, BoxRecord> _deletedAs = {};
  int? _readAt;
  // The last page noted from the screen, and its base: between two saves each
  // change is compared with the one before, not with the file again.
  NotedPage? _lastBase, _lastMine;

  /// What the entry's `consumed` key holds for this mark. A deleted box one of
  /// whose versions still is in a box of its own isn't named: after a restart
  /// the entry must still owe that version. Its other versions, its own among
  /// them, are settled instead.
  RecoveryConsumed get record {
    final owing = {
      for (final id in touched)
        if (_placed[id]?.any((p) => p.isOpen && _isOf(id, p.version)) ?? false) id,
    };
    final settled = {
      for (final e in resolved.entries) e.key: {...e.value},
    };
    for (final MapEntry(key: id, value: list) in _placed.entries) {
      if (touched.contains(id) && !owing.contains(id)) continue;
      final add = [
        // The user deleted the box it was put in, perhaps when its own was gone.
        for (final p in list)
          if (p.allDeleted && !p.guess) p.version,
        if (owing.contains(id)) ..._goneWith(id, list),
      ];
      for (final k in add) {
        if (!_isSettled(id, k)) (settled[id] ??= {}).add(k);
      }
    }
    return RecoveryConsumed(
      copyTime: copyTime,
      deleted: touched.difference(owing),
      hasAiAccess: headerTouched,
      aiAccess: userAi?.text,
      resolved: {
        for (final e in settled.entries) e.key: {for (final k in e.value) k.raw.text},
      },
      dismissed: dismissed,
    );
  }

  // What went with the box [id] when the user deleted it: its versions but those
  // [placed], the one it showed, and the deletions recorded on it.
  List<BoxConflict> _goneWith(String id, List<_Placed> placed) => [
    for (final k in _versions[id]!)
      if (!placed.any((p) => p.isOpen && _same(p.version, k, id))) k,
    if (_deletedAs[id] case final shown?) BoxConflict.other(node: shown.withoutConflicts().toRaw(), at: 0),
    ...?_deletions[id],
  ];

  /// Takes the own changes of a `consumed` key (a raw value that doesn't read is
  /// left out; the key's reader has checked them already).
  void takeOwn(RecoveryConsumed c) {
    touched
      ..clear()
      ..addAll(c.deleted);
    _goneBefore
      ..clear()
      ..addAll(c.deleted.difference(_copyIds));
    _firstRead.clear();
    _deletedAs.clear();
    headerTouched = c.hasAiAccess;
    userAi = c.aiAccess == null ? null : RawJson.parse(c.aiAccess!);
    resolved.clear();
    settledOn.clear();
    for (final e in c.resolved.entries) {
      final set = <BoxConflict>{
        for (final text in e.value) ?BoxConflict.tryRead(RawJson.parse(text)),
      };
      if (set.isNotEmpty) resolved[e.key] = set;
    }
    dismissed
      ..clear()
      ..addAll(c.dismissed);
    _placed.clear();
    _lastBase = _lastMine = null;
    _fromEntry = true;
    _readAt ??= DateTime.now().millisecondsSinceEpoch;
  }

  /// Takes the state of [source], the mark of the entry this one is a copy of
  /// (a move). Its own changes come with the entry ([takeOwn]), called first.
  void carryFrom(ConsumedCopy source) {
    rounds = source.rounds;
    parked = source.parked && !source.waiting; // looked at again where it is now
    unparked = source.unparked;
    failed = source.failed;
    decideNow = source.decideNow;
    settledOn.addAll(source.settledOn);
    _ownBoxes.addAll(source._ownBoxes);
    // Not a version placed since: the box it was put in may be among the deleted.
    _firstRead.addAll(source._firstRead);
    for (final MapEntry(key: id, value: list) in source._notGone.entries) {
      _notGone[id] = {
        for (final k in list)
          if (!(source._placed[id]?.any((p) => _same(p.version, k, id)) ?? false)) k,
      };
    }
  }

  /// The user changed the page from [base] to [mine]. [live]: [mine] is the page
  /// on the screen, not an older one that was saved.
  void noteEdits(NotedPage base, NotedPage mine, {bool live = false}) {
    final baseById = _byId(base), mineById = _byId(mine);
    if (_fromEntry) {
      for (final id in _versions.keys) {
        _noteFirstRead(id, base);
      }
      _placeFromPage(base, baseById);
    }
    final now = mineById.keys.toSet();
    final deleted = {
      for (final n in base.nodes)
        if (!now.contains(n.id)) n.id,
    };
    final before = live && identical(base, _lastBase) ? _lastMine! : base;
    final beforeById = identical(before, base) ? baseById : _byId(before);
    _notePlaced(before, beforeById, baseById, mine, mineById, now, {
      ...deleted,
      for (final n in before.nodes)
        if (!now.contains(n.id)) n.id,
    }, live);
    _deletedAs.removeWhere((id, _) => now.contains(id));
    for (final id in deleted) {
      final shown = beforeById[id] ?? baseById[id];
      if (_copyIds.contains(id) && shown is BoxRecord) _deletedAs.putIfAbsent(id, () => shown);
    }
    if (live) {
      _lastBase = base;
      _lastMine = mine;
    }
    if (_fromEntry) _noteOwnBoxes(base, mine);
    // Of the boxes the copy doesn't have, only one that may have held a version
    // the page lacked says anything, and only after a restart ([_evidence]).
    final mayHaveHeld = {for (final list in _placed.values) for (final p in list) if (p.guess) ...p.at};
    touched
      ..removeAll(now)
      ..addAll(deleted.where((id) => _copyIds.contains(id) || mayHaveHeld.contains(id)));
    _goneBefore.removeAll(now);
    _noteSettled(baseById, mine);
    final ai = mine.meta.rawAiAccess;
    if (base.meta.rawAiAccess == ai) return;
    headerTouched = ai != copyAi;
    userAi = headerTouched ? ai : null;
  }

  // Fills [_ownBoxes]. A box that looked like one in [base], or that a version
  // was put in here, stays one, whatever the user does with it.
  void _noteOwnBoxes(NotedPage base, NotedPage mine) {
    for (final x in base.nodes) {
      if (_mayHoldAny(x)) _ownBoxes.putIfAbsent(x.id, () => false);
    }
    for (final list in _placed.values) {
      for (final p in list) {
        for (final id in p.at) {
          _ownBoxes[id] = false;
        }
      }
    }
    for (final x in mine.nodes) {
      if (x is BoxRecord && _mayHoldAny(x)) _ownBoxes.putIfAbsent(x.id, () => x.editedAt! >= _readAt!);
    }
  }

  // Which recorded versions left their box for one of their own between [base]
  // and [mine], and what the user did with those: edited, deleted ([gone]) or put
  // back. [saved]: the nodes of the page's file.
  void _notePlaced(
    NotedPage base,
    Map<String, CanvasNode> baseById,
    Map<String, CanvasNode> saved,
    NotedPage mine,
    Map<String, CanvasNode> mineById,
    Set<String> now,
    Set<String> gone,
    bool live,
  ) {
    for (final MapEntry(key: id, value: list) in _placed.entries) {
      for (final p in list) {
        p.deleted.removeAll(now);
        for (final x in p.at) {
          final was = baseById[x] ?? saved[x];
          if (was == null || p.deleted.contains(x)) continue;
          final holds = _holds(p, id, was);
          if (!gone.contains(x)) {
            if (holds != _Holds.maybe) _Placed.follow(holds == _Holds.yes ? p.held : p.lost, x, saved[x], mineById[x]);
          } else if (holds != _Holds.no) {
            // Deleting a box replaced since by one without it settles nothing.
            p.deleted.add(x);
            if (holds == _Holds.maybe) p.guess = true;
          }
        }
      }
    }
    if (live) {
      // An Undo put it back on its box: it is there to be settled again.
      for (final MapEntry(key: id, value: list) in _placed.entries) {
        final on = mineById[id];
        if (on is BoxRecord) list.removeWhere((p) => recordsStillOpen([p.version], on, [on]).isNotEmpty);
      }
    }
    final added = [
      for (final n in mine.nodes)
        if (n is BoxRecord && !baseById.containsKey(n.id)) n,
    ];
    for (final b in base.nodes) {
      if (b is! BoxRecord || b.conflicts.isEmpty) continue;
      final n = mineById[b.id];
      if (n != null && n is! BoxRecord) continue;
      final left = [
        for (final k in n is BoxRecord ? recordsSettledBetween(b, n, [n]) : _versionsOf(b).skip(1))
          if (_boxOf(k, b.id) != null) k,
      ];
      if (left.isEmpty) continue;
      final list = _placed[b.id] ??= [];
      final open = <BoxConflict>[];
      for (final k in left) {
        final had = list.where((p) => _same(p.version, k, b.id)).firstOrNull;
        if (had != null && (had.allDeleted || had.at.any((x) => _holds(had, b.id, mineById[x]) != _Holds.no))) continue;
        if (had != null) list.remove(had);
        final from = {for (final x in added) if (_comesFrom(x, _boxOf(k, b.id)!)) x.id};
        from.isEmpty ? open.add(k) : list.add(_madeHere(k, from, mineById));
      }
      // A merged result or Keep theirs may hold it: it stays required, as is.
      if (n is BoxRecord && !sameBoxVersion(n, b)) continue;
      // Edited more than once since: any new box of its type that isn't known
      // to come from another version. None: the user settled it.
      final taken = {for (final p in list) ...p.at};
      for (final k in open) {
        if (_isSettled(b.id, k)) continue;
        final type = _boxOf(k, b.id)!.typeId;
        final maybe = {
          for (final x in added)
            if (x.typeId == type && !taken.contains(x.id)) x.id,
        };
        if (maybe.isNotEmpty) list.add(_madeHere(k, maybe, mineById));
      }
    }
    _placed.removeWhere((_, list) => list.isEmpty);
  }

  // [k], which the user put in the boxes [at] here just now, as they are in [mine].
  static _Placed _madeHere(BoxConflict k, Set<String> at, Map<String, CanvasNode> mine) {
    final p = _Placed(k, at);
    for (final x in at) {
      _Placed.follow(p.held, x, null, mine[x]);
    }
    return p;
  }

  // Whether [x], as it is, holds the version [p] of the copy's box [id]: it is
  // that version, its first edit, or what the user made of a box that held it.
  _Holds _holds(_Placed p, String id, CanvasNode? x) {
    final v = _boxOf(p.version, id);
    if (x is! BoxRecord || v == null) return _Holds.no;
    if (_comesFrom(x, v) || !p.guess && _Placed.isIn(p.held, x)) return _Holds.yes;
    return _Placed.isIn(p.lost, x) || !_mayHold(x, v.typeId) ? _Holds.no : _Holds.maybe;
  }

  // The same of [page], for the boxes the user didn't delete: each must hold it,
  // since which one does may not be known.
  _Holds _isOn(_Placed p, String id, NotedPage page) {
    final all = {for (final x in p.at) if (!p.deleted.contains(x)) _holds(p, id, page.node(x))};
    if (p.guess && all.contains(_Holds.yes)) return _Holds.yes;
    if (all.contains(_Holds.no)) return _Holds.no;
    return p.guess || all.contains(_Holds.maybe) ? _Holds.maybe : _Holds.yes;
  }

  // Issues the user settled (0120): a recorded version in base's box and not in
  // mine's, unless mine's box is that version (the user took it), and a landed
  // marker base's box has and mine's doesn't. Back in mine: no longer settled.
  void _noteSettled(Map<String, CanvasNode> baseById, NotedPage mine) {
    final boxes = [for (final n in mine.nodes) if (n is BoxRecord) n];
    for (final n in boxes) {
      final r = resolved[n.id];
      final b = baseById[n.id], held = settledOn[n.id];
      // Followed only from the version it is, so never to a file put back.
      final follows = r == null || b is BoxRecord && held != null && sameBoxVersion(b, held);
      if (r != null) r.removeAll(recordsStillOpen(r, n, boxes));
      final placed = _placed[n.id] ?? const <_Placed>[];
      final add = <BoxConflict>[
        // Only a plain "keep mine" settles a record: the box is still base's
        // version, which records the other one no more, at any depth, and no box
        // of mine holds it (Place both, a merged result or Keep theirs carry it
        // forward, so it stays required: after a revert it may be recorded
        // again, but it is never lost).
        if (b is BoxRecord && sameBoxVersion(n, b))
          for (final k in recordsSettledBetween(b, n, boxes))
            if (!placed.any((p) => _same(p.version, k, n.id))) k,
      ];
      for (final p in placed) {
        if (p.guess) continue;
        if (p.allDeleted) {
          add.add(p.version); // the user deleted the box it was put in
        } else {
          r?.removeWhere((k) => _same(k, p.version, n.id));
        }
      }
      if (add.isNotEmpty) (resolved[n.id] ??= {}).addAll(add);
      if (resolved[n.id]?.isEmpty ?? false) resolved.remove(n.id);
      if (!resolved.containsKey(n.id)) {
        settledOn.remove(n.id);
      } else if (follows) {
        settledOn[n.id] = n;
      }
      if (n.landed != null) {
        dismissed.remove(n.id);
      } else if (b is BoxRecord && b.landed != null) {
        dismissed.add(n.id);
      }
    }
  }

  // Fills [_notGone] for the copy's box [id], once after a restart: a version
  // that [page] shows, records or has in a box of its own was in no box deleted
  // before.
  void _noteFirstRead(String id, NotedPage page) {
    if (!_fromEntry || !_firstRead.add(id)) return;
    final on = page.node(id);
    _notGone[id] = {
      for (final k in _versions[id] ?? const <BoxConflict>[])
        if (_boxOf(k, id) case final v?)
          if (on is BoxRecord && recordsStillOpen([k], on, [on]).isNotEmpty || page.nodes.any((x) => x is BoxRecord && _comesFrom(x, v))) k,
    };
  }

  // After a restart, before the user's next change: the boxes of [base] that a
  // version of the copy, which its box neither shows nor records, was put in.
  void _placeFromPage(NotedPage base, Map<String, CanvasNode> baseById) {
    for (final MapEntry(key: id, value: versions) in _versions.entries) {
      if (touched.contains(id)) continue;
      final on = baseById[id];
      for (final k in versions) {
        if (_isSettled(id, k) || (_placed[id]?.any((p) => _same(p.version, k, id)) ?? false)) continue;
        if (on is BoxRecord && (recordsStillOpen([k], on, [on]).isNotEmpty || _comesFrom(on, _boxOf(k, id) ?? on))) continue;
        final p = _evidence(base, k, id);
        if (p != null && p.guess && _isMissing(id, k, on)) continue;
        if (p != null) (_placed[id] ??= []).add(p);
      }
    }
  }

  // Where the version [k] of the copy's box [id] may have been put, by the boxes
  // of [page] the copy doesn't have: one that comes from it, else any edited
  // since the merge that is of its type (or encrypted since) and isn't the
  // user's own ([_ownBoxes]), and one the entry names as deleted. Null when
  // there is none.
  _Placed? _evidence(NotedPage page, BoxConflict k, String id) {
    final v = _boxOf(k, id);
    if (v == null) return null;
    final others = [for (final n in page.nodes) if (n is BoxRecord && !_copyIds.contains(n.id)) n];
    final from = {for (final x in others) if (_comesFrom(x, v)) x.id};
    if (from.isNotEmpty) return _Placed(k, from);
    final gone = _notGone[id]?.contains(k) ?? false ? const <String>{} : _goneBefore;
    final maybe = {
      ...gone,
      for (final x in others)
        if (_mayHold(x, v.typeId)) x.id,
    };
    return maybe.isEmpty ? null : (_Placed(k, maybe, guess: true)..deleted.addAll(gone));
  }

  // Whether [k] is the version the copy's box [id] showed and the page lacks that
  // box ([on]), which nobody deleted here. A version leaves its box for another
  // only from the records of a box that is there, so then no box that merely
  // might hold it says anything: it is missing.
  bool _isMissing(String id, BoxConflict k, CanvasNode? on) =>
      on == null && identical(k, _versions[id]!.first) && !touched.contains(id) && !_isDeletedInEntry(id);

  // Whether the entry says that the user deleted the copy's box [id] when it
  // showed another version than the copy's: that one is settled ([_goneWith]).
  bool _isDeletedInEntry(String id) => resolved[id]?.any((k) => k.node != null && !_isOf(id, k)) ?? false;

  // Whether box [x] is the version [v] in a box of its own, or its first edit.
  // An edit of a revision that two versions of the copy have may be either's.
  bool _comesFrom(BoxRecord x, BoxRecord v) =>
      x.typeId == v.typeId && (sameBoxVersion(x, v) || directlyDescends(x, v) && !_sharedRevs.contains(v.rev));

  bool _mayHold(BoxRecord x, String type) =>
      (x.typeId == type || isEncryptedBox(x)) && (x.editedAt ?? 0) >= mergedAt.millisecondsSinceEpoch && _ownBoxes[x.id] != true;

  bool _mayHoldAny(CanvasNode? x) => x is BoxRecord && _types.any((type) => _mayHold(x, type));

  // The types of [_versions].
  late final Set<String> _types = {
    for (final e in _versions.entries)
      for (final k in e.value) ?_boxOf(k, e.key)?.typeId,
  };

  // The revisions that versions of different content in [_versions] share.
  late final Set<String> _sharedRevs = () {
    final first = <String, BoxRecord>{};
    final shared = <String>{};
    for (final e in _versions.entries) {
      for (final k in e.value) {
        final v = _boxOf(k, e.key), rev = v?.rev;
        if (v == null || rev == null) continue;
        if (!sameBoxVersion(first.putIfAbsent(rev, () => v), v)) shared.add(rev);
      }
    }
    return shared;
  }();

  /// The copy's node [n] as a re-check requires it of the page [disk], without
  /// what the user settled or deleted since the merge (0120). A version they
  /// placed is required while no box of [disk] is shown to hold it, also when they
  /// deleted the box it was recorded on. Null when nothing of [n] is still open.
  ///
  /// A version may be in a box edited before a restart or elsewhere, or not: [strict]
  /// requires it, otherwise it is left out. [unsure] is called for each box with
  /// one left out (with [strict] too, when the user deleted the box).
  CanvasNode? required(CanvasNode n, NotedPage disk, CodecRegistry codecs, {bool strict = false, void Function()? unsure}) {
    final deleted = touched.contains(n.id);
    if (n is! BoxRecord) return deleted ? null : n;
    final on = disk.node(n.id);
    _noteFirstRead(n.id, disk);
    final gone = <BoxConflict>[], unknown = <BoxConflict>[];
    var owed = false, guessed = false;
    for (final k in _versions[n.id]!) {
      if (_isSettled(n.id, k)) continue;
      final known = _placed[n.id]?.where((p) => _same(p.version, k, n.id)).firstOrNull;
      final found = known ?? (_fromEntry && !deleted ? _evidence(disk, k, n.id) : null);
      final holds = found == null ? _Holds.no : _isOn(found, n.id, disk);
      final p = holds == _Holds.maybe && _isMissing(n.id, k, on) ? null : found;
      if (p == null || strict && holds == _Holds.maybe && !deleted) {
        unknown.add(k);
      } else if (on is BoxRecord && recordsStillOpen([k], on, [on]).isNotEmpty) {
        continue; // there as it was
      } else if (holds == _Holds.no) {
        owed = true;
      } else {
        gone.add(k);
        if (holds == _Holds.maybe) guessed = true;
      }
    }
    // A box the user deleted goes with what it still showed and recorded. One
    // that is merely not there is required, whatever was placed.
    if (deleted) gone.addAll([...unknown, ...?_deletions[n.id]]);
    if (guessed) unsure?.call();
    if (deleted && !owed) return null;
    final b = dismissed.contains(n.id) && n.landed != null ? n.withoutLanded() : n;
    final settled = {...?resolved[n.id], ...gone};
    if (settled.isEmpty) return b;
    final codec = codecs.codecFor(on is BoxRecord ? on.typeId : n.typeId);
    return withoutSettledRecords(b, settled, disk, codec: codec, kept: settledOn[n.id]);
  }

  bool _isSettled(String id, BoxConflict k) => resolved[id]?.any((s) => _same(s, k, id)) ?? false;

  bool _isOf(String id, BoxConflict k) => _versions[id]?.any((v) => _same(v, k, id)) ?? false;
}

// The nodes of [page] by id, the first of each.
Map<String, CanvasNode> _byId(NotedPage page) => {
  for (final n in page.nodes.reversed) n.id: n,
};

// The version [k] holds for box [id], when it is a Noted box.
BoxRecord? _boxOf(BoxConflict k, String id) {
  final node = k.node;
  final box = node == null ? null : readNode(node, fallbackId: id);
  return box is BoxRecord ? box : null;
}

bool _same(BoxConflict a, BoxConflict b, String id) {
  final x = _boxOf(a, id), y = _boxOf(b, id);
  return x == null || y == null ? a == b : sameBoxVersion(x, y);
}

// The version of [box] itself, then those it records at any depth (only its own
// records while one of them doesn't read here).
List<BoxConflict> _versionsOf(BoxRecord box) {
  final all = <BoxConflict>{};
  final deep = conflictsAllReadable(box);
  void add(BoxConflict k) {
    if (k.node != null && all.add(k) && deep) k.inner.forEach(add);
  }

  box.conflicts.forEach(add);
  return [BoxConflict.other(node: box.toRaw(), at: 0), ...all];
}
