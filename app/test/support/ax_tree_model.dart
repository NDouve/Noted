// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

/// The rules by which Flutter's Windows engine takes a semantics update into
/// its accessibility tree, as far as they concern which node is whose child
/// (`accessibility_bridge.cc`, `CommitUpdates`, and `ax_tree.cc`,
/// `Unserialize`, in 3.47.8). The engine logs a refused update as "Failed to
/// update ui::AXTree" and keeps a stale tree from then on, and a program that
/// reads the window can then crash the app.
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

/// A test binding that also gives every semantics update to an [AxTreeModel].
class AxModelBinding extends AutomatedTestWidgetsFlutterBinding {
  static AxModelBinding ensureInitialized() => _instance ??= AxModelBinding();
  static AxModelBinding? _instance;

  AxTreeModel model = AxTreeModel();

  @override
  ui.SemanticsUpdateBuilder createSemanticsUpdateBuilder() =>
      _RecordingBuilder(super.createSemanticsUpdateBuilder(), (update) => model.commit(update));
}

class _RecordingBuilder implements ui.SemanticsUpdateBuilder {
  _RecordingBuilder(this._real, this._done);

  final ui.SemanticsUpdateBuilder _real;
  final void Function(Map<int, List<int>>) _done;
  final Map<int, List<int>> _update = {};

  @override
  ui.SemanticsUpdate build() {
    _done(_update);
    return _real.build();
  }

  @override
  Object? noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #updateNode) {
      _update[invocation.namedArguments[#id] as int] = [
        ...invocation.namedArguments[#childrenInTraversalOrder] as List<int>,
      ];
      Function.apply(_real.updateNode, const [], invocation.namedArguments);
      return null;
    }
    if (invocation.memberName == #updateCustomAction) {
      Function.apply(_real.updateCustomAction, const [], invocation.namedArguments);
      return null;
    }
    return super.noSuchMethod(invocation);
  }
}
