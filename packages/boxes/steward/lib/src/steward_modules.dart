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
  /// Insert → Steward, offered by older builds only: the steward is set up in
  /// Binder settings (curator stage 1).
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

  /// "Assign to the steward" on the selected box that no steward owns now.
  static const String assign = 'noted.steward.assign';
}

/// The steward box (0239): the rules the steward follows, its connected
/// stewards and whether it may write while Noted is closed. Since curator
/// stage 1 the steward is set up in Binder settings: a box whose settings
/// moved there shows only that ([StewardActions.movedToBinderSettings]); one
/// that still holds its binder's steward (not migrated yet) shows its rules,
/// codes and switch, with Revoke, and no Connect. It still decodes and renders
/// (invariant 1); Insert is no longer offered.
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

  /// "Steward: Read / Write / Organize" for the selected note or flow box, or
  /// AI box the steward made (Read and Organize only), for the one steward
  /// approved on this machine (a picker per code for several is not built).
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
        id: StewardCommands.assign,
        label: 'Assign to the steward',
        icon: Icons.assignment_ind_outlined,
        enabled: () {
          final id = selected();
          return !c.readOnly && id != null && a.isStewardOrphan(id);
        },
        listenable: c,
        invoke: () async {
          final id = selected();
          if (id != null) await a.assignToSteward(id);
        },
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

/// The text a steward box or inbox shows once its UI is in Binder settings.
const String stewardMovedText = 'Moved to Binder settings';

/// The steward's inbox (0239): entries the steward and the user made. Its UI
/// is in Binder settings (curator stage 1): on its page the box shows only
/// [stewardMovedText]. The data, its merge and the MCP's writes are unchanged.
final class StewardInboxModule extends BoxModule<StewardInboxData> {
  const StewardInboxModule({this.actions});

  @override
  BoxCodec<StewardInboxData> get codec => const StewardInboxCodec();

  final StewardActions? actions;

  @override
  Widget buildEditor(BuildContext context, BoxContext<StewardInboxData> box) => const _Moved(stewardMovedText, key: ValueKey('steward-inbox-moved'));

  @override
  Widget buildView(BuildContext context, BoxContext<StewardInboxData> box) => const _Moved(stewardMovedText, key: ValueKey('steward-inbox-moved'));
}

// What a steward box or inbox shows once its UI is in Binder settings.
class _Moved extends StatelessWidget {
  const _Moved(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(8),
    child: Text(
      text,
      style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
    ),
  );
}

// Runs [action]; a failure is shown in a snack bar.
Future<void> _run(BuildContext context, Future<void> Function() action) async {
  try {
    await action();
  } on Object catch (e) {
    if (context.mounted) ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text('$e')));
  }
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
  late final BoxFieldHistory _history;
  late StewardBoxData _shown;

  /// The rules text last shown or committed: an update that carries it again
  /// changed only the settings.
  late String _arrived;

  static const String _saving = 'Saving…';

  // The closed-writes switch, and what was last said there of its save.
  final GlobalKey _switch = GlobalKey();
  String? _said;
  bool _switched = false;
  bool _inRules = false;

  // Brings what the switch says of its save into sight when that changes, unless
  // the user is in the rules by then.
  void _sayUnsaved(String? unsaved) {
    if (unsaved == _said) return;
    _said = unsaved;
    if (unsaved == null || (_inRules && !_switched)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final at = _switch.currentContext;
      final tile = at?.findRenderObject();
      if (at == null || tile == null || !mounted) return;
      Scrollable.maybeOf(at)?.position.ensureVisible(tile, alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd);
    });
  }

  @override
  void initState() {
    super.initState();
    _shown = widget.box.data;
    _arrived = stewardRulesText(_shown);
    _rules = TextEditingController(text: _arrived);
    _history = BoxFieldHistory(_rules, onEdit: _commitRules);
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
      _arrived = stewardRulesText(next);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && identical(_shown, next)) widget.box.commit(next);
      });
      return;
    }
    // The record carries every edit committed so far (the per-box merge has
    // joined a concurrent change to the rules with ours), so it is shown.
    _arrived = text;
    _shown = d;
    if (_rules.text.trimRight() != text) _history.restart(() => _rules.text = text);
  }

  @override
  void dispose() {
    _history.dispose();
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
    _arrived = stewardRulesText(next);
    widget.box.commit(next);
    _history.committed(context, widget.box.boxId);
  }

  @override
  Widget build(BuildContext context) {
    // Set up in Binder settings: the box shows only that (curator stage 1).
    final moved = widget.actions?.movedToBinderSettings(widget.box.boxId);
    if (moved != null) return _Moved(moved, key: const ValueKey('steward-moved'));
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
                _inRules = has;
                if (has) _switched = false;
                if (!has) _commitRules();
              },
              child: _history.wrap(
                context,
                widget.box.boxId,
                TextField(
                  key: const ValueKey('steward-rules'),
                  controller: _rules,
                  maxLines: null,
                  onChanged: (_) => _commitRules(),
                  decoration: const InputDecoration(hintText: 'Rules for the steward', isDense: true),
                ),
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
            ListenableBuilder(
              listenable: actions.changes,
              builder: (context, _) {
                final unsaved = actions.closedWritesUnsaved(widget.box.boxId);
                final saving = actions.closedWritesSaving(widget.box.boxId);
                _sayUnsaved(saving ? _saving : unsaved);
                return KeyedSubtree(
                  key: _switch,
                  child: SwitchListTile(
                    key: const ValueKey('steward-closed-switch'),
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: Text.rich(
                      TextSpan(
                        text: 'Allow writes while Noted is closed',
                        children: [
                          if (saving)
                            TextSpan(text: '  $_saving', style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                        ],
                      ),
                    ),
                    subtitle: unsaved == null
                        ? null
                        : Semantics(
                            liveRegion: true,
                            child: Text(
                              unsaved,
                              key: const ValueKey('steward-closed-unsaved'),
                              style: text.bodySmall?.copyWith(fontWeight: FontWeight.w600),
                            ),
                          ),
                    value: d.closedWrites,
                    onChanged: (v) {
                      _switched = true;
                      _run(context, () => actions.setClosedWrites(widget.box.boxId, v));
                    },
                  ),
                );
              },
            )
          else
            Text(
              d.closedWrites ? 'Writes while Noted is closed: allowed' : 'Writes while Noted is closed: off',
              key: const ValueKey('steward-closed'),
              style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
        ],
      ),
      ),
    );
  }
}
