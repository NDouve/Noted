// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'steward_codecs.dart';

/// The steward box (0237): the rules the steward follows, its connected
/// stewards and whether it may write while Noted is closed. Codes are issued
/// and revoked by the app (they are box settings, never an undo step); this
/// view shows them and edits the rules.
final class StewardBoxModule extends BoxModule<StewardBoxData> {
  const StewardBoxModule({this.codec = const StewardBoxCodec()});

  @override
  final BoxCodec<StewardBoxData> codec;

  @override
  Widget buildEditor(BuildContext context, BoxContext<StewardBoxData> box) => _StewardBox(box: box, editable: true);

  @override
  Widget buildView(BuildContext context, BoxContext<StewardBoxData> box) => _StewardBox(box: box, editable: false);
}

/// The steward's inbox (0237): entries the steward and the user made. Filing,
/// dismissing and the delete button of a delete request are the app's.
final class StewardInboxModule extends BoxModule<StewardInboxData> {
  const StewardInboxModule();

  @override
  BoxCodec<StewardInboxData> get codec => const StewardInboxCodec();

  @override
  Widget buildEditor(BuildContext context, BoxContext<StewardInboxData> box) => _Inbox(data: box.data);

  @override
  Widget buildView(BuildContext context, BoxContext<StewardInboxData> box) => _Inbox(data: box.data);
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
  const _StewardBox({required this.box, required this.editable});

  final BoxContext<StewardBoxData> box;
  final bool editable;

  @override
  State<_StewardBox> createState() => _StewardBoxState();
}

class _StewardBoxState extends State<_StewardBox> {
  late final TextEditingController _rules;
  late StewardBoxData _shown;

  @override
  void initState() {
    super.initState();
    _shown = widget.box.data;
    _rules = TextEditingController(text: stewardRulesText(_shown));
  }

  @override
  void didUpdateWidget(_StewardBox old) {
    super.didUpdateWidget(old);
    final d = widget.box.data;
    if (identical(d, _shown)) return;
    final text = stewardRulesText(d);
    _shown = d;
    if (_rules.text.trimRight() != text) _rules.text = text;
  }

  @override
  void dispose() {
    _rules.dispose();
    super.dispose();
  }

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
    return Padding(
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
              Text(c.label.isEmpty ? 'Unnamed steward' : c.label, key: ValueKey('steward-code-${c.id}'), style: text.bodySmall),
          Text(
            d.closedWrites ? 'Writes while Noted is closed: allowed' : 'Writes while Noted is closed: off',
            key: const ValueKey('steward-closed'),
            style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

class _Inbox extends StatelessWidget {
  const _Inbox({required this.data});

  final StewardInboxData data;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final open = [for (final e in data.entries) if (e.status == 'open') e];
    return Padding(
      padding: const EdgeInsets.all(8),
      child: ListView(
        shrinkWrap: true,
        children: [
          Text('Inbox', style: text.titleSmall),
          if (open.isEmpty) Text('Nothing waiting.', key: const ValueKey('steward-inbox-empty'), style: text.bodySmall),
          for (final e in open)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Text('[${e.type}] ${e.text}', key: ValueKey('steward-entry-${e.id}'), style: text.bodySmall),
            ),
        ],
      ),
    );
  }
}
