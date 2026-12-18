// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Run 2026-12-17-01, task T2b-A (design t2b-held-version). Whether two box
// records are "the same version" is decided in one place,
// `packages/noted_core/lib/src/merge/held_version.dart` (`heldVersion`,
// `sameVersion`, `mayHold`, `placedAs`). Any other source line that compares a
// revision, content or seal by hand, or names a removed test, is a hit; each hit
// needs an entry below saying why that line doesn't decide whether a version is
// held. The test fails on a hit with no entry and on an entry with no hit.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// What a line of source must not hold outside the helper: the old version tests
/// (`sameBoxVersion`, `sameBoxContent`, `_sealKept`, `_sameHeldVersion`,
/// `_derivedFrom`, `_nodeIsVersion`, `_recordIsVersion`), the seal predicates and
/// `withStickySeal`, a comparison with `rev` or `baseRev`, a comparison of the
/// stored seal text, and a `rev` in an interpolated signature or a tuple.
final RegExp _pattern = RegExp(
  r'\b(sameBoxVersion|sameBoxContent|_sealKept|_sameHeldVersion|_derivedFrom|_nodeIsVersion|_recordIsVersion|isCertifiedSeal|withStickySeal)\b'
  r'|\b(rev|baseRev)\s*[!=]=(?!\s*null\b)'
  r'|[!=]=\s*[\w.!?]*\b(rev|baseRev)\b(?!\s*\()'
  r'|\[.seal.\]\??\.text\s*[!=]='
  r'|\$\{\w+\.(rev|baseRev)\}'
  r'|[(,]\s*\w+\.(rev|baseRev)\s*[,)]',
);

const String _helper = 'packages/noted_core/lib/src/merge/held_version.dart';

/// A hit that is allowed: the [snippet] is part of the one line it covers.
typedef _Allowed = ({String path, String snippet, String reason});

const List<_Allowed> _allowed = [
  (
    path: 'packages/noted_canvas/lib/src/attachment_convert.dart',
    snippet: 'box.snapshotText, box.rev, box.data?.text',
    reason: 'a conversion currency stamp: exact, and wider than a version; a sealed record refuses content writes',
  ),
  (
    path: 'packages/noted_canvas/lib/src/canvas_controller.dart',
    snippet: 'n is BoxRecord && was is BoxRecord && (was.rev != n.rev',
    reason: 'a shrink-measurement hint: a changed rev or data',
  ),
  (
    path: 'packages/noted_canvas/lib/src/canvas_controller.dart',
    snippet: 'was is! BoxRecord || was.rev != n.rev',
    reason: 'a shrink-measurement hint: a changed rev or data',
  ),
  (
    path: 'packages/noted_core/lib/src/edit/page_history.dart',
    snippet: r'${n.rev}\u0000',
    reason: 'exact-byte undo keys (0204), not a held decision',
  ),
  (
    path: 'packages/noted_core/lib/src/merge/conflict_copy.dart',
    snippet: 'r = withStickySeal(r, loser);',
    reason: 'the merge keeps a seal on the kept record; the loser is recorded by heldVersion',
  ),
  (
    path: 'packages/noted_core/lib/src/merge/conflict_copy.dart',
    snippet: 'if (m.isCertifiedSeal && !xx.isCertifiedSeal && versionOf(xx, m) != Held.same)',
    reason: 'the sealed keep rule of the replay: which record stays; the held test is versionOf',
  ),
  (
    path: 'packages/noted_core/lib/src/merge/conflict_copy.dart',
    snippet: 'var r = withStickySeal(m, xx);',
    reason: 'the replay keeps the certified record\'s seal',
  ),
  (
    path: 'packages/noted_core/lib/src/merge/conflict_copy.dart',
    snippet: 'if (m.isCertifiedSeal && !t.isCertifiedSeal && versionOf(t, m) != Held.same) continue;',
    reason: 'the sealed keep rule of the replay: which record stays; the held test is versionOf',
  ),
  (
    path: 'packages/noted_core/lib/src/merge/merge_rules.dart',
    snippet: 'mine.isCertifiedSeal || !other.isCertifiedSeal',
    reason: 'sealedKeep chooses which version to keep and compares nothing',
  ),
  (
    path: 'packages/noted_core/lib/src/merge/merge_rules.dart',
    snippet: 'BoxRecord withStickySeal(',
    reason: 'the definition: a record that has a seal keeps it',
  ),
  (
    path: 'packages/noted_core/lib/src/merge/page_issues.dart',
    snippet: 'other.isCertifiedSeal ? null',
    reason: 'one record\'s property: whether Keep the other version is offered',
  ),
  (
    path: 'packages/noted_core/lib/src/merge/page_merge.dart',
    snippet: 'bool changedFromBase(BoxRecord x, BoxRecord base)',
    reason: 'three-way change detection: content only, a layout change mints a rev (0199, 0203)',
  ),
  (
    path: 'packages/noted_core/lib/src/merge/page_merge.dart',
    snippet: 'bool keptRevChanged(BoxRecord x, BoxRecord base)',
    reason: 'three-way change detection: an outside edit under the base rev (0199, 0203)',
  ),
  (
    path: 'packages/noted_core/lib/src/merge/page_merge.dart',
    snippet: 'r = withStickySeal(keep, other);',
    reason: 'the merge keeps a seal on the kept record; the other is recorded by contentDiffers',
  ),
  (
    path: 'packages/noted_core/lib/src/merge/page_merge.dart',
    snippet: 'x.rev != b.rev && x.rawLayout == r.rawLayout',
    reason: 'rev bookkeeping: the rev goes with the layout that won',
  ),
  (
    path: 'packages/noted_core/lib/src/model/page.dart',
    snippet: 'bool get changedAfterSealing',
    reason: 'the model\'s definition',
  ),
  (
    path: 'packages/noted_core/lib/src/model/page.dart',
    snippet: 'bool get isCertifiedSeal',
    reason: 'the model\'s definition',
  ),
  (
    path: 'packages/noted_core/lib/src/model/page.dart',
    snippet: "noted['seal']?.text == s.raw.text",
    reason: 'a seal writer\'s idempotence check',
  ),
  (
    path: 'packages/noted_core/lib/src/model/page.dart',
    snippet: "noted['seal']?.text == raw.text",
    reason: 'a seal writer\'s idempotence check',
  ),
  (
    path: 'packages/noted_core/lib/src/steward/rollover.dart',
    snippet: '!n.isCertifiedSeal',
    reason: 'one record\'s property: a filter, not a comparison',
  ),
];

// Run 2026-12-18-01, task 3 (design t3-held-version, revision 3). Whether a page
// still holds a version is decided by `heldVersion` alone, so outside it:
//
// Q1: no call to, or tear-off of, a pairwise or private test (the page-level
//     function replaced them), and none of the removed names.
// Q2: no use of the filtering `conflicts` getter or of the getter-based writers
//     and no direct read or write of the `conflicts` key. A decision or a writer
//     goes through `conflictEntries` / `withConflictEntries` / `heldVersion`;
//     what remains is display, settings and MCP reads, each on the list below.
final RegExp _q1 = RegExp(
  r'\b(mayHold|placedAs|carriedBy|claimByRev|_sameModuloId|_recordedForm|_holdsRecorded|_recordIsVersionOf|_recordHeldBy)\b',
);
final RegExp _q2 = RegExp(r'\.conflicts\b|withConflicts?\(|withoutConflicts\(|[' "'" r'"]conflicts[' "'" r'"]');
final RegExp _removedPage = RegExp(r'\b(claimByRev|_holdsRecorded|_recordIsVersionOf|_recordHeldBy)\b');

/// `model/page.dart` defines the getter and its writers; its lines are listed one by one in
/// [_allowedQ2].
const String _pageModel = 'packages/noted_core/lib/src/model/page.dart';

const List<_Allowed> _allowedQ1 = [
  (
    path: 'packages/noted_core/lib/src/steward/steward_effective.dart',
    snippet: 'bool mayHold(String pageId)',
    reason: 'an unrelated name: a steward file may hold a page',
  ),
  (
    path: 'packages/noted_core/lib/src/steward/steward_effective.dart',
    snippet: 'pages.any(f.mayHold)',
    reason: 'an unrelated name: a steward file may hold a page',
  ),
  (
    path: 'app/lib/src/notebook_steward.dart',
    snippet: 'ids.any(f.mayHold)',
    reason: 'an unrelated name: a steward file may hold a page',
  ),
  (
    path: 'app/lib/src/notebook_steward.dart',
    snippet: 'pages.any(f.mayHold)',
    reason: 'an unrelated name: a steward file may hold a page',
  ),
];

const List<_Allowed> _allowedQ2 = [
  (
    path: 'app/lib/src/ai/ai_merge_service.dart',
    snippet: 'for (final c in box.conflicts)',
    reason: 'display: the first readable recorded version offered to the page AI; never written back',
  ),
  (
    path: 'app/lib/src/notebook.dart',
    snippet: "final raw = n.noted['conflicts'];",
    reason: 'Save a copy (0286, 0290): counts the raw entries to see that none was dropped; a read',
  ),
  (
    path: 'app/lib/src/notebook.dart',
    snippet: 'final readable = n.conflicts;',
    reason: 'Save a copy (0286, 0290): the readable entries it asks; a read',
  ),
  (
    path: 'packages/noted_canvas/lib/src/canvas_controller.dart',
    snippet: 'final raw = box.conflicts.isEmpty',
    reason: 'the issue being shown: the first readable record (UI)',
  ),
  (
    path: 'packages/noted_canvas/lib/src/canvas_controller.dart',
    snippet: 'final settled = (conflict',
    reason: 'the issue being resolved: its record, dropped from carriers (UI)',
  ),
  (
    path: 'packages/noted_canvas/lib/src/canvas_controller.dart',
    snippet: 'final picked = conflict',
    reason: 'the issue being resolved: its record, written to carriers (UI)',
  ),
  (
    path: 'packages/noted_canvas/lib/src/canvas_controller.dart',
    snippet: 'final c = conflict ?? (box.conflicts',
    reason: 'the issue being resolved (UI)',
  ),
  (
    path: 'packages/noted_canvas/lib/src/canvas_controller.dart',
    snippet: '!box.conflicts.contains(c)',
    reason: 'the issue being resolved is still the box\'s (UI)',
  ),
  (
    path: 'packages/noted_canvas/lib/src/page_ai_merge.dart',
    snippet: 'final raw = box.conflicts.first.node!;',
    reason: 'the issue being merged by the page AI: its readable record',
  ),
  (
    path: 'packages/noted_canvas/lib/src/page_issues_dialog.dart',
    snippet: 'now.conflicts.isEmpty',
    reason: 'the issue being resolved is still there (UI)',
  ),
  (
    path: 'packages/noted_canvas/lib/src/page_issues_dialog.dart',
    snippet: 'box.conflicts.toSet().length',
    reason: 'the count of other versions shown (UI)',
  ),
  (
    path: 'packages/noted_core/lib/src/ai/box_settings.dart',
    snippet: 'for (final c in box.conflicts)',
    reason: 'settings of every readable recorded version; a read',
  ),
  (
    path: 'packages/noted_core/lib/src/merge/page_issues.dart',
    snippet: 'final conflicts = box.conflicts;',
    reason: 'the issues list: the first readable record is the issue shown',
  ),
  (
    path: 'packages/noted_core/lib/src/merge/page_issues.dart',
    snippet: 'final all = box.conflicts;',
    reason: '_pick: the readable record a resolution is about; the removal is raw (_without)',
  ),
  (
    path: 'packages/noted_core/lib/src/merge/page_issues.dart',
    snippet: '.withoutConflicts()',
    reason: 'Place both: the placed copy is the version itself; its stripped descendants stay required (rule 5)',
  ),
  (
    path: 'packages/noted_core/lib/src/steward/steward_settings.dart',
    snippet: 'for (final c in box.conflicts)',
    reason: 'settings of every readable recorded version; a read',
  ),
  (
    path: 'packages/noted_core/lib/src/template/template.dart',
    snippet: ".remove('conflicts')",
    reason: 'a new template copy starts without recorded versions; no version is compared',
  ),
  (
    path: 'packages/noted_mcp/lib/src/tools.dart',
    snippet: 'for (final c in node.conflicts)',
    reason: 'the MCP read: the first readable record; never written back (invariant 4)',
  ),
  // model/page.dart defines the getter and its writers; one entry per line.
  (path: _pageModel, snippet: "final raw = noted['conflicts'];", reason: 'the definition: the getter reads the field'),
  (path: _pageModel, snippet: 'bool get hasRecordedConflicts', reason: 'the definition: the field is present, readable or not'),
  (path: _pageModel, snippet: 'bool get isConflicted', reason: 'the definition: a presence and a readable record'),
  (path: _pageModel, snippet: 'BoxRecord withConflict(BoxConflict conflict) =>', reason: 'the definition of the getter-based writer'),
  (path: _pageModel, snippet: 'withConflicts([...conflicts, conflict]);', reason: 'the definition of the getter-based writer'),
  (path: _pageModel, snippet: 'BoxRecord withConflicts(List<BoxConflict> value) {', reason: 'the definition of the getter-based writer'),
  (path: _pageModel, snippet: 'if (value.isEmpty) return withoutConflicts();', reason: 'the definition of the getter-based writer'),
  (path: _pageModel, snippet: "if (noted['conflicts']?.text == text) return this;", reason: 'the definition: idempotence check of the writer'),
  (path: _pageModel, snippet: "return _withNoted(noted.set('conflicts', RawJson.trusted(text)));", reason: 'the definition of the writer'),
  (path: _pageModel, snippet: 'BoxRecord withoutConflicts() =>', reason: 'the definition of the writer'),
  (path: _pageModel, snippet: "noted.containsKey('conflicts') ? _withNoted(noted.remove('conflicts')) : this;", reason: 'the definition of the writer'),
];

/// The lines of [src] that [pattern] hits: the comment lines are dropped.
List<String> _hitsOf(RegExp pattern, String src) => [
  for (final line in src.split(RegExp(r'\r?\n')))
    if (!line.trimLeft().startsWith('//') && pattern.hasMatch(line)) line,
];

/// Every source line [pattern] hits outside [skip], and the lines no entry of
/// [allowed] covers; also the entries that cover no line or more than one.
({List<String> unlisted, List<String> notOnce}) _scan(RegExp pattern, List<_Allowed> allowed, Set<String> skip) {
  final unlisted = <String>[];
  final per = List<int>.filled(allowed.length, 0);
  for (final e in _sources().entries) {
    if (skip.contains(e.key)) continue;
    for (final line in _hitsOf(pattern, e.value.readAsStringSync())) {
      final at = allowed.indexWhere((a) => a.path == e.key && line.contains(a.snippet));
      if (at < 0) {
        unlisted.add('${e.key}: ${line.trim()}');
      } else {
        per[at]++;
      }
    }
  }
  return (
    unlisted: unlisted,
    notOnce: [
      for (var i = 0; i < allowed.length; i++)
        if (per[i] != 1) '${per[i]} hits: ${allowed[i].path}: ${allowed[i].snippet}',
    ],
  );
}

/// The lines of [src] that hold a hit: the comment lines are dropped.
List<String> _hits(String src) => [
  for (final line in src.split(RegExp(r'\r?\n')))
    if (!line.trimLeft().startsWith('//') && _pattern.hasMatch(line)) line,
];

/// The Dart sources of the app and of every package, third party code left out,
/// as repository paths with `/`.
Map<String, File> _sources() {
  final out = <String, File>{};
  void add(Directory lib, String prefix) {
    if (!lib.existsSync()) return;
    for (final f in lib.listSync(recursive: true)) {
      if (f is! File || !f.path.endsWith('.dart')) continue;
      final rel = f.path.substring(lib.path.length).replaceAll(r'\', '/');
      out['$prefix/lib$rel'] = f;
    }
  }

  add(Directory('lib'), 'app');
  for (final d in Directory('../packages').listSync()) {
    if (d is! Directory) continue;
    final name = d.path.replaceAll(r'\', '/').split('/').last;
    if (name == 'third_party') continue;
    if (name == 'boxes') {
      for (final b in d.listSync()) {
        if (b is Directory) add(Directory('${b.path}/lib'), 'packages/boxes/${b.path.replaceAll(r'\', '/').split('/').last}');
      }
    } else {
      add(Directory('${d.path}/lib'), 'packages/$name');
    }
  }
  return out;
}

void main() {
  test('every hand-written version comparison outside held_version.dart is on the allow list', () {
    final sources = _sources();
    expect(sources.keys, contains(_helper), reason: 'the helper was found');
    expect(sources.length, greaterThan(100), reason: 'the sources were found');
    final unlisted = <String>[];
    final hitsPerEntry = List<int>.filled(_allowed.length, 0);
    for (final e in sources.entries) {
      if (e.key == _helper) continue;
      for (final line in _hits(e.value.readAsStringSync())) {
        final at = _allowed.indexWhere((a) => a.path == e.key && line.contains(a.snippet));
        if (at < 0) {
          unlisted.add('${e.key}: ${line.trim()}');
        } else {
          hitsPerEntry[at]++;
        }
      }
    }
    expect(
      unlisted,
      isEmpty,
      reason: 'compare versions with heldVersion, sameVersion, mayHold or placedAs (held_version.dart), or add an entry for a line that is no version test',
    );
    // One entry covers exactly one line: none with no hit (stale), none with
    // two (a second line would pass unseen).
    final notOnce = [
      for (var i = 0; i < _allowed.length; i++)
        if (hitsPerEntry[i] != 1) '${hitsPerEntry[i]} hits: ${_allowed[i].path}: ${_allowed[i].snippet}',
    ];
    expect(notOnce, isEmpty, reason: 'each allow entry matches exactly one line: remove a stale entry, or make a broad one exact');
    expect(_allowed.length, 20);
    expect(hitsPerEntry.fold<int>(0, (a, b) => a + b), 20);
  });

  test('the removed names are not named anywhere, and no allow entry lets one back', () {
    final removed = RegExp(r'\b(sameBoxVersion|_sealKept|_sameHeldVersion|_derivedFrom|_nodeIsVersion|_recordIsVersion)\b');
    final seen = <String>[];
    for (final e in _sources().entries) {
      for (final line in _hits(e.value.readAsStringSync())) {
        if (removed.hasMatch(line)) seen.add('${e.key}: ${line.trim()}');
      }
    }
    expect(seen, isEmpty);
    expect(_allowed.any((a) => removed.hasMatch(a.snippet)), isFalse, reason: 'a removed name has no allow entry');
  });

  test('Q1: no call to a pairwise or private test outside held_version.dart, and none of the removed names', () {
    final r = _scan(_q1, _allowedQ1, {_helper});
    expect(r.unlisted, isEmpty, reason: 'ask heldVersion (held_version.dart) instead');
    expect(r.notOnce, isEmpty, reason: 'each allow entry matches exactly one line');
    // The removed names are named nowhere, the helper included.
    final seen = <String>[];
    for (final e in _sources().entries) {
      for (final line in _hitsOf(_removedPage, e.value.readAsStringSync())) {
        seen.add('${e.key}: ${line.trim()}');
      }
    }
    expect(seen, isEmpty);
  });

  test('Q2: the filtering conflicts getter and its writers are read only where listed', () {
    final r = _scan(_q2, _allowedQ2, {_helper});
    expect(
      r.unlisted,
      isEmpty,
      reason: 'decide with heldVersion and write with conflictEntries / withConflictEntries (held_version.dart), or add an entry for a read',
    );
    expect(r.notOnce, isEmpty, reason: 'each allow entry matches exactly one line');
  });

  test('the Q1 and Q2 scanners flag the old forms and ignore the new function', () {
    for (final line in ['x.conflicts.every(y.conflicts.contains)', '[...x.conflicts, ...add]', 'mayHold(a, b)']) {
      expect(_hitsOf(_q1, line).isNotEmpty || _hitsOf(_q2, line).isNotEmpty, isTrue, reason: line);
    }
    expect(_hitsOf(_q1, 'pages.any(f.mayHold)'), isNotEmpty, reason: 'a tear-off');
    expect(_hitsOf(_q2, "n.noted['conflicts']"), isNotEmpty);
    expect(_hitsOf(_q2, 'r.withConflicts(want)'), isNotEmpty);
    for (final line in ['heldVersion(ws, cs, use: HeldUse.retire)', 'conflictEntries(b)', 'withConflictEntries(b, e)']) {
      expect(_hitsOf(_q1, line), isEmpty, reason: line);
      expect(_hitsOf(_q2, line), isEmpty, reason: line);
    }
  });

  test('the scanner flags a hand-written comparison and ignores a null check', () {
    for (final line in [
      'if (a.rev == b.rev) {}',
      'x.baseRev == y.rev',
      'sameBoxContent(a, b)',
      "a.noted['seal']?.text == b.noted['seal']?.text",
      "'\${n.rev}'",
      '(box.rev, box.data)',
      'b.isCertifiedSeal',
      'withStickySeal(r, o)',
      'sameBoxVersion(a, b)',
    ]) {
      expect(_hits(line), [line], reason: line);
    }
    for (final line in [
      'if (c.rev != null) {}',
      'final r = c.rev;',
      '// a.rev == b.rev in a comment',
      '/// sameBoxContent(a, b) in a doc comment',
      'heldVersion(d, c) == Held.same',
    ]) {
      expect(_hits(line), isEmpty, reason: line);
    }
  });
}
