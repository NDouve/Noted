// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Source test: stops the core from growing (the lists are in
// core_size_limits.dart, and only shrink).
//
// Size: a non-test Dart file has at most 1,500 lines. A file over that today
// is listed with its exact count. `notebook.dart` and its `part` files count
// as one, under `notebook.dart`. Test folders and `build` are exempt only
// directly under a package root; of the hidden folders, `.github/scripts` is
// counted.
//
// Ownership: the private fields of `Notebook` that more than one method
// writes are listed by name. Writers are the methods, constructors, getters,
// setters and functions of the whole library (`notebook.dart` and its parts);
// a closure or local function is part of the one that holds it. A count falls
// only when a field gets an owner in its own library file, so `Notebook` takes
// no mixin and no other superclass ([_superclass]).
//
// A write is an assignment in any form, `++`/`--`, an index assignment, or a
// call of [_mutators], on the field or on an element of it. The sources are
// parsed, not resolved, so:
// - aliases are out of reach (`final m = _f; m.clear()`), as is a tear-off
//   (`forEach(_f.add)`);
// - `other._f` counts as the field `_f` of `Notebook`, whatever `other` is;
// - a call of a mutator's name counts, whatever the field's type is.

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';

import 'core_size_limits.dart';

const _maxLines = 1500;
const _library = 'app/lib/src/notebook.dart';

/// What `Notebook` extends; it has no `with`.
const _superclass = 'ChangeNotifier';

const _advice =
    'Split the file or give the data one owner; new work never raises a number. '
    'The only exception: the run that merges a `lane/*` branch that existed on '
    '2026-12-27 may raise a number to the merged value, and says so in its report.';

const _mutators = {
  'add', 'addAll', 'addEntries', 'addFirst', 'addLast', 'clear', 'fillRange', //
  'insert', 'insertAll', 'putIfAbsent', 'remove', 'removeAll', 'removeAt',
  'removeFirst', 'removeLast', 'removeRange', 'removeWhere', 'replaceRange',
  'retainAll', 'retainWhere', 'setAll', 'setRange', 'shuffle', 'sort', 'update',
  'updateAll',
};

/// Getters that give an element, or the elements, of a collection.
const _elementGetters = {'first', 'last', 'single', 'firstOrNull', 'lastOrNull', 'singleOrNull', 'values'};

/// Properties of a list that change it when assigned.
const _listSetters = {'first', 'last', 'length'};

/// Whether [path] (from the repository root, forward slashes) is a Dart source
/// the size limit is about: not a test or test support, not third-party, not a
/// build output or in a hidden folder. Generated ones: [_isGenerated].
/// [roots] are the package folders ([_roots]).
bool _isCounted(String path, Set<String> roots) {
  if (!path.endsWith('.dart')) return false;
  if (path.startsWith('packages/third_party/')) return false;
  if (path.startsWith('.github/') && !path.startsWith('.github/scripts/')) {
    return false;
  }
  var prefix = '';
  for (final name in path.split('/')..removeLast()) {
    if (_isSkipped(prefix, name, roots)) return false;
    prefix = '$prefix$name/';
  }
  return true;
}

/// Whether [path], holding [text], is a generator's output and so exempt. The
/// name alone isn't enough. One that isn't there is not generated yet.
bool _isGenerated(String path, String? text) =>
    path.endsWith('.g.dart') &&
    (text == null || text.contains('\n// GENERATED CODE') || text.startsWith('// GENERATED CODE'));

/// Whether nothing in the folder [name] under [prefix] is counted.
bool _isSkipped(String prefix, String name, Set<String> roots) {
  if (name.startsWith('.')) return '$prefix$name' != '.github';
  if ('$prefix$name' == '.github/scripts/test') return true;
  return const {
        'test',
        'integration_test',
        'test_driver',
        'build',
      }.contains(name) &&
      roots.contains(prefix);
}

/// The folders of [files] that have a `pubspec.yaml`, each ending in a slash,
/// the repository root as ''.
Set<String> _roots(Map<String, String> files) => {
  for (final path in files.keys)
    if (path == 'pubspec.yaml' || path.endsWith('/pubspec.yaml'))
      path.substring(0, path.length - 'pubspec.yaml'.length),
};

int _lineCount(String text) {
  final breaks = '\n'.allMatches(text).length;
  return text.isEmpty || text.endsWith('\n') ? breaks : breaks + 1;
}

CompilationUnit _parse(String path, String text) =>
    parseString(content: text, path: null).unit;

/// The files of the notebook library in [files]: `notebook.dart` and the parts
/// it names, generated ones aside ([_isGenerated]).
List<String> _libraryFiles(Map<String, String> files) {
  final text = files[_library];
  if (text == null) return const [];
  final parts = [
    for (final part in _parse(
      _library,
      text,
    ).directives.whereType<PartDirective>())
      Uri.parse(_library).resolve(part.uri.stringValue!).path,
  ];
  return [
    _library,
    for (final path in parts)
      if (!_isGenerated(path, files[path])) path,
  ];
}

List<String> _checkSizes(Map<String, String> files, Map<String, int> limits) {
  final roots = _roots(files);
  final counts = {
    for (final MapEntry(:key, :value) in files.entries)
      if (_isCounted(key, roots) && !_isGenerated(key, value))
        key: _lineCount(value),
  };
  for (final part in _libraryFiles(files).skip(1)) {
    counts[_library] = counts[_library]! + counts.remove(part)!;
  }
  final problems = <String>[];
  for (final MapEntry(key: path, value: found) in counts.entries) {
    final listed = limits[path];
    if (listed == null) {
      if (found > _maxLines) {
        problems.add('$path: at most $_maxLines lines, found $found. $_advice');
      }
    } else if (found <= _maxLines) {
      problems.add(
        '$path: listed with $listed lines, found $found, which needs no entry: '
        'take it off the list in core_size_limits.dart.',
      );
    } else if (found > listed) {
      problems.add('$path: at most $listed lines, found $found. $_advice');
    } else if (found < listed) {
      problems.add(
        '$path: listed with $listed lines, found $found: lower its number in '
        'core_size_limits.dart in the same commit.',
      );
    }
  }
  for (final path in limits.keys) {
    if (!counts.containsKey(path)) {
      problems.add(
        '$path: listed, but no such file is counted: take it off the list in '
        'core_size_limits.dart.',
      );
    }
  }
  return problems;
}

/// The ways `Notebook`'s class clause lets a field leave the count without an
/// owner: a mixin, a superclass other than [_superclass], or a [_superclass]
/// the library declares itself. Also each class of the library that extends
/// `Notebook`: its writes of inherited fields would not be counted.
List<String> _checkClause(Map<String, String> files) {
  final declarations = [
    for (final path in _libraryFiles(files))
      ..._parse(path, files[path]!).declarations,
  ];
  final notebook = declarations
      .whereType<ClassDeclaration>()
      .where((type) => type.namePart.typeName.lexeme == 'Notebook')
      .firstOrNull;
  final superclass = notebook?.extendsClause?.superclass.name.lexeme;
  final mixins = notebook?.withClause?.mixinTypes ?? const <NamedType>[];
  final own = declarations.any(
    (d) => switch (d) {
      ClassDeclaration() => d.namePart.typeName.lexeme == _superclass,
      ClassTypeAlias() => d.name.lexeme == _superclass,
      TypeAlias() => d.name.lexeme == _superclass,
      _ => false,
    },
  );
  final problems = [
    for (final d in declarations)
      if (switch (d) {
            ClassDeclaration() => d.extendsClause?.superclass,
            ClassTypeAlias() => d.superclass,
            _ => null,
          }?.name.lexeme ==
          'Notebook')
        '${d is ClassDeclaration ? d.namePart.typeName.lexeme : (d as ClassTypeAlias).name.lexeme}: '
            'no class may extend Notebook in its own library, or its writes of a field are not counted.',
  ];
  if (superclass == _superclass && mixins.isEmpty && !own) return problems;
  return [
    ...problems,
    'Notebook: may only be `class Notebook extends $_superclass`, with no `with` '
        'and no $_superclass of its own library; found extends $superclass, with '
        '[${mixins.map((m) => m.name.lexeme).join(', ')}]'
        '${own ? ', and the library declares $_superclass' : ''}. A field moved '
        'into a mixin or base class has no new owner: a count falls only when a '
        'field gets an owner in its own library file.',
  ];
}

/// The private fields of `Notebook` with more than one writer, each with its
/// writers.
Map<String, List<String>> _sharedFields(Map<String, String> files) {
  final units = {
    for (final path in _libraryFiles(files)) path: _parse(path, files[path]!),
  };
  final fields = <String>{
    for (final unit in units.values)
      for (final type in unit.declarations.whereType<ClassDeclaration>())
        if (type.namePart.typeName.lexeme == 'Notebook')
          for (final member in type.body.members.whereType<FieldDeclaration>())
            for (final field in member.fields.variables)
              if (field.name.lexeme.startsWith('_')) field.name.lexeme,
  };
  final writers = <String, Map<(String, int), String>>{};
  for (final MapEntry(key: path, value: unit) in units.entries) {
    unit.accept(_Writes(path, unit, fields, writers));
  }
  return {
    for (final MapEntry(:key, :value) in writers.entries)
      if (value.length > 1) key: value.values.toList()..sort(),
  };
}

List<String> _checkOwnership(
  Map<String, String> files,
  List<String> listed,
  int count,
) {
  final shared = _sharedFields(files);
  final problems = <String>[
    ..._checkClause(files),
    for (final name in shared.keys.toList()..sort())
      if (!listed.contains(name))
        'Notebook.$name: at most 1 writing method, found ${shared[name]!.length} '
            '(${shared[name]!.join(', ')}). $_advice',
    for (final name in listed)
      if (!shared.containsKey(name))
        'Notebook.$name: no longer written by several methods: take it off the '
            'list in core_size_limits.dart and lower the count.',
  ];
  if (shared.length != count || listed.length != count) {
    problems.add(
      'Fields of Notebook with several writers: the number is $count, found '
      '${shared.length} with ${listed.length} listed. A lower number must be '
      'written down. $_advice',
    );
  }
  if (listed.join(' ') != (listed.toSet().toList()..sort()).join(' ')) {
    problems.add('The names in core_size_limits.dart are sorted and unique.');
  }
  return problems;
}

/// Collects, for each of [fields], the declarations that write it.
class _Writes extends RecursiveAstVisitor<void> {
  _Writes(this.path, this.unit, this.fields, this.writers);

  final String path;
  final CompilationUnit unit;
  final Set<String> fields;

  /// By field: each writing declaration, by file and offset, with the line a
  /// failure shows.
  final Map<String, Map<(String, int), String>> writers;

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    _target(node.leftHandSide);
    super.visitAssignmentExpression(node);
  }

  @override
  void visitPrefixExpression(PrefixExpression node) {
    if (const {'++', '--'}.contains(node.operator.lexeme)) {
      _target(node.operand);
    }
    super.visitPrefixExpression(node);
  }

  @override
  void visitPostfixExpression(PostfixExpression node) {
    if (const {'++', '--'}.contains(node.operator.lexeme)) {
      _target(node.operand);
    }
    super.visitPostfixExpression(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final target = node.realTarget;
    if (target != null && _mutators.contains(node.methodName.name)) {
      _held(target);
    }
    super.visitMethodInvocation(node);
  }

  @override
  void visitAssignedVariablePattern(AssignedVariablePattern node) {
    _bare(node, node.name.lexeme);
    super.visitAssignedVariablePattern(node);
  }

  @override
  void visitForEachPartsWithIdentifier(ForEachPartsWithIdentifier node) {
    _bare(node, node.identifier.name);
    super.visitForEachPartsWithIdentifier(node);
  }

  @override
  void visitConstructorFieldInitializer(ConstructorFieldInitializer node) {
    _record(node, node.fieldName.name);
    super.visitConstructorFieldInitializer(node);
  }

  @override
  void visitFieldFormalParameter(FieldFormalParameter node) {
    _record(node, node.name.lexeme);
    super.visitFieldFormalParameter(node);
  }

  /// An assignment to [left].
  void _target(Expression left) {
    final e = _unwrap(left);
    if (e is IndexExpression) return _held(e.realTarget);
    if (e is PropertyAccess && _listSetters.contains(e.propertyName.name)) {
      _held(e.realTarget);
    }
    if (e is PrefixedIdentifier && _listSetters.contains(e.identifier.name)) {
      _held(e.prefix);
    }
    _field(e);
  }

  /// A change of what [expression] holds: the field itself or an element.
  void _held(Expression expression) {
    final e = _unwrap(expression);
    if (e is IndexExpression) return _held(e.realTarget);
    if (e is PropertyAccess && _elementGetters.contains(e.propertyName.name)) {
      return _held(e.realTarget);
    }
    if (e is PrefixedIdentifier && _elementGetters.contains(e.identifier.name)) {
      return _held(e.prefix);
    }
    _field(e);
  }

  Expression _unwrap(Expression e) => switch (e) {
    ParenthesizedExpression() => _unwrap(e.expression),
    PostfixExpression() when e.operator.lexeme == '!' => _unwrap(e.operand),
    AsExpression() => _unwrap(e.expression),
    _ => e,
  };

  /// Records a write when [e] names one of the fields.
  void _field(Expression e) {
    switch (e) {
      case SimpleIdentifier():
        _bare(e, e.name);
      case PrefixedIdentifier():
        _record(e, e.identifier.name);
      case PropertyAccess():
        // `this._f` in another class is that class's own field.
        if (e.realTarget is ThisExpression && !_inNotebook(e)) return;
        _record(e, e.propertyName.name);
    }
  }

  /// A write of the plain name [name]: the field, unless something nearer has
  /// that name.
  void _bare(AstNode node, String name) {
    if (!fields.contains(name) || !_inNotebook(node)) return;
    for (AstNode? a = node, from; a != null; from = a, a = a.parent) {
      if (_declares(a, name, from)) return;
    }
    _record(node, name);
  }

  /// Whether [node] is in the class `Notebook`, or an extension or mixin on it.
  bool _inNotebook(AstNode node) {
    for (AstNode? a = node; a != null; a = a.parent) {
      if (a is ClassDeclaration) {
        return a.namePart.typeName.lexeme == 'Notebook';
      }
      if (a is ExtensionDeclaration) {
        final on = a.onClause?.extendedType;
        return on is NamedType && on.name.lexeme == 'Notebook';
      }
      if (a is MixinDeclaration) {
        final on = a.onClause?.superclassConstraints ?? const <NamedType>[];
        return on.any((type) => type.name.lexeme == 'Notebook');
      }
    }
    return false;
  }

  /// Whether [node] is a scope that declares the local or parameter [name] for
  /// its child [from].
  bool _declares(AstNode node, String name, AstNode? from) {
    bool variables(VariableDeclarationList list) =>
        list.variables.any((v) => v.name.lexeme == name);
    bool pattern(AstNode p) {
      final found = _Declared(name);
      p.accept(found);
      return found.found;
    }

    bool statements(List<Statement> list) => list.any(
      (s) => switch (s) {
        VariableDeclarationStatement() => variables(s.variables),
        FunctionDeclarationStatement() =>
          s.functionDeclaration.name.lexeme == name,
        PatternVariableDeclarationStatement() => pattern(s.declaration.pattern),
        _ => false,
      },
    );
    bool parameters(FormalParameterList? list) =>
        list != null &&
        list.parameters.any(
          (p) => p is! FieldFormalParameter && p.name?.lexeme == name,
        );
    bool loop(ForLoopParts parts) => switch (parts) {
      ForPartsWithDeclarations() => variables(parts.variables),
      ForPartsWithPattern() => pattern(parts.variables.pattern),
      ForEachPartsWithDeclaration() => parts.loopVariable.name.lexeme == name,
      ForEachPartsWithPattern() => pattern(parts.pattern),
      _ => false,
    };

    return switch (node) {
      Block() => statements(node.statements),
      SwitchPatternCase() =>
        pattern(node.guardedPattern) || statements(node.statements),
      SwitchMember() => statements(node.statements),
      SwitchExpressionCase() => pattern(node.guardedPattern),
      // An if-case variable reaches the guard and the first branch only.
      IfStatement(:final caseClause?) => from != node.expression && from != node.elseStatement && pattern(caseClause),
      IfElement(:final caseClause?) => from != node.expression && from != node.elseElement && pattern(caseClause),
      ForStatement() => loop(node.forLoopParts),
      ForElement() => loop(node.forLoopParts),
      CatchClause() =>
        node.exceptionParameter?.name.lexeme == name ||
            node.stackTraceParameter?.name.lexeme == name,
      // A field of an extension or mixin on Notebook hides Notebook's.
      ExtensionDeclaration() =>
        node.body.members.whereType<FieldDeclaration>().any(
          (f) => variables(f.fields),
        ),
      MixinDeclaration() => node.body.members.whereType<FieldDeclaration>().any(
        (f) => variables(f.fields),
      ),
      FunctionExpression() => parameters(node.parameters),
      MethodDeclaration() => parameters(node.parameters),
      ConstructorDeclaration() => parameters(node.parameters),
      _ => false,
    };
  }

  /// Notes that the declaration holding [node] writes [name].
  void _record(AstNode node, String name) {
    if (!fields.contains(name)) return;
    AstNode unitMember = node;
    while (unitMember is! ClassMember &&
        unitMember.parent is! CompilationUnit) {
      unitMember = unitMember.parent!;
    }
    final line = unit.lineInfo.getLocation(unitMember.offset).lineNumber;
    writers.putIfAbsent(name, () => {})[(path, unitMember.offset)] =
        '$path:$line';
  }
}

/// Looks for a pattern variable called [name].
class _Declared extends RecursiveAstVisitor<void> {
  _Declared(this.name);

  final String name;
  bool found = false;

  @override
  void visitDeclaredVariablePattern(DeclaredVariablePattern node) {
    if (node.name.lexeme == name) found = true;
    super.visitDeclaredVariablePattern(node);
  }
}

/// Every counted source under [top], by its path from there, and an empty entry
/// for each `pubspec.yaml`.
Map<String, String> _sources(Directory top) {
  final files = <String, String>{};
  void walk(Directory folder, String prefix) {
    if (File.fromUri(folder.uri.resolve('pubspec.yaml')).existsSync()) {
      files['${prefix}pubspec.yaml'] = '';
    }
    final roots = _roots(files);
    for (final entry in folder.listSync(followLinks: false)) {
      final name = entry.uri.pathSegments.lastWhere((s) => s.isNotEmpty);
      final path = '$prefix$name';
      if (entry is Directory) {
        if (!_isSkipped(prefix, name, roots)) walk(entry, '$path/');
      } else if (entry is File && _isCounted(path, roots)) {
        files[path] = entry.readAsStringSync();
      }
    }
  }

  walk(top.absolute, '');
  return files;
}

/// A file of [lines] lines.
String _lines(int lines, [String break_ = '\n']) => '//$break_' * lines;

/// A notebook library whose class holds [body].
Map<String, String> _notebook(String body, [String more = '']) => {
  _library: 'class Notebook extends ChangeNotifier {\n$body\n}\n$more',
};

/// The names of the shared fields in a class that declares `_f` and holds
/// [body].
Iterable<String> _shared(String body) =>
    _sharedFields(_notebook('var _f;\nvoid first() { _f = 0; }\n$body')).keys;

void main() {
  group('the repository', () {
    late final Map<String, String> files = _sources(Directory('..'));

    test('no file grows past its size', () {
      expect(files, contains(_library), reason: 'run from app/');
      final problems = _checkSizes(files, fileLineLimits);
      expect(problems, isEmpty, reason: problems.join('\n'));
    });

    test('no field of Notebook gains a second writing method', () {
      expect(files, contains(_library), reason: 'run from app/');
      final problems = _checkOwnership(
        files,
        sharedNotebookFields,
        sharedNotebookFieldCount,
      );
      expect(problems, isEmpty, reason: problems.join('\n'));
    });
  });

  group('size', () {
    List<String> check(Map<String, String> files, [Map<String, int>? limits]) =>
        _checkSizes(files, limits ?? const {});

    test('1,500 lines pass, 1,501 fail, listed or not ending in a break', () {
      expect(check({'app/lib/a.dart': _lines(1500)}), isEmpty);
      expect(
        check({'app/lib/a.dart': _lines(1501)}).single,
        allOf(
          contains('app/lib/a.dart'),
          contains('at most 1500 lines, found 1501'),
          contains('Split the file'),
          contains('2026-12-27'),
        ),
      );
      expect(check({'app/lib/a.dart': '${_lines(1500)}//'}), hasLength(1));
    });

    test('CRLF and LF count the same', () {
      expect(check({'app/lib/a.dart': _lines(1500, '\r\n')}), isEmpty);
      expect(check({'app/lib/a.dart': _lines(1501, '\r\n')}), hasLength(1));
    });

    test('a listed file has its exact count', () {
      const limits = {'app/lib/a.dart': 1600};
      expect(check({'app/lib/a.dart': _lines(1600)}, limits), isEmpty);
      expect(
        check({'app/lib/a.dart': _lines(1601)}, limits).single,
        contains('at most 1600 lines, found 1601'),
      );
      expect(
        check({'app/lib/a.dart': _lines(1599)}, limits).single,
        contains('lower its number'),
      );
    });

    test('a listed file at 1,500, or gone, leaves the list', () {
      const limits = {'app/lib/a.dart': 1500};
      expect(
        check({'app/lib/a.dart': _lines(1500)}, limits).single,
        contains('take it off the list'),
      );
      expect(
        check({}, const {'app/lib/a.dart': 1600}).single,
        contains('no such file'),
      );
    });

    test('a part counts with the notebook library', () {
      final files = {
        _library: "part 'notebook_part.dart';\n${_lines(999)}",
        'app/lib/src/notebook_part.dart': _lines(600),
      };
      expect(
        check(files).single,
        contains('$_library: at most 1500 lines, found 1600'),
      );
      expect(check(files, const {_library: 1600}), isEmpty);
    });

    test('a generated part of the notebook library is exempt from both checks', () {
      const part = 'app/lib/src/notebook.g.dart';
      const library = "part 'notebook.g.dart';\nclass Notebook extends ChangeNotifier { var _f; void a() { _f = 0; } }";
      const more = 'extension X on Notebook { void b() { _f = 1; } }';
      for (final text in [null, '// GENERATED CODE - DO NOT MODIFY BY HAND\n$more\n${_lines(1501)}']) {
        final files = {_library: library, part: ?text};
        expect(check(files), isEmpty);
        expect(_checkOwnership(files, const [], 0), isEmpty);
      }
      // One written by hand under such a name isn't.
      final byHand = {_library: library, part: '// Not generated.\n$more\n${_lines(1501)}'};
      expect(check(byHand), hasLength(1));
      expect(_checkOwnership(byHand, const [], 0), isNotEmpty);
      expect(check({'packages/noted_canvas/lib/src/a.g.dart': _lines(1501)}), hasLength(1));
    });

    const pubspecs = {
      'pubspec.yaml': '',
      'app/pubspec.yaml': '',
      'packages/y/pubspec.yaml': '',
    };

    test(
      'tests, generated, third-party, build and hidden files are exempt',
      () {
        for (final path in [
          'app/test/a.dart',
          'app/test/support/a.dart',
          'app/integration_test/a.dart',
          'app/test_driver/a.dart',
          'packages/y/test/a.dart',
          'packages/third_party/x/lib/a.dart',
          'app/build/a.dart',
          'build/a.dart',
          '.w/t/app/lib/a.dart',
          'app/.dart_tool/a.dart',
          '.github/a.dart',
          '.github/other/a.dart',
          '.github/scripts/test/a.dart',
          'app/lib/a.txt',
        ]) {
          final files = {...pubspecs, path: _lines(1501)};
          expect(check(files), isEmpty, reason: path);
        }
      },
    );

    test('test and build folders inside a package are counted', () {
      for (final path in [
        'app/scripts/test_data.dart',
        'packages/y/lib/src/build/x.dart',
        'packages/y/lib/src/test/x.dart',
        'packages/y/lib/integration_test/x.dart',
        'app/lib/test_driver/x.dart',
        '.github/scripts/a.dart',
      ]) {
        final files = {...pubspecs, path: _lines(1501)};
        expect(check(files), hasLength(1), reason: path);
      }
    });

    test('the walk reads the same folders', () {
      final top = Directory.systemTemp.createTempSync('noted_core_size');
      addTearDown(() => top.deleteSync(recursive: true));
      for (final path in [
        'pubspec.yaml',
        'y/pubspec.yaml',
        'y/test/a.dart',
        'y/build/a.dart',
        'y/lib/build/a.dart',
        'y/lib/test/a.dart',
        '.w/a.dart',
        '.github/scripts/a.dart',
        '.github/scripts/test/a.dart',
      ]) {
        File.fromUri(top.uri.resolve(path)).createSync(recursive: true);
      }
      expect(_sources(top).keys.toSet(), {
        'pubspec.yaml',
        'y/pubspec.yaml',
        'y/lib/build/a.dart',
        'y/lib/test/a.dart',
        '.github/scripts/a.dart',
      });
    });
  });

  group('ownership', () {
    test('a second writing method fails and is named', () {
      final files = _notebook(
        'var _f; void a() { _f = 1; } void b() { _f = 2; }',
      );
      expect(
        _checkOwnership(files, const [], 0).first,
        allOf(
          contains('Notebook._f: at most 1 writing method, found 2'),
          contains('one owner'),
        ),
      );
      expect(_checkOwnership(files, const ['_f'], 1), isEmpty);
    });

    test('the list and the number are exact and sorted', () {
      final one = _notebook('var _f; void a() { _f = 1; _f = 2; }');
      expect(
        _checkOwnership(one, const ['_f'], 1).first,
        contains('no longer written by several methods'),
      );
      expect(
        _checkOwnership(one, const [], 1).single,
        contains('number is 1, found 0'),
      );
      final two = _notebook(
        'var _a, _b; void a() { _a = _b = 1; } void b() { _a = _b = 2; }',
      );
      expect(
        _checkOwnership(two, const ['_a', '_b'], 3).single,
        contains('number is 3'),
      );
      expect(
        _checkOwnership(two, const ['_b', '_a'], 2).single,
        contains('sorted'),
      );
    });

    test('each form of write counts', () {
      for (final write in [
        '_f = 1;',
        '_f += 1;',
        '_f ??= 1;',
        '_f++;',
        '++_f;',
        '_f--;',
        '--_f;',
        '_f[0] = 1;',
        '_f[0] ??= 1;',
        '_f[0]++;',
        '_f[0][1] = 1;',
        '_f![0] = 1;',
        '_f?[0] = 1;',
        '(_f) = 1;',
        '(_f).add(x);',
        '(_f as List).add(x);',
        'this._f = 1;',
        'Notebook._f = 1;',
        'other._f = 1;',
        'a.other._f = 1;',
        'this._f[0] = 1;',
        '_f.length = 0;',
        'this._f.length = 0;',
        // Written out, so that a name dropped from [_mutators] fails here.
        for (final m in [
          'add', 'addAll', 'addEntries', 'addFirst', 'addLast', 'clear', //
          'fillRange', 'insert', 'insertAll', 'putIfAbsent', 'remove',
          'removeAll', 'removeAt', 'removeFirst', 'removeLast', 'removeRange',
          'removeWhere', 'replaceRange', 'retainAll', 'retainWhere', 'setAll',
          'setRange', 'shuffle', 'sort', 'update', 'updateAll',
        ])
          '_f.$m(x);',
        '_f.first = x;',
        '_f.first.clear();',
        'this._f.last.add(x);',
        '_f.single[0] = 1;',
        '_f.firstOrNull?.clear();',
        '_f.lastOrNull?.add(x);',
        '_f.singleOrNull?.add(x);',
        '_f.values.first.add(x);',
        '_f.first.first = x;',
        '_f.last = x;',
        'this._f.first = x;',
        'this._f.last = x;',
        'this._f.add(x);',
        'other._f.add(x);',
        '_f!.add(x);',
        '_f?.add(x);',
        '_f[0]!.add(x);',
        '_f..add(x)..clear();',
        '_f..[0] = 1;',
        'this.._f = 1;',
        'this.._f.add(x);',
        '(_f, y) = (1, 2);',
        'for (_f in x) {}',
        'void local() { _f = 1; }',
        'run(() => _f = 1);',
      ]) {
        expect(_shared('void second() { $write }'), ['_f'], reason: write);
      }
    });

    test('reads and changes of an element\'s property do not count', () {
      for (final read in [
        'var a = _f;',
        '_f.length;',
        '_f.contains(x);',
        '_f.forEach(x);',
        '_f.value = 1;',
        '_f!;',
        '-_f;',
        'x[_f] = 1;',
        'x.add(_f);',
        'add(_f);',
      ]) {
        expect(_shared('void second() { $read }'), isEmpty, reason: read);
      }
    });

    test('a local or parameter of the same name is not the field', () {
      for (final member in [
        'void second(int _f) { _f = 1; }',
        'void second({int _f = 0}) { _f = 1; }',
        'void second() { var _f = 0; _f = 1; }',
        'void second() { var (_f, b) = x; _f = 1; }',
        'void second() { run((_f) => _f.add(1)); }',
        'void second() { void _f() {} _f = 1; }',
        'void second() { for (var _f = 0; _f < 1; _f++) {} }',
        'void second() { for (final _f in x) { _f.clear(); } }',
        'void second() { for (final (_f, b) in x) { _f.clear(); } }',
        'void second() { try {} catch (_f) { _f = 1; } }',
        'void second() { if (x case final _f) { _f.clear(); } }',
        'void second() { if (x case final _f when _f.remove(1)) {} }',
        'void second() { switch (x) { case final _f: _f.clear(); } }',
        'void second() { var y = switch (x) { final _f => _f.clear() }; }',
      ]) {
        expect(_shared(member), isEmpty, reason: member);
      }
      // The shadow ends with its block; `this.` reaches past it.
      for (final member in [
        'void second() { { var _f = 0; } _f = 1; }',
        'void second(int _f) { this._f = _f; }',
        'void second() { if (x case int _f) {} else { _f = 0; } }',
        'void second() { var y = [if (x case int _f) 1 else _f = 0]; }',
        'void second() { if (_f.add(1) case final _f) {} }',
      ]) {
        expect(_shared(member), ['_f'], reason: member);
      }
    });

    test(
      'constructors, getters and setters count; the declaration does not',
      () {
        for (final member in [
          'Notebook() { _f = 1; }',
          'Notebook() : _f = 1;',
          'Notebook(this._f);',
          'int get g => _f = 1;',
          'set s(int v) { _f = v; }',
          'static void s() { _f = 1; }',
          'late final _g = () => _f = 1;',
        ]) {
          expect(_shared(member), ['_f'], reason: member);
        }
        expect(
          _sharedFields(_notebook('var _f = 0; void a() { _f = 1; }')),
          isEmpty,
        );
        expect(
          _sharedFields(
            _notebook('var f; void a() { f = 1; } void b() { f = 2; }'),
          ),
          isEmpty,
          reason: 'public',
        );
      },
    );

    test('other declarations of the library write too, in parts as well', () {
      for (final other in [
        'extension E on Notebook { void b() { _f = 2; } }',
        'class Other { void b(Notebook n) { n._f = 2; } }',
        'void b(Notebook n) { n._f.clear(); }',
      ]) {
        final files = _notebook('var _f; void a() { _f = 1; }', other);
        expect(_sharedFields(files).keys, ['_f'], reason: other);
      }
      for (final other in [
        'class Other { var _f; void b() { _f = 2; this._f = 3; } }',
        'extension E on List { void b() { _f = 2; } }',
        'extension E on Notebook { static var _f; void b() { _f = 2; } }',
      ]) {
        final files = _notebook('var _f; void a() { _f = 1; }', other);
        expect(_sharedFields(files), isEmpty, reason: other);
      }
      final parts = {
        _library: "part 'notebook_part.dart';\nclass Notebook { var _f; void a() { _f = 1; } }",
        'app/lib/src/notebook_part.dart': "part of 'notebook.dart';\nextension E on Notebook { void b() { _f = 2; } }",
      };
      expect(_sharedFields(parts)['_f'], [
        '$_library:2',
        'app/lib/src/notebook_part.dart:2',
      ]);
    });

    test('a mixin on Notebook fails', () {
      final files = {
        _library:
            'mixin M { var _g; }\n'
            'class Notebook extends ChangeNotifier with M { var _f; }',
      };
      expect(
        _checkOwnership(files, const [], 0).single,
        allOf(contains('with [M]'), contains('owner in its own library file')),
      );
    });

    test('a base class, or another superclass, fails', () {
      for (final source in [
        'class _Base extends ChangeNotifier { var _g; }\n'
            'class Notebook extends _Base {}',
        'class Notebook extends Other {}',
        'class Notebook {}',
        'class ChangeNotifier { var _g; }\n'
            'class Notebook extends ChangeNotifier {}',
        'typedef ChangeNotifier = Other;\n'
            'class Notebook extends ChangeNotifier {}',
      ]) {
        expect(
          _checkOwnership({_library: source}, const [], 0).single,
          contains('owner in its own library file'),
          reason: source,
        );
      }
    });

    test('a subclass of Notebook in its library fails', () {
      for (final more in [
        'class Child extends Notebook { void b() { _f = 2; } }',
        'class Child = Notebook with M;',
      ]) {
        final files = _notebook('var _f; void a() { _f = 1; }', more);
        expect(
          _checkOwnership(files, const [], 0).single,
          contains('Child: no class may extend Notebook'),
          reason: more,
        );
      }
    });

    test('a mixin on Notebook writes its fields', () {
      for (final write in ['_f = 2;', 'this._f = 2;']) {
        final files = _notebook(
          'var _f; void a() { _f = 1; }',
          'mixin M on Notebook { void b() { $write } }',
        );
        expect(_sharedFields(files).keys, ['_f'], reason: write);
      }
      for (final other in [
        'mixin M on Notebook { static var _f; void b() { _f = 2; } }',
        'mixin M on List { void b() { _f = 2; } }',
      ]) {
        final files = _notebook('var _f; void a() { _f = 1; }', other);
        expect(_sharedFields(files), isEmpty, reason: other);
      }
    });

    test('formatting, comments and CRLF do not change the count', () {
      const short =
          'var _a, _b; void a() { _a = 1; _b.add(1); } '
          'void b() { _a = 2; _b..clear(); }';
      final long =
          '''
var _a,
    _b;
// _a = 3;
void a() {
  /* _b.clear(); */
  _a
      =
      1;
  _b
      .add(
        1,
      );
}

void b() {
  _a = 2;
  _b
    ..clear();
}
'''
              .replaceAll('\n', '\r\n');
      expect(_sharedFields(_notebook(short)).keys, {'_a', '_b'});
      expect(_sharedFields(_notebook(long)).keys, {'_a', '_b'});
    });
  });
}
