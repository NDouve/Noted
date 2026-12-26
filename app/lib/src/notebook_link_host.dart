// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:noted_box_map/map_model.dart' show MapCodec;
import 'package:noted_box_plan/noted_box_plan.dart' show PlanCodec;
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'kept_page_view.dart' show KeptPageView;
import 'notebook.dart';
import 'search_scope.dart';
import 'settings_panel.dart' show boxTypeSingularName;

/// Opens and lists the pages and boxes that links in notes point at, over the
/// notebook's folders and binders ([NotedLinkHost]). A link is an id; a page
/// or box that isn't in a folder or binder the notebook has loaded (or that is
/// gone) is `pageGone` or `boxGone`, and nothing opens.
class NotebookLinkHost implements NotedLinkHost {
  NotebookLinkHost(this.notebook, {required this.reveals, this.beforeOpen, this.onProblem});

  final Notebook notebook;

  /// Told to select a box and bring it into view once its page is open.
  final ValueNotifier<BoxRevealRequest?> reveals;

  /// Called before a page opens (the narrow layout closes its drawer).
  final void Function()? beforeOpen;

  /// Shows why an existing page couldn't be opened (its binder is away, a
  /// change is waiting): the notebook's own message.
  final void Function(String message)? onProblem;

  SearchablePage? _entry(String pageId) {
    for (final p in notebook.searchScope().pages) {
      if (p.id == pageId) return p;
    }
    return null;
  }

  // The page as the notebook holds it: the open one from its model, another
  // read through its store; null if it can't be read.
  Future<NotedPage?> _pageOf(SearchablePage entry) async {
    final open = notebook.current?.page;
    if (open != null && open.id == entry.id) return open;
    try {
      return await entry.load();
    } on Object {
      return null;
    }
  }

  @override
  Future<NotedLinkResult> open(NotedLink link) async {
    if (KeptPageView.refusesLinks()) return NotedLinkResult.cancelled;
    final from = notebook.currentId;
    if (notebook.folderMoveEnd case final end?) {
      await end;
      if (notebook.currentId != null && notebook.currentId != from) return NotedLinkResult.opened; // another page was opened meanwhile
    }
    switch (link.kind) {
      case NotedLinkKind.page:
        if (_entry(link.id) == null) {
          // Known but out of reach (a binder that is away or locked) is not gone.
          return notebook.knowsPage(link.id) ? NotedLinkResult.pageUnavailable : NotedLinkResult.pageGone;
        }
        return _show(link.id);
      case NotedLinkKind.box:
        // The page the user was on when they clicked: if another opens while the
        // other pages are read, this click opens nothing (known limit: the read
        // itself is not cancelled).
        final startedOn = notebook.currentId;
        final open = notebook.current?.page;
        String? pageId = open != null && open.node(link.id) is BoxRecord ? open.id : null;
        var unread = false;
        if (pageId == null) {
          for (final entry in notebook.searchScope().pages) {
            if (entry.id == notebook.currentId) continue;
            final page = await _pageOf(entry);
            if (page == null) unread = true;
            if (page?.node(link.id) is BoxRecord) {
              pageId = entry.id;
              break;
            }
          }
        }
        if (notebook.currentId != startedOn) return NotedLinkResult.opened;
        // The box may be on a page that couldn't be read: it isn't called gone.
        if (pageId == null) return unread ? NotedLinkResult.pageUnavailable : NotedLinkResult.boxGone;
        final result = await _show(pageId);
        if (result == NotedLinkResult.opened && notebook.currentId == pageId) {
          reveals.value = BoxRevealRequest(pageId: pageId, boxId: link.id);
        }
        return result;
    }
  }

  // What is said, whatever the reason, when a pin's page doesn't open: the
  // plan's or map's own notice, which must not tell the reasons apart (0253)
  // and is gone with its page. A pin opens only from its plan or map in Focus
  // view.
  static const String _plainNotice = "This page isn't available.";

  // Opens [pageId]. If it doesn't open, [onProblem] is told why (the notebook's
  // message) and the answer is `opened`: there is nothing more to say.
  Future<NotedLinkResult> _show(String pageId) async {
    beforeOpen?.call();
    final before = notebook.current;
    final shown = before?.focusViewId;
    final box = shown == null ? null : before!.page.node(shown);
    final isPin = box is BoxRecord && (box.typeId == PlanCodec.id || box.typeId == MapCodec.id);
    try {
      await notebook.open(pageId);
    } on NotebookException catch (e) {
      // The plan or map is still there to say it.
      if (isPin && identical(notebook.current, before)) return NotedLinkResult.pageUnavailable;
      onProblem?.call(isPin ? _plainNotice : e.message);
      return NotedLinkResult.opened;
    }
    final stayed = before != null && identical(notebook.current, before) && notebook.currentId != pageId;
    return stayed ? NotedLinkResult.cancelled : NotedLinkResult.opened;
  }

  @override
  Future<List<LinkablePage>> pages() async {
    final reachable = {for (final p in notebook.searchScope().pages) p.id};
    final out = <LinkablePage>[];
    void walk(PageTree tree) {
      void visit(PageMeta p) {
        if (reachable.contains(p.id)) out.add(LinkablePage(p.id, notebook.pagePath(p.id)));
        for (final c in tree.childrenOf(p.id)) {
          visit(c);
        }
      }

      for (final r in tree.roots) {
        visit(r);
      }
    }

    walk(notebook.tree);
    for (final b in notebook.binders) {
      walk(b.tree);
    }
    return out;
  }

  @override
  Future<List<LinkableBox>> boxesOn(String pageId) async {
    final entry = _entry(pageId);
    final page = entry == null ? null : await _pageOf(entry);
    if (page == null) return const [];
    return [
      for (final n in page.nodes)
        if (n is BoxRecord) LinkableBox(n.id, boxLinkLabel(n)),
    ];
  }
}

/// What a box is called in the box picker: its first line of text, cut to 60
/// characters, else its type. An encrypted box is only ever its type (its
/// snapshot is a fixed label, and its content is never read here).
String boxLinkLabel(BoxRecord box) {
  final typeName = boxTypeSingularName(box.typeId) ?? 'Box';
  if (isEncryptedBox(box)) return typeName;
  for (final line in box.snapshotText.split(RegExp(r'[\r\n  ]'))) {
    final t = line.replaceAll(RegExp(r'[\x00-\x1f\x7f-\x9f]+'), ' ').trim();
    if (t.isEmpty) continue;
    final runes = t.runes.toList();
    return runes.length <= 60 ? t : '${String.fromCharCodes(runes.take(59))}…';
  }
  return typeName;
}
