// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Task 6 (sealed boxes): every caller of a writer the seal guards, with why
// it can't change a sealed box. A new caller, or one that went away, fails
// this test until it is listed here with its guard.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The writers the seal guards: the regular expression that finds a call.
final Map<String, RegExp> _writers = {
  'commitBox': RegExp(r'(^|[^A-Za-z_.])commitBox\('),
  'withContent': RegExp(r'\.withContent\('),
  'spliceBoxContent': RegExp(r'(^|[^A-Za-z_.])spliceBoxContent\('),
  'commit': RegExp(r'\.commit\('),
  'editBox': RegExp(r'\.editBox\('),
  'replaceBoxData': RegExp(r'\.replaceBoxData\('),
  'commitBoxSettings': RegExp(r'\.commitBoxSettings\('),
};

/// Every caller, by file (from the repository root) and writer: how many
/// calls, and the guard that keeps each from changing a sealed box.
const Map<String, (int, String)> _callers = {
  // --- the writers themselves ----------------------------------------------
  'packages/noted_core/lib/src/box_api/codec_registry.dart|commitBox': (
    1,
    'the declaration',
  ),
  'packages/noted_core/lib/src/box_api/codec_registry.dart|withContent': (
    1,
    'commitBox itself: withContent throws SealedBoxError',
  ),
  'packages/noted_core/lib/src/format/page_splice.dart|spliceBoxContent': (
    1,
    'the declaration',
  ),
  'packages/noted_core/lib/src/format/page_splice.dart|withContent': (
    1,
    'spliceBoxContent: a sealed record throws SealedBoxError before it',
  ),
  'packages/noted_canvas/lib/src/box_module.dart|commit': (
    1,
    'BoxContext.commit: the binding is read-only on a sealed box, and CanvasController.commit refuses it',
  ),
  // --- noted_core ----------------------------------------------------------
  'packages/noted_core/lib/src/ai/box_settings.dart|withContent': (
    1,
    'rawBoxForCopy: only on copies, made with BoxRecord.unsealedCopy first (placeBoth, withoutCopiedSettings)',
  ),
  'packages/noted_core/lib/src/edit/page_history.dart|commitBox': (
    2,
    'a content step on a now sealed box is dropped; the settings graft skips a sealed record',
  ),
  'packages/noted_core/lib/src/merge/page_issues.dart|commitBox': (
    3,
    '_withSettled returns a sealed kept record unchanged; placeBoth commits to an unsealedCopy; acceptMerged returns a sealed box unchanged',
  ),
  'packages/noted_core/lib/src/merge/page_merge.dart|commitBox': (
    1,
    '_mergeBox never codec-merges when either side is sealed',
  ),
  'packages/noted_core/lib/src/template/template.dart|commitBox': (
    1,
    'withoutCopiedSettings: a box holding a seal is an unsealedCopy first',
  ),
  // --- noted_canvas --------------------------------------------------------
  'packages/noted_canvas/lib/src/canvas_controller.dart|commitBox': (
    4,
    'commit, editBox, replaceBoxData and commitBoxSettings return before it for a sealed record',
  ),
  'packages/noted_canvas/lib/src/page_canvas.dart|commitBox': (
    2,
    'a new box from a pasted or dropped file (createBox): never sealed',
  ),
  'packages/noted_canvas/lib/src/box_host.dart|commit': (
    1,
    'CanvasController.commit refuses a sealed record',
  ),
  'packages/noted_canvas/lib/src/attachment_convert.dart|replaceBoxData': (
    1,
    'sealed boxes are skipped; replaceBoxData refuses them too',
  ),
  // --- box modules (through their read-only binding and the controller) ----
  'packages/boxes/ai/lib/src/ai_module.dart|commit': (
    1,
    'BoxContext.commit: read-only binding; CanvasController.commit refuses',
  ),
  'packages/boxes/attachments/lib/src/image_module.dart|commit': (
    1,
    'BoxContext.commit: read-only binding; CanvasController.commit refuses',
  ),
  'packages/boxes/encrypted/lib/src/encrypted_module.dart|commit': (
    2,
    'BoxContext.commit: read-only binding; CanvasController.commit refuses',
  ),
  'packages/boxes/flow/lib/src/flow_view.dart|commit': (
    4,
    'BoxContext.commit: read-only binding; CanvasController.commit refuses',
  ),
  'packages/boxes/flow/lib/src/flow_view.dart|editBox': (
    2,
    'CanvasController.editBox refuses a sealed record (returns null)',
  ),
  'packages/boxes/note/lib/src/note_module.dart|commit': (
    1,
    'BoxContext.commit: read-only binding; CanvasController.commit refuses',
  ),
  'packages/boxes/steward/lib/src/steward_modules.dart|commit': (
    2,
    'BoxContext.commit: read-only binding; CanvasController.commit refuses',
  ),
  'packages/boxes/template/lib/src/sticky_label_module.dart|commit': (
    1,
    'BoxContext.commit: read-only binding; CanvasController.commit refuses',
  ),
  'packages/boxes/drawing/lib/src/drawing_tools.dart|commitBox': (
    1,
    'a new drawing box (createBox): never sealed',
  ),
  'packages/boxes/drawing/lib/src/drawing_tools.dart|editBox': (
    2,
    'CanvasController.editBox refuses a sealed record (returns null)',
  ),
  // --- noted_mcp -----------------------------------------------------------
  'packages/noted_mcp/lib/src/closed_access.dart|spliceBoxContent': (
    4,
    'sealRefusal on the bytes first (_spliced, boxRefusal, _stewardLastCheck); each call catches SealedBoxError explicitly',
  ),
  // --- the app -------------------------------------------------------------
  'app/lib/src/notebook.dart|commitBox': (
    5,
    'closed steward writes and the AI write: _stewardLive is null for a sealed box, written() answers sealRefusal, _aiTargetRefusal refuses it',
  ),
  'app/lib/src/notebook.dart|replaceBoxData': (
    6,
    'open-page steward, inbox and AI writes: the same checks first; replaceBoxData returns 0 for a sealed record',
  ),
  'app/lib/src/notebook.dart|commitBoxSettings': (
    2,
    'CanvasController.commitBoxSettings returns null for a sealed record',
  ),
};

void main() {
  test('every caller of a guarded writer is listed with its guard', () {
    final root = Directory('..');
    final dirs = ['app/lib', 'packages'];
    final found = <String, int>{};
    for (final d in dirs) {
      for (final f in Directory('${root.path}/$d').listSync(recursive: true)) {
        if (f is! File || !f.path.endsWith('.dart')) continue;
        final rel = f.path
            .substring(root.path.length + 1)
            .replaceAll(r'\', '/');
        // Library code only: tests and generated folders aren't callers.
        if (!rel.contains('/lib/') ||
            rel.contains('/.dart_tool/') ||
            rel.contains('/build/')) {
          continue;
        }
        final lines = f.readAsLinesSync().where(
          (l) => !l.trimLeft().startsWith('//'),
        );
        for (final l in lines) {
          for (final w in _writers.entries) {
            final n = w.value.allMatches(l).length;
            if (n > 0) {
              found['$rel|${w.key}'] = (found['$rel|${w.key}'] ?? 0) + n;
            }
          }
        }
      }
    }
    final listed = {for (final e in _callers.entries) e.key: e.value.$1};
    final unlisted = {
      for (final e in found.entries)
        if (listed[e.key] != e.value) e.key: e.value,
    };
    final gone = {
      for (final e in listed.entries)
        if (found[e.key] != e.value) e.key: e.value,
    };
    expect(
      unlisted,
      isEmpty,
      reason: 'callers found (file|writer: count) that differ from the list: check their guard and list them',
    );
    expect(gone, isEmpty, reason: 'listed callers no longer found as listed');
    for (final e in _callers.values) {
      expect(e.$2, isNotEmpty);
    }
  });
}
