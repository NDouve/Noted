// Temporary: Noted with a model of the engine's accessibility tree in it, which
// prints what the first refused updates were about.
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'main.dart' as app;

class AxTreeModel {
  Map<int, List<int>> _children = {};
  Map<int, int> _parent = {};

  /// What the engine would have logged, one per refused update.
  final List<String> refused = [];

  int updates = 0;

  void commit(Map<int, List<int>> update) {
    updates++;
    final removal = <int, List<int>>{};
    for (final MapEntry(key: id, value: children) in update.entries) {
      for (final child in children) {
        if (!_children.containsKey(child)) continue;
        final parent = _parent[child];
        if (parent == null || parent == id) continue;
        (removal[parent] ??= [..._children[parent]!]).remove(child);
      }
    }
    if (removal.isNotEmpty) {
      final error = _apply(removal);
      if (error != null) {
        refused.add('removing moved nodes: $error');
        return;
      }
    }
    final pending = {...update};
    final lists = <List<int>>[];
    void take(int id, List<int> into) {
      into.add(id);
      for (final child in update[id]!) {
        if (pending.containsKey(child)) {
          take(child, into);
          pending.remove(child);
        }
      }
    }

    while (pending.isNotEmpty) {
      final id = pending.keys.first;
      final list = <int>[];
      take(id, list);
      lists.add(list);
      pending.remove(id);
    }
    final error = _apply({
      for (final list in lists.reversed)
        for (final id in list) id: update[id]!,
    });
    if (error != null) refused.add(error);
  }

  String? _apply(Map<int, List<int>> nodes) {
    final children = {..._children};
    final parent = {..._parent};
    final uninitialised = <int>{};
    void destroy(int id) {
      for (final child in children.remove(id) ?? const <int>[]) {
        if (parent[child] == id) destroy(child);
      }
      parent.remove(id);
      uninitialised.remove(id);
    }

    for (final MapEntry(key: id, value: next) in nodes.entries) {
      if (!children.containsKey(id)) {
        if (_children.isNotEmpty) return '$id will not be in the tree and is not the new root';
        children[id] = [];
      }
      final old = children[id]!;
      for (final child in old) {
        if (!next.contains(child)) destroy(child);
      }
      for (final child in next) {
        if (old.contains(child)) continue;
        if (children.containsKey(child)) {
          return 'Node $child is not marked for destruction, would be reparented to $id';
        }
        children[child] = [];
        parent[child] = id;
        uninitialised.add(child);
      }
      children[id] = next;
      uninitialised.remove(id);
    }
    if (uninitialised.isNotEmpty) return 'Nodes left pending by the update: ${uninitialised.join(' ')}';
    _children = children;
    _parent = parent;
    return null;
  }
}


class _Binding extends WidgetsFlutterBinding {
  final model = AxTreeModel();
  final about = <int, String>{};
  final recent = <String>[];
  int told = 0;

  @override
  ui.SemanticsUpdateBuilder createSemanticsUpdateBuilder() => _Recorder(super.createSemanticsUpdateBuilder(), this);

  void done(Map<int, List<int>> update, Map<int, String> texts) {
    if (update.length > 1 || update.isNotEmpty) about.addAll(texts);
    final before = model.refused.length;
    final parents = {...model._parent};
    model.commit(update);
    recent.add('update ${model.updates}: ${[for (final e in update.entries) '${e.key}${e.value}'].join(' ')}');
    if (recent.length > 6) recent.removeAt(0);
    if (model.refused.length == before || told++ >= 3) return;
    final error = model.refused.last;
    stdoutLine('AXWHY refused in update ${model.updates}: $error');
    for (final r in recent) {
      stdoutLine('AXWHY   ${r.length > 1500 ? '${r.substring(0, 1500)}...' : r}');
    }
    for (final match in RegExp(r'\d+').allMatches(error).take(3)) {
      var id = int.parse(match[0]!);
      stdoutLine('AXWHY   node ${about[id]}');
      for (var up = 0; up < 8 && parents[id] != null; up++) {
        id = parents[id]!;
        stdoutLine('AXWHY     was under ${about[id]}');
      }
    }
    for (final e in update.entries) {
      stdoutLine('AXWHY   in it ${about[e.key]}');
      for (final c in e.value.take(12)) {
        stdoutLine('AXWHY       child ${about[c]}');
      }
    }
  }

  void stdoutLine(String s) => debugPrintSynchronously(s);
}

class _Recorder implements ui.SemanticsUpdateBuilder {
  _Recorder(this._real, this._b);
  final ui.SemanticsUpdateBuilder _real;
  final _Binding _b;
  final Map<int, List<int>> _update = {};
  final Map<int, String> _texts = {};

  @override
  ui.SemanticsUpdate build() {
    _b.done(_update, _texts);
    return _real.build();
  }

  @override
  Object? noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #updateNode) {
      final a = invocation.namedArguments;
      final id = a[#id] as int;
      _update[id] = [...a[#childrenInTraversalOrder] as List<int>];
      String cut(Object? s) => '$s'.replaceAll('\n', '|').substring(0, '$s'.length > 40 ? 40 : '$s'.length);
      final r = a[#rect] as ui.Rect;
      _texts[id] = '$id label "${cut(a[#label])}" tooltip "${cut(a[#tooltip])}" role ${a[#role]} parent ${a[#traversalParent]} size ${r.width.round()}x${r.height.round()} traversal ${a[#childrenInTraversalOrder]} hit ${a[#childrenInHitTestOrder]}';
      Function.apply(_real.updateNode, const [], a);
      return null;
    }
    if (invocation.memberName == #updateCustomAction) {
      Function.apply(_real.updateCustomAction, const [], invocation.namedArguments);
      return null;
    }
    return super.noSuchMethod(invocation);
  }
}

Future<void> main(List<String> args) async {
  _Binding();
  await app.main(args);
}
