// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart' show NotedMetrics;
import 'package:noted_core/noted_core.dart';

import 'ai_alias_offer.dart';
import 'ai_box_access.dart';
import 'ai_code_dialog.dart';
import 'ai_dialog_body.dart';
import 'ai_focus_ring.dart';

/// Box header → Connect a chat: choose Writer or Reader, name the connection
/// (and optionally let it expire), then show its code once.
Future<void> showAiConnectDialog(BuildContext context, AiBoxAccess access, String boxId) {
  return showDialog<void>(
    context: context,
    builder: (context) => AiConnectDialog(access: access, boxId: boxId),
  );
}

enum _Stage { role, details, code }

/// The days a new code lasts, 0 for never.
const List<int> aiExpiryDays = [0, 1, 7, 30];

String _expiryLabel(int days) => switch (days) {
  0 => 'None',
  1 => '1 day',
  _ => '$days days',
};

/// What came of a code that was asked for: the code, or why there is none.
typedef _Result = ({AiCodeRole role, String label, String? code, String? error, List<String> names});

class AiConnectDialog extends StatefulWidget {
  const AiConnectDialog({super.key, required this.access, required this.boxId}) : _result = null;

  // Tells what came of a code whose dialog was closed before.
  const AiConnectDialog._told(this.access, this.boxId, this._result);

  final AiBoxAccess access;
  final String boxId;
  final _Result? _result;

  @override
  State<AiConnectDialog> createState() => _AiConnectDialogState();
}

class _AiConnectDialogState extends State<AiConnectDialog> {
  final TextEditingController _label = TextEditingController();
  _Stage _stage = _Stage.role;
  AiCodeRole _role = AiCodeRole.writer;
  int _days = 0;
  bool _busy = false;
  String? _error;

  // While a code is made: its label, and the Writer it is to replace.
  String _asked = '';
  AiCode? _replaces;

  // The code, only while it is on screen; Noted keeps just its hash.
  String? _code;
  String _codeLabel = '';
  AiAliasOffer? _offer;
  String? _prefill;
  List<String> _alsoRemoved = const [];

  @override
  void initState() {
    super.initState();
    if (widget._result case final r?) {
      _role = r.role;
      _label.text = r.label;
      _show(r);
    }
  }

  @override
  void dispose() {
    _label.dispose();
    super.dispose();
  }

  void _choose(AiCodeRole role) => setState(() {
    _role = role;
    _error = null;
    _stage = _Stage.details;
  });

  Future<void> _create() async {
    final label = _label.text.trim();
    if (label.isEmpty || _busy) return;
    // The names of the Writer this code retires, read before it is issued: issuing
    // retires the old Writer, and Noted removes its aliases then.
    final retiring = _role == AiCodeRole.writer ? _currentWriter() : null;
    setState(() {
      _busy = true;
      _error = null;
      _asked = label;
      _replaces = retiring;
    });
    final names = retiring == null ? const <String>[] : widget.access.aliasNames(retiring.id);
    final role = _role;
    final navigator = Navigator.of(context);
    final route = ModalRoute.of(context);
    String? code, error;
    try {
      code = await widget.access.connect(
        widget.boxId,
        role: role,
        label: label,
        expires: _days == 0 ? null : DateTime.now().add(Duration(days: _days)),
      );
    } catch (e) {
      // The code wasn't saved, or that isn't known: none is shown.
      error = switch (e) {
        StateError(:final message) || AiBoxAccessException(:final message) => message,
        _ => 'Could not create the code.',
      };
    }
    final result = (role: role, label: label, code: code, error: error, names: names);
    if (mounted && (route?.isActive ?? true)) {
      setState(() => _show(result));
    } else if (navigator.mounted) {
      // Closed meanwhile: what came of it is told all the same.
      await showDialog<void>(
        context: navigator.context,
        builder: (context) => AiConnectDialog._told(widget.access, widget.boxId, result),
      );
    }
  }

  void _show(_Result r) {
    _busy = false;
    _error = r.error;
    final code = r.code;
    if (code == null) {
      _stage = _Stage.details;
      return;
    }
    _code = code;
    _prefill = r.names.firstOrNull;
    _alsoRemoved = r.names.skip(1).toList();
    _offer = widget.access.aliasOffer(code);
    _codeLabel = r.label;
    _stage = _Stage.code;
  }

  void _done() {
    // Drop the code with the dialog.
    _code = null;
    _offer = null;
    Navigator.pop(context);
  }

  // Not a code that waits for its save: it isn't connected yet.
  AiCode? _currentWriter() {
    final waits = widget.access.unsaved(widget.boxId).codes;
    for (final c in widget.access.connections(widget.boxId)) {
      if (c.role == AiCodeRole.writer && !c.isRevoked && !waits.contains(c.id)) return c;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    // The code is shown once: a click outside or Escape must not close it.
    return PopScope(
      canPop: _stage != _Stage.code,
      child: switch (_stage) {
        _Stage.role => _roleStage(context),
        _Stage.details => ListenableBuilder(listenable: widget.access, builder: (context, _) => _detailsStage(context)),
        _Stage.code => _codeStage(context),
      },
    );
  }

  Widget _roleTile(
    BuildContext context, {
    required Key key,
    required IconData icon,
    required String title,
    required String body,
    required AiCodeRole role,
  }) {
    final m = NotedMetrics.of(context);
    final scheme = Theme.of(context).colorScheme;
    return FocusVisibleRing(
      radius: m.radiusMd,
      child: ListTile(
        key: key,
        shape: RoundedRectangleBorder(
          borderRadius: m.borderMd,
          side: BorderSide(color: scheme.outlineVariant),
        ),
        leading: Icon(icon, size: m.icon, color: scheme.onSurfaceVariant),
        title: Text(title),
        subtitle: Text(body),
        onTap: () => _choose(role),
      ),
    );
  }

  Widget _roleStage(BuildContext context) {
    final m = NotedMetrics.of(context);
    return AlertDialog(
      title: const Text('Connect a chat'),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _roleTile(
              context,
              key: const ValueKey('ai-role-writer'),
              icon: Icons.edit_note_rounded,
              title: 'Writer',
              body: 'Reads this box and writes into it. A box has one Writer.',
              role: AiCodeRole.writer,
            ),
            SizedBox(height: m.space2),
            _roleTile(
              context,
              key: const ValueKey('ai-role-reader'),
              icon: Icons.visibility_outlined,
              title: 'Reader',
              body: 'Reads this box only. A box can have any number of Readers.',
              role: AiCodeRole.reader,
            ),
          ],
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel'))],
    );
  }

  Widget _detailsStage(BuildContext context) {
    final m = NotedMetrics.of(context);
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final isWriter = _role == AiCodeRole.writer;
    final writer = !isWriter ? null : _busy ? _replaces : _currentWriter();
    final named = writer == null || writer.label.isEmpty ? '' : ' (${writer.label})';
    final problem = widget.access.problem;
    final waiting = widget.access.waiting(widget.boxId);
    // The present Writer is refused from the start, and comes back when the page
    // can't be saved.
    final waitsText = !_busy || waiting == null
        ? null
        : '"$_asked" isn\'t connected yet.'
              '${writer == null ? '' : ' The present Writer$named can\'t use this box meanwhile, and stays the Writer if the page can\'t be saved.'}';
    return AlertDialog(
      title: Text(isWriter ? 'Connect a Writer' : 'Connect a Reader'),
      content: SizedBox(
        width: 440,
        child: AiDialogBody(
          cueKey: const ValueKey('ai-connect-cue'),
          messages: [
            if (problem != null) (key: 'ai-problem', about: null, text: problem, isError: true),
            if (_error != null) (key: 'ai-error', about: null, text: _error!, isError: true),
            if (waiting != null) (key: 'ai-waiting', about: null, text: waiting, isError: false),
            if (waitsText != null) (key: 'ai-not-connected', about: null, text: waitsText, isError: false),
          ],
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: const ValueKey('ai-label'),
                controller: _label,
                autofocus: true,
                textInputAction: TextInputAction.done,
                decoration: const InputDecoration(
                  labelText: 'Label',
                  hintText: 'Feedback – work chat',
                ),
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) => _create(),
              ),
              SizedBox(height: m.space4),
              Text('Expires', style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
              SizedBox(height: m.space1),
              Wrap(
                spacing: m.space2,
                children: [
                  for (final d in aiExpiryDays)
                    ChoiceChip(
                      key: ValueKey('ai-expiry-$d'),
                      label: Text(_expiryLabel(d)),
                      selected: _days == d,
                      onSelected: (_) => setState(() => _days = d),
                    ),
                ],
              ),
              if (writer != null && waitsText == null) ...[
                SizedBox(height: m.space4),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.info_outline_rounded, size: m.icon, color: scheme.onSurfaceVariant),
                    SizedBox(width: m.space2),
                    Expanded(
                      child: Text(
                        'This box already has a Writer$named. '
                        'It stops working when you connect this one.',
                        key: const ValueKey('ai-writer-warning'),
                        style: text.bodySmall,
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('ai-connect-back'),
          onPressed: _busy ? () => Navigator.pop(context) : () => setState(() => _stage = _Stage.role),
          child: Text(_busy ? 'Close' : 'Back'),
        ),
        FilledButton(
          key: const ValueKey('ai-connect-create'),
          onPressed: _label.text.trim().isEmpty || _busy || problem != null || waiting != null ? null : _create,
          child: const Text('Create code'),
        ),
      ],
    );
  }

  Widget _codeStage(BuildContext context) => AiCodeDialog(
    label: _codeLabel,
    code: _code ?? '',
    keyPrefix: 'ai-code',
    copyKey: 'ai-copy',
    onDone: _done,
    offer: _offer,
    prefill: _prefill,
    alsoRemoved: _alsoRemoved,
  );
}
