// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Source test: an operation over several files takes one CoordinationCheck and
// hands it to every step. In the notebook library (`notebook.dart` and its
// parts):
// - `captureCoordinationCheck` is never called inside a loop, a closure run for
//   each of several ([_forEach]), a `catch` or a `finally`, except in
//   [_perTurn];
// - in the methods of [_operations], it is called only at the sites named in
//   [_sites], and never in an argument of another call;
// - there, every call of one of [_steps] passes `expect:`.
//
// The sources are parsed, not resolved: a step is known by its name, and a
// closure counts where it is written, so a check captured in a method (or a
// local function) that a loop calls is out of reach.

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';

/// Methods that take a check in each turn of a loop, with the reason.
const _perTurn = {
  '_listTemplatesNow': 'each folder is a scan of its own',
  '_landKeptAssetsNow':
      'the kept files of each page are an operation of its own',
  '_mergeOwnCopyRounds': 'each round merges anew, after its own gate',
};

/// Where a method of [_operations] takes a check: one reason for each.
const _sites = {
  '_moveAcross': ['the whole move, its rollback included'],
  '_deleteOriginals': ['Delete the original, page and subpages'],
  '_undoDeleteNow': ['one Undo'],
  '_expireDeleted': ['what one delete set aside'],
  '_expireRecordNow': ['a later retry of one record'],
  '_putBackHeld': ['a put-back that is no part of an Undo'],
  '_publishConflictCopy': ['a copy that is no part of an operation'],
  '_moveFolder': ['a folder moved by itself'],
  '_moveFilesOneByOne': ['files moved by themselves'],
  '_savePageAsTemplateNow': ['the save', "the source's sweep"],
  '_saveBinderAsTemplate': ['the save', "the sources' sweeps"],
  '_deleteTemplateNow': ['a delete that is no rollback of a save'],
  '_createFromTemplate': [
    'a new binder in a folder that was chosen',
    "the template's sweeps",
  ],
  '_makeBinderFolder': ['a new binder, the making of its folder included'],
  '_listTemplatesNow': ['the scan of one folder'],
  '_landKeptAssetsNow': ['the kept files of one page'],
  '_mergeConflictCopy': [
    'the merge into the open page',
    'the merge into the closed page',
  ],
  '_mergeOwnCopyRounds': ['one round of the merge'],
};

/// The methods of the operations over several files.
const _operations = {
  // Move, by rename and by copy, and Delete the original.
  '_moveAcross', '_renameTree', '_renameOnePage', '_copyAcross', //
  '_deleteOriginals', '_deleteOneOriginal',
  // Delete and Undo, with the set-asides and their expiry.
  '_deleteGuarded', '_setAsideInPlace', '_moveDir', '_undoDeleteNow',
  '_putBackHeld', '_expireDeleted', '_expireRecord', '_expireRecordNow',
  '_pruneSetAside',
  // A folder of attachments moved.
  '_moveAssetsByRename', '_moveFolder', '_moveFilesOneByOne',
  // Templates, and binders made from one.
  '_savePageAsTemplateNow', '_saveBinderAsTemplate', '_saveTemplate',
  '_undoTemplateSave', '_deleteTemplateNow', '_cleanTemplateAssets',
  '_createFromTemplate', '_listTemplatesNow',
  // A new binder: its folder, its first file, the removal. The claim on the
  // folder carries the check.
  '_makeBinderFolder', '_createBinder', '_publishFirst',
  '_publishBinderFile', '_removeNewFolder', '_openBinder', '_newBinderFolder',
  'createBinderFromTemplate', 'createBinderFromTemplateInDefault',
  // The copy beside a file, kept files and a merged conflict copy.
  '_publishConflictCopy', '_landKeptAssetsNow', '_landFiles',
  '_removeEmptyDirs', '_mergeConflictCopy', '_mergeOwnCopyRounds',
  '_keepAndDeleteCopy',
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
  '_publishConflictCopy', '_putBack', '_removeDir', '_moveFilesOneByOne',
  '_expireRecord', '_expireRecordNow', '_keepAndDeleteCopy',
  '_publishFirst', '_publishBinderFile', 'createFolderExclusiveMade',
  'removeMadeFolderIfIntact', 'removeEmptyFolder',
  '_writeIfUnchangedFull',
};

/// Calls that run a closure given to them once for each of several.
const _forEach = {
  'map', 'forEach', 'expand', 'where', 'any', 'every', 'fold', 'reduce', //
  'wait', 'doWhile', 'generate', 'asyncMap', 'asyncExpand', 'listen',
  'firstWhere', 'lastWhere', 'singleWhere', 'indexWhere', 'removeWhere',
  'retainWhere', 'takeWhile', 'skipWhile', 'sort', 'periodic',
};

/// Steps of `TemplateStore(…)`, whose names are too common for [_steps].
const _templateSteps = {'save', 'delete'};

/// The publish of a binder file, `binders.create(…)` or `store.create(…)`:
/// likewise.
const _binderStep = 'create';
const _binderStores = {'binders', 'store'};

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
        ..._sites.keys,
        ..._perTurn.keys,
      }.difference(v.seen))
        '$name: listed, but the notebook library has no such method.',
    if (whole)
      for (final name in _perTurn.keys)
        if (!v.captured.contains(name))
          '$name: takes no check in a loop any more: take it off the list.',
    for (final name in _operations)
      if ((v.sites[name] ?? 0, _sites[name]?.length ?? 0) case (
        final taken,
        final named,
      ) when taken > named || whole && taken < named)
        '$name: takes $taken checks, and $named are named in _sites.',
  ];
}

class _Checks extends RecursiveAstVisitor<void> {
  final problems = <String>[];
  final seen = <String>{};

  /// The methods that captured a check in a loop, a `catch` or a `finally`.
  final captured = <String>{};

  /// How many checks each method takes, outside the arguments of a call.
  final sites = <String, int>{};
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
      final call = _takenBy(node);
      if (call == null || !_operations.contains(_method)) {
        sites[_method] = (sites[_method] ?? 0) + 1;
      } else {
        problems.add('$_method: $call takes a check of its own.');
      }
      final where = _repeats(node);
      if (where != null) {
        captured.add(_method);
        if (!_perTurn.containsKey(_method)) {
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
            target.methodName.name == 'TemplateStore') ||
        (name == _binderStep &&
            target is SimpleIdentifier &&
            _binderStores.contains(target.name));
    if (step &&
        _operations.contains(_method) &&
        !_ownCheck.containsKey((_method, name))) {
      final expect = node.argumentList.arguments
          .whereType<NamedArgument>()
          .where((a) => a.name.lexeme == 'expect')
          .firstOrNull
          ?.argumentExpression;
      // A check taken in an argument is reported where it is taken.
      final fresh = _Captures();
      node.argumentList.accept(fresh);
      if ((expect == null || expect is NullLiteral) &&
          !fresh.nodes.any((c) => _takenBy(c) == name)) {
        problems.add('$_method: $name without `expect:`.');
      }
    }
    super.visitMethodInvocation(node);
  }

  /// The call that [capture] is an argument of, by name or by position, itself
  /// or in an expression such as `expect ?? …`; null when it is none.
  String? _takenBy(AstNode capture) {
    for (
      AstNode at = capture.parent!;
      at is Expression || at is NamedArgument || at is ArgumentList;
      at = at.parent!
    ) {
      if (at is FunctionExpression) return null;
      if (at is! ArgumentList) continue;
      return switch (at.parent) {
        MethodInvocation(:final methodName) => methodName.name,
        final other => '$other',
      };
    }
    return null;
  }

  /// The loop, `catch` or `finally` of its method that [node] is in, if any. A
  /// closure given to one of [_forEach] is a loop.
  String? _repeats(AstNode node) {
    var closure = false;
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
        case FunctionExpression():
          closure = true;
        case MethodInvocation(:final argumentList, :final methodName)
            when closure &&
                child == argumentList &&
                _forEach.contains(methodName.name):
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

/// Every call of [_capture] in a node.
class _Captures extends RecursiveAstVisitor<void> {
  final nodes = <MethodInvocation>[];

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (node.methodName.name == _capture) nodes.add(node);
    super.visitMethodInvocation(node);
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
        ('fs.map((f) => $_capture([f]));', 'a loop'),
        ('fs.forEach((f) { run(() => $_capture([f])); });', 'a loop'),
        ('await Future.wait(fs.map((f) async => $_capture([f])));', 'a loop'),
        ('await Future.wait([() async { $_capture([1]); }()]);', 'a loop'),
        ('await Future.forEach(fs, (f) => $_capture([f]));', 'a loop'),
        ('final l = List.generate(2, (i) => $_capture([i]));', 'a loop'),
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
        'await lock(dir, () async { $_capture([1]); });',
        'fs.map(g($_capture([1])));',
      ]) {
        expect(of('other', body), isEmpty, reason: body);
      }
    });

    test('a listed method may take one per turn', () {
      for (final name in _perTurn.keys) {
        expect(
          of(name, 'for (final f in fs) { final c = $_capture([f]); }'),
          isEmpty,
          reason: name,
        );
      }
    });

    test('a listed method takes a check only at its named sites', () {
      for (final name in _operations) {
        final named = _sites[name]?.length ?? 0;
        String takes(int n) =>
            [for (var i = 0; i < n; i++) 'final c$i = $_capture([1]);'].join();
        expect(of(name, takes(named)), isEmpty, reason: name);
        expect(
          of(name, takes(named + 1)).single,
          '$name: takes ${named + 1} checks, and $named are named in _sites.',
        );
      }
    });

    test('the moves of a folder, the expiry and the merges are listed', () {
      for (final (name, call) in [
        ('_moveAssetsByRename', '_moveFolder(a, b)'),
        ('_moveFolder', '_moveFilesOneByOne(a, b)'),
        ('_moveFolder', 'moveExclusive(a, b)'),
        ('_expireDeleted', '_expireRecord(r)'),
        ('_expireRecord', '_expireRecordNow(r, d)'),
        ('_mergeConflictCopy', '_keepAndDeleteCopy(s, c)'),
        ('_mergeConflictCopy', '_writeIfUnchangedFull(l, p, t)'),
        ('_mergeOwnCopyRounds', '_keepAndDeleteCopy(s, c)'),
        ('_mergeOwnCopyRounds', '_writeIfUnchangedFull(l, p, t)'),
      ]) {
        expect(
          of(name, '$call;').single,
          contains('without `expect:`'),
          reason: '$name, $call',
        );
      }
      expect(
        of(
          '_expireDeleted',
          'for (final r in rs) { final c = $_capture([r]); _expireRecord(r, expect: c); }',
        ).single,
        contains('inside a loop'),
      );
    });

    test('the makings of a new binder are listed', () {
      for (final (name, call) in [
        ('_makeBinderFolder', 'createFolderCoordinated(d)'),
        ('_makeBinderFolder', 'createFolderExclusiveMade(p)'),
        ('_createBinder', '_publishFirst(c, b)'),
        ('_publishFirst', 'store.create(b)'),
        ('_publishBinderFile', 'store.create(b)'),
        ('_createFromTemplate', '_publishFirst(c, b)'),
        ('_createFromTemplate', '_publishBinderFile(c, b)'),
        ('_removeNewFolder', 'removeMadeFolderIfIntact(m)'),
        ('_removeNewFolder', 'removeEmptyFolder(p)'),
        ('_openBinder', 'binders.create(b)'),
      ]) {
        expect(
          of(name, '$call;').single,
          contains('without `expect:`'),
          reason: '$name, $call',
        );
      }
    });

    test('a check taken in an argument fails, by name or by position', () {
      for (final call in [
        '_landFiles(a, $_capture([1]))',
        'deleteFileIfMatches(a, $_capture([1]))',
        'deleteFileIfMatches(a, ($_capture([1])))',
        'deleteFileIfMatches(a, expect: check ?? $_capture([1]))',
      ]) {
        expect(
          of('_moveAcross', '$call;').single,
          contains('of its own'),
          reason: call,
        );
      }
    });

    test('a step without the operation\'s check fails', () {
      for (final call in [
        for (final s in _steps) '$s(x)',
        for (final s in _templateSteps) 'TemplateStore(d).$s(x)',
        for (final s in _binderStores) '$s.$_binderStep(x)',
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
          _operations.length + // every named site's method is one of them
              _perTurn.length +
              _sites.length,
        ),
      );
    });
  });
}
