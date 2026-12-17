// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_core/noted_core.dart';

import 'notebook.dart';
import 'steward_settings_section.dart' show StewardEntryBody, StewardEntryCard;

// The Inbox page of a binder (design 2026-12-16-01-t4-binder-inbox, part 2): the
// entries of `Inbox.md` newest first with File to page… and Dismiss, the
// steward inbox box's entries as before, and below them the copies with Delete,
// the "not identified" rows, the problems and the offers to create or adopt the
// file. Entries are data: their text is shown by the note box's read-only view
// (no HTML, no image, links per 0134 and 0135), never run.

/// What the Inbox row of a binder says.
String inboxRowLabel(int count) => count > 0 ? 'Inbox ($count)' : 'Inbox';

/// Opens the Inbox page of binder [binderPath].
Future<void> showInboxPage(BuildContext context, Notebook notebook, String binderPath) => showDialog<void>(
  context: context,
  builder: (context) => Dialog(
    insetPadding: const EdgeInsets.all(24),
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 720, maxHeight: 720),
      child: InboxPage(key: ValueKey('inbox-page-$binderPath'), notebook: notebook, binderPath: binderPath),
    ),
  ),
);

/// The Inbox page's content.
class InboxPage extends StatefulWidget {
  const InboxPage({super.key, required this.notebook, required this.binderPath});

  final Notebook notebook;
  final String binderPath;

  @override
  State<InboxPage> createState() => _InboxPageState();
}

class _InboxPageState extends State<InboxPage> {
  String? _error;
  bool _busy = false;

  Notebook get _nb => widget.notebook;

  @override
  void initState() {
    super.initState();
    _run(() async {
      await _nb.refreshInbox(widget.binderPath);
    }, quiet: true);
  }

  Future<void> _run(Future<void> Function() job, {bool quiet = false}) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      if (!quiet) _error = null;
    });
    try {
      await job();
      await _nb.refreshInbox(widget.binderPath, pass: false);
    } on NotebookException catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<String?> _pickPage(BuildContext context) async {
    final s = _nb.binders.where((b) => b.path == widget.binderPath).firstOrNull;
    if (s == null) return null;
    final rows = <(PageMeta, int)>[];
    void walk(PageMeta p, int depth) {
      rows.add((p, depth));
      for (final c in s.tree.childrenOf(p.id)) {
        walk(c, depth + 1);
      }
    }

    for (final r in s.tree.roots) {
      walk(r, 0);
    }
    final ok = [
      for (final r in rows)
        if (!_nb.isReadOnlyPage(r.$1.id) && _nb.boxTypeAvailabilityFor(r.$1.id, 'noted.note').allowed) r,
    ];
    return showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('File to page'),
        children: [
          if (ok.isEmpty) const Padding(padding: EdgeInsets.all(16), child: Text('No page here allows note boxes.')),
          for (final r in ok)
            SimpleDialogOption(
              key: ValueKey('inbox-page-pick-${r.$1.id}'),
              onPressed: () => Navigator.pop(context, r.$1.id),
              child: Padding(
                padding: EdgeInsets.only(left: 16.0 * r.$2),
                child: Text(_nb.pageTitleOf(r.$1.id) ?? 'Untitled page', maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
            ),
          Align(
            alignment: Alignment.centerRight,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: TextButton(key: const ValueKey('inbox-page-pick-cancel'), onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
            ),
          ),
        ],
      ),
    );
  }

  String _when(DateTime? t) {
    if (t == null) return '';
    String two(int n) => n.toString().padLeft(2, '0');
    final l = t.toLocal();
    return '${l.year}-${two(l.month)}-${two(l.day)} ${two(l.hour)}:${two(l.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _nb,
      builder: (context, _) {
        final data = _nb.inboxData(widget.binderPath);
        final text = Theme.of(context).textTheme;
        final scheme = Theme.of(context).colorScheme;
        final muted = text.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
        final warn = text.bodySmall?.copyWith(color: scheme.error);
        final children = <Widget>[];
        if (data == null) {
          children.add(const Padding(padding: EdgeInsets.all(16), child: Text('Reading the inbox…')));
        } else if (data.busy != null) {
          children.add(Padding(padding: const EdgeInsets.all(16), child: Text(data.busy!, key: const ValueKey('inbox-busy'), style: warn)));
        } else {
          children.addAll(_inboxMd(context, data, muted, warn));
          children.addAll(_stewardSection(context));
          children.addAll(_files(context, data, muted, warn));
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      inboxRowLabel(_nb.inboxCount(widget.binderPath)),
                      key: const ValueKey('inbox-title'),
                      style: text.titleMedium,
                    ),
                  ),
                  IconButton(
                    key: const ValueKey('inbox-close'),
                    tooltip: 'Close',
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(_error!, key: const ValueKey('inbox-error'), style: warn),
              ),
            Flexible(
              child: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 16), shrinkWrap: true, children: children),
            ),
          ],
        );
      },
    );
  }

  List<Widget> _inboxMd(BuildContext context, InboxPageData data, TextStyle? muted, TextStyle? warn) {
    final out = <Widget>[];
    if (data.headerless) {
      out.addAll([
        Text("Inbox.md isn't a Noted inbox: it has no header line.", style: warn),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            key: const ValueKey('inbox-adopt'),
            onPressed: _busy ? null : () => _run(() => _nb.inboxAdopt(widget.binderPath)),
            child: const Text('Use Inbox.md as the inbox'),
          ),
        ),
      ]);
      return out;
    }
    if (!data.exists) {
      out.addAll([
        Text('This binder has no Inbox.md.', key: const ValueKey('inbox-none'), style: muted),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            key: const ValueKey('inbox-create'),
            onPressed: _busy ? null : () => _run(() => _nb.inboxCreateFile(widget.binderPath)),
            child: const Text('Create Inbox.md'),
          ),
        ),
      ]);
      return out;
    }
    if (data.newerFormat) out.add(Text('Inbox.md is from a newer Noted. Update Noted.', style: warn));
    if (data.full) out.add(Text(inboxFullText, style: warn));
    if (data.items.isEmpty && data.problems.isEmpty) {
      out.add(Text('Nothing waiting.', key: const ValueKey('inbox-empty'), style: muted));
    }
    for (final i in data.items) {
      out.add(_item(context, i, data, muted, warn));
    }
    return out;
  }

  Widget _item(BuildContext context, InboxItem i, InboxPageData data, TextStyle? muted, TextStyle? warn) {
    final text = Theme.of(context).textTheme;
    final handled = i.status != 'open';
    return Card(
      key: ValueKey('inbox-entry-${i.id}'),
      margin: const EdgeInsets.only(top: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // The label is as claimed, shown as text.
            Text(
              [if (i.entry.writer != null) i.entry.writer!, _when(i.entry.time)].where((s) => s.isNotEmpty).join(' · '),
              key: ValueKey('inbox-entry-${i.id}-who'),
              style: text.labelMedium,
            ),
            const SizedBox(height: 4),
            // An oversized or malformed entry is plain text, as written (never rendered).
            if (i.entry.plain)
              SelectableText(i.entry.body, key: ValueKey('inbox-entry-${i.id}-body'), style: text.bodyMedium)
            else
              StewardEntryBody(key: ValueKey('inbox-entry-${i.id}-body'), text: inboxBodyWithoutImages(i.entry.body), bodyId: i.id),
            const SizedBox(height: 4),
            if (handled) Text(i.status == 'filed' ? 'Filed' : 'Dismissed', key: ValueKey('inbox-entry-${i.id}-status'), style: muted),
            if (i.boxGone) Text('Its filed box is gone', key: ValueKey('inbox-entry-${i.id}-gone'), style: warn),
            if (handled && i.unfiled > 0) Text(i.unfiled == 1 ? '1 more occurrence' : '${i.unfiled} more occurrences', style: muted),
            if (i.filing) Text('Filing…', style: muted),
            if (!handled || i.unfiled > 0)
              Wrap(
                spacing: 8,
                children: [
                  TextButton(
                    key: ValueKey('inbox-file-${i.id}'),
                    onPressed: _busy || !data.writable
                        ? null
                        : () async {
                            final page = await _pickPage(context);
                            if (page == null) return;
                            await _run(() => _nb.inboxFileToPage(widget.binderPath, i.hash, page));
                          },
                    child: const Text('File to page…'),
                  ),
                  TextButton(
                    key: ValueKey('inbox-dismiss-${i.id}'),
                    onPressed: _busy || !data.writable ? null : () => _run(() => _nb.inboxDismiss(widget.binderPath, i.hash)),
                    child: const Text('Dismiss'),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  // The steward inbox box's entries, as in Binder settings.
  List<Widget> _stewardSection(BuildContext context) {
    final view = _nb.stewardViewOf(widget.binderPath);
    final inbox = view?.inbox;
    if (inbox == null) return const [];
    final open = [
      for (final x in inbox.data.entries)
        if (x.status == 'open') x,
    ];
    if (open.isEmpty) return const [];
    return [
      const SizedBox(height: 16),
      Text('Steward inbox', key: const ValueKey('inbox-steward'), style: Theme.of(context).textTheme.labelMedium),
      for (final x in open)
        StewardEntryCard(
          key: ValueKey('steward-entry-${x.id}'),
          entry: x,
          notebook: _nb,
          binderPath: widget.binderPath,
          readOnly: false,
          run: (job) => _run(job),
        ),
    ];
  }

  List<Widget> _files(BuildContext context, InboxPageData data, TextStyle? muted, TextStyle? warn) {
    final out = <Widget>[];
    if (data.files.isNotEmpty) {
      out.addAll([const SizedBox(height: 16), Text('Copies', style: Theme.of(context).textTheme.labelMedium)]);
    }
    for (final f in data.files) {
      out.add(
        Row(
          key: ValueKey('inbox-file-${f.name}'),
          children: [
            Expanded(
              child: Text(
                [f.name, if (f.leftBySync) 'Left here by sync from another folder', if (f.problem != null) f.problem!, if (!f.identified) 'not identified'].join(' · '),
                style: f.problem != null ? warn : muted,
              ),
            ),
            if (!f.leftBySync)
            TextButton(
              key: ValueKey('inbox-delete-${f.name}'),
              onPressed: _busy || !data.writable ? null : () => _run(() => _nb.inboxDeleteCopy(widget.binderPath, f.name)),
              child: const Text('Delete'),
            ),
          ],
        ),
      );
    }
    for (final p in data.problems) {
      out.add(Text(p, key: ValueKey('inbox-problem-$p'), style: warn));
    }
    return out;
  }
}
