// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Task 6 (sealed boxes): every caller of a writer the seal guards, with why
// it can't change a sealed box. A new caller, or one that went away, fails
// this test until it is listed here with its guard. Being listed isn't
// enough: a caller of a CanvasController writer must also handle its refusal
// (null or 0 on a sealed box), never take it as done, and a caller of a
// throwing writer must check or catch SealedBoxError.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The writers the seal guards: the regular expression that finds a call.
final Map<String, RegExp> _writers = {
  'commitBox': RegExp(r'(^|[^A-Za-z_.])commitBox\('),
  'withContent': RegExp(r'\.withContent\('),
  'spliceBoxContent': RegExp(r'(^|[^A-Za-z_.])spliceBoxContent\('),
  'commit': RegExp(r'\.commit\('),
  'commitEndingContentHistory': RegExp(r'\.commitEndingContentHistory\('),
  'editBox': RegExp(r'\.editBox\('),
  'replaceBoxData': RegExp(r'\.replaceBoxData\('),
  'putBoxRecord': RegExp(r'\.putBoxRecord\('),
  'commitBoxSettings': RegExp(r'\.commitBoxSettings\('),
  'withLabel': RegExp(r'\.withLabel\('),
  'withRawLabel': RegExp(r'\.withRawLabel\('),
  'spliceBoxLabel': RegExp(r'(^|[^A-Za-z_.])spliceBoxLabel\('),
  'withLayoutRestored': RegExp(r'(^|[^A-Za-z_])withLayoutRestored\('),
  'spliceBoxRecord': RegExp(r'(^|[^A-Za-z_.])spliceBoxRecord\('),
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
  'packages/noted_core/lib/src/format/page_splice.dart|spliceBoxLabel': (
    1,
    'the declaration',
  ),
  'packages/noted_core/lib/src/format/page_splice.dart|withLabel': (
    1,
    'spliceBoxLabel: withLabel throws SealedBoxError for a different label on a sealed record',
  ),
  'packages/noted_canvas/lib/src/box_module.dart|commit': (
    1,
    'BoxContext.commit: the binding is read-only on a sealed box, and CanvasController.commit refuses it',
  ),
  'packages/noted_core/lib/src/format/page_splice.dart|spliceBoxRecord': (
    2,
    'the declaration, and spliceBoxLabel, whose change is withLabel (a sealed record throws SealedBoxError)',
  ),
  'packages/noted_core/lib/src/model/page.dart|withLayoutRestored': (
    2,
    'the declaration, and withLayoutChange, which keeps a sealed record\'s rev (the layout is geometry, the seal certifies the rev)',
  ),
  'packages/noted_core/lib/src/merge/page_merge.dart|withLayoutRestored': (
    2,
    '_mergeBox: only when the result isn\'t sealed, and it calls _mergeFrame only then',
  ),
  'packages/noted_mcp/lib/src/closed_access.dart|spliceBoxRecord': (
    3,
    'move_box of a managed-layout box: after the steward\'s level check (a sealed box\'s levels are inert, so not_permitted), and placeManagedMove goes through withLayoutChange, which keeps a sealed rev; move_box with area on a held box (same check, placeManagedHeld); set_page_layout (adoptIntoManaged takes only boxes the shared move_box predicate allows, never a sealed one)',
  ),
  // --- noted_core ----------------------------------------------------------
  'packages/noted_core/lib/src/ai/box_settings.dart|withContent': (
    2,
    'rawBoxForCopy: only on copies, made with BoxRecord.unsealedCopy first (placeBoth, withoutCopiedSettings); '
        'withoutReplaceRight skips a sealed record',
  ),
  'packages/noted_core/lib/src/edit/page_history.dart|commitBox': (
    2,
    'a content step on a now sealed box is dropped; the settings graft skips a sealed record',
  ),
  'packages/noted_core/lib/src/edit/page_history.dart|withRawLabel': (
    1,
    'a label step on a now sealed box is dropped before it',
  ),
  'packages/noted_core/lib/src/merge/page_merge.dart|withRawLabel': (
    2,
    '_mergeBox: only when the result isn\'t sealed; mergeBaseInDoubt: only when the base isn\'t, and it is a merge base, never written',
  ),
  'packages/noted_core/lib/src/merge/replaced_versions.dart|withRawLabel': (
    1,
    'merge: only when none of base, mine and theirs is sealed (_older)',
  ),
  'packages/noted_core/lib/src/merge/conflict_copy.dart|withRawLabel': (
    2,
    'recordLostEdits and settledInFile: only when the result isn\'t sealed',
  ),
  'packages/noted_core/lib/src/merge/page_issues.dart|commitBox': (
    3,
    '_withSettled returns a sealed kept record unchanged; placeBoth commits to an unsealedCopy; acceptMerged returns a sealed box unchanged',
  ),
  'packages/noted_core/lib/src/merge/page_merge.dart|commitBox': (
    2,
    '_mergeBox never codec-merges, nor calls _mergeFrame, when either side is sealed',
  ),
  'packages/noted_core/lib/src/template/template.dart|commitBox': (
    1,
    'withoutCopiedSettings: a box holding a seal is an unsealedCopy first',
  ),
  // --- noted_canvas --------------------------------------------------------
  'packages/noted_canvas/lib/src/canvas_controller.dart|commitBox': (
    10,
    'commit, editBox, replaceBoxData and commitBoxSettings return before it for a sealed record; so does _commitRemoved (two calls), for a box an outside change removed; _editOver makes the edit from the version before the seal, which commitOver only records in the sealed box; _madeFrom makes that version, which is put on no page, from a record that isn\'t sealed; _shownAs keeps a sealed record as it is; withTypedData takes a box newTypedBox made, not yet in the page (0318): never sealed',
  ),
  'packages/noted_canvas/lib/src/canvas_editor_drafts.dart|commitBox': (
    1,
    'changeRemovedBoxSettings returns null before it for a sealed record',
  ),
  'packages/noted_canvas/lib/src/canvas_controller.dart|withLabel': (
    1,
    'setLabel: canSetLabel is false for a sealed record; callers handle the false',
  ),
  'packages/noted_canvas/lib/src/canvas_controller.dart|withRawLabel': (
    1,
    '_noteAroundEdits: not called for a sealed record; the version is only kept for the undo step',
  ),
  'packages/noted_canvas/lib/src/page_canvas.dart|commit': (
    1,
    'the box typing just made (0318), through CanvasController.commit: a new box, never sealed, and commit returns for a sealed record',
  ),
  'packages/noted_canvas/lib/src/page_canvas.dart|commitBox': (
    2,
    'a new box from a pasted or dropped file (createBox): never sealed',
  ),
  'packages/noted_canvas/lib/src/box_host.dart|commitBox': (
    1,
    '_commitOver: returns before it when the record the module was given is sealed; a box sealed by the replacement is merged by mergePage, which keeps the certified side',
  ),
  'packages/noted_canvas/lib/src/commit_over.dart|commitBox': (
    1,
    'commitOverMarked: CanvasController.commit returns before it for a sealed record, and the edit only goes in a new box beside it',
  ),
  'packages/noted_canvas/lib/src/box_host.dart|commit': (
    1,
    'CanvasController.commit refuses a sealed record',
  ),
  'packages/boxes/note/lib/src/math_blocks.dart|replaceBoxData': (
    1,
    'cancelling the equation dialog puts the box back: replaceBoxData returns 0 for a sealed record, and a notice says it stays',
  ),
  'packages/noted_canvas/lib/src/attachment_convert.dart|replaceBoxData': (
    1,
    'sealed boxes are skipped; replaceBoxData refuses them too',
  ),
  // --- the app -------------------------------------------------------------
  'app/lib/src/attachment_risk.dart|withContent': (
    2,
    'repairAttachments, a box that can be decoded and one that can\'t: a sealed one is skipped before each',
  ),
  // --- box modules (through their read-only binding and the controller) ----
  'packages/boxes/ai/lib/src/ai_module.dart|commit': (
    1,
    'BoxContext.commit: read-only binding; CanvasController.commit refuses',
  ),
  'packages/boxes/attachments/lib/src/edited_copies.dart|commitBox': (
    1,
    'the box of an imported copy (createBox): never sealed',
  ),
  'packages/boxes/attachments/lib/src/image_module.dart|commit': (
    3,
    'BoxContext.commit: read-only binding, and over a box sealed since, the host records the edit in it (commitOver); CanvasController.commit refuses',
  ),
  'packages/boxes/attachments/lib/src/image_module.dart|commitBox': (
    1,
    'alt text merged into a changed box: returns before it when the shown or current record is sealed',
  ),
  'packages/boxes/code/lib/src/code_editor_box.dart|commit': (
    3,
    'BoxContext.commit: read-only binding; CanvasController.commit refuses (null: the editor reports the refusal and keeps its text, _write)',
  ),
  'packages/boxes/code/lib/src/code_editor_box.dart|editBox': (
    3,
    'editBox refuses a sealed record (null), or records in it an edit made before the seal: the editor reports it (_refused) and ends the session without an undo step; a sealed box opens no editor (read-only binding)',
  ),
  'packages/boxes/code/lib/src/text_file_module.dart|commitBox': (
    1,
    'a new text file box (createBox): never sealed',
  ),
  'packages/boxes/code/lib/src/text_file_module.dart|commit': (
    3,
    'the binding wrapper forwarding to BoxContext.commit (read-only binding), and _commit: CanvasController.commit refuses (null) and the save stops; the fallback is the read-only BoxContext.commit',
  ),
  'packages/boxes/encrypted/lib/src/encrypted_module.dart|commit': (
    1,
    'BoxContext.commit: read-only binding; CanvasController.commit refuses',
  ),
  'packages/boxes/encrypted/lib/src/encrypted_history.dart|commitEndingContentHistory': (
    1,
    '_rewrap, BoxContext.commit with its guards: read-only binding; CanvasController.commit refuses',
  ),
  'packages/boxes/flow/lib/src/flow_view.dart|commit': (
    2,
    'BoxContext.commit: read-only binding; CanvasController.commit refuses. setLayoutMode (Auto to Manual) returns first unless widget.editable, which only the editable binding sets',
  ),
  'packages/boxes/flow/lib/src/flow_view.dart|editBox': (
    1,
    'editBox refuses a sealed record (null): _commitOn answers it as a FlowOpError, which commitFlowOps returns and the draft saved at deactivate shows with its text',
  ),
  'packages/boxes/plan/lib/src/ui/active_plan.dart|commitBox': (
    2,
    '_merge, the two sides of a merge with newer data: _edit returns before it when LiveRecord.check blocks a sealed record',
  ),
  'packages/boxes/plan/lib/src/ui/active_plan.dart|editBox': (
    1,
    'LiveRecord.check blocks a sealed record first, and editBox refuses one too (null): the plan says that it can\'t be changed; a sealed box has no active plan (read-only binding)',
  ),
  'packages/boxes/sheet/lib/src/ui/sheet_box_view.dart|editBox': (
    2,
    'LiveRecord.check blocks a sealed record first, and editBox refuses one too (null): the editor says so and keeps the draft; a sealed box opens no draft (read-only binding). '
        'The second is the first key typed over a box that was sealed since the last build (_dataForDraft): editBox records it beside the sealed box, which stays as it is, or gives null',
  ),
  'packages/boxes/sheet/lib/src/ui/sheet_name_draft.dart|editBox': (
    1,
    '_writeLeft, a draft or name whose view is gone: LiveRecord.check blocks a sealed record first (the text goes to a new box), and editBox refuses one too (null)',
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
    '_drawings skips sealed boxes, so a stroke over one makes a new box and the eraser records nothing; editBox refuses one too',
  ),
  'packages/noted_core/lib/src/steward/rollover.dart|withLabel': (
    1,
    'buildArchiveCopy: a new record, never a sealed one',
  ),
  'packages/noted_core/lib/src/steward/rollover.dart|withContent': (
    1,
    'clearRolledBlocks: rolloverRefusal (sealed first) runs on the same bytes at the clear, in the app and in the MCP server',
  ),
  // --- noted_mcp -----------------------------------------------------------
  'packages/noted_mcp/lib/src/closed_access.dart|spliceBoxContent': (
    5,
    'sealRefusal on the bytes first (_spliced, boxRefusal, _stewardLastCheck; the rollover clear: rolloverRefusal at the clear); each call catches SealedBoxError explicitly',
  ),
  'packages/noted_mcp/lib/src/closed_access.dart|withLabel': (
    1,
    'labelled(): only on a record the steward creates, never sealed',
  ),
  'packages/noted_mcp/lib/src/closed_access.dart|spliceBoxLabel': (
    1,
    'sealRefusal on the bytes first (boxRefusal, _stewardLastCheck); catches SealedBoxError explicitly',
  ),
  // --- the app -------------------------------------------------------------
  'app/lib/src/notebook_correct.dart|commitBox': (
    1,
    'a correction: _correctionVerdict (through _stewardLive) is null for a sealed box, on the same reading of the file',
  ),
  'app/lib/src/notebook_correct.dart|replaceBoxData': (
    1,
    'restoring a previous version: restoreRefusal answers sealRefusal right before; replaceBoxData returns 0 for a sealed record',
  ),
  'app/lib/src/notebook_steward.dart|commitBox': (
    2,
    'orphan reassign skips a sealed box (_stewardOrphanSkip, sealedBoxText) and _stewardPublishBox returns null for one',
  ),
  'app/lib/src/ai/settings_grant.dart|commitBox': (
    1,
    'beforeDisallow: passes a sealed version over; what it makes is put on no page as it is',
  ),
  'app/lib/src/ai/settings_grant.dart|withContent': (
    1,
    'withoutIn: null for a sealed record',
  ),
  'app/lib/src/notebook.dart|commitBox': (
    9,
    'closed steward writes, the revoke of an issued code whose alias could not be saved (_stewardLive) and the AI writes (the closed page\'s, its conditional build on the round\'s snapshot, and the open page\'s replace with expect_revision, made from the file\'s box): _stewardLive is null for a sealed box, written() answers sealRefusal, _aiTargetRefusal refuses it (the conditional build judges the snapshot first); _keepWithoutGrants passes a sealed box over',
  ),
  'app/lib/src/notebook.dart|putBoxRecord': (
    1,
    '_showReplaced: the AI replace that landed, judged by _aiTargetRefusal on the file\'s box and the screen\'s; putBoxRecord returns false for a sealed record',
  ),
  'app/lib/src/notebook.dart|replaceBoxData': (
    7,
    'open-page steward, inbox and AI writes: the same checks first; replaceBoxData returns 0 for a sealed record',
  ),
  'app/lib/src/notebook_tracker.dart|replaceBoxData': (
    1,
    'approving a tracker proposal on the open page: replaceBoxData returns 0 for a sealed record, and the call throws then ("nothing was changed")',
  ),
  'app/lib/src/notebook.dart|withLabel': (
    2,
    'set_box_label: labelRefusal answers sealRefusal first, open and closed; setLabel\'s false is notWritable',
  ),
  'app/lib/src/notebook.dart|commitBoxSettings': (
    4,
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
