// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async' show unawaited;

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart' show NotedMetrics;
import 'package:noted_core/noted_core.dart';

import 'notebook.dart';
import 'steward_settings_section.dart' show StewardEntryBody, StewardEntryCard;

// The Inbox page of a binder (design 2026-12-17-01-t4-inbox-part1): the open
// entries of `Inbox.md` newest first with File to page… and Dismiss, a total of
// what is filed and dismissed, and the steward inbox box's open entries. Entries
// are data: their text is shown by the note box's read-only view (no HTML, no
// image, links per 0134 and 0135), never run.

/// What the Inbox row of a binder says.
String inboxRowLabel(int count) => count > 0 ? 'Inbox ($count)' : 'Inbox';

/// What an entry of `Inbox.md` can be given.
enum InboxEntryAction { fileToPage, dismiss }

/// The actions of an open entry. One place for both kinds of entry's actions: in
/// part 1 it gives File to page… and Dismiss for an `Inbox.md` entry; Route and
/// Defer (task 4) are added here.
List<InboxEntryAction> inboxEntryActions(InboxItem item) => const [
  InboxEntryAction.fileToPage,
  InboxEntryAction.dismiss,
];

/// The total line under the open entries: "n filed · m dismissed", or null when
/// neither is more than zero.
String? inboxTotalText(InboxPageData data) {
  final parts = [
    if (data.filedTotal > 0) '${data.filedTotal} filed',
    if (data.dismissedTotal > 0) '${data.dismissedTotal} dismissed',
  ];
  return parts.isEmpty ? null : parts.join(' · ');
}

/// Under the total, while [Notebook.tidyInbox] is on: where the handled entries go.
const String inboxCleanupText = 'Handled entries leave Inbox.md after 30 days. An entry that is in the file more than once stays.';

/// Opens the Inbox page of binder [binderPath].
Future<void> showInboxPage(
  BuildContext context,
  Notebook notebook,
  String binderPath,
) => showDialog<void>(
  context: context,
  builder: (context) => Dialog(
    insetPadding: const EdgeInsets.all(24),
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 720, maxHeight: 720),
      child: InboxPage(
        key: ValueKey('inbox-page-$binderPath'),
        notebook: notebook,
        binderPath: binderPath,
      ),
    ),
  ),
);

/// The Inbox page's content.
class InboxPage extends StatefulWidget {
  const InboxPage({
    super.key,
    required this.notebook,
    required this.binderPath,
  });

  final Notebook notebook;
  final String binderPath;

  @override
  State<InboxPage> createState() => _InboxPageState();
}

class _InboxPageState extends State<InboxPage> {
  String? _error;
  String? _note;
  bool _busy = false;

  Notebook get _nb => widget.notebook;

  // The binder is followed by its id: a pull-only folder renamed outside Noted is
  // rehomed under a new path, and this page goes on showing it.
  String? _binderId;
  late String _lastPath = widget.binderPath;

  String get _path {
    final id = _binderId;
    if (id != null) {
      final s = _nb.binders.where((b) => b.binder?.id == id).firstOrNull;
      if (s != null) _lastPath = s.path;
    }
    return _lastPath;
  }

  @override
  void initState() {
    super.initState();
    _binderId = widget.notebook.binders.where((b) => b.path == widget.binderPath).firstOrNull?.binder?.id;
    final nb = widget.notebook;
    final path = _path;
    // The steward inbox box's entries are loaded here when nothing has loaded
    // them yet (a binder added after startup), best effort: a binder that can't
    // give one shows the Inbox.md side only.
    _run(() async {
      await nb.refreshInbox(path);
    }, quiet: true);
    _requestSteward(path);
    nb.addListener(_followPath);
  }

  @override
  void dispose() {
    widget.notebook.removeListener(_followPath);
    super.dispose();
  }

  // The path the steward view was last asked for.
  String? _stewardAskedFor;

  // Not part of the page's own job, so the Inbox.md side never waits for it.
  void _requestSteward(String path) {
    _stewardAskedFor = path;
    final seen = _nb.stewardViewOf(path);
    if (seen == null || (_binderId != null && seen.binderId != _binderId)) {
      unawaited(
        _nb
            .stewardView(path, settle: false)
            .then<void>((_) {}, onError: (Object _) {}),
      );
    }
  }

  // A rehome gives the binder a new path, and nothing has read its steward
  // there: asked once per path.
  void _followPath() {
    final path = _path;
    if (path != _stewardAskedFor) _requestSteward(path);
  }

  Future<void> _run(Future<void> Function() job, {bool quiet = false}) async {
    if (_busy) return;
    // Everything after an await uses these, never the State (it may be gone).
    final nb = widget.notebook;
    final path = _path;
    setState(() {
      _busy = true;
      if (!quiet) {
        _error = null;
        _note = null;
      }
    });
    try {
      await job();
      // Each action ends with its own refresh inside the job: one per completed
      // action. A refusal ends without one, so it is read in the catch.
    } on NotebookException catch (e) {
      if (mounted) setState(() => _error = e.message);
      await nb.refreshInbox(path);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _runCard(Future<void> Function() job) async {
    try {
      await job();
    } on NotebookException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  // Whether binder settings would show this binder read-only (the value the
  // steward list gets there too).
  bool get _readOnly {
    final s = _nb.binders.where((b) => b.path == _path).firstOrNull;
    return s == null || !s.available || _nb.isPullOnlyLocation(s.path);
  }

  Future<String?> _pickPage(BuildContext context) async {
    final s = _nb.binders.where((b) => b.path == _path).firstOrNull;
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
        if (!_nb.isReadOnlyPage(r.$1.id) &&
            _nb.boxTypeAvailabilityFor(r.$1.id, 'noted.note').allowed)
          r,
    ];
    return showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('File to page'),
        children: [
          if (ok.isEmpty)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('No page here allows note boxes.'),
            ),
          for (final r in ok)
            SimpleDialogOption(
              key: ValueKey('inbox-page-pick-${r.$1.id}'),
              onPressed: () => Navigator.pop(context, r.$1.id),
              child: Padding(
                padding: EdgeInsets.only(left: 16.0 * r.$2),
                child: Text(
                  _nb.pageTitleOf(r.$1.id) ?? 'Untitled page',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          Align(
            alignment: Alignment.centerRight,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: TextButton(
                key: const ValueKey('inbox-page-pick-cancel'),
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancel'),
              ),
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
        final data = _nb.inboxData(_path);
        final text = Theme.of(context).textTheme;
        final scheme = Theme.of(context).colorScheme;
        final muted = text.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
        final warn = text.bodySmall?.copyWith(color: scheme.error);
        final children = <Widget>[];
        if (data == null) {
          children.add(
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('Reading the inbox…'),
            ),
          );
        } else if (data.busy != null) {
          children.add(
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                data.busy!,
                key: const ValueKey('inbox-busy'),
                style: warn,
              ),
            ),
          );
        } else {
          children.addAll(_inboxMd(context, data, muted, warn));
        }
        children.addAll(_stewardSection(context));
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
                      inboxRowLabel(_nb.inboxCount(_path)),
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
                child: Text(
                  _error!,
                  key: const ValueKey('inbox-error'),
                  style: warn,
                ),
              ),
            if (_note != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(
                  _note!,
                  key: const ValueKey('inbox-note'),
                  style: muted,
                ),
              ),
            Flexible(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                shrinkWrap: true,
                children: children,
              ),
            ),
          ],
        );
      },
    );
  }

  List<Widget> _inboxMd(
    BuildContext context,
    InboxPageData data,
    TextStyle? muted,
    TextStyle? warn,
  ) {
    final out = <Widget>[];
    if (data.notice != null) {
      out.add(
        Text(data.notice!, key: const ValueKey('inbox-notice'), style: muted),
      );
      if (data.canAdopt) {
        out.add(
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              key: const ValueKey('inbox-adopt'),
              onPressed: _busy
                  ? null
                  : () => _run(() => _nb.inboxAdopt(_path)),
              child: const Text('Use Inbox.md as the inbox'),
            ),
          ),
        );
      }
      if (data.canCreate) {
        out.add(
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              key: const ValueKey('inbox-create'),
              onPressed: _busy
                  ? null
                  : () => _run(() => _nb.inboxCreateFile(_path)),
              child: const Text('Create Inbox.md'),
            ),
          ),
        );
      }
    }
    if (data.refusal != null) {
      out.add(
        Text(data.refusal!, key: const ValueKey('inbox-refusal'), style: warn),
      );
    }
    if (data.newerFormat && data.refusal == null) {
      out.add(
        Text(
          'Inbox.md is from a newer Noted. Update Noted.',
          key: const ValueKey('inbox-newer'),
          style: warn,
        ),
      );
    }
    if (data.notice == null && data.items.isEmpty) {
      out.add(
        Text(
          'Nothing waiting.',
          key: const ValueKey('inbox-empty'),
          style: muted,
        ),
      );
    }
    for (final i in data.items) {
      out.add(_item(context, i, data, muted, warn));
    }
    final total = inboxTotalText(data);
    if (total != null) {
      out.add(
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(total, key: const ValueKey('inbox-total'), style: muted),
        ),
      );
      if (_nb.tidyInbox) {
        out.add(
          Text(inboxCleanupText, key: const ValueKey('inbox-cleanup'), style: muted),
        );
      }
    }
    // One line for each file, apart from the next and from the cards.
    final space = NotedMetrics.of(context).space2;
    Widget line(String text, String key, TextStyle? style) => Padding(
      padding: EdgeInsets.only(top: space),
      child: Text(text, key: ValueKey(key), style: style),
    );
    for (final c in data.copyLines) {
      out.add(line(c, 'inbox-copy-$c', muted));
    }
    for (final p in data.problems) {
      out.add(line(p, 'inbox-problem-$p', warn));
    }
    return out;
  }

  Widget _item(
    BuildContext context,
    InboxItem i,
    InboxPageData data,
    TextStyle? muted,
    TextStyle? warn,
  ) {
    final text = Theme.of(context).textTheme;
    final actions = inboxEntryActions(i);
    final m = NotedMetrics.of(context);
    final scheme = Theme.of(context).colorScheme;
    // The steward card's own border, so both kinds of entry look alike.
    return Padding(
      key: ValueKey('inbox-entry-${i.id}'),
      padding: EdgeInsets.only(top: m.space2),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border.all(color: scheme.outlineVariant),
          borderRadius: BorderRadius.circular(m.radiusSm),
        ),
        child: Padding(
          padding: EdgeInsets.all(m.space2),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // The label is as claimed, shown as text.
              Text(
                [
                  if (i.entry.writer != null) i.entry.writer!,
                  _when(i.entry.time),
                ].where((s) => s.isNotEmpty).join(' · '),
                key: ValueKey('inbox-entry-${i.id}-who'),
                style: text.labelMedium,
              ),
              const SizedBox(height: 4),
              // An oversized or malformed entry is plain text, as written (never rendered).
              if (i.entry.plain)
                SelectableText(
                  i.entry.body,
                  key: ValueKey('inbox-entry-${i.id}-body'),
                  style: text.bodyMedium,
                )
              else
                StewardEntryBody(
                  key: ValueKey('inbox-entry-${i.id}-body'),
                  text: inboxBodyWithoutImages(i.entry.body),
                  bodyId: i.id,
                ),
              const SizedBox(height: 4),
              if (i.boxGone)
                Text(
                  'Its filed box is gone',
                  key: ValueKey('inbox-entry-${i.id}-gone'),
                  style: warn,
                ),
              if (i.covered > 0)
                Text(
                  i.openCount == 1
                      ? '1 more occurrence'
                      : '${i.openCount} more occurrences',
                  key: ValueKey('inbox-entry-${i.id}-more'),
                  style: muted,
                ),
              Wrap(
                spacing: 8,
                children: [
                  for (final a in actions)
                    switch (a) {
                      InboxEntryAction.fileToPage => TextButton(
                        key: ValueKey('inbox-file-${i.id}'),
                        onPressed: _busy || !data.writable
                            ? null
                            : () async {
                                final page = await _pickPage(context);
                                if (page == null || !mounted) return;
                                await _run(() async {
                                  final note = await _nb.inboxFileToPage(
                                    _path,
                                    i.hash,
                                    page,
                                  );
                                  if (mounted) setState(() => _note = note);
                                });
                              },
                        child: const Text('File to page…'),
                      ),
                      InboxEntryAction.dismiss => TextButton(
                        key: ValueKey('inbox-dismiss-${i.id}'),
                        onPressed: _busy || !data.writable
                            ? null
                            : () => _run(
                                () =>
                                    _nb.inboxDismiss(_path, i.hash),
                              ),
                        child: const Text('Dismiss'),
                      ),
                    },
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  // The steward inbox box's open entries, with today's cards (File into, Route,
  // Defer, Mark handled); `readOnly` is the binder's real read-only state.
  List<Widget> _stewardSection(BuildContext context) {
    final view = _nb.stewardViewOf(_path);
    // A view read from another binder (one replaced at this path) is not shown.
    final s = _nb.binders.where((b) => b.path == _path).firstOrNull;
    final current = s?.saved?.id ?? s?.binder?.id;
    final inbox = view != null && current != null && view.binderId == current
        ? view.inbox
        : null;
    if (inbox == null) return const [];
    final open = [
      for (final x in inbox.data.entries)
        if (x.isOpenAt(DateTime.now())) x,
    ];
    if (open.isEmpty) return const [];
    return [
      const SizedBox(height: 16),
      Text(
        'Steward inbox',
        key: const ValueKey('inbox-steward'),
        style: Theme.of(context).textTheme.labelMedium,
      ),
      for (final x in open)
        StewardEntryCard(
          key: ValueKey('steward-entry-${x.id}'),
          entry: x,
          notebook: _nb,
          binderPath: _path,
          readOnly: _readOnly,
          run: _runCard,
        ),
    ];
  }
}
