// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A publish or a move that lost its answer may have landed. The callers in lib
// use the calls that say so: `publishExclusive` only knows yes and no, so each
// caller of it is named here with its reason, and a file that moves handles
// `MoveOutcome.unknown`. (`publishNew` throws PublicationUnconfirmed, which is no
// FileSystemException, and `publishForAnswer` gives all three.)

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Where the yes-and-no publish may be named, and why.
const Map<String, String> _yesNoCallers = {
  'packages/noted_core/lib/src/storage/exclusive_publish.dart': 'declares it',
  'packages/noted_core/lib/noted_core.dart': 'exports it',
  'packages/noted_mcp/lib/src/closed_writer.dart': 'asks publishAnswerOf after a no or a throw',
  'packages/noted_sync/lib/src/journal.dart': 'the pull reads a no as "version not applied"',
  'packages/noted_sync/lib/src/pull_engine.dart': 'the pull reads a no as "version not applied"',
  'app/lib/src/notebook_inbox.dart': 'Create Inbox.md: a no writes nothing more, and the file there is read',
};

/// The lines of [source] that name the yes-and-no publish outside a comment.
List<String> yesNoPublishes(String source) => [
  for (final line in source.split(RegExp(r'\r?\n')))
    if (RegExp(r'\bpublishExclusive(Uncoordinated)?\b').hasMatch(line.split('//').first)) line.trim(),
];

/// Whether [source] moves files and never says what an unknown answer means.
bool dropsUnknownMove(String source) {
  final code = source.split(RegExp(r'\r?\n')).map((l) => l.split('//').first).join('\n');
  return RegExp(r'\bmoveExclusive\(').hasMatch(code) && !code.contains('MoveOutcome.unknown');
}

void main() {
  final root = Directory.current.path.endsWith('app') ? Directory.current.parent : Directory.current;
  final lib = <String, String>{
    for (final dir in [Directory('${root.path}/app/lib'), Directory('${root.path}/packages')])
      for (final f in dir.listSync(recursive: true, followLinks: false))
        if (f is File && f.path.endsWith('.dart') && f.path.replaceAll(r'\', '/').contains('/lib/'))
          f.path.replaceAll(r'\', '/').substring(root.path.length + 1): f.readAsStringSync(),
  };

  test('every caller of the publish that only knows yes and no is named with its reason', () {
    final found = {
      for (final e in lib.entries)
        if (yesNoPublishes(e.value).isNotEmpty) e.key,
    };
    expect(
      found.difference(_yesNoCallers.keys.toSet()),
      isEmpty,
      reason: 'call publishNew or publishForAnswer: a publish that lost its answer is neither done nor "taken"',
    );
    expect(_yesNoCallers.keys.toSet().difference(found), isEmpty, reason: 'no longer there: take it off the list');
  });

  test('every file that moves files says what an unknown answer means', () {
    expect([
      for (final e in lib.entries)
        if (dropsUnknownMove(e.value)) e.key,
    ], isEmpty);
  });

  test('the checks find what they are for', () {
    expect(yesNoPublishes('if (!await publishExclusive(tmp, path)) return false;'), hasLength(1));
    expect(yesNoPublishes('this.publish = publishExclusive,'), hasLength(1));
    expect(yesNoPublishes('// publishExclusive\nawait publishExclusiveIf(a, b);'), isEmpty);
    expect(dropsUnknownMove('if (await moveExclusive(a, b) == MoveOutcome.moved) {}'), isTrue);
    expect(dropsUnknownMove('await moveExclusive(a, b);\ncase MoveOutcome.unknown:'), isFalse);
  });
}
