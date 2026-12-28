// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart' show NotedMetrics, ScrollCue;
import 'package:noted_core/noted_core.dart' show LocalGrantFallback, LocalGrantPermission, LocalGrantsProblem;
import 'package:url_launcher/url_launcher.dart';

import 'ai/local_ai_service.dart';
import 'notebook.dart';

/// Opens docs/mcp.md in the browser; false when nothing did. Replaced in tests.
@visibleForTesting
Future<bool> Function() openServerGuide = () async {
  try {
    return await launchUrl(
      Uri.parse('https://github.com/NDouve/Noted/blob/main/docs/mcp.md'),
      mode: LaunchMode.externalApplication,
    );
  } on Object {
    return false;
  }
};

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

// What one binder's controls show: its row, until the user sets something.
class _Draft {
  // Set by the user, so it is sent at Save and no longer follows the row.
  bool touched = false;

  // What it was set on, and the binder's name then.
  LocalBasis? basis;
  String title = '';
  LocalGrantPermission? permission;
  bool phraseNeeded = false;
  LocalGrantFallback fallback = LocalGrantFallback.nothing;
  bool again = false;
  bool shown = false;

  void follow(LocalBinderRow row) {
    if (touched) return;
    permission = row.grant?.permission;
    phraseNeeded = row.grant?.binding != null;
    fallback = row.grant?.binding?.fallback ?? LocalGrantFallback.nothing;
  }

  bool differs(LocalBinderRow row) =>
      touched &&
      (permission != row.grant?.permission ||
          again ||
          permission != null &&
              (phraseNeeded != (row.grant?.binding != null) ||
                  phraseNeeded && (phrase.text.isNotEmpty || fallback != row.grant?.binding?.fallback)));

  final TextEditingController phrase = TextEditingController();
}

class _ConnectAiDialogState extends State<ConnectAiDialog> {
  final Map<String, _Draft> _drafts = {};
  final FocusNode _saveFocus = FocusNode();
  final FocusNode _closeFocus = FocusNode();
  String? _message;
  bool _failed = false;

  // While a change runs: the binders whose drafts a refresh dropped.
  List<String>? _dropped;

  LocalAiService get ai => widget.service;

  @override
  void initState() {
    super.initState();
    ai.addListener(_dropStale);
    unawaited(ai.refresh());
  }

  @override
  void dispose() {
    ai.removeListener(_dropStale);
    _forget();
    _saveFocus.dispose();
    _closeFocus.dispose();
    ai.dispose();
    super.dispose();
  }

  // The binders something was set for.
  List<String> _forget([bool Function(String key, _Draft d)? which]) {
    final titles = <String>[];
    _drafts.removeWhere((key, d) {
      if (which != null && !which(key, d)) return false;
      if (d.touched) titles.add(d.title);
      d.phrase.dispose();
      return true;
    });
    return titles;
  }

  // What was set on another list or folder than there is now must not be saved.
  void _dropStale() {
    final titles = _forget((key, d) => d.touched && !ai.standsOn(key, d.basis!));
    if (titles.isEmpty) return;
    if (_dropped case final dropped?) {
      dropped.addAll(titles);
    } else {
      setState(() {
        _failed = true;
        _message = _droppedText(titles);
      });
    }
  }

  static String _droppedText(List<String> titles) =>
      "What you set for ${titles.join(', ')} isn't kept, because the list or a folder changed or can't be checked. "
      'Set it again.';

  _Draft _draft(LocalBinderRow row) => (_drafts[row.key] ??= _Draft())..follow(row);

  bool get _canSave => ai.loaded && ai.problemText == null && ai.rows.isNotEmpty;

  bool get _unsaved => ai.rows.any((r) => _drafts[r.key]?.differs(r) ?? false);

  // [all]: the change was about every binder, so nothing set before it is left.
  Future<void> _change(Future<String?> Function() change, String done, {bool all = false}) async {
    setState(() => _message = null);
    final dropped = _dropped = [];
    final error = await change();
    _dropped = null;
    if (!mounted) return;
    setState(() {
      // A phrase is never shown again; after a failure the user can go on, unless
      // the rows are others now.
      if (error == null || all) {
        _forget();
      } else if (ai.outdated) {
        dropped.addAll(_forget());
      }
      _failed = error != null;
      _message = error == null ? done : [error, if (dropped.isNotEmpty) _droppedText(dropped)].join(' ');
    });
    // The button that was pressed was disabled, and may be gone.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) (_canSave ? _saveFocus : _closeFocus).requestFocus();
    });
  }

  Future<void> _save() => _change(
    () => ai.save({
      for (final row in ai.rows)
        if (_drafts[row.key] case final d? when d.touched)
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
    final sure = await _ask(
      'connect-ai-confirm',
      'Disconnect all?',
      'AI apps lose this access. Project phrases are removed, so Open pages and codes work without them.',
      yes: 'Disconnect all',
      no: 'Cancel',
    );
    if (sure) await _change(ai.disconnectAll, 'Disconnected. No binder is allowed.', all: true);
  }

  Future<void> _close() async {
    final sure = await _ask(
      'connect-ai-unsaved',
      'Close without saving?',
      "What you changed isn't saved.",
      yes: "Don't save",
      no: 'Keep editing',
    );
    if (sure && mounted) Navigator.pop(context);
  }

  // Whether the user chose [yes], the destructive answer, and the dialog is still
  // there.
  Future<bool> _ask(String key, String title, String text, {required String yes, required String no}) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        key: ValueKey(key),
        title: Text(title),
        content: Text(text),
        actions: [
          OutlinedButton(
            key: ValueKey('$key-yes'),
            style: OutlinedButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
            onPressed: () => Navigator.pop(context, true),
            child: Text(yes),
          ),
          FilledButton(
            key: ValueKey('$key-no'),
            autofocus: true,
            onPressed: () => Navigator.pop(context, false),
            child: Text(no),
          ),
        ],
      ),
    );
    return sure == true && mounted;
  }

  Future<void> _guide() async {
    if (await openServerGuide() || !mounted) return;
    setState(() {
      _failed = true;
      _message = "Noted couldn't open docs/mcp.md in the browser.";
    });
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
      return PopScope(
        // While it saves, what was set is on its way.
        canPop: ai.busy || !_unsaved,
        onPopInvokedWithResult: (popped, _) {
          if (!popped) unawaited(_close());
        },
        child: AlertDialog(
          key: const ValueKey('connect-ai'),
          title: const Text('Connect an AI'),
          content: SizedBox(
            width: 560,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Flexible(
                  child: ScrollCue(
                    cueKey: const ValueKey('connect-ai-cue'),
                    child: _body(context, canSet),
                  ),
                ),
                if (_message case final text?) _result(context, text),
              ],
            ),
          ),
          actions: [
            TextButton(
              key: const ValueKey('connect-ai-close'),
              focusNode: _closeFocus,
              onPressed: () => Navigator.maybePop(context),
              child: const Text('Close'),
            ),
            if (_canSave)
              FilledButton(
                key: const ValueKey('connect-ai-save'),
                focusNode: _saveFocus,
                onPressed: ai.busy ? null : _save,
                child: Text(ai.busy ? 'Saving…' : 'Save'),
              ),
          ],
        ),
      );
    },
  );

  // How the last change ended: always in sight, over the buttons.
  Widget _result(BuildContext context, String text) {
    final theme = Theme.of(context);
    final color = _failed ? theme.colorScheme.error : theme.colorScheme.onSurfaceVariant;
    return Padding(
      padding: EdgeInsets.only(top: NotedMetrics.of(context).space2),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height / 4),
        child: SingleChildScrollView(
          child: Semantics(
            liveRegion: true,
            child: Text(
              text,
              key: const ValueKey('connect-ai-message'),
              style: theme.textTheme.bodySmall?.copyWith(color: color),
            ),
          ),
        ),
      ),
    );
  }

  Widget _body(BuildContext context, bool canSet) {
    final m = NotedMetrics.of(context);
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    final red = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error);
    final gap = SizedBox(height: m.space2);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(header: true, child: Text('This computer', style: theme.textTheme.titleSmall)),
        SizedBox(height: m.space1),
        Text("Every AI app using this computer's Noted server gets this access.", style: theme.textTheme.bodyMedium),
        gap,
        Text('Reading includes Privileged pages. Guarded pages stay private.', style: muted),
        Text(
          "Read and file to Inbox also lets AI apps add entries to the binder's Inbox, even while Noted is closed.",
          style: muted,
        ),
        Text('Pages set to Open can be read in every binder, as before.', style: muted),
        Text('Codes you already made keep working.', style: muted),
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
                  : () => _change(ai.startOver, 'The new list is empty. The damaged file was kept.', all: true),
              child: const Text('Start over'),
            ),
          ],
        ] else ...[
          if (ai.rows.isEmpty) Text('There are no binders in Noted.', style: muted),
          for (final row in ai.rows) _binder(context, row, muted, red),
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
        ] else if (ai.loaded) ...[
          Text(ai.serverText!, key: const ValueKey('connect-ai-no-server'), style: muted),
          TextButton(key: const ValueKey('connect-ai-guide'), onPressed: _guide, child: const Text('How to set it up')),
        ],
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
    void set(VoidCallback change) => setState(() {
      if (!d.touched) {
        d
          ..touched = true
          ..basis = ai.basisOf(row)
          ..title = row.title;
      }
      change();
    });
    ChoiceChip chip(String key, String label, bool selected, VoidCallback? onTap) => ChoiceChip(
      key: ValueKey('connect-ai-$key-$id'),
      label: Text(label, softWrap: true, maxLines: 4, overflow: TextOverflow.visible),
      selected: selected,
      onSelected: onTap == null || !free ? null : (_) => set(onTap),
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
                onChanged: free ? (v) => set(() => d.again = v ?? false) : null,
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
                chip(
                  'file',
                  'Read and file to Inbox',
                  d.permission == LocalGrantPermission.readAndFile,
                  canRead ? () => d.permission = LocalGrantPermission.readAndFile : null,
                ),
              ],
            ),
            if (row.inboxNotChosen && d.permission == LocalGrantPermission.readAndFile)
              Text(
                "Nothing can be filed here yet: Inbox.md has no Noted header. On this binder's Inbox page, choose "
                'Use Inbox.md as the inbox.',
                key: ValueKey('connect-ai-inbox-$id'),
                style: red,
              ),
            if (d.permission == null && row.grant?.binding != null) Text('Its project phrase goes too.', style: muted),
            if (d.permission != null) ..._phrase(row, d, muted, chip, set, free),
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
    void Function(VoidCallback change) set,
    bool free,
  ) {
    final m = NotedMetrics.of(context);
    final kept = row.grant?.binding != null;
    return [
      CheckboxListTile(
        key: ValueKey('connect-ai-phrase-needed-${row.key}'),
        contentPadding: EdgeInsets.zero,
        controlAffinity: ListTileControlAffinity.leading,
        title: const Text('Require a project phrase'),
        subtitle: const Text(
          "A phrase you choose and put in a project's instructions; only chats that send it get this access.",
        ),
        value: d.phraseNeeded,
        onChanged: free ? (v) => set(() => d.phraseNeeded = v ?? false) : null,
      ),
      if (d.phraseNeeded) ...[
        TextField(
          key: ValueKey('connect-ai-phrase-${row.key}'),
          controller: d.phrase,
          enabled: free,
          onChanged: (_) => set(() {}),
          obscureText: !d.shown,
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(
            labelText: kept ? 'New project phrase' : 'Project phrase',
            helperText: kept ? 'Leave this empty to keep the one you set.' : "Noted doesn't show it again.",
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
        Text('Without the phrase', style: muted),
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
              'Read, no changes',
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
