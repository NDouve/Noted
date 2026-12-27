// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

// [refusal] as a sentence: without the op's name it may start with.
String _reason(String refusal) {
  final why = refusal.replaceFirst(RegExp(r'^[a-z]+[A-Z][A-Za-z]*: '), '').replaceFirst(RegExp(r'\.?$'), '.');
  return '${why[0].toUpperCase()}${why.substring(1)}';
}

/// The refusal of an edit whose text was put in a new box.
const String flowTypedBelow = 'This box can\'t be changed now. What you typed is in a new box below it.';

/// Says that an edit was refused, and why. With [typed], the text of an editor that
/// closed with it, the notice stays and has the text to copy, unless that is kept
/// already ([flowTypedBelow]).
void showFlowRefusal(ScaffoldMessengerState? messenger, String refusal, {String typed = ''}) {
  if (typed.trim().isEmpty || refusal == flowTypedBelow) {
    messenger?.showSnackBar(SnackBar(content: Text(refusal)));
  } else {
    showTypedTextNotice(messenger, message: "What you typed isn't saved. ${_reason(refusal)}", text: typed);
  }
}

/// A view with an inline editor whose draft is committed on submit, tap
/// outside or blur. While a draft is open it is registered with the page's
/// canvas ([CanvasController.addEditorCommit]), so the notebook can have it
/// committed before it saves and closes the page: a keyboard page switch has
/// no pointer event, and the view's own late commit would come after the
/// page's session is gone.
mixin DraftCommitHook<T extends StatefulWidget> on State<T> {
  CanvasController? _hooked;

  /// The box the draft is in: the draft is also committed before an outside
  /// change deletes that box, which is kept with it, or its type is disallowed.
  String get draftBoxId;

  /// Commits the open draft, if any, and closes its editor. Never starts
  /// another edit.
  void commitDraft();

  /// Whether an editor is open, so the draft stays registered.
  bool get draftOpen;

  /// Commits one of the lists of ops as one undo step: null when done, else why
  /// it was refused. [now]: as in [commitFlowOps].
  String? commitDraftOps(List<FlowOp> ops, {FlowData? now});

  /// Call when a draft opens.
  void hookDraft() {
    if (_hooked != null) return;
    final c = context.findAncestorStateOfType<PageCanvasState>()?.controller;
    if (c == null) return;
    c.addEditorCommit(_commitIfMounted, boxId: draftBoxId);
    _hooked = c;
  }

  /// Call when the draft ends, and when the view is disposed.
  void unhookDraft() {
    _hooked?.removeEditorCommit(_commitIfMounted);
    _hooked = null;
  }

  void _commitIfMounted() {
    if (mounted) commitDraft();
  }

  FlowPutBack? _lost;

  /// Call from a build that hands over data without the item an open editor is
  /// of, with [edit], what was typed in it (null: nothing was). The editor closes,
  /// and [edit] is committed after the frame, or by [commitLost] before that.
  void loseDraft(FlowPutBack? edit) {
    _lost = edit;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) commitLost();
    });
  }

  /// Commits what [loseDraft] was given: the edit wins over the deletion made
  /// elsewhere (0051). [commitDraft] calls it first. [now] is the page's data, when
  /// the view doesn't show it yet.
  void commitLost({FlowData? now}) {
    final lost = _lost;
    _lost = null;
    if (!draftOpen) unhookDraft();
    if (lost == null) return;
    String? why;
    for (final ops in lost.tries) {
      why = commitDraftOps(ops, now: now);
      if (why == null) return;
      if (why == flowTypedBelow) return showFlowRefusal(ScaffoldMessenger.maybeOf(context), why);
    }
    showTypedTextNotice(
      ScaffoldMessenger.maybeOf(context),
      message: "${lost.item} was deleted elsewhere, so what you typed in it isn't saved. ${_reason(why ?? lost.refusal!)}",
      text: lost.text,
    );
  }
}

/// What was typed in an item that a change made elsewhere removed.
class FlowPutBack {
  FlowPutBack._(FlowItem item, this.text, this.tries, [this.refusal]) : item = _named(item);

  /// Item [id] of [before] with [edit] applied, put back in [now]. If it can't
  /// come back as it was (its status is gone, or the tracker's rules refuse it), a
  /// new item with its title goes beside where it was. [text] is what was typed.
  factory FlowPutBack.item(FlowData before, FlowData now, String id, FlowOp edit, String text) {
    final r = applyFlowOps(before, [edit]);
    if (r is! FlowOpsApplied) return FlowPutBack._(before.itemsById[id]!, text, const [], (r as FlowOpError).message);
    final item = r.data.itemsById[id]!;
    return FlowPutBack._(before.itemsById[id]!, text, [
      ?_restore(item, now),
      [FlowWireOp.addItem({'id': newId(), 'title': item.title, ..._place(before, now, id)})],
    ]);
  }

  /// A step titled [title] that was typed in phase [phase] of [before]: in the
  /// phase, put back, or beside where the phase was.
  factory FlowPutBack.step(FlowData before, FlowData now, String phase, String title) {
    final restored = _restore(before.itemsById[phase]!, now);
    return FlowPutBack._(before.itemsById[phase]!, title, [
      if (restored != null) [...restored, FlowWireOp.addItem({'id': newId(), 'title': title, 'parent': phase})],
      [FlowWireOp.addItem({'id': newId(), 'title': title, ..._place(before, now, phase)})],
    ]);
  }

  /// What was typed in [item] can't be stored, because of [why].
  FlowPutBack.refused(FlowItem item, String text, String why) : this._(item, text, const [], why);

  /// The item that is gone, for the notice: its title as it was, in quotes.
  final String item;
  final String text;

  /// The ops to try, in order; empty when [refusal] says why there are none.
  final List<List<FlowOp>> tries;
  final String? refusal;

  static String _named(FlowItem item) {
    final title = flowOneLine(item.title).characters;
    if (title.isEmpty) return 'An item with no title';
    return '"${title.length > 60 ? '${title.take(60)}…' : title}"';
  }

  // [item] as it was, in [now]: without a parent or group that is gone too.
  static List<FlowOp>? _restore(FlowItem item, FlowData now) {
    if (!now.statusesById.containsKey(item.fields['status'])) return null;
    final raw = {...item.fields};
    if (!now.itemsById.containsKey(raw['parent'])) raw.remove('parent');
    if (!now.groupsById.containsKey(raw['group'])) raw.remove('group');
    return [FlowRestoreOp(FlowKind.item, item.id, raw)];
  }

  // The parent and `after` that put a new item where [id] was in [before].
  static Map<String, Object?> _place(FlowData before, FlowData now, String id) {
    String? parentOf(FlowData d, FlowItem i) => d.itemsById.containsKey(i.parent) ? i.parent : null;
    final item = before.itemsById[id]!;
    final parent = now.itemsById.containsKey(item.parent) ? item.parent : null;
    String? after;
    for (final i in before.items) {
      if (i.id == id) break;
      final still = now.itemsById[i.id];
      if (still != null && parentOf(now, still) == parent) after = i.id;
    }
    return {'parent': ?parent, 'after': after};
  }
}
