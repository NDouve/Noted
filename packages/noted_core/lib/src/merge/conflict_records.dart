// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import '../json/raw_json.dart';
import '../model/page.dart';
import 'conflict_copy.dart' show sameBoxContent, sameBoxVersion;

// A box's `conflicts` are one flat list: a recorded version has no `conflicts`
// of its own. Files written before that nest them, and are read as they are; a
// merge that writes the list anyway lifts them out ([flatRecords]).

// An entry this build can't read ([conflictEntryReadable]: a deletion that also
// names a version) is kept exactly as written, and nothing stands in for it, nor
// it for anything else.

// The version [entry] holds, when it is a box with `conflicts` of its own that
// this build knows whole; null for every other entry, which stays as written.
({BoxRecord box, List<BoxConflict> inner})? _nested(BoxConflict entry) {
  if (!conflictEntryReadable(entry.raw)) return null;
  final box = _boxIn(entry);
  if (box == null || !box.hasRecordedConflicts || !conflictsAllReadable(box)) return null;
  final inner = box.conflicts;
  return _knownFields(entry) && inner.every(_knownFields) ? (box: box, inner: inner) : null;
}

bool _knownFields(BoxConflict e) {
  const known = {'node', 'at', 'device', 'deleted'};
  return RawObject.parse(e.raw.text).entries.every((f) => known.contains(f.$1));
}

/// Whether [records] hold [entry], or the version it records as recorded at
/// another time; a deletion, and an entry this build can't read or with a field
/// it doesn't know, only as written.
bool holdsRecord(List<BoxConflict> records, BoxConflict entry) =>
    records.contains(entry) ||
    !entry.deleted &&
        conflictEntryReadable(entry.raw) &&
        _knownFields(entry) &&
        recordsNode(records, entry.node);

/// Whether one of [records] records [node] as another version.
bool recordsNode(List<BoxConflict> records, RawJson? node) =>
    records.any((r) => !r.deleted && r.node == node);

/// Whether one of [records] is a deletion of the box and nothing else.
bool recordsDeletion(List<BoxConflict> records) =>
    records.any((r) => r.deleted && r.node == null);

/// Whether [records] hold what [entry] says, at whatever time it was recorded:
/// its version, or a deletion; one this build can't read, only as written.
bool recordsSame(List<BoxConflict> records, BoxConflict entry) {
  if (!conflictEntryReadable(entry.raw)) return records.contains(entry);
  return entry.deleted
      ? recordsDeletion(records)
      : recordsNode(records, entry.node);
}

/// [entries], to be recorded in [box], with every version once and at the top:
/// one recorded inside another is lifted out, unless it is there already or is
/// [box]'s own. A plain deletion inside another goes: it holds nothing (0320).
/// An entry whose inner records don't all read stays whole.
List<BoxConflict> flatRecords(BoxRecord box, List<BoxConflict> entries) {
  if (!entries.any((e) => _nested(e) != null)) return entries;
  final out = <BoxConflict>[];
  // What is held at the top already, by version.
  final have = <BoxRecord>[
    for (final e in entries)
      if (!e.deleted && _nested(e) == null) ?_boxIn(e),
  ];
  void add(BoxConflict e, {required bool lifted}) {
    final nested = _nested(e);
    if (nested == null && !lifted) {
      out.add(e);
      return;
    }
    if (e.deleted) return;
    final version = nested?.box ?? _boxIn(e);
    final known =
        version != null &&
        (nested != null || !version.hasRecordedConflicts) &&
        ((lifted && _sameRecorded(version, box)) ||
            have.any((h) => _sameRecorded(version, h)));
    if (!known) {
      if (version != null) have.add(version);
      out.add(nested == null ? e : _stripped(e, nested.box));
    }
    for (final i in nested?.inner ?? const <BoxConflict>[]) {
      add(i, lifted: true);
    }
  }

  for (final e in entries) {
    add(e, lifted: false);
  }
  return out;
}

BoxConflict _stripped(BoxConflict e, BoxRecord box) => BoxConflict.other(
  node: box.withoutConflicts().toRaw(),
  at: e.at,
  device: e.device,
);

/// Whether [box] holds what the nested [entry] held, lifted out by
/// [flatRecords]: its version, and each one recorded inside it, without the
/// plain deletions.
bool holdsLifted(BoxRecord box, BoxConflict entry) {
  if (_nested(entry) == null) return false;
  final records = box.conflicts;
  final have = [
    for (final c in records)
      if (!c.deleted) ?_boxIn(c),
  ];
  bool holds(BoxConflict e) {
    if (e.deleted) return true;
    final version = _boxIn(e);
    final nested = _nested(e);
    if (version == null || (nested == null && version.hasRecordedConflicts)) {
      return recordsNode(records, e.node);
    }
    return (_sameRecorded(version, box) ||
            have.any((h) => _sameRecorded(version, h))) &&
        (nested?.inner.every(holds) ?? true);
  }

  return holds(entry);
}

BoxRecord? _boxIn(BoxConflict entry) {
  final node = entry.node;
  if (node == null || !node.isObject) return null;
  try {
    return BoxRecord.tryRead(RawObject.parse(node.text), node);
  } on FormatException {
    return null;
  }
}

// The same version with the same label: nothing the user would miss.
bool _sameRecorded(BoxRecord a, BoxRecord b) =>
    sameBoxVersion(a, b) && a.rawLabel?.text == b.rawLabel?.text;

/// Whether two of [versions] of one box, or of the versions they record, have
/// the same `rev` with other content: another program changed the box and kept
/// its `rev` (0199), so no text of it may be taken for a derived one.
bool isEditedOutside(Iterable<CanvasNode?> versions) {
  final byRev = <String, BoxRecord>{};
  for (final box in versions.whereType<BoxRecord>()) {
    for (final x in [box, for (final c in box.conflicts) ?_boxIn(c)]) {
      if (x.rev case final rev? when !sameBoxContent(byRev.putIfAbsent(rev, () => x), x)) return true;
    }
  }
  return false;
}
