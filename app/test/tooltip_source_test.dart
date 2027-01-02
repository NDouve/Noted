// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Source test: a control with a tooltip has a semantics node of its own, so
// that Windows takes the update that shows the tooltip (why: TooltipAnchor).
// - `Tooltip` is built by NotedTooltip only.
// - A `PopupMenuButton` with a `child` builds a bare Tooltip around it, so it
//   is the child of a TooltipAnchor, or has the tooltip ''. With an `icon` it
//   is an IconButton, which makes its own node.
//
// - No tooltip is written inside an ExcludeSemantics (or excludeSemantics:
//   true), nor with a node of its own inside a MergeSemantics: its node isn't
//   sent then. Only what is written in one expression is seen.
//
// The third-party packages are not scanned: their toolbars aren't used.

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';

/// What breaks the rule in [source], as `line: what`.
List<String> bareTooltips(String source) {
  final unit = parseString(content: source, throwIfDiagnostics: false);
  final found = <String>[];
  unit.unit.accept(_Finder((node, what) => found.add('${unit.lineInfo.getLocation(node.offset).lineNumber}: $what')));
  return found;
}

class _Finder extends RecursiveAstVisitor<void> {
  _Finder(this.report);

  final void Function(AstNode node, String what) report;

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (node.target == null) _check(node, node.methodName.name, node.argumentList);
    super.visitMethodInvocation(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    _check(node, node.constructorName.type.name.lexeme, node.argumentList);
    super.visitInstanceCreationExpression(node);
  }

  void _check(AstNode node, String name, ArgumentList arguments) {
    if (name == 'Tooltip' || name == 'RawTooltip') report(node, name);
    final named = {
      for (final a in arguments.arguments.whereType<NamedArgument>()) a.name.lexeme: a.argumentExpression.toSource(),
    };
    if (named.containsKey('tooltip') || const {'NotedTooltip', 'TooltipAnchor'}.contains(name)) {
      final cut = _cutOff(node, own: named['ownNode'] != 'false');
      if (cut != null) report(node, '$name under $cut');
    }
    if (name != 'PopupMenuButton' || !named.containsKey('child') || named['tooltip'] == "''") return;
    if (_call(node.parent?.parent?.parent)?.$1 != 'TooltipAnchor') report(node, name);
  }

  /// The widget around [node], in the same expression, that keeps its node out
  /// of the semantics tree.
  static String? _cutOff(AstNode node, {required bool own}) {
    for (AstNode? a = node.parent; a != null && a is! FunctionBody; a = a.parent) {
      if (_call(a) case (final name, final arguments)) {
        if (name == 'ExcludeSemantics' || own && name == 'MergeSemantics') return name;
        if (arguments.arguments.any((x) => x.toSource() == 'excludeSemantics: true')) return 'excludeSemantics';
      }
    }
    return null;
  }

  static (String, ArgumentList)? _call(AstNode? node) => switch (node) {
    MethodInvocation(:final methodName, :final argumentList) => (methodName.name, argumentList),
    InstanceCreationExpression(:final constructorName, :final argumentList) => (
      constructorName.type.name.lexeme,
      argumentList,
    ),
    _ => null,
  };
}

void main() {
  test('finds a bare Tooltip and a menu button that builds one', () {
    String build(String body) => 'final w = $body;';
    expect(bareTooltips(build("Tooltip(message: 'a', child: b)")), ['1: Tooltip']);
    expect(bareTooltips(build("const Tooltip(message: 'a', child: b)")), ['1: Tooltip']);
    expect(bareTooltips(build("NotedTooltip(message: 'a', child: b)")), isEmpty);
    expect(bareTooltips(build("PopupMenuButton<int>(tooltip: 'a', child: b)")), ['1: PopupMenuButton']);
    expect(bareTooltips(build('PopupMenuButton<int>(child: b)')), ['1: PopupMenuButton']);
    expect(bareTooltips(build("PopupMenuButton<int>(tooltip: '', child: b)")), isEmpty);
    expect(bareTooltips(build("PopupMenuButton<int>(tooltip: 'a', icon: b)")), isEmpty);
    expect(bareTooltips(build("TooltipAnchor(child: PopupMenuButton<int>(tooltip: 'a', child: b))")), isEmpty);
    for (final (around, name) in [
      ('ExcludeSemantics(child: ', 'ExcludeSemantics'),
      ('MergeSemantics(child: ', 'MergeSemantics'),
      ('Semantics(excludeSemantics: true, child: ', 'excludeSemantics'),
    ]) {
      expect(bareTooltips(build("${around}Row(children: [NotedTooltip(message: 'a', child: b)]))")), ['1: NotedTooltip under $name']);
      expect(bareTooltips(build("${around}IconButton(tooltip: 'a', icon: b))")), ['1: IconButton under $name']);
    }
    expect(bareTooltips(build("MergeSemantics(child: NotedTooltip(message: 'a', ownNode: false, child: b))")), isEmpty);
    expect(bareTooltips(build("Center(child: PopupMenuButton<int>(tooltip: 'a', child: b))")), ['1: PopupMenuButton']);
  });

  test('every tooltip of the app and its boxes has a node of its own', () {
    final root = Directory.current.parent.path;
    final found = <String>[];
    var files = 0;
    for (final top in ['$root/app/lib', '$root/packages']) {
      for (final f in Directory(top).listSync(recursive: true).whereType<File>()) {
        final path = f.path.replaceAll(r'\', '/').substring(root.length + 1);
        if (!path.endsWith('.dart') || !path.contains('/lib/')) continue;
        if (path.startsWith('packages/third_party/') || path.contains('/build/') || path.contains('/.dart_tool/')) continue;
        if (path == 'packages/noted_canvas/lib/src/noted_tooltip.dart') continue;
        files++;
        found.addAll([for (final b in bareTooltips(f.readAsStringSync())) '$path:$b']);
      }
    }
    expect(files, greaterThan(200));
    expect(found, isEmpty, reason: 'use NotedTooltip, or put the button in a TooltipAnchor');
  });
}
