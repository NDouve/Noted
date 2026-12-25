// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'tracker_support.dart';

/// Applies [ops] as one undo step: null when done, else the reason it was
/// refused (plain text).
typedef TrackerApply = String? Function(List<FlowOp> ops);

/// Opens the item editor for [itemId]: Type, Priority, the suggested phase and
/// a brief's fields for a work item; the phase commands, the exit line and the
/// cap for a phase. [data] gives the box's data now, [apply] commits, and
/// [offReason] (when set) turns every control off and says why. With [canvas], the
/// page's, what is typed is an open editor of box [boxId] on it.
Future<void> showTrackerItemDialog(
  BuildContext context, {
  required String itemId,
  required FlowData Function() data,
  required TrackerApply apply,
  String? offReason,
  CanvasController? canvas,
  String? boxId,
}) => showDialog<void>(
  context: context,
  builder: (_) => TrackerItemDialog(itemId: itemId, data: data, apply: apply, offReason: offReason, canvas: canvas, boxId: boxId),
);

/// The item editor (see [showTrackerItemDialog]). Edits to the fields are kept
/// in the dialog and saved together by Save, as one undo step; each command (a
/// phase's state, the exit line met, a brief's decision) is one undo step of
/// its own, committed at once. While the fields hold changes they are registered
/// with [canvas]: a page that saves, closes or locks takes them first. Close drops
/// them, and puts back what the page took; a notice says what it couldn't.
class TrackerItemDialog extends StatefulWidget {
  const TrackerItemDialog({super.key, required this.itemId, required this.data, required this.apply, this.offReason, this.canvas, this.boxId});

  final String itemId;
  final FlowData Function() data;
  final TrackerApply apply;
  final String? offReason;
  final CanvasController? canvas;
  final String? boxId;

  @override
  State<TrackerItemDialog> createState() => _TrackerItemDialogState();
}

// One field of the editor: its value in an item, and in the editor.
typedef _Field = ({String label, String key, bool brief, Object? Function(FlowItem i) of, Object? mine});

class _TrackerItemDialogState extends State<TrackerItemDialog> {
  String? _error;
  late String? _type, _priority, _suggested, _size;
  late final TextEditingController _exit, _cap, _goal, _outcome, _briefExit;
  String? _laterPick;
  late FlowItem _first;

  // The fields saved from here since, by label: the value each has had since.
  final Map<String, Object?> _saved = {};

  FlowItem? get _item => widget.data().itemsById[widget.itemId];

  @override
  void initState() {
    super.initState();
    // The caller opens the dialog for an item that exists; one that is gone by
    // now is shown as gone.
    final i = _item ?? FlowItem({'id': widget.itemId, 'title': ''});
    _first = i;
    _type = i.type;
    _priority = i.priority;
    _suggested = i.suggestedPhase;
    final b = i.brief;
    _size = b?['size'] is String ? b!['size']! as String : null;
    _exit = TextEditingController(text: i.exit);
    _cap = TextEditingController(text: i.fields['cap'] is int ? '${i.fields['cap']}' : '');
    _goal = TextEditingController(text: b?['goal'] is String ? b!['goal']! as String : '');
    _outcome = TextEditingController(text: b?['outcome'] is String ? b!['outcome']! as String : '');
    _briefExit = TextEditingController(text: b?['exit'] is String ? b!['exit']! as String : '');
    for (final c in [_exit, _cap, _goal, _outcome, _briefExit]) {
      c.addListener(_register);
    }
  }

  CanvasController? _registered;

  // Registers the changed fields with the page's canvas, or takes them back when
  // nothing is changed any more.
  void _register() {
    final canvas = widget.canvas;
    final i = _item;
    if (canvas == null || canvas.isDisposed || !_on || i == null || !_fields(i).any(_changed)) return _unregister();
    if (_registered != null) return;
    canvas.addEditorCommit(_commitDraft, boxId: widget.boxId);
    _registered = canvas;
  }

  void _unregister() {
    _registered?.removeEditorCommit(_commitDraft);
    _registered = null;
  }

  @override
  void dispose() {
    _unregister();
    _exit.dispose();
    _cap.dispose();
    _goal.dispose();
    _outcome.dispose();
    _briefExit.dispose();
    super.dispose();
  }

  bool get _on => widget.offReason == null;

  // Runs [ops] as one undo step and shows the refusal, if any.
  void _run(List<FlowOp> ops) {
    if (!_on) return;
    final why = widget.apply(ops);
    setState(() => _error = why);
  }

  void _runBuilt(TrackerOpsResult r) {
    if (r.ops == null) {
      setState(() => _error = r.refusal);
    } else {
      _run(r.ops!);
    }
  }

  String? _text(TextEditingController c) => c.text.trim().isEmpty ? null : c.text;

  // The text typed in the dialog and not saved.
  String get _typed => [
    for (final f in _fields(_first))
      if (_changed(f) && f.mine is String && !const {'type', 'priority', 'suggestedPhase', 'size'}.contains(f.key)) f.mine! as String,
  ].join('\n');

  // The fields the dialog has for [i], as they are in the editor.
  List<_Field> _fields(FlowItem i) {
    if (i.trackerKind == FlowItemKind.phase) {
      final capText = _cap.text.trim();
      return [
        (label: 'Exit line', key: 'exit', brief: false, of: (x) => x.exit.isEmpty ? null : x.exit, mine: _exit.text.isEmpty ? null : _exit.text),
        // Text that isn't a cap stays text.
        (label: 'Cap', key: 'cap', brief: false, of: (x) => x.fields['cap'] is int ? x.fields['cap'] : null, mine: capText.isEmpty ? null : int.tryParse(capText) ?? capText),
      ];
    }
    _Field brief(String key, String label, String? mine) =>
        (label: label, key: key, brief: true, of: (x) => x.brief?[key] is String ? x.brief![key] : null, mine: mine);
    return [
      (label: 'Type', key: 'type', brief: false, of: (x) => x.type, mine: _type),
      (label: 'Priority', key: 'priority', brief: false, of: (x) => x.priority, mine: _priority),
      (label: 'Suggested phase', key: 'suggestedPhase', brief: false, of: (x) => x.suggestedPhase, mine: _suggested),
      if (i.isBrief) ...[
        brief('goal', 'Goal', _text(_goal)),
        brief('outcome', 'Outcome', _text(_outcome)),
        brief('exit', 'Exit', _text(_briefExit)),
        brief('size', 'Size', _size),
      ],
    ];
  }

  // What [f] held when the dialog opened, or since it was saved from here.
  Object? _opened(_Field f) => _saved.containsKey(f.label) ? _saved[f.label] : f.of(_first);

  bool _changed(_Field f) => f.mine != _opened(f);

  static bool _badCap(_Field f) => f.key == 'cap' && f.mine != null && (f.mine is! int || (f.mine! as int) < 0);

  // The ops that save [fields] in item [id].
  static List<FlowOp> _opsOf(String id, List<_Field> fields) {
    Map<String, Object?> of({required bool brief}) => {
      for (final f in fields)
        if (f.brief == brief) f.key: f.mine,
    };
    final plain = of(brief: false);
    final brief = of(brief: true);
    return [
      if (plain.isNotEmpty) FlowWireOp.updateItem(id, plain),
      if (brief.isNotEmpty) FlowWireOp.setBrief(id, brief),
    ];
  }

  // Save writes the fields the user changed since the dialog opened, each only
  // while the item still holds the value it had then: a field that was changed
  // elsewhere meanwhile is refused (nothing is written, the text stays) rather
  // than overwritten with a stale value.
  void _save() {
    final i = _item;
    if (i == null) {
      setState(() => _error = 'The item is gone.');
      return;
    }
    final changed = _fields(i).where(_changed).toList();
    if (changed.any(_badCap)) {
      setState(() => _error = 'The cap is a whole number.');
      return;
    }
    final clashes = [
      for (final f in changed)
        if (f.of(i) != _opened(f)) f.label,
    ];
    if (clashes.isNotEmpty) {
      setState(() => _error = '${clashes.join(', ')} changed elsewhere since you opened this. Nothing was saved and your text is kept; close this and open the item again to see the new value.');
      return;
    }
    if (changed.isNotEmpty) {
      _run(_opsOf(i.id, changed));
      if (_error != null || !mounted) return;
    }
    _isSaved = true;
    Navigator.of(context).maybePop();
  }

  // The page is about to be saved, closed or locked: what can be stored of the
  // changes is committed now, and the dialog stays. What can't be (the field was
  // changed elsewhere, or the tracker refuses it) stays in the dialog, which says
  // so.
  void _commitDraft() {
    if (!mounted) return;
    final i = _item;
    final left = <String>[];
    if (i != null) {
      final ready = <_Field>[];
      for (final f in _fields(i).where(_changed)) {
        if (_badCap(f)) {
          left.add('${f.label}: it is a whole number.');
        } else if (f.of(i) != _opened(f)) {
          left.add('${f.label}: it changed elsewhere since you opened this.');
        } else {
          ready.add(f);
        }
      }
      void saved(_Field f) => _saved[f.label] = f.mine;
      if (ready.isNotEmpty) {
        if (widget.apply(_opsOf(i.id, ready)) == null) {
          ready.forEach(saved);
        } else {
          // Refused together: each by itself.
          for (final f in ready) {
            final why = widget.apply(_opsOf(i.id, [f]));
            why == null ? saved(f) : left.add('${f.label}: $why');
          }
        }
      }
    }
    setState(() => _error = left.isEmpty ? null : 'Not saved yet, your text is kept here. ${left.join(' ')}');
    if (left.isEmpty) _unregister();
  }

  bool _isSaved = false;

  // Closed other than by Save: each field [_commitDraft] stored gets the value it
  // had when the dialog opened, if the item still holds what was stored.
  void _takeBack() {
    if (_isSaved || _saved.isEmpty) return;
    final i = _item;
    final back = <_Field>[];
    final left = <String>[];
    for (final f in _fields(_first)) {
      if (!_saved.containsKey(f.label) || _saved[f.label] == f.of(_first)) continue;
      if (i == null || f.of(i) != _saved[f.label]) {
        left.add(f.label);
      } else {
        back.add((label: f.label, key: f.key, brief: f.brief, of: f.of, mine: f.of(_first)));
      }
    }
    var why = i == null ? 'the item is gone' : 'it changed elsewhere';
    if (back.isNotEmpty) {
      final refused = widget.apply(_opsOf(widget.itemId, back));
      if (refused != null) {
        left.addAll([for (final f in back) f.label]);
        why = refused;
      }
    }
    if (left.isEmpty) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(content: Text('${left.join(', ')}: not put back as before you opened the item ($why).')),
    );
  }

  Widget _chips<T>(String keyPrefix, List<(T?, String, String)> entries, T? current, ValueChanged<T?> onPick) => Wrap(
    spacing: 6,
    runSpacing: 4,
    children: [
      for (final (v, label, tip) in entries)
        Tooltip(
          message: tip,
          child: ChoiceChip(
            key: ValueKey('$keyPrefix-${v ?? 'none'}'),
            label: Text(label),
            selected: current == v,
            onSelected: _on
                ? (_) {
                    onPick(v);
                    _register();
                  }
                : null,
          ),
        ),
    ],
  );

  // Closed (by Close, Escape or a click outside): what isn't saved is dropped.
  @override
  Widget build(BuildContext context) => PopScope(
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) return;
      _unregister();
      _takeBack();
    },
    child: _dialog(context),
  );

  Widget _dialog(BuildContext context) {
    final d = widget.data();
    final i = _item;
    if (i == null) {
      return AlertDialog(
        key: const ValueKey('flow-item-dialog'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('The item is gone.', key: ValueKey('flow-item-gone')),
            // What was typed can still be copied.
            if (_typed.isNotEmpty) SelectableText(_typed, key: const ValueKey('flow-item-typed')),
          ],
        ),
        actions: [TextButton(key: const ValueKey('flow-item-close'), onPressed: () => Navigator.of(context).maybePop(), child: const Text('Close'))],
      );
    }
    final isPhase = i.trackerKind == FlowItemKind.phase;
    final children = <Widget>[
      if (widget.offReason != null)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(widget.offReason!, key: const ValueKey('flow-item-off'), style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ),
    ];
    if (isPhase) {
      children.addAll(_phase(d, i));
    } else if (i.trackerKind == null) {
      children.addAll(_work(d, i));
    } else {
      children.add(const Text('A section has no Type or Priority.'));
    }
    if (_error != null) {
      children.add(Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(_error!, key: const ValueKey('flow-item-error'), style: TextStyle(color: Theme.of(context).colorScheme.error)),
      ));
    }
    return AlertDialog(
      key: const ValueKey('flow-item-dialog'),
      title: Text(flowOneLine(_first.title.isEmpty ? 'Untitled' : _first.title), maxLines: 2, overflow: TextOverflow.ellipsis),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: children)),
      ),
      actions: [
        TextButton(key: const ValueKey('flow-item-close'), onPressed: () => Navigator.of(context).maybePop(), child: const Text('Close')),
        if (i.trackerKind != FlowItemKind.inbox && i.trackerKind != FlowItemKind.triage)
          FilledButton(key: const ValueKey('flow-item-save'), onPressed: _on ? _save : null, child: const Text('Save')),
      ],
    );
  }

  Widget _label(String t) => Padding(
    padding: const EdgeInsets.only(top: 12, bottom: 4),
    child: Text(t, style: Theme.of(context).textTheme.labelMedium),
  );

  List<Widget> _work(FlowData d, FlowItem i) {
    final phases = d.phases;
    return [
      _label('Type'),
      _chips<String>('flow-type', [
        (null, 'None', 'No Type'),
        for (final e in flowTypeTitles.entries) (e.key, e.value, 'Type: ${e.value}'),
      ], _type, (v) => setState(() => _type = v)),
      _label('Priority'),
      _chips<String>('flow-priority', [
        (null, 'None', 'No Priority'),
        for (final e in flowPriorityTitles.entries) (e.key, flowPriorityLabels[e.key]!, e.value),
      ], _priority, (v) => setState(() => _priority = v)),
      if (phases.isNotEmpty) ...[
        _label('Suggested phase'),
        _chips<String>('flow-suggested', [
          (null, 'None', 'No suggested phase'),
          for (final p in phases) (p.id, flowOneLine(p.title), 'Suggest ${flowOneLine(p.title)}'),
        ], _suggested, (v) => setState(() => _suggested = v)),
      ],
      if (i.isBrief) ..._brief(d, i),
      if (flowCanMakePhase(d, i)) ...[
        _label('Phase'),
        Align(
          alignment: Alignment.centerLeft,
          child: Tooltip(
            message: 'Turn this top-level item into a Later phase. Unsaved edits above stay in this dialog.',
            child: OutlinedButton(
              key: const ValueKey('flow-make-phase'),
              onPressed: _on ? () => _runBuilt(trackerMakePhaseOps(widget.data(), i.id)) : null,
              child: const Text('Make this a phase'),
            ),
          ),
        ),
      ],
    ];
  }

  List<Widget> _brief(FlowData d, FlowItem i) {
    final later = flowLaterPhases(d);
    Widget field(String key, String label, TextEditingController c) => Padding(
      padding: const EdgeInsets.only(top: 8),
      child: TextField(
        key: ValueKey(key),
        controller: c,
        enabled: _on,
        minLines: 1,
        maxLines: 4,
        decoration: InputDecoration(labelText: label, isDense: true, border: const OutlineInputBorder()),
      ),
    );
    return [
      _label('Brief'),
      field('flow-brief-goal', 'Goal', _goal),
      field('flow-brief-outcome', 'Outcome', _outcome),
      field('flow-brief-exit', 'Exit', _briefExit),
      _label('Size'),
      _chips<String>('flow-brief-size', [
        (null, 'None', 'No size'),
        for (final s in const ['S', 'M', 'L']) (s, s, 'Size $s'),
      ], _size, (v) => setState(() => _size = v)),
      _label('Decision: ${i.briefDecision}'),
      if (later.length > 1)
        _chips<String>('flow-later-pick', [for (final p in later) (p.id, flowOneLine(p.title), 'Move the ideas to ${flowOneLine(p.title)}')], _laterPick, (v) => setState(() => _laterPick = v)),
      Wrap(
        spacing: 8,
        children: [
          OutlinedButton(
            key: const ValueKey('flow-brief-now'),
            onPressed: _on ? () => _runBuilt(trackerBriefOps(widget.data(), i.id, 'now')) : null,
            child: const Text('Now'),
          ),
          OutlinedButton(
            key: const ValueKey('flow-brief-later'),
            onPressed: _on ? () => _runBuilt(trackerBriefOps(widget.data(), i.id, 'later', laterPhase: _laterPick)) : null,
            child: const Text('Later'),
          ),
          OutlinedButton(
            key: const ValueKey('flow-brief-cut'),
            onPressed: _on ? () => _runBuilt(trackerBriefOps(widget.data(), i.id, 'cut')) : null,
            child: const Text('Cut'),
          ),
        ],
      ),
    ];
  }

  List<Widget> _phase(FlowData d, FlowItem i) {
    final state = i.trackerState;
    Widget cmd(String key, String label, String to) => OutlinedButton(
      key: ValueKey(key),
      onPressed: _on && state != to ? () => _run([FlowWireOp.updateItem(i.id, {'state': to})]) : null,
      child: Text(label),
    );
    final open = d.itemsUnder(i.id).where((x) => !d.isClosed(x)).length;
    return [
      _label('Phase: ${state ?? 'no state'}'),
      Wrap(
        spacing: 8,
        children: [
          cmd('flow-phase-active', 'Activate', FlowPhaseStateValue.active),
          cmd('flow-phase-later', 'Move to Later', FlowPhaseStateValue.later),
          cmd('flow-phase-done', 'Mark Done', FlowPhaseStateValue.done),
        ],
      ),
      Padding(padding: const EdgeInsets.only(top: 4), child: Text('$open open ${open == 1 ? 'item' : 'items'}')),
      _label('Exit line'),
      TextField(
        key: const ValueKey('flow-phase-exit'),
        controller: _exit,
        enabled: _on,
        minLines: 2,
        maxLines: 8,
        decoration: const InputDecoration(isDense: true, border: OutlineInputBorder()),
        onChanged: (_) => setState(() {}),
      ),
      CheckboxListTile(
        key: const ValueKey('flow-phase-exit-met'),
        contentPadding: EdgeInsets.zero,
        controlAffinity: ListTileControlAffinity.leading,
        title: const Text('Exit line met'),
        subtitle: _exit.text != i.exit ? const Text('Save the exit line first.') : null,
        value: i.exitConfirmed,
        onChanged: _on && i.exit.isNotEmpty && _exit.text == i.exit
            ? (v) => _run([FlowWireOp.updateItem(i.id, {'exitConfirmed': v == true ? flowExitHash(i.exit) : null})])
            : null,
      ),
      _label('Cap (open items)'),
      SizedBox(
        width: 120,
        child: TextField(
          key: const ValueKey('flow-phase-cap'),
          controller: _cap,
          enabled: _on,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(isDense: true, border: const OutlineInputBorder(), hintText: '$flowDefaultCap'),
        ),
      ),
    ];
  }
}
