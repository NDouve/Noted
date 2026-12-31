// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Source test: an operation over several files takes one CoordinationCheck and
// hands it to every step. In the notebook library (`notebook.dart` and its
// parts):
// - `captureCoordinationCheck` is never called inside a loop, a `catch` or a
//   `finally`, except in [_perFolder];
// - in the methods of [_operations], every call of one of [_steps] passes
//   `expect:`, and never one captured in the argument itself.
//
// The sources are parsed, not resolved: a step is known by its name, and a
// closure counts where it is written, so a check captured in a method that a
// loop calls is out of reach.

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';

/// Methods that take a check for each folder of a loop, with the reason.
const _perFolder = {
  '_listTemplatesNow': 'each folder is a scan of its own',
  '_landKeptAssetsNow':
      'the kept files of each page are an operation of its own',
};

/// The methods of the operations over several files.
const _operations = {
  // Move, by rename and by copy, and Delete the original.
  '_moveAcross', '_renameTree', '_renameOnePage', '_copyAcross', //
  '_deleteOriginals', '_deleteOneOriginal',
  // Delete and Undo, with the set-asides and their expiry.
  '_deleteGuarded', '_setAsideInPlace', '_moveDir', '_undoDeleteNow',
  '_putBackHeld', '_expireRecordNow', '_pruneSetAside',
  // Templates, and binders made from one.
  '_savePageAsTemplateNow', 'saveBinderAsTemplate', '_saveTemplate',
  '_undoTemplateSave', '_deleteTemplateNow', '_cleanTemplateAssets',
  '_instantiateBinder', 'createBinderFromTemplateInDefault', 'createBinder',
  // The copy beside a file, kept files and a merged conflict copy.
  '_publishConflictCopy', '_landKeptAssetsNow', '_landFiles',
  '_removeEmptyDirs', '_keepAndDeleteCopy',
};

/// What writes, moves or deletes, and takes the check as `expect:`.
const _steps = {
  'publishExclusive', 'replaceIfUnchanged', 'deleteFileIfMatches', //
  'deleteFileIfUnchanged', 'sweepAsideFiles', 'moveExclusive', 'moveTo',
  'saveNew', 'saveNewText', 'deleteIfUnchanged', 'coordinated',
  'createFolderCoordinated', 'removeFolderCoordinated', 'pruneEmptyDirs',
  'pruneEmptyFolder', 'sweepAttachmentLeftovers', 'copyAttachmentTree',
  'copyAttachmentFile', 'removeCreated', 'removeCreatedDetailed',
  '_copyDir',
  '_copyDirNotify',
  '_moveDir',
  '_moveFolder',
  '_moveAssetsByRename',
  '_renameStoreFile', '_writeNew', '_restoreText', '_deleteIfUnchanged',
  '_publishConflictCopy', '_putBack', '_removeDir',
};

/// Steps of `TemplateStore(…)`, whose names are too common for [_steps].
const _templateSteps = {'save', 'delete'};

/// A step that takes its own check, by method and step, with the reason.
const _ownCheck = {
  ('_expireRecordNow', '_putBack'):
      'the page is back: a put-back, not an expiry',
};

const _capture = 'captureCoordinationCheck';

/// The problems of the library's [texts].
List<String> _problems(Iterable<String> texts, {bool whole = true}) {
  final v = _Checks();
  for (final text in texts) {
    parseString(content: text).unit.accept(v);
  }
  return [
    ...v.problems,
    if (whole)
      for (final name in {
        ..._operations,
        ..._perFolder.keys,
      }.difference(v.seen))
        '$name: listed, but the notebook library has no such method.',
    if (whole)
      for (final name in _perFolder.keys)
        if (!v.captured.contains(name))
          '$name: takes no check in a loop any more: take it off the list.',
  ];
}

class _Checks extends RecursiveAstVisitor<void> {
  final problems = <String>[];
  final seen = <String>{};

  /// The methods that captured a check in a loop, a `catch` or a `finally`.
  final captured = <String>{};
  String _method = '';

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    _method = node.name.lexeme;
    seen.add(_method);
    super.visitMethodDeclaration(node);
    _method = '';
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final name = node.methodName.name;
    if (name == _capture) {
      final where = _repeats(node);
      if (where != null) {
        captured.add(_method);
        if (!_perFolder.containsKey(_method)) {
          problems.add(
            '$_method: $_capture inside $where. An operation takes one check, '
            'before its first change, and hands it to every step.',
          );
        }
      }
    }
    final target = node.realTarget;
    final step =
        _steps.contains(name) ||
        (_templateSteps.contains(name) &&
            target is MethodInvocation &&
            target.methodName.name == 'TemplateStore');
    if (step &&
        _operations.contains(_method) &&
        !_ownCheck.containsKey((_method, name))) {
      final expect = node.argumentList.arguments
          .whereType<NamedArgument>()
          .where((a) => a.name.lexeme == 'expect')
          .firstOrNull
          ?.argumentExpression;
      if (expect == null || expect is NullLiteral) {
        problems.add('$_method: $name without `expect:`.');
      } else if (expect is MethodInvocation &&
          expect.methodName.name == _capture) {
        problems.add('$_method: $name takes a check of its own.');
      }
    }
    super.visitMethodInvocation(node);
  }

  /// The loop, `catch` or `finally` of its method that [node] is in, if any.
  String? _repeats(AstNode node) {
    for (
      AstNode child = node, at = node.parent!;
      at is! MethodDeclaration && at is! CompilationUnit;
      child = at, at = at.parent!
    ) {
      switch (at) {
        // What a loop runs over, or starts with, is evaluated once.
        case ForStatement() || ForElement():
          final parts = at is ForStatement
              ? at.forLoopParts
              : (at as ForElement).forLoopParts;
          if (child == parts && _once(parts, node)) break;
          return 'a loop';
        case WhileStatement() || DoStatement():
          return 'a loop';
        case CatchClause():
          return 'a catch';
        case TryStatement(:final finallyBlock) when finallyBlock == child:
          return 'a finally';
        default:
          break;
      }
    }
    return null;
  }

  bool _once(ForLoopParts parts, AstNode node) {
    bool within(AstNode? n) =>
        n != null && n.offset <= node.offset && node.end <= n.end;
    return switch (parts) {
      ForEachParts(:final iterable) => within(iterable),
      ForPartsWithDeclarations(:final variables) => within(variables),
      ForPartsWithExpression(:final initialization) => within(initialization),
      _ => false,
    };
  }
}

/// The notebook library's texts, from the app folder.
List<String> _library() {
  final main = File('lib/src/notebook.dart').readAsStringSync();
  return [
    main,
    for (final part in parseString(
      content: main,
    ).unit.directives.whereType<PartDirective>())
      File('lib/src/${part.uri.stringValue}').readAsStringSync(),
  ];
}

void main() {
  test(
    'an operation of the notebook takes one check and hands it to every step',
    () {
      expect(_problems(_library()), isEmpty);
    },
  );

  group('planted', () {
    List<String> of(String method, String body) => _problems([
      'class Notebook { void $method() async { $body } }',
    ], whole: false);

    test('a check captured in a loop, a catch or a finally fails', () {
      for (final (body, where) in [
        ('for (final f in fs) { $_capture([f]); }', 'a loop'),
        (
          'for (var i = 0; i < 2; i++) { run(() => $_capture([i])); }',
          'a loop',
        ),
        ('for (var c = 0; c < $_capture([1]); c++) {}', 'a loop'),
        ('final l = [for (final f in fs) $_capture([f])];', 'a loop'),
        ('while (x) { $_capture([1]); }', 'a loop'),
        ('do { $_capture([1]); } while (x);', 'a loop'),
        ('try {} catch (e) { $_capture([1]); }', 'a catch'),
        ('try {} on Object { $_capture([1]); }', 'a catch'),
        ('try {} finally { $_capture([1]); }', 'a finally'),
      ]) {
        expect(
          of('other', body).single,
          contains('inside $where'),
          reason: body,
        );
      }
    });

    test('a check captured before a loop, or in the try itself, passes', () {
      for (final body in [
        'final c = $_capture([for (final f in fs) f]); for (final f in fs) {}',
        'for (final f in g($_capture([1]))) {}',
        'try { $_capture([1]); } finally {}',
      ]) {
        expect(of('other', body), isEmpty, reason: body);
      }
    });

    test('a listed method may take one per folder', () {
      expect(
        of('_listTemplatesNow', 'for (final f in fs) { $_capture([f]); }'),
        isEmpty,
      );
    });

    test('a step without the operation\'s check fails', () {
      for (final call in [
        for (final s in _steps) '$s(x)',
        for (final s in _templateSteps) 'TemplateStore(d).$s(x)',
      ]) {
        final arg = call.substring(0, call.length - 1);
        expect(
          of('_moveAcross', '$call;').single,
          contains('without `expect:`'),
          reason: call,
        );
        expect(
          of('_moveAcross', '$arg, expect: null);').single,
          contains('without `expect:`'),
          reason: call,
        );
        expect(
          of('_moveAcross', 'run(() => $arg, expect: $_capture([1])));').single,
          contains('of its own'),
          reason: call,
        );
        expect(
          of('_moveAcross', '$arg, expect: check);'),
          isEmpty,
          reason: call,
        );
        expect(
          of('other', '$call;'),
          isEmpty,
          reason: 'not one of the operations',
        );
      }
    });

    test('a listed method that is gone fails', () {
      expect(
        _problems(['class Notebook {}']),
        hasLength(
          {..._operations, ..._perFolder.keys}.length + _perFolder.length,
        ),
      );
    });
  });
}
