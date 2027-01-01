// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart' show notedPageLink;

import '../../model_model.dart';
import 'model_control.dart';
import 'model_controls.dart';
import 'model_words_ui.dart';

/// The panel's source link: a web address or a page, added, changed, removed
/// and opened. It needs no model, so it works when the file can't be shown.
class ModelLinkSection extends StatefulWidget {
  const ModelLinkSection({super.key, required this.control});

  final ModelControl control;

  @override
  State<ModelLinkSection> createState() => _ModelLinkSectionState();
}

class _ModelLinkSectionState extends State<ModelLinkSection> {
  late final TextEditingController _text = TextEditingController(text: widget.control.linkDraft);
  late bool _isChanging = widget.control.linkDraft != null;
  // What the open field was last filled for (ModelControl.linkWas).
  late String? _filledFor = widget.control.linkWas;
  String? _error;
  final FocusNode _field = FocusNode();

  /// Where the focus was before the field opened.
  FocusNode? _before;

  /// The linked page's title, as the link host last gave it; on screen only.
  String? _titleOf;
  String? _title;
  bool _isAsking = false;

  ModelControl get control => widget.control;

  // Asked at every build, so that a rename shows at the next one.
  Future<void> _askTitle(String pageId) async {
    final host = notedLinkHost;
    if (_isAsking) return;
    _isAsking = true;
    String? title;
    try {
      final pages = await host?.pages() ?? const <LinkablePage>[];
      title = pages.where((page) => page.id == pageId).firstOrNull?.title;
    } on Object catch (e) {
      debugPrint('Noted: asking for a linked page failed: ${e.runtimeType}');
    }
    _isAsking = false;
    if (!mounted || _titleOf == pageId && _title == title) return;
    setState(() {
      _titleOf = pageId;
      _title = title;
    });
  }

  String _pageWords(String pageId) {
    _askTitle(pageId);
    final title = _titleOf == pageId ? shownName(_title ?? '') : '';
    return title.isEmpty ? ModelText.pageLink : title;
  }

  void _typed(String text) {
    if (_error != null) setState(() => _error = null);
    control.draftLink(text);
  }

  void _submit() {
    final typed = _text.text.trim();
    if (typed.isNotEmpty && typed != control.linkWas && ModelLink.tryParse(typed) == null) {
      setState(() => _error = ModelText.badLink);
      return;
    }
    // A page's address isn't shown, so an empty field may be an untouched one.
    final was = control.linkWas ?? '';
    final isUntouched = typed.isEmpty && control.linkDraft == null && _shownOf(was) != was;
    if (!isUntouched) control.saveLink(typed);
    _close();
  }

  void _close() {
    control.dropLink();
    setState(_clear);
    final before = _before;
    _before = null;
    if (before != null && before.context != null) {
      before.requestFocus();
    } else {
      _field.unfocus();
    }
  }

  void _clear() {
    _isChanging = false;
    _error = null;
    _text.clear();
  }

  // A page's address isn't shown.
  static String _shownOf(String stored) => ModelLink.tryParse(stored)?.pageId == null ? stored : '';

  // The control closed the field, or what nothing was typed over was replaced
  // by this box's own edit.
  @override
  void didUpdateWidget(ModelLinkSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_isChanging || control.linkDraft != null || control.linkWas == _filledFor) return;
    final was = _filledFor = control.linkWas;
    if (was == null) return _clear();
    if ((ModelLink.tryParse(_text.text)?.href ?? _text.text) != was) _text.text = _shownOf(was);
  }

  void _change() {
    _before = FocusManager.instance.primaryFocus;
    control.openLink();
    setState(() {
      _isChanging = true;
      _filledFor = control.linkWas;
      _text.text = _shownOf(control.data.linkText);
    });
    // The view holds the focus, so `autofocus` alone doesn't take it.
    _field.requestFocus();
  }

  Future<void> _pick() async {
    final control = this.control, pick = control.module.pickPage, host = notedLinkHost;
    if (pick == null || host == null) return;
    control.holdLink(this);
    final LinkablePage? page;
    try {
      page = await pick(context, host);
    } finally {
      control.releaseLink(this);
    }
    if (page == null || !mounted) return;
    control.saveLink(notedPageLink(page.id));
    _close();
  }

  Future<void> _open(ModelLink link) async {
    final open = control.module.openLink, canvas = control.canvas;
    if (open == null) return;
    // A page on this one is under Focus view.
    if (link.pageId != null && link.pageId == canvas?.page.id) canvas!.leaveFocusView();
    await open(link.href, context: context);
  }

  @override
  void dispose() {
    control.releaseLink(this);
    control.leaveLink();
    _text.dispose();
    _field.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), text = NotedTypography.of(context);
    final data = control.data, link = data.link, stored = data.linkText;
    final canEdit = control.canEdit;
    final typing = canEdit && _isChanging;
    if (stored.isEmpty && !canEdit) return const SizedBox.shrink();
    Widget button(String words, VoidCallback onPressed) =>
        ModelTextButton(label: words, isOutlined: true, onPressed: onPressed);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.only(top: metrics.space3, bottom: metrics.space1),
          child: Semantics(header: true, child: Text(ModelText.link, style: text.label)),
        ),
        if (stored.isNotEmpty && !_isChanging)
          Text(
            // A page's id says nothing; what is no link is shown as it is.
            link == null
                ? shownName(stored)
                : link.pageId != null
                ? _pageWords(link.pageId!)
                : link.label,
            style: text.body,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
        if (stored.isNotEmpty && link == null && !_isChanging) Text(ModelText.notOpened, style: text.small),
        if (typing)
          Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onKeyEvent: (node, event) {
              if (event.logicalKey != LogicalKeyboardKey.escape || !_isChanging) return KeyEventResult.ignored;
              if (event is KeyDownEvent) _close();
              return KeyEventResult.handled;
            },
            child: TextField(
              controller: _text,
              focusNode: _field,
              autofocus: true,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: ModelText.address,
                errorText: _error,
                errorMaxLines: 3,
                isDense: true,
              ),
              onChanged: _typed,
              onSubmitted: (_) => _submit(),
            ),
          ),
        Wrap(
          spacing: metrics.space1,
          runSpacing: metrics.space1,
          children: [
            if (link != null && !_isChanging && control.module.openLink != null)
              button(ModelText.openLabel, () => _open(link)),
            if (canEdit && stored.isEmpty && !_isChanging) button(ModelText.addLink, _change),
            if (typing) button(ModelText.saveLink, _submit),
            if (typing && control.module.pickPage != null && notedLinkHost != null) button(ModelText.choosePage, _pick),
            if (canEdit && stored.isNotEmpty && !_isChanging) button(ModelText.changeLink, _change),
            if (canEdit && stored.isNotEmpty && !_isChanging) button(ModelText.removeLink, () => control.setLink('')),
            if (_isChanging) button('Cancel', _close),
          ],
        ),
      ],
    );
  }
}
