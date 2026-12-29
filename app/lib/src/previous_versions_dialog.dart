// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_box_steward/noted_box_steward.dart' show StewardReplaceChoice;
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart' show noteToMarkdown;

import 'notebook.dart';
import 'steward_history.dart';

/// Where the dialog opens: the window's navigator, set by the app at start.
BuildContext? Function()? previousVersionsContextOf;

/// *Previous versions* of box [boxId] on the open page of [notebook].
Future<void> showPreviousVersionsDialog(Notebook notebook, String boxId) async {
  final context = previousVersionsContextOf?.call();
  if (context == null || !context.mounted) return;
  // The page the box was chosen on: a box of the same id on another page is not it.
  final page = notebook.current;
  final entries = await notebook.previousVersions(boxId);
  if (!context.mounted || page == null || !identical(notebook.current, page)) return;
  await showDialog<void>(
    context: context,
    builder: (_) => PreviousVersionsDialog(notebook: notebook, page: page, boxId: boxId, entries: entries),
  );
}

/// The choices about stewards replacing text in a box, one row each, for the
/// toolbar's one button; the chosen one is made.
Future<void> showReplaceChoicesDialog(List<StewardReplaceChoice> choices) async {
  final context = previousVersionsContextOf?.call();
  if (context == null || !context.mounted) return;
  final chosen = await showDialog<StewardReplaceChoice>(
    context: context,
    builder: (context) => SimpleDialog(
      title: const Text('Replacing text I wrote'),
      children: [
        for (final r in choices) SimpleDialogOption(onPressed: () => Navigator.of(context).pop(r), child: Text(r.label)),
        SimpleDialogOption(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
      ],
    ),
  );
  await chosen?.run();
}

/// The earlier texts of one box: a list, the chosen one read-only, and Restore.
class PreviousVersionsDialog extends StatefulWidget {
  const PreviousVersionsDialog({super.key, required this.notebook, required this.page, required this.boxId, required this.entries});

  final Notebook notebook;

  /// The open page the dialog is for; it restores into no other.
  final CanvasController page;
  final String boxId;
  final List<StewardHistoryEntry> entries;

  @override
  State<PreviousVersionsDialog> createState() => _PreviousVersionsDialogState();
}

class _PreviousVersionsDialogState extends State<PreviousVersionsDialog> {
  late List<StewardHistoryEntry> _entries = widget.entries;
  String? _chosen;
  String? _text;
  String? _error;
  bool _busy = false;

  // The low layout's one scroll view, and how far each version was read in it.
  // The furthest, not the last: choosing another means scrolling up to the list.
  final ScrollController _low = ScrollController();
  final Map<String, double> _read = {};

  @override
  void initState() {
    super.initState();
    widget.page.addListener(_boxChanged);
    _low.addListener(() {
      final id = _chosen;
      if (id == null || _text == null) return;
      if (_low.offset > (_read[id] ?? 0)) _read[id] = _low.offset;
    });
    if (_entries.isNotEmpty) _choose(_entries.first.id);
  }

  @override
  void dispose() {
    widget.page.removeListener(_boxChanged);
    _low.dispose();
    super.dispose();
  }

  bool get _here => identical(widget.notebook.current, widget.page);

  // A box that was encrypted or sealed meanwhile shows no earlier text.
  Future<void> _boxChanged() async {
    if (_busy || _entries.isEmpty) return;
    final left = await widget.notebook.previousVersions(widget.boxId);
    if (!mounted) return;
    setState(() {
      if (left.isNotEmpty) return;
      _entries = const [];
      _chosen = null;
      _text = null;
    });
  }

  Future<void> _choose(String id) async {
    _chosen = id;
    _text = null;
    _error = null;
    final document = await widget.notebook.previousVersion(widget.boxId, id);
    if (!mounted || _chosen != id) return;
    setState(() {
      if (document == null) {
        _error = "That version can't be read any more.";
      } else {
        _text = noteToMarkdown({'document': document}).trimRight();
      }
    });
    final place = _read[id];
    if (document == null || place == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _chosen == id && _low.hasClients) _low.jumpTo(place.clamp(0, _low.position.maxScrollExtent));
    });
  }

  Future<void> _restore() async {
    setState(() => _busy = true);
    try {
      if (!_here) throw const NotebookException('The box is no longer on this page.');
      await widget.notebook.restorePreviousVersion(widget.boxId, _chosen!);
      if (mounted) Navigator.of(context).pop();
    } on Object catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = '$e';
        });
      }
    }
  }

  String _when(DateTime at) {
    final l = MaterialLocalizations.of(context);
    final t = at.toLocal();
    return '${l.formatMediumDate(t)}, ${l.formatTimeOfDay(TimeOfDay.fromDateTime(t))}';
  }

  @override
  Widget build(BuildContext context) {
    final m = NotedMetrics.of(context);
    final type = NotedTypography.of(context);
    final scheme = Theme.of(context).colorScheme;
    final refusal = _here ? widget.notebook.restoreRefusal(widget.boxId) : 'The box is no longer on this page.';
    final note = _error ?? refusal;
    final text = _text;
    final rows = [
      for (final (i, e) in _entries.indexed)
        ListTile(
          key: ValueKey('version-${e.id}'),
          dense: true,
          autofocus: i == 0,
          selected: e.id == _chosen,
          leading: SizedBox.square(dimension: m.icon, child: e.id == _chosen ? Icon(Icons.check_rounded, size: m.icon) : null),
          title: Text(_when(e.at)),
          subtitle: Text(e.by.isEmpty ? 'Replaced when you restored a version' : 'Replaced by ${e.by}'),
          onTap: _busy
              ? null
              : () => setState(() {
                  _choose(e.id);
                }),
        ),
    ];
    final intro = Text('Text a steward replaced, kept on this device for 30 days.', style: type.small.copyWith(color: scheme.onSurfaceVariant));
    final shown = text == null ? null : SelectableText(text.isEmpty ? '(empty)' : text, key: const ValueKey('version-text'), style: type.body);
    final last = note == null
        ? null
        : Padding(
            padding: EdgeInsets.only(top: m.space2),
            child: Text(
              note,
              key: const ValueKey('versions-note'),
              style: type.small.copyWith(color: _error == null ? scheme.onSurfaceVariant : scheme.error),
            ),
          );
    final scale = MediaQuery.textScalerOf(context).scale(10) / 10;
    return AlertDialog(
      title: const Text('Previous versions'),
      content: SizedBox(
        width: 520,
        child: Material(
          type: MaterialType.transparency,
          child: LayoutBuilder(
            builder: (context, room) {
              Widget column(List<Widget> children) =>
                  Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: children);
              if (_entries.isEmpty) {
                return SingleChildScrollView(child: column([Text('No earlier text is kept for this box.', style: type.body), ?last]));
              }
              final heading = Text('Replaced text', style: type.bodyStrong);
              // Too low for two panes: one scroll view holds everything.
              if (room.maxHeight < 280 * scale) {
                return SingleChildScrollView(
                  controller: _low,
                  child: column([
                    intro,
                    SizedBox(height: m.space2),
                    Column(key: const ValueKey('versions-list'), children: rows),
                    const Divider(),
                    heading,
                    ?shown,
                    ?last,
                  ]),
                );
              }
              return column([
                intro,
                SizedBox(height: m.space2),
                Flexible(
                  flex: 2,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: 160 * scale),
                    child: ListView(key: const ValueKey('versions-list'), shrinkWrap: true, children: rows),
                  ),
                ),
                const Divider(),
                heading,
                SizedBox(height: m.space1),
                if (shown != null)
                  Flexible(
                    flex: 3,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxHeight: 240 * scale),
                      // Each version keeps its own place.
                      child: SingleChildScrollView(key: PageStorageKey('version-text-$_chosen'), child: shown),
                    ),
                  ),
                ?last,
              ]);
            },
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Close')),
        if (_entries.isNotEmpty && refusal == null)
          FilledButton(key: const ValueKey('versions-restore'), onPressed: text == null || _busy ? null : _restore, child: const Text('Restore')),
      ],
    );
  }
}
