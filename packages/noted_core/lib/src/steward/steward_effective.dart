// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import '../binder/binder.dart';
import '../model/box_types.dart';
import '../model/page.dart';
import 'steward_rules.dart';
import 'steward_settings.dart';

// The effective steward (curator stage 1): one pure function the app and the
// MCP server both use, from saved files only. Its result grants, or is
// blocked; blocked authorizes nothing. Rules 1 to 6 of the design note
// (run 2026-12-08-02, task 4, revision 3).

/// One file beside the binder file named `noted-binder*.json`, or the binder
/// file of another listed folder with the same `binderId` (rule 2).
final class StewardCopy {
  /// A copy that reads as a binder of a format this build reads.
  const StewardCopy.readable(this.path, Binder this.binder) : binderId = null;

  /// A copy that can't be used: unavailable (locked, evicted, a read error),
  /// unparseable or of a newer format. [binderId] is the id its readable bytes
  /// show, if any.
  const StewardCopy.unusable(this.path, {this.binderId}) : binder = null;

  final String path;
  final Binder? binder;
  final String? binderId;

  String get name => path.split(RegExp(r'[\\/]')).last;
}

final RegExp _binderIdText = RegExp(r'"binderId"\s*:\s*"((?:[^"\\]|\\.)*)"');

/// Classifies the copy at [path] from its [bytes] (null: it couldn't be read).
StewardCopy stewardCopyOf(String path, List<int>? bytes) {
  if (bytes == null) return StewardCopy.unusable(path);
  final text = utf8.decode(bytes, allowMalformed: true);
  try {
    return StewardCopy.readable(path, Binder.parse(text));
  } on Object {
    // Unparseable or newer: only the id its bytes show, if any.
    String? id;
    try {
      final j = jsonDecode(text.startsWith('﻿') ? text.substring(1) : text);
      if (j is Map && j['binderId'] is String) id = j['binderId']! as String;
    } on Object {
      final m = _binderIdText.firstMatch(text);
      if (m != null) {
        try {
          id = jsonDecode('"${m.group(1)}"') as String;
        } on Object {
          id = null;
        }
      }
    }
    return StewardCopy.unusable(path, binderId: id);
  }
}

/// Whether [name] is a binder-file copy rule 2 counts: `noted-binder*.json`
/// other than the binder file (temporary files and asides are not).
bool isStewardCopyName(String name) =>
    name.startsWith('noted-binder') &&
    name.endsWith('.json') &&
    name != binderFileName;

/// Whether a binder is read from the file [name] in its folder: a page, the
/// binder file, or a conflict copy of either.
bool isBinderFolderFile(String name) =>
    name.endsWith('.canvas') ||
    name == binderFileName ||
    isStewardCopyName(name);

/// One page file of the binder, as read from disk.
final class StewardPageFile {
  /// A file that parsed as [page]. [stewardTypeAllowed]: its page chain (its
  /// own header, the pages above, the binder) allows the steward box type.
  const StewardPageFile.read(
    this.path,
    NotedPage this.page, {
    required this.stewardTypeAllowed,
  }) : mayBe = const {};

  /// A file that couldn't be read. [mayBe] are the page ids it may hold (its
  /// name's); empty: it may be any page.
  const StewardPageFile.unreadable(this.path, {this.mayBe = const {}})
    : page = null,
      stewardTypeAllowed = false;

  final String path;
  final NotedPage? page;
  final bool stewardTypeAllowed;
  final Set<String> mayBe;

  bool get readable => page != null;

  bool mayHold(String pageId) => page != null
      ? page!.id == pageId
      : (mayBe.isEmpty || mayBe.contains(pageId));
}

/// A steward box found in a page file.
final class StewardBoxSeen {
  const StewardBoxSeen(this.file, this.box, {required this.typeAllowed});

  final StewardPageFile file;
  final BoxRecord box;

  /// Rule 6: false when the file's page chain disallows the type: never
  /// decoded, contributes nothing, counts as present.
  final bool typeAllowed;

  String get pageId => file.page!.id;

  /// Whether the box or a recorded version of it is marked encrypted
  /// ([stewardBoxIsEncrypted]), or a recorded version, at any depth, is refused
  /// because a field is there twice: the codes it revokes can't be told, so
  /// nothing is authorized ([stewardVersionRefusedText]). A newer format's entry
  /// doesn't count.
  bool get versionRefused =>
      typeAllowed && (box.hasRepeatingConflict || stewardBoxIsEncrypted(box));
}

/// What a copy holds that restricts the steward (rule 2).
final class StewardCopyNote {
  const StewardCopyNote(
    this.path,
    this.stewardId,
    this.revoked,
    this.closedOff,
  );

  final String path;
  final String stewardId;
  final Set<String> revoked;
  final bool closedOff;

  String get name => path.split(RegExp(r'[\\/]')).last;
}

/// The effective steward of a binder.
sealed class EffectiveSteward {
  const EffectiveSteward();
}

/// Nothing is authorized; [reason] says why.
final class StewardBlocked extends EffectiveSteward {
  const StewardBlocked(this.reason, {this.copies = const []});

  final String reason;

  /// The copies that block (rule 2), for Binder settings.
  final List<String> copies;
}

/// `noted.steward` is disallowed at the binder level: the steward is off,
/// its settings kept (rule 6).
final class StewardSwitchedOff extends EffectiveSteward {
  const StewardSwitchedOff();
}

/// No `steward` member: the binder's one steward box is the source, as
/// before, with the copies' restrictions for its id applied ([apply]).
final class StewardInBox extends EffectiveSteward {
  const StewardInBox(this.notes);

  /// The restricting copies, each with the steward id it holds.
  final List<StewardCopyNote> notes;

  /// [data] of the box [boxId] with every restriction for that id applied.
  StewardBoxData apply(String boxId, StewardBoxData data) {
    var d = data;
    for (final n in notes) {
      if (n.stewardId != boxId) continue;
      d = d.withRevoked(n.revoked);
      if (n.closedOff) d = d.withClosedWrites(false);
    }
    return d;
  }
}

/// A `steward` member: the settings, with the copies' and the migrated box's
/// restrictions applied.
final class StewardInBinder extends EffectiveSteward {
  const StewardInBinder({
    required this.stored,
    required this.data,
    required this.notes,
    this.box = const [],
    this.deletedByOlder = false,
    this.rulesChanged = false,
    this.retiredButPresent = false,
    this.boxRestrictions = const (revoked: <String>{}, closedOff: false),
  });

  /// The member as stored in the binder file.
  final StewardSettings stored;

  /// What grants: rules, codes, tombstones and closed writes, every
  /// restriction applied.
  final StewardBoxData data;

  final List<StewardCopyNote> notes;

  /// The migrated box in every file that holds it (empty: none, or never
  /// migrated).
  final List<StewardBoxSeen> box;

  /// Rule 4: the migrated box is missing from every page and not retired. Every
  /// code is refused and closed writes are off (derived, not written).
  final bool deletedByOlder;

  /// Rule 3: the box's rules hash is not `migratedFrom.rulesHash`.
  final bool rulesChanged;

  /// Rule 4: the box is present while `retired` is true; a new build clears it.
  final bool retiredButPresent;

  /// What the box contributed (rule 3), merged into [data].
  final ({Set<String> revoked, bool closedOff}) boxRestrictions;

  String get id => stored.id;

  /// The Organize code [codeId] bound to these settings in binder [binderId],
  /// or null (none, bound elsewhere, or every code refused).
  StewardCode? code(String codeId, String binderId) {
    if (deletedByOlder) return null;
    final c = data.code(codeId);
    return c != null && c.boundTo(box: stored.id, binder: binderId) ? c : null;
  }

  /// The migrated box's main data as saved in its first file, if it decodes.
  StewardBoxData? get boxData {
    for (final b in box) {
      if (!b.typeAllowed) continue;
      final v = stewardBoxVersionsOf(b.box).versions;
      if (v.isNotEmpty && !blocksAiWrite(b.box)) return v.first;
    }
    return null;
  }

  /// The box still accepts something the settings refuse (a tombstone it
  /// lacks, or closed writes on while off here): a mirror is pending.
  bool get mirrorPending {
    final d = boxData;
    if (d == null) return box.any((b) => b.typeAllowed);
    return _accepts(d);
  }

  bool _accepts(StewardBoxData d) =>
      !d.revoked.containsAll(data.revoked) ||
      (d.closedWrites && !data.closedWrites);

  /// Whether the box holds a recorded version that can't be read here.
  bool get boxUnreadable =>
      box.any((b) => b.typeAllowed && holdsUnreadableVersion(b.box));

  /// What the user is told of [mirrorPending]: a box that [boxUnreadable] can't
  /// be mirrored to, so it counts only when its own data lacks something.
  bool get olderStillAccept => boxUnreadable
      ? box.any((b) {
          if (!b.typeAllowed) return false;
          final v = stewardBoxVersionsOf(b.box).versions;
          return v.isNotEmpty && _accepts(v.first);
        })
      : mirrorPending;
}

/// The text of a block for a copy that can't be read.
String stewardCopyBlocksText(String name) =>
    'A copy of the binder file can\'t be read ($name).';

/// The text of a block for a page that can't be read.
const String stewardPageUnreadableText =
    'A page of this binder can\'t be read.';

/// The text of a block when the steward box, or a recorded version of it, is
/// marked encrypted, or has a recorded version refused for a field that is there
/// twice ([StewardBoxSeen.versionRefused]).
const String stewardVersionRefusedText =
    'The steward box has another version that can\'t be read, so its revoked codes can\'t be checked.';

/// The text of a block for steward settings that can't be read.
const String stewardSettingsUnreadableText =
    'The steward settings in the binder file can\'t be read.';

/// The text of a block when a copy has steward settings and the binder's
/// steward box can't be told.
const String stewardIdentityText =
    'A copy of the binder file has steward settings, and this binder\'s steward box can\'t be identified.';

/// The steward boxes in [files].
List<StewardBoxSeen> stewardBoxesIn(Iterable<StewardPageFile> files) => [
  for (final f in files)
    if (f.page != null)
      for (final n in f.page!.nodes)
        if (n is BoxRecord && n.typeId == stewardBoxTypeId)
          StewardBoxSeen(f, n, typeAllowed: f.stewardTypeAllowed),
];

/// The effective steward of binder [binder] (its file as read), given every
/// copy rule 2 counts ([copies]) and every page file of the binder, conflict
/// copies included ([files]).
EffectiveSteward effectiveSteward({
  required Binder binder,
  required List<StewardCopy> copies,
  required List<StewardPageFile> files,
}) {
  final binderId = binder.id;
  // Rule 6.
  if (!effectiveBoxTypeAllowed(
    stewardBoxTypeId,
    const [],
    binder: binder,
  ).allowed) {
    return const StewardSwitchedOff();
  }
  // Rule 2: the copies first.
  final notes = <StewardCopyNote>[];
  final blocking = <String>[];
  var copyHasSteward = false;
  for (final c in copies) {
    final b = c.binder;
    if (b == null) {
      if (c.binderId != null && c.binderId != binderId) continue;
      blocking.add(c.path);
      continue;
    }
    if (b.id != binderId || !b.hasStewardMember) continue;
    copyHasSteward = true;
    final s = b.steward;
    if (s == null) {
      blocking.add(c.path);
      continue;
    }
    final closedOff = !s.data.closedWrites;
    if (s.data.revoked.isNotEmpty || closedOff) {
      notes.add(StewardCopyNote(c.path, s.id, s.data.revoked, closedOff));
    }
  }
  if (blocking.isNotEmpty) {
    return StewardBlocked(
      stewardCopyBlocksText(blocking.first.split(RegExp(r'[\\/]')).last),
      copies: blocking,
    );
  }
  final boxes = stewardBoxesIn(files);
  final anyUnreadable = files.any((f) => !f.readable);
  // The source.
  if (!binder.hasStewardMember) {
    if (copyHasSteward) {
      final ids = {for (final b in boxes) b.box.id};
      if (ids.length != 1 || anyUnreadable) {
        return const StewardBlocked(stewardIdentityText);
      }
    }
    if (boxes.any((b) => b.versionRefused)) {
      return const StewardBlocked(stewardVersionRefusedText);
    }
    return StewardInBox(notes);
  }
  final stored = binder.steward;
  if (stored == null) {
    return const StewardBlocked(stewardSettingsUnreadableText);
  }
  var s = stored;
  for (final n in notes) {
    if (n.stewardId == s.id) {
      s = s.restricted(revoked: n.revoked, closedOff: n.closedOff);
    }
  }
  final from = s.migratedFrom;
  if (from == null) {
    return StewardInBinder(stored: stored, data: s.data, notes: notes);
  }
  // Rule 3.
  final found = [
    for (final b in boxes)
      if (b.box.id == from.box) b,
  ];
  if (found.isEmpty) {
    // Rule 4: retired by this build (its restrictions were merged then), or
    // missing from every page, with every page readable.
    if (from.retired) {
      return StewardInBinder(stored: stored, data: s.data, notes: notes);
    }
    if (anyUnreadable) return const StewardBlocked(stewardPageUnreadableText);
    return StewardInBinder(
      stored: stored,
      data: s.data.withClosedWrites(false),
      notes: notes,
      deletedByOlder: true,
    );
  }
  final pages = {for (final b in found) b.pageId};
  for (final f in files) {
    if (!f.readable && pages.any(f.mayHold)) {
      return const StewardBlocked(stewardPageUnreadableText);
    }
  }
  if (found.any((b) => b.versionRefused)) {
    return const StewardBlocked(stewardVersionRefusedText);
  }
  final versions = <StewardBoxData>[];
  for (final b in found) {
    if (!b.typeAllowed) continue;
    versions.addAll(stewardBoxVersionsOf(b.box).versions);
  }
  final r = stewardBoxRestrictions(
    versions,
    baselineClosedWrites: from.closedWrites,
  );
  s = s.restricted(revoked: r.revoked, closedOff: r.closedOff);
  StewardBoxData? main;
  for (final b in found) {
    if (!b.typeAllowed) continue;
    final v = stewardBoxVersionsOf(b.box).versions;
    if (v.isNotEmpty) {
      main = v.first;
      break;
    }
  }
  return StewardInBinder(
    stored: stored,
    data: s.data,
    notes: notes,
    box: found,
    boxRestrictions: r,
    rulesChanged:
        main != null &&
        from.rulesHash != null &&
        stewardRulesHash(main.rules) != from.rulesHash,
    retiredButPresent: from.retired,
  );
}
