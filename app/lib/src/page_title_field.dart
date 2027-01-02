// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart' show CanvasController;
import 'package:noted_core/noted_core.dart';

import 'notebook.dart';

/// A matched range of a page's title to mark in the title field, after a
/// title result of the search was opened. Decoration only: it is painted
/// over the text and never selects, focuses or edits it.
@immutable
class TitleHighlight {
  const TitleHighlight({
    required this.pageId,
    required this.title,
    required this.ranges,
  });

  final String pageId;

  /// The title the ranges are in. The highlight shows only while the field
  /// still holds exactly this text.
  final String title;
  final List<SearchRange> ranges;
}

class _HighlightingController extends TextEditingController {
  _HighlightingController({super.text});

  TitleHighlight? highlight;
  Color? background;
  Color? foreground;

  void repaint() => notifyListeners();

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final h = highlight;
    if (h == null || h.title != text || value.composing.isValid) {
      return super.buildTextSpan(
        context: context,
        style: style,
        withComposing: withComposing,
      );
    }
    final spans = <TextSpan>[];
    var at = 0;
    for (final r in h.ranges) {
      if (r.start < at || r.end > text.length) continue;
      if (r.start > at) spans.add(TextSpan(text: text.substring(at, r.start)));
      spans.add(
        TextSpan(
          text: text.substring(r.start, r.end),
          style: TextStyle(backgroundColor: background, color: foreground),
        ),
      );
      at = r.end;
    }
    if (at < text.length) spans.add(TextSpan(text: text.substring(at)));
    return TextSpan(style: style, children: spans);
  }
}

/// The title above a page's canvas, edited in place. Enter or leaving the
/// field renames the page; an empty title is put back to the old one.
///
/// A page just created asks for the caret here ([Notebook.requestTitleFocus]),
/// with the whole title selected so typing replaces "Untitled page".
class PageTitleField extends StatefulWidget {
  const PageTitleField({
    super.key,
    required this.notebook,
    required this.pageId,
    this.highlight,
    this.onNamed,
  });

  final Notebook notebook;
  final String pageId;

  /// Enter was pressed in the title.
  final VoidCallback? onNamed;

  /// The range of the title to mark, if it is for this page. Cleared when
  /// the title is edited and when the field goes away.
  final ValueNotifier<TitleHighlight?>? highlight;

  @override
  State<PageTitleField> createState() => _PageTitleFieldState();
}

class _PageTitleFieldState extends State<PageTitleField> {
  late final _HighlightingController _text;
  final FocusNode _focus = FocusNode();

  // The title as last shown or saved, to tell whether the text was changed.
  String _known = '';

  // The binder whose folder was away while the field had the focus, or null: what is typed then
  // never goes over a newer title (see [Notebook.holdTitle]).
  String? _awayIn;

  Notebook get _nb => widget.notebook;

  // A title kept while the page's folder is away is shown as its own.
  String get _title => _nb.heldTitleOf(widget.pageId) ?? _nb.current?.page.meta.title ?? '';

  // What was typed. Null when the text is as it was last shown or saved, so a
  // title only looked at never undoes a rename made elsewhere, and when it is
  // empty, which is no title.
  String? get _typed {
    final t = _text.text.trim();
    return t.isEmpty || t == _known.trim() ? null : t;
  }

  // The canvas that was told of the title being typed (see [_holdDraft]).
  CanvasController? _draftIn;

  @override
  void initState() {
    super.initState();
    _known = _title;
    _text = _HighlightingController(text: _title);
    _text.addListener(_textChanged);
    widget.highlight?.addListener(_highlightChanged);
    _highlightChanged();
    _focus.addListener(_onFocus);
    _nb.addListener(_sync);
    _nb.registerTitleTyping(widget.pageId, _typing, _commit, put: _commitTyped);
    WidgetsBinding.instance.addPostFrameCallback((_) => _takeFocusIfAsked());
  }

  @override
  void dispose() {
    // Leaving the page keeps what was typed, as the cover does.
    final typed = _typed;
    final (nb, id) = (_nb, widget.pageId);
    final was = _known;
    if (typed != null && !nb.holdTitle(id, typed, was, awayIn: _awayIn) && nb.readOnlyReason == null) {
      Future.microtask(() async {
        try {
          await nb.rename(id, typed);
          nb.titleTaken(id, typed);
        } on Object {
          nb.holdTitle(id, typed, was); // its folder went meanwhile
        }
      });
    }
    _nb.removeListener(_sync);
    _nb.unregisterTitleTyping(_typing);
    _draftIn?.removeEditorCommit(_takeDraft);
    widget.highlight?.removeListener(_highlightChanged);
    final h = widget.highlight;
    if (h != null && h.value?.pageId == widget.pageId) {
      // Opening another page drops the mark.
      Future.microtask(() {
        if (h.value?.pageId == id) h.value = null;
      });
    }
    _focus.removeListener(_onFocus);
    _focus.dispose();
    _text.dispose();
    super.dispose();
  }

  void _highlightChanged() {
    final h = widget.highlight?.value;
    final mine = h != null && h.pageId == widget.pageId ? h : null;
    if (!identical(_text.highlight, mine)) {
      _text.highlight = mine;
      // Repaint with (or without) the mark; the text itself is unchanged.
      _text.repaint();
    }
  }

  // Whether the field holds a title the page doesn't have yet.
  bool _typing() => _typed != null;

  // Any edit of the title drops the mark.
  void _textChanged() {
    if (_focus.hasFocus) _awayIn ??= _nb.titleAwayIn(widget.pageId);
    final h = _text.highlight;
    if (h != null && h.title != _text.text) {
      widget.highlight?.value = null;
    }
    _holdDraft();
    if (_typed == null) _nb.keepTitleDraft(widget.pageId, null, _known);
    _showWaits();
    _nb.pageDraftChanged();
  }

  // Whether the title shown waits for the page's folder, or for a page that can be written.
  bool _waits = false;

  void _showWaits() {
    final waits = _nb.heldTitleOf(widget.pageId) != null || (_typed != null && _nb.titleAwayIn(widget.pageId) != null);
    if (waits != _waits && mounted) setState(() => _waits = waits);
  }

  // While a title typed is not the page's, the page takes it in before it is
  // saved and left without the focus moving (closing the window, its folder
  // going away), as it does the draft of a box's editor.
  void _holdDraft() {
    final c = _nb.current;
    final typing = _focus.hasFocus && c?.page.id == widget.pageId && _typed != null && _typed != _title;
    final to = typing ? c : null;
    if (identical(to, _draftIn)) return;
    _draftIn?.removeEditorCommit(_takeDraft);
    _draftIn = to;
    to?.addEditorCommit(_takeDraft);
  }

  // The draft as the canvas takes it. A title whose page's folder is away stays
  // in the field, where it is kept as [Notebook.holdTitle] says: put in the page
  // it could go over a newer one. It is saved on this device meanwhile.
  void _takeDraft() {
    _nb.titleFolderGone(widget.pageId) ? _nb.keepTitleDraft(widget.pageId, _typed, _known) : _commit();
  }

  // The page was renamed elsewhere (the sidebar): show it, unless the title
  // is being typed.
  void _sync() {
    if (_focus.hasFocus) _awayIn ??= _nb.titleAwayIn(widget.pageId);
    if (!_focus.hasFocus && _text.text != _title) _show();
    _holdDraft();
    _showWaits();
    _takeFocusIfAsked();
  }

  void _show() {
    _known = _title;
    _text.text = _title;
  }

  void _takeFocusIfAsked() {
    if (!mounted || !_nb.takeTitleFocus(widget.pageId)) return;
    _focus.requestFocus();
    _text.selection = TextSelection(baseOffset: 0, extentOffset: _text.text.length);
  }

  void _onFocus() {
    if (_focus.hasFocus) {
      _awayIn = _nb.titleAwayIn(widget.pageId);
    } else {
      _commit();
    }
    _holdDraft();
  }

  // For an export of the page: the title is set now, and the field stays open.
  // An empty one is no title yet. False when the page didn't take it, as while its
  // folder is away: there it waits as [Notebook.holdTitle] says.
  bool _commitTyped() {
    if (_nb.heldTitleOf(widget.pageId) != null) return false;
    final t = _typed;
    // Not typed: the page may have been renamed elsewhere since.
    if (t == null || t == _title) return true;
    if (_awayIn != null || _nb.titleFolderGone(widget.pageId)) return false;
    if (_nb.readOnlyReason != null || _nb.currentId != widget.pageId) return false;
    // The open page has it before the first wait.
    _nb.rename(widget.pageId, t).ignore();
    if (_title != t) return false;
    _known = t;
    _holdDraft();
    return true;
  }

  Future<void> _commit() async {
    final awayIn = _awayIn;
    if (!_focus.hasFocus) _awayIn = null;
    final t = _typed;
    if (t == null) {
      if (_text.text != _title) _show(); // nothing was typed: the newer title is shown
      return;
    }
    final (nb, id, was) = (_nb, widget.pageId, _known);
    _known = t;
    _holdDraft(); // taken: no draft any more
    if (t == _title) {
      nb.titleTaken(id, t);
      return;
    }
    // Held, it isn't only in the field any more.
    bool held({String? awayIn}) {
      if (!nb.holdTitle(id, t, was, awayIn: awayIn)) return false;
      nb.pageDraftChanged();
      if (mounted) _showWaits();
      return true;
    }

    if (awayIn != null && held(awayIn: awayIn)) return;
    try {
      await nb.rename(id, t);
      nb.titleTaken(id, t);
    } on NotebookException {
      if (!held() && mounted) _show();
    }
  }

  // Esc while the page's folder is away: the page keeps the title it has.
  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent || e.logicalKey != LogicalKeyboardKey.escape || !_nb.titleWaits(widget.pageId)) return KeyEventResult.ignored;
    _nb.dropHeldTitle(widget.pageId);
    _text.text = _known = _title;
    _focus.unfocus();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    _text
      ..background = scheme.tertiaryContainer
      ..foreground = scheme.onTertiaryContainer;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onKey,
      child: TextField(
        key: const ValueKey('page-title-field'),
        controller: _text,
        focusNode: _focus,
        readOnly: _nb.readOnlyReason != null,
        style: Theme.of(context).textTheme.headlineSmall,
        maxLines: 1,
        decoration: InputDecoration(
          isCollapsed: true,
          border: InputBorder.none,
          hintText: 'Untitled page',
          helperText: _waits ? 'Waits until the page can be saved' : null,
        ),
        onSubmitted: (_) {
          _commit();
          _focus.unfocus();
          widget.onNamed?.call();
        },
      ),
    );
  }
}
