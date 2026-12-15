// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart' show NotedMetrics;
import 'package:noted_core/noted_core.dart' show aiAliasNameRule, cleanAiAliasName;

import 'ai_alias_offer.dart';


/// The dialog that shows a new code once, with Copy and Done. The caller keeps
/// the dialog open until [onDone] (see its `PopScope`) and drops the code
/// there.
///
/// With an [offer] it also has *Save for a local AI as…* (0272): a name field
/// and Save. Nothing is saved without it. [prefill] fills the field when the
/// new code replaces one that had an alias; the user still presses Save. Once
/// an alias is saved the code is hidden behind Show.
///
/// The widget keys are [keyPrefix] `-title`, `-note` and `-done`, [keyPrefix]
/// itself for the code, and [copyKey] for Copy; with an offer also
/// [keyPrefix] `-alias`, `-alias-save`, `-alias-error`, `-alias-saved`,
/// `-show`, `-replace-cancel` and `-replace-confirm`.
class AiCodeDialog extends StatefulWidget {
  const AiCodeDialog({
    super.key,
    required this.label,
    required this.code,
    required this.keyPrefix,
    required this.copyKey,
    required this.onDone,
    this.offer,
    this.prefill,
    this.alsoRemoved = const [],
  });

  final String label;
  final String code;
  final String keyPrefix;
  final String copyKey;
  final VoidCallback onDone;

  /// Null: no alias store here, and the dialog is as it was.
  final AiAliasOffer? offer;

  /// The alias the replaced code had, to fill the field with.
  final String? prefill;

  /// The other names the replaced code had, which went with it: told to the
  /// user, since only [prefill] is offered again.
  final List<String> alsoRemoved;

  @override
  State<AiCodeDialog> createState() => _AiCodeDialogState();
}

class _AiCodeDialogState extends State<AiCodeDialog> {
  bool _copied = false;
  late final TextEditingController _name = TextEditingController(text: widget.prefill ?? '');
  bool _saving = false;
  String? _savedAs;
  String? _error;
  bool _revealed = true;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.code));
    if (mounted) setState(() => _copied = true);
  }

  Future<bool> _confirmReplace(String name) async {
    final p = widget.keyPrefix;
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Replace?'),
        content: Text('"$name" is saved for another code. Saving it here makes that code lose the name.'),
        actions: [
          TextButton(
            key: ValueKey('$p-replace-cancel'),
            autofocus: true,
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            key: ValueKey('$p-replace-confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Replace'),
          ),
        ],
      ),
    );
    return yes == true;
  }

  Future<void> _save() async {
    final offer = widget.offer;
    if (offer == null || _saving) return;
    final name = cleanAiAliasName(_name.text);
    if (name == null) {
      setState(() => _error = aiAliasNameRule);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final held = await offer.check(name);
      // Only a name whose code is known to be revoked is taken silently.
      if (held != null && !held.revoked) {
        if (!mounted) return;
        if (!await _confirmReplace(name)) {
          if (mounted) setState(() => _saving = false);
          return;
        }
      }
      final out = await offer.save(name, held);
      if (!mounted) return;
      setState(() {
        _saving = false;
        if (out.ok) {
          _savedAs = name;
          _revealed = false;
        } else {
          _error = out.message;
        }
      });
    } on Object {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = "Noted couldn't save the name.";
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final m = NotedMetrics.of(context);
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final p = widget.keyPrefix;
    final offer = widget.offer;
    return AlertDialog(
      title: Text('Code for ${widget.label}', key: ValueKey('$p-title')),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding: EdgeInsets.all(m.space3),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerLow,
                  border: Border.all(color: scheme.outlineVariant),
                  borderRadius: BorderRadius.circular(m.radiusMd),
                ),
                child: _revealed
                    ? SelectableText(
                        widget.code,
                        key: ValueKey(p),
                        style: text.bodyMedium?.copyWith(fontFamily: 'monospace'),
                      )
                    : Text(
                        'Hidden.',
                        key: ValueKey('$p-hidden'),
                        style: text.bodyMedium,
                      ),
              ),
              SizedBox(height: m.space2),
              Text(
                _savedAs == null
                    ? 'Copy it now: Noted shows it only once. It works only on this computer.'
                    : 'Shown here until you close this dialog. It works only on this computer.',
                key: ValueKey('$p-note'),
                style: text.bodySmall,
              ),
              if (offer?.unavailableText case final why?) ...[
                SizedBox(height: m.space3),
                Text(
                  why,
                  key: ValueKey('$p-no-alias'),
                  style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ] else if (offer != null) ...[
                if (offer.notice case final note?) ...[
                  SizedBox(height: m.space3),
                  Text(
                    note,
                    key: ValueKey('$p-alias-notice'),
                    style: text.bodySmall?.copyWith(color: scheme.error),
                  ),
                ],
                SizedBox(height: m.space3),
                Text(
                  "Any AI app on this computer that uses Noted's server can then use this name.",
                  style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
                SizedBox(height: m.space2),
                if (widget.alsoRemoved.isNotEmpty) ...[
                  Text(
                    'These names of the earlier code were removed with it: ${widget.alsoRemoved.map((n) => '"$n"').join(', ')}.',
                    key: ValueKey('$p-removed'),
                    style: text.bodySmall,
                  ),
                  SizedBox(height: m.space2),
                ],
                if (_savedAs == null)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: TextField(
                          key: ValueKey('$p-alias'),
                          controller: _name,
                          enabled: !_saving,
                          decoration: InputDecoration(
                            labelText: 'Save for a local AI as…',
                            // Under a name taken from the code this one replaces.
                            helperText: widget.prefill != null && _name.text == widget.prefill
                                ? 'Name of the replaced code'
                                : null,
                          ),
                          onChanged: (_) => setState(() => _error = null),
                          onSubmitted: (_) => _save(),
                        ),
                      ),
                      SizedBox(width: m.space2),
                      Padding(
                        padding: EdgeInsets.only(top: m.space2),
                        child: FilledButton(
                          key: ValueKey('$p-alias-save'),
                          onPressed: _saving || _name.text.trim().isEmpty ? null : _save,
                          child: const Text('Save'),
                        ),
                      ),
                    ],
                  )
                else
                  Row(
                    children: [
                      Icon(Icons.check_rounded, size: m.icon, color: scheme.primary),
                      SizedBox(width: m.space2),
                      Expanded(
                        child: Text('Saved as "$_savedAs"', key: ValueKey('$p-alias-saved'), style: text.bodyMedium),
                      ),
                      // At least one width for both words, so the row doesn't re-wrap, and
                      // more when large text needs it.
                      ConstrainedBox(
                        constraints: const BoxConstraints(minWidth: 88),
                        child: TextButton(
                          key: ValueKey('$p-show'),
                          onPressed: () => setState(() => _revealed = !_revealed),
                          child: Text(_revealed ? 'Hide' : 'Show'),
                        ),
                      ),
                    ],
                  ),
                if (_error != null) ...[
                  SizedBox(height: m.space2),
                  Text(_error!, key: ValueKey('$p-alias-error'), style: TextStyle(color: scheme.error)),
                ],
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton.icon(
          key: ValueKey(widget.copyKey),
          onPressed: _copy,
          icon: Icon(
            _copied ? Icons.check_rounded : Icons.copy_rounded,
            size: m.icon,
            color: scheme.onSurfaceVariant,
          ),
          label: Text(_copied ? 'Copied' : 'Copy'),
        ),
        FilledButton(
          key: ValueKey('$p-done'),
          onPressed: _saving ? null : widget.onDone,
          child: const Text('Done'),
        ),
      ],
    );
  }
}
