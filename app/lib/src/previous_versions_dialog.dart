// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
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

  @override
  void initState() {
    super.initState();
    widget.page.addListener(_boxChanged);
    if (_entries.isNotEmpty) _choose(_entries.first.id);
  }

  @override
  void dispose() {
    widget.page.removeListener(_boxChanged);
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
    return AlertDialog(
      title: const Text('Previous versions'),
      content: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_entries.isEmpty)
              Text('No earlier text is kept for this box.', style: type.body)
            else ...[
              Text('Text a steward replaced, kept on this device for 30 days.', style: type.small.copyWith(color: scheme.onSurfaceVariant)),
              SizedBox(height: m.space2),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 160),
                child: Material(
                  type: MaterialType.transparency,
                  child: ListView(
                    key: const ValueKey('versions-list'),
                    shrinkWrap: true,
                    children: [
                      for (final e in _entries)
                        ListTile(
                          key: ValueKey('version-${e.id}'),
                          dense: true,
                          selected: e.id == _chosen,
                          title: Text(_when(e.at)),
                          subtitle: Text(e.by.isEmpty ? 'Replaced when you restored a version' : 'Replaced by ${e.by}'),
                          onTap: _busy
                              ? null
                              : () => setState(() {
                                  _choose(e.id);
                                }),
                        ),
                    ],
                  ),
                ),
              ),
              const Divider(),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 240),
                child: SingleChildScrollView(
                  child: SelectableText(text == null ? '' : (text.isEmpty ? '(empty)' : text), key: const ValueKey('version-text'), style: type.body),
                ),
              ),
            ],
            if (note != null)
              Padding(
                padding: EdgeInsets.only(top: m.space2),
                child: Text(
                  note,
                  key: const ValueKey('versions-note'),
                  style: type.small.copyWith(color: _error == null ? scheme.onSurfaceVariant : scheme.error),
                ),
              ),
          ],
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
