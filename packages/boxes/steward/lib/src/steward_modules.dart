// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'steward_actions.dart';
import 'steward_codecs.dart';

/// Command ids of the steward's modules.
abstract final class StewardCommands {
  static const String insert = 'noted.steward.insert';

  /// "Steward: Read", "Steward: Write" and "Steward: Organize" on the
  /// selected box: `noted.steward.level.<wire>`.
  static String level(StewardLevel l) => 'noted.steward.level.${l.wire}';

  /// "Rollover: Off / Size limit / Steward-controlled" on the selected note or
  /// AI box (task 8): `noted.steward.rollover.<mode>`, and the size limit
  /// presets `noted.steward.rollover.limit.<kb>`.
  static String rollover(String mode) => 'noted.steward.rollover.$mode';
  static String rolloverLimit(int kb) => 'noted.steward.rollover.limit.$kb';
  static const List<int> rolloverLimits = [64, 256, 1024];
}

/// The steward box (0239): the rules the steward follows, its connected
/// stewards and whether it may write while Noted is closed. Codes are issued
/// and revoked by the app (they are box settings, never an undo step); this
/// view shows them and edits the rules.
final class StewardBoxModule extends BoxModule<StewardBoxData> {
  const StewardBoxModule({this.codec = const StewardBoxCodec(), this.actions});

  @override
  final BoxCodec<StewardBoxData> codec;

  /// The app's side; null: the box only shows (no connecting, no Insert).
  final StewardActions? actions;

  @override
  Widget buildEditor(BuildContext context, BoxContext<StewardBoxData> box) =>
      _StewardBox(box: box, editable: true, actions: actions);

  @override
  Widget buildView(BuildContext context, BoxContext<StewardBoxData> box) =>
      _StewardBox(box: box, editable: false, actions: actions);

  /// Insert → Steward, and "Steward: Read / Write / Organize" for the
  /// selected note or flow box, or AI box the steward made (Read and Organize
  /// only), for the one steward approved on this machine
  /// (a picker per code for several is not built).
  @override
  List<Command> commands(CommandHost host) {
    final a = actions;
    if (a == null) return const [];
    final c = host.controller;
    String? selected() {
      final id = c.selectedId;
      final n = id == null ? null : c.page.node(id);
      return n is BoxRecord ? n.id : null;
    }

    String? code() => a.approvedCodes.length == 1 ? a.approvedCodes.keys.single : null;

    bool offered(StewardLevel level) {
      final id = selected(), k = code();
      return id != null && k != null && a.stewardLevelsOffered(id, k).contains(level);
    }

    return [
      Command(
        id: StewardCommands.insert,
        label: 'Steward',
        icon: Icons.support_agent_rounded,
        text: () => 'Steward',
        enabled: () => !c.readOnly && a.canInsert,
        listenable: c,
        invoke: a.insert,
      ),
      for (final level in StewardLevel.values)
        Command(
          id: StewardCommands.level(level),
          label: 'Steward: ${level.label}',
          icon: switch (level) {
            StewardLevel.read => Icons.visibility_outlined,
            StewardLevel.write => Icons.edit_note_rounded,
            StewardLevel.organize => Icons.account_tree_outlined,
          },
          enabled: () => !c.readOnly && offered(level),
          checked: () {
            final id = selected(), k = code();
            return id != null && k != null && a.stewardLevelsOffered(id, k).isNotEmpty && a.stewardLevelOf(id, k) == level;
          },
          listenable: c,
          invoke: () async {
            final id = selected(), k = code();
            if (id == null || k == null) return;
            await a.setStewardLevel(id, k, level);
          },
        ),
      for (final (mode, label) in const [('off', 'Off'), ('size', 'Size limit'), ('steward', 'Steward-controlled')])
        Command(
          id: StewardCommands.rollover(mode),
          label: 'Rollover: $label',
          icon: Icons.archive_outlined,
          enabled: () {
            final id = selected();
            return !c.readOnly && id != null && a.rolloverModeOf(id) != null;
          },
          checked: () {
            final id = selected();
            return id != null && a.rolloverModeOf(id) == mode;
          },
          listenable: c,
          invoke: () async {
            final id = selected();
            if (id == null) return;
            await a.setRolloverMode(id, mode);
          },
        ),
      for (final kb in StewardCommands.rolloverLimits)
        Command(
          id: StewardCommands.rolloverLimit(kb),
          label: 'Rollover limit: ${kb >= 1024 ? "${kb ~/ 1024} MB" : "$kb KB"}',
          icon: Icons.straighten_rounded,
          enabled: () {
            final id = selected();
            return !c.readOnly && id != null && a.rolloverModeOf(id) == 'size';
          },
          checked: () {
            final id = selected();
            return id != null && a.rolloverModeOf(id) == 'size' && a.rolloverLimitKbOf(id) == kb;
          },
          listenable: c,
          invoke: () async {
            final id = selected();
            if (id == null) return;
            await a.setRolloverMode(id, 'size', limitKb: kb);
          },
        ),
    ];
  }
}

/// The steward's inbox (0239): entries the steward and the user made. Filing,
/// dismissing and the delete button of a delete request are the app's.
final class StewardInboxModule extends BoxModule<StewardInboxData> {
  const StewardInboxModule({this.actions});

  @override
  BoxCodec<StewardInboxData> get codec => const StewardInboxCodec();

  final StewardActions? actions;

  @override
  Widget buildEditor(BuildContext context, BoxContext<StewardInboxData> box) =>
      _Inbox(boxId: box.boxId, data: box.data, actions: box.readOnly ? null : actions);

  @override
  Widget buildView(BuildContext context, BoxContext<StewardInboxData> box) =>
      _Inbox(boxId: box.boxId, data: box.data, actions: null);
}

// Runs [action]; a failure is shown in a snack bar.
Future<void> _run(BuildContext context, Future<void> Function() action) async {
  try {
    await action();
  } on Object catch (e) {
    if (context.mounted) ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text('$e')));
  }
}

// Delete… on a delete request: what it names is checked first; a box is
// confirmed here, a page by the page list's own confirmation.
Future<void> _confirmDelete(BuildContext context, StewardActions actions, String inboxId, StewardEntry e) async {
  final target = actions.describeDeleteRequest(inboxId, e.id);
  if (!target.isPage) {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete box?'),
        content: Text('The steward asks to delete ${target.what}.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          OutlinedButton(
            key: const ValueKey('steward-delete-confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (!(ok ?? false)) return;
  }
  await actions.deleteRequested(inboxId, e.id, '${e.json['source'] ?? ''}');
}

/// Connect a steward: asks for a label, issues the code and shows it once.
Future<void> connectStewardDialog(BuildContext context, StewardActions actions, String boxId) async {
  final label = TextEditingController();
  final name = await showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Connect a steward'),
      content: TextField(
        key: const ValueKey('steward-label'),
        controller: label,
        autofocus: true,
        decoration: const InputDecoration(labelText: 'Label'),
        onSubmitted: (v) => Navigator.pop(context, v),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          key: const ValueKey('steward-connect-create'),
          onPressed: () => Navigator.pop(context, label.text),
          child: const Text('Connect'),
        ),
      ],
    ),
  );
  label.dispose();
  if (name == null || !context.mounted) return;
  String? code;
  await _run(context, () async => code = await actions.connect(boxId, name));
  if (code == null || !context.mounted) return;
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (context) => AlertDialog(
      title: Text('Code for ${name.trim().isEmpty ? 'Steward' : name.trim()}'),
      content: SelectableText(code!, key: const ValueKey('steward-code')),
      actions: [
        FilledButton(
          key: const ValueKey('steward-code-done'),
          onPressed: () => Navigator.pop(context),
          child: const Text('Done'),
        ),
      ],
    ),
  );
}

/// The rules document as markdown, and back.
String stewardRulesText(StewardBoxData data) => noteToMarkdown(data.rules).trimRight();

Map<String, Object?> stewardRulesFromText(String text) => {
  'document': {
    'type': 'page',
    'children': [
      ...markdownToNoteBlocks(text),
      if (text.trim().isEmpty)
        {
          'type': 'paragraph',
          'data': {'delta': <Object?>[]},
        },
    ],
  },
};

class _StewardBox extends StatefulWidget {
  const _StewardBox({required this.box, required this.editable, this.actions});

  final BoxContext<StewardBoxData> box;
  final bool editable;
  final StewardActions? actions;

  @override
  State<_StewardBox> createState() => _StewardBoxState();
}

class _StewardBoxState extends State<_StewardBox> {
  late final TextEditingController _rules;
  late StewardBoxData _shown;

  /// The rules text of the last record that arrived (not our own edits): an
  /// update that carries it again changed only the settings.
  late String _arrived;

  @override
  void initState() {
    super.initState();
    _shown = widget.box.data;
    _arrived = stewardRulesText(_shown);
    _rules = TextEditingController(text: _arrived);
  }

  @override
  void didUpdateWidget(_StewardBox old) {
    super.didUpdateWidget(old);
    final d = widget.box.data;
    if (identical(d, _shown)) return;
    final text = stewardRulesText(d);
    if (text == _arrived && _rules.text.trimRight() != text) {
      // Only the settings changed (codes, closed writes) while a draft is
      // being typed: the draft stays, and goes into the record that arrived.
      final next = d.withRules(stewardRulesFromText(_rules.text));
      _shown = next;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && identical(_shown, next)) widget.box.commit(next);
      });
      return;
    }
    // The record carries every edit committed so far (the per-box merge has
    // joined a concurrent change to the rules with ours), so it is shown.
    _arrived = text;
    _shown = d;
    if (_rules.text.trimRight() != text) _rules.text = text;
  }

  @override
  void dispose() {
    _rules.dispose();
    super.dispose();
  }

  /// Commits the rules as they are typed, as the AI box and the sticky label
  /// do: one commit per edit, so the page model, autosave and recovery hold
  /// the text. Losing focus commits too (a no-op once committed).
  void _commitRules() {
    if (!widget.editable || widget.box.readOnly) return;
    if (_rules.text.trimRight() == stewardRulesText(_shown)) return;
    final next = _shown.withRules(stewardRulesFromText(_rules.text));
    _shown = next;
    widget.box.commit(next);
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final d = widget.box.data;
    final live = [for (final c in d.codes) if (!d.revoked.contains(c.id)) c];
    final actions = widget.editable && !widget.box.readOnly ? widget.actions : null;
    // The box keeps its height and its body scrolls, so with several codes the
    // switch and Connect stay reachable. The wheel scrolls it; Ctrl+wheel still
    // zooms the canvas.
    return BoxScrollScope(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(8),
        child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('Steward', style: text.titleSmall),
          const SizedBox(height: 4),
          if (widget.editable && !widget.box.readOnly)
            Focus(
              onFocusChange: (has) {
                if (!has) _commitRules();
              },
              child: TextField(
                key: const ValueKey('steward-rules'),
                controller: _rules,
                maxLines: null,
                onChanged: (_) => _commitRules(),
                decoration: const InputDecoration(hintText: 'Rules for the steward', isDense: true),
              ),
            )
          else
            Text(stewardRulesText(d), key: const ValueKey('steward-rules-text')),
          const SizedBox(height: 8),
          if (live.isEmpty)
            Text('No steward is connected.', key: const ValueKey('steward-no-codes'), style: text.bodySmall)
          else
            for (final c in live)
              Row(
                children: [
                  Expanded(
                    child: Text(c.label.isEmpty ? 'Unnamed steward' : c.label, key: ValueKey('steward-code-${c.id}'), style: text.bodySmall),
                  ),
                  if (actions != null)
                    IconButton(
                      key: ValueKey('steward-revoke-${c.id}'),
                      tooltip: 'Revoke',
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.block_rounded, size: 16),
                      onPressed: () => _run(context, () => actions.revoke(widget.box.boxId, c.id)),
                    ),
                ],
              ),
          if (actions != null)
            SwitchListTile(
              key: const ValueKey('steward-closed-switch'),
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: const Text('Allow writes while Noted is closed'),
              value: d.closedWrites,
              onChanged: (v) => _run(context, () => actions.setClosedWrites(widget.box.boxId, v)),
            )
          else
            Text(
              d.closedWrites ? 'Writes while Noted is closed: allowed' : 'Writes while Noted is closed: off',
              key: const ValueKey('steward-closed'),
              style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          if (actions != null)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: const ValueKey('steward-connect'),
                icon: const Icon(Icons.link_rounded, size: 16),
                label: const Text('Connect a steward'),
                onPressed: () => connectStewardDialog(context, actions, widget.box.boxId),
              ),
            ),
        ],
      ),
      ),
    );
  }
}

class _Inbox extends StatelessWidget {
  const _Inbox({required this.boxId, required this.data, this.actions});

  final String boxId;
  final StewardInboxData data;
  final StewardActions? actions;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final open = [for (final e in data.entries) if (e.status == 'open') e];
    // An explicit padding: a ListView otherwise adds the window's top inset,
    // which left a gap above the heading.
    return BoxScrollScope(
      child: ListView(
        padding: const EdgeInsets.all(8),
        shrinkWrap: true,
        children: [
          Text('Inbox', style: text.titleSmall),
          if (open.isEmpty) Text('Nothing waiting.', key: const ValueKey('steward-inbox-empty'), style: text.bodySmall),
          for (final e in open)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                children: [
                  Expanded(child: Text('[${e.type}] ${e.text}', key: ValueKey('steward-entry-${e.id}'), style: text.bodySmall)),
                  if (actions != null) ...[
                    if (e.type == 'delete_request')
                      TextButton(
                        key: ValueKey('steward-delete-${e.id}'),
                        onPressed: () => _run(context, () => _confirmDelete(context, actions!, boxId, e)),
                        child: const Text('Delete…'),
                      )
                    else
                      TextButton(
                        key: ValueKey('steward-file-${e.id}'),
                        onPressed: () => _run(context, () => actions!.setEntryStatus(boxId, e.id, 'filed')),
                        child: const Text('File'),
                      ),
                    TextButton(
                      key: ValueKey('steward-dismiss-${e.id}'),
                      onPressed: () => _run(context, () => actions!.setEntryStatus(boxId, e.id, 'dismissed')),
                      child: const Text('Dismiss'),
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }
}
