// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart' show NotedMetrics, ScrollCue;
import 'package:noted_core/noted_core.dart' show LocalGrantFallback, LocalGrantPermission, LocalGrantsProblem;

import 'ai/local_ai_service.dart';
import 'notebook.dart';

/// Settings, Connect an AI, over [notebook]. Nothing on mobile, which has no AI
/// server.
Future<void> showConnectAi(BuildContext context, Notebook notebook) async {
  final service = LocalAiService.of(notebook);
  if (service == null) return;
  await showDialog<void>(
    context: context,
    builder: (context) => ConnectAiDialog(service: service),
  );
}

/// What the AI apps on this computer may read without a code, binder by binder.
/// Nothing changes before Save, except by Disconnect all and Start over. The
/// decisions and their steps are [service]'s; the dialog disposes it.
class ConnectAiDialog extends StatefulWidget {
  const ConnectAiDialog({super.key, required this.service});

  final LocalAiService service;

  @override
  State<ConnectAiDialog> createState() => _ConnectAiDialogState();
}

// What the user has set for one binder and not saved.
class _Draft {
  _Draft(LocalBinderRow row)
    : permission = row.grant?.permission,
      phraseNeeded = row.grant?.binding != null,
      fallback = row.grant?.binding?.fallback ?? LocalGrantFallback.nothing;

  LocalGrantPermission? permission;
  bool phraseNeeded;
  LocalGrantFallback fallback;
  bool again = false;
  bool shown = false;
  final TextEditingController phrase = TextEditingController();
}

class _ConnectAiDialogState extends State<ConnectAiDialog> {
  final Map<String, _Draft> _drafts = {};
  final GlobalKey _top = GlobalKey();
  String? _message;
  bool _failed = false;

  LocalAiService get ai => widget.service;

  @override
  void initState() {
    super.initState();
    unawaited(ai.refresh());
  }

  @override
  void dispose() {
    _forget();
    ai.dispose();
    super.dispose();
  }

  void _forget() {
    for (final d in _drafts.values) {
      d.phrase.dispose();
    }
    _drafts.clear();
  }

  _Draft _draft(LocalBinderRow row) => _drafts[row.key] ??= _Draft(row);

  Future<void> _change(Future<String?> Function() change, String done) async {
    setState(() => _message = null);
    final error = await change();
    if (!mounted) return;
    setState(() {
      _failed = error != null;
      _message = error ?? done;
      // A phrase is never shown again; after a failure the user can go on.
      if (error == null) _forget();
    });
    // How it ended is said at the top, which Save may have left out of sight.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_top.currentContext case final top?) Scrollable.ensureVisible(top);
    });
  }

  Future<void> _save() => _change(
    () => ai.save({
      for (final row in ai.rows)
        if (_drafts[row.key] case final d?)
          row.key: LocalChoice(
            permission: d.permission,
            fallback: d.phraseNeeded ? d.fallback : null,
            phrase: d.phrase.text.trim().isEmpty ? null : d.phrase.text,
            again: d.again,
          ),
    }),
    'Saved.',
  );

  Future<void> _disconnect() async {
    if (ai.anyPhrase) {
      final sure = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          key: const ValueKey('connect-ai-confirm'),
          title: const Text('Disconnect all?'),
          content: const Text(
            'The project phrases go too: pages set to Open, and codes, then work in those binders without one.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            OutlinedButton(
              key: const ValueKey('connect-ai-confirm-disconnect'),
              style: OutlinedButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Disconnect all'),
            ),
          ],
        ),
      );
      if (sure != true || !mounted) return;
    }
    await _change(ai.disconnectAll, 'Disconnected. No binder is allowed.');
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: ai.configuration!));
    if (mounted) {
      setState(() {
        _failed = false;
        _message = 'Configuration copied.';
      });
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: ai,
    builder: (context, _) {
      final canSet = ai.loaded && ai.problemText == null;
      return AlertDialog(
        key: const ValueKey('connect-ai'),
        title: const Text('Connect an AI'),
        content: SizedBox(
          width: 560,
          child: ScrollCue(
            cueKey: const ValueKey('connect-ai-cue'),
            child: _body(context, canSet),
          ),
        ),
        actions: [
          TextButton(
            key: const ValueKey('connect-ai-close'),
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
          if (canSet && ai.rows.isNotEmpty)
            FilledButton(
              key: const ValueKey('connect-ai-save'),
              onPressed: ai.busy ? null : _save,
              child: Text(ai.busy ? 'Saving…' : 'Save'),
            ),
        ],
      );
    },
  );

  Widget _body(BuildContext context, bool canSet) {
    final m = NotedMetrics.of(context);
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    final red = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error);
    final gap = SizedBox(height: m.space2);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_message case final text?) ...[
          Semantics(
            key: _top,
            liveRegion: true,
            child: Text(text, key: const ValueKey('connect-ai-message'), style: _failed ? red : muted),
          ),
          gap,
        ],
        Semantics(header: true, child: Text('This computer', style: theme.textTheme.titleSmall)),
        SizedBox(height: m.space1),
        Text("Every AI app using this computer's Noted server gets this access.", style: theme.textTheme.bodyMedium),
        gap,
        Text('Reading includes Privileged pages. Guarded pages stay private.', style: muted),
        Text('Pages set to Open can be read in every binder, as before.', style: muted),
        Text(
          'Existing codes can allow other changes, and while Noted is closed only those you allowed for that.',
          style: muted,
        ),
        if (ai.access.aliasNotice case final notice?) Text(notice, style: red),
        gap,
        if (!ai.loaded)
          Text('Reading the list…', style: muted)
        else if (ai.problemText case final text?) ...[
          Text(text, key: const ValueKey('connect-ai-problem'), style: red),
          if (ai.problem == LocalGrantsProblem.damaged) ...[
            gap,
            OutlinedButton(
              key: const ValueKey('connect-ai-start-over'),
              onPressed: ai.busy
                  ? null
                  : () => _change(ai.startOver, 'The new list is empty. The damaged file was kept.'),
              child: const Text('Start over'),
            ),
          ],
        ] else ...[
          if (ai.rows.isEmpty) Text('There are no binders in Noted.', style: muted),
          for (final row in ai.rows) _binder(context, row, muted, red),
        ],
        if (canSet && ai.rows.isNotEmpty) ...[
          const Divider(),
          Text(
            'Save makes and approves a Reader code for each binder you allow, and revokes it when you take the binder '
            'away.',
            style: muted,
          ),
        ],
        if (canSet && ai.anyAllowed) ...[
          gap,
          OutlinedButton(
            key: const ValueKey('connect-ai-disconnect'),
            style: OutlinedButton.styleFrom(foregroundColor: theme.colorScheme.error),
            onPressed: ai.busy ? null : _disconnect,
            child: const Text('Disconnect all'),
          ),
        ],
        const Divider(),
        Semantics(header: true, child: Text('Noted server', style: theme.textTheme.titleSmall)),
        SizedBox(height: m.space1),
        if (ai.server case final command?) ...[
          SelectableText(command, key: const ValueKey('connect-ai-command'), style: theme.textTheme.bodySmall),
          gap,
          OutlinedButton(
            key: const ValueKey('connect-ai-copy'),
            onPressed: _copy,
            child: const Text('Copy configuration'),
          ),
          Text("Add it to the AI app's MCP servers.", style: muted),
        ] else if (ai.loaded)
          Text(
            "The Noted server isn't installed on this computer. docs/mcp.md says how to install it.",
            key: const ValueKey('connect-ai-no-server'),
            style: muted,
          ),
      ],
    );
  }

  Widget _binder(BuildContext context, LocalBinderRow row, TextStyle? muted, TextStyle? red) {
    final m = NotedMetrics.of(context);
    final text = Theme.of(context).textTheme;
    final d = _draft(row);
    final id = row.key;
    final keeps = row.grant != null;
    final free = !ai.busy;
    ChoiceChip chip(String key, String label, bool selected, VoidCallback? onTap) => ChoiceChip(
      key: ValueKey('connect-ai-$key-$id'),
      label: Text(label, softWrap: true, maxLines: 4, overflow: TextOverflow.visible),
      selected: selected,
      onSelected: onTap == null || !free ? null : (_) => setState(onTap),
    );
    // What stands can be kept; anything new needs a folder that can be allowed.
    final canRead = row.canAllow || keeps;
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: 'Access to ${row.title}',
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: m.space2),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(row.title, style: text.titleSmall),
            Text(row.path, style: muted),
            Text(row.nowText, key: ValueKey('connect-ai-now-$id'), style: text.bodySmall),
            if (row.problemText case final p?) Text(p, key: ValueKey('connect-ai-why-$id'), style: red),
            if (row.moved && row.canAllow)
              CheckboxListTile(
                key: ValueKey('connect-ai-again-$id'),
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: const Text('Allow the folder as it is now'),
                value: d.again,
                onChanged: free ? (v) => setState(() => d.again = v ?? false) : null,
              ),
            SizedBox(height: m.space1),
            Wrap(
              spacing: m.space2,
              runSpacing: m.space1,
              children: [
                chip('none', 'Nothing', d.permission == null, () => d.permission = null),
                chip(
                  'read',
                  'Read',
                  d.permission == LocalGrantPermission.read,
                  canRead ? () => d.permission = LocalGrantPermission.read : null,
                ),
                if (localFilingOffered || d.permission == LocalGrantPermission.readAndFile)
                  chip(
                    'file',
                    'Read and file to Inbox',
                    d.permission == LocalGrantPermission.readAndFile,
                    canRead ? () => d.permission = LocalGrantPermission.readAndFile : null,
                  ),
              ],
            ),
            if (d.permission == null && row.grant?.binding != null) Text('Its project phrase goes too.', style: muted),
            if (d.permission != null) ..._phrase(row, d, muted, chip, free),
          ],
        ),
      ),
    );
  }

  List<Widget> _phrase(
    LocalBinderRow row,
    _Draft d,
    TextStyle? muted,
    ChoiceChip Function(String key, String label, bool selected, VoidCallback? onTap) chip,
    bool free,
  ) {
    final m = NotedMetrics.of(context);
    final set = row.grant?.binding != null;
    return [
      CheckboxListTile(
        key: ValueKey('connect-ai-phrase-needed-${row.key}'),
        contentPadding: EdgeInsets.zero,
        controlAffinity: ListTileControlAffinity.leading,
        title: const Text('Require a project phrase'),
        value: d.phraseNeeded,
        onChanged: free ? (v) => setState(() => d.phraseNeeded = v ?? false) : null,
      ),
      if (d.phraseNeeded) ...[
        TextField(
          key: ValueKey('connect-ai-phrase-${row.key}'),
          controller: d.phrase,
          enabled: free,
          obscureText: !d.shown,
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(
            labelText: set ? 'New project phrase' : 'Project phrase',
            helperText: set
                ? 'Leave this empty to keep the one you set.'
                : "Put it in the project's instructions too. Noted doesn't show it again.",
            helperMaxLines: 6,
            suffixIcon: IconButton(
              key: ValueKey('connect-ai-show-${row.key}'),
              tooltip: d.shown ? 'Hide phrase' : 'Show phrase',
              icon: Icon(d.shown ? Icons.visibility_off_rounded : Icons.visibility_rounded),
              onPressed: () => setState(() => d.shown = !d.shown),
            ),
          ),
        ),
        SizedBox(height: m.space2),
        Text('Without the phrase:', style: muted),
        SizedBox(height: m.space1),
        Wrap(
          spacing: m.space2,
          runSpacing: m.space1,
          children: [
            chip(
              'without-nothing',
              'Nothing',
              d.fallback == LocalGrantFallback.nothing,
              () => d.fallback = LocalGrantFallback.nothing,
            ),
            chip(
              'without-read',
              'Read only',
              d.fallback == LocalGrantFallback.readOnly,
              () => d.fallback = LocalGrantFallback.readOnly,
            ),
          ],
        ),
        Text('This applies to Open pages and to calls with a code too.', style: muted),
      ],
    ];
  }
}
