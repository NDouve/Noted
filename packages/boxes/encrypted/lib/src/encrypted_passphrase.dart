// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

/// The shortest passphrase accepted for a new scope.
const int minPassphraseLength = 10;

/// What the passphrase dialog returns.
typedef PassphraseAnswer = ({String passphrase, bool remember});

/// Ends one passphrase dialog from outside: its fields are cleared and only
/// its own route is taken off. It stays [fired], so a dialog that had no frame
/// yet when it fired goes as soon as it gets one.
class PromptCancel extends ChangeNotifier {
  bool get fired => _fired;
  bool _fired = false;

  void fire() {
    if (_fired) return;
    _fired = true;
    notifyListeners();
  }
}

/// Asks for a passphrase. With [confirm] it asks twice and requires at least
/// [minPassphraseLength] characters (a new scope). [canRemember] offers
/// "Remember on this device" (off by default). Null when cancelled, by the user
/// or by [cancel].
Future<PassphraseAnswer?> showPassphraseDialog(
  BuildContext context, {
  required String title,
  required String message,
  String? note,
  String? error,
  bool confirm = false,
  bool canRemember = false,
  PromptCancel? cancel,
}) => showDialog<PassphraseAnswer>(
  context: context,
  builder: (_) => _PassphraseDialog(
    title: title,
    message: message,
    note: note,
    error: error,
    confirm: confirm,
    canRemember: canRemember,
    cancel: cancel,
  ),
);

class _PassphraseDialog extends StatefulWidget {
  const _PassphraseDialog({
    required this.title,
    required this.message,
    required this.note,
    required this.error,
    required this.confirm,
    required this.canRemember,
    required this.cancel,
  });

  final String title;
  final String message;
  final String? note;
  final String? error;
  final bool confirm;
  final bool canRemember;
  final PromptCancel? cancel;

  @override
  State<_PassphraseDialog> createState() => _PassphraseDialogState();
}

class _PassphraseDialogState extends State<_PassphraseDialog> {
  final TextEditingController _first = TextEditingController();
  final TextEditingController _second = TextEditingController();
  bool _remember = false;
  String? _problem;
  ModalRoute<Object?>? _route;

  @override
  void initState() {
    super.initState();
    _problem = widget.error;
    widget.cancel?.addListener(_cancelled);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
    if (widget.cancel?.fired ?? false) _cancelled();
  }

  // Not during a build: the fields and the navigator can't change then.
  void _cancelled() {
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) => _leave());
    } else {
      _leave();
    }
  }

  void _leave() {
    if (!mounted) return;
    _first.clear();
    _second.clear();
    final route = _route;
    if (route != null && route.isActive) Navigator.of(context).removeRoute(route);
  }

  @override
  void dispose() {
    widget.cancel?.removeListener(_cancelled);
    // The text is dropped with the controllers; clear them first so the
    // passphrase isn't left in a value something else still holds.
    _first.clear();
    _second.clear();
    _first.dispose();
    _second.dispose();
    super.dispose();
  }

  void _submit() {
    if (widget.cancel?.fired ?? false) return;
    final text = _first.text;
    if (text.isEmpty) return;
    if (widget.confirm) {
      if (text.length < minPassphraseLength) {
        setState(() => _problem = 'Use at least $minPassphraseLength characters.');
        return;
      }
      if (_second.text != text) {
        setState(() => _problem = 'The passphrases don’t match.');
        return;
      }
    }
    Navigator.of(context).pop<PassphraseAnswer>((passphrase: text, remember: _remember));
  }

  Widget _field(TextEditingController c, String label, Key key, {bool autofocus = false}) => TextField(
    key: key,
    controller: c,
    autofocus: autofocus,
    obscureText: true,
    autofillHints: null,
    autocorrect: false,
    enableSuggestions: false,
    enableIMEPersonalizedLearning: false,
    decoration: InputDecoration(labelText: label),
    onSubmitted: (_) => _submit(),
  );

  @override
  Widget build(BuildContext context) {
    // Emptied as the route closes by any way, so the frames that draw it
    // closing, and the field Flutter keeps after it, hold no passphrase. The
    // answer was read from the controller before the pop.
    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) return;
        _first.clear();
        _second.clear();
      },
      child: _dialog(context),
    );
  }

  Widget _dialog(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      key: const ValueKey('enc-passphrase-dialog'),
      title: Text(widget.title),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.message),
            if (widget.note != null) ...[
              const SizedBox(height: 8),
              Text(widget.note!, key: const ValueKey('enc-note')),
            ],
            const SizedBox(height: 12),
            _field(_first, 'Passphrase', const ValueKey('enc-passphrase'), autofocus: true),
            if (widget.confirm)
              _field(_second, 'Passphrase again', const ValueKey('enc-passphrase-confirm')),
            if (_problem != null) ...[
              const SizedBox(height: 8),
              Text(_problem!, key: const ValueKey('enc-error'), style: TextStyle(color: scheme.error)),
            ],
            if (widget.canRemember)
              CheckboxListTile(
                key: const ValueKey('enc-remember'),
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                value: _remember,
                onChanged: (v) => setState(() => _remember = v ?? false),
                title: const Text('Remember on this device'),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('enc-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(key: const ValueKey('enc-ok'), onPressed: _submit, child: const Text('OK')),
      ],
    );
  }
}
