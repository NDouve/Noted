// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Every phrase the problem log looks for still starts a printed line, every
// printed line has a phrase or is listed here as no problem, and main()
// installs the log first.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/problem_log.dart';

String _read(File f) => f.readAsStringSync().replaceAll('\r\n', '\n');

/// The app's and Noted's packages' source, `packages/third_party` left out.
List<File> _sources() {
  final libs = [
    Directory('lib'),
    for (final at in ['../packages', '../packages/boxes'])
      for (final d in Directory(at).listSync())
        if (d is Directory && !d.path.endsWith('third_party'))
          Directory('${d.path}/lib'),
  ];
  return [
    for (final lib in libs)
      if (lib.existsSync())
        for (final f in lib.listSync(recursive: true))
          if (f is File &&
              f.path.endsWith('.dart') &&
              !f.path.endsWith('problem_log.dart'))
            f,
  ];
}

/// Printed lines that report no problem, by the text they start with.
const Set<String> _noProblem = {
  // The emulator job counts these.
  'NOTED_MAIN_START',
  'Noted: window close requested; saving before exit.',
  // The link path's steps.
  'Noted: insert link: Link command invoked',
  'Noted: insert link: started',
  'Noted: insert link: dialog opened (collapsed: ',
  'Noted: insert link: dialog closed (',
  "Noted: insert link: using the note's current editor",
  'Noted: insert link: inserted at caret',
  'Noted: insert link: applied to selection',
  'Noted: insert link: Ctrl+K reached the editor',
};

/// Calls whose line isn't a literal of their own: `linkLog`'s printer (its
/// lines are read at the `linkLog` calls) and a stack printed in debug builds.
const Set<String> _forwarders = {r"'Noted: $line'", r"'$s'"};

// A Dart string literal; group 1 or 2 is its content.
final RegExp _literal = RegExp(
  r"""\s*(?:'((?:\\.|\$\{[^}]*\}|[^'\\])*)'|"((?:\\.|[^"\\])*)")""",
);

/// The fixed start of the string that begins at [at]: adjacent literals joined,
/// up to the first interpolation. Null when no literal begins there.
String? _fixedStart(String source, int at) {
  var m = _literal.matchAsPrefix(source, at);
  if (m == null) return null;
  final out = StringBuffer();
  while (m != null) {
    var text = m[1] ?? m[2]!;
    final provider = text.startsWith(r'$providerName: ');
    if (provider) text = text.substring(r'$providerName: '.length);
    final cut = text.indexOf(r'$');
    if (provider) out.write('${logProviders.first}: ');
    out.write(
      (cut < 0 ? text : text.substring(0, cut)).replaceAll(r"\'", "'"),
    );
    if (cut >= 0) break;
    m = _literal.matchAsPrefix(source, m.end);
  }
  return out.toString();
}

/// The line starts of every `debugPrint(…)` and `linkLog(…)` in [source]; a
/// call that can't be read comes back as `?` and the text after it.
List<String> _printed(String source) {
  final lines = <String>[];
  for (final call in RegExp(r'\b(debugPrint|linkLog)\(\s*').allMatches(source)) {
    final lead = call[1] == 'linkLog' ? 'Noted: ' : '';
    final rest = source.substring(call.end);
    if (_forwarders.any(rest.startsWith)) continue;
    final start = _fixedStart(source, call.end);
    if (start != null) {
      lines.add('$lead$start');
      continue;
    }
    // `condition ? 'one' : 'other'`.
    final either = RegExp(r'[\w.!]+\s*\?(?=\s*\S)').matchAsPrefix(rest);
    final first = either == null
        ? null
        : _literal.matchAsPrefix(rest, either.end);
    final colon = first == null
        ? null
        : RegExp(r'\s*:').matchAsPrefix(rest, first.end);
    final second = colon == null ? null : _fixedStart(rest, colon.end);
    if (second == null) {
      lines.add('?${rest.split('\n').first}');
    } else {
      lines.add('$lead${_fixedStart(rest, either!.end)}');
      lines.add('$lead$second');
    }
  }
  return lines;
}

bool _covered(String line) {
  final log = ProblemLog()..recordLine(line);
  return log.problems.isNotEmpty;
}

void main() {
  test('every printed line has a phrase or reports no problem', () {
    final lines = {
      for (final f in _sources()) ..._printed(_read(f)),
    };
    expect(lines.length, greaterThan(200), reason: 'the calls are not read');
    expect([
      for (final line in lines)
        if (!_noProblem.contains(line) && !_covered(line)) line,
    ], isEmpty);
    // Nothing is listed as no problem that is no longer printed.
    expect(_noProblem.difference(lines), isEmpty);
  });

  test('every listed log phrase starts a printed string', () {
    // An apostrophe is written \' in most of the sources.
    final source = [
      for (final f in _sources()) _read(f),
    ].join('\n').replaceAll(r"\'", "'");
    bool starts(String text) =>
        source.contains("'$text") ||
        source.contains('"$text') ||
        // A linkLog line is printed with "Noted: " before it.
        (text.startsWith('Noted: ') &&
            source.contains("linkLog('${text.substring('Noted: '.length)}"));
    final gone = [
      for (final p in logPhrases)
        if (!starts(p)) p,
      for (final p in providerLogPhrases)
        if (!starts('\$providerName: $p')) p,
    ];
    expect(gone, isEmpty);
  });

  test('main() installs the problem log straight after the binding', () {
    expect(
      _read(File('lib/main.dart')),
      contains(
        '  WidgetsFlutterBinding.ensureInitialized();\n  installProblemLog();\n',
      ),
    );
  });
}
