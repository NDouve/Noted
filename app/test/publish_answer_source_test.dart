// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A publish or a move that lost its answer may have landed. The callers in lib
// use the calls that say so: `publishExclusive` only knows yes and no, so each
// caller of it is named here with its reason. A function that calls
// `publishForAnswer`, `publishNew` or `moveExclusive` says what an unknown answer
// means, or is named here too. The check reads the text of the function: that it
// does the right thing is for the tests.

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
  'app/lib/src/steward_history.dart': 'after a no or a throw it drops only files that hold what it wrote, and says no record was kept',
};

/// The lines of [source] that name the yes-and-no publish outside a comment.
List<String> yesNoPublishes(String source) => [
  for (final line in source.split(RegExp(r'\r?\n')))
    if (RegExp(r'\bpublishExclusive(Uncoordinated)?\b').hasMatch(line.split('//').first)) line.trim(),
];

/// The functions that call one of the three and don't name the unknown answer,
/// and why.
const Map<String, String> _unnamed = {
  'app/lib/src/notebook.dart _settleAbsence': 'anything but landed: what is there is read at the next retry',
  'app/lib/src/notebook.dart _takenHashName': 'a put-back is not looked at: nothing more is done either way',
  'app/lib/src/attachment_copy.dart restoreKeptCopy': 'anything but taken: the caller reads and checks what is at the name',
  'app/lib/src/icloud_folders.dart _readList': 'anything but taken: the copy is read back and compared',
  'app/lib/src/icloud_folders.dart _publishProbe': 'only a sure yes passes the probe',
};

/// The functions of [source] that drop an unknown answer: `name: call`. A
/// function is the text from one declaration to the next, by the indent.
List<String> droppedUnknowns(String source) {
  final out = <String>[];
  final code = [for (final l in source.split(RegExp(r'\r?\n'))) l.trimLeft().startsWith('//') ? '' : l.split(' // ').first];
  final top = RegExp(r'^[A-Za-z@_]'), member = RegExp(r'^  [A-Za-z@_]');
  final type = RegExp(r'^(?:(?:abstract|base|final|sealed|interface|mixin) )*(?:class|mixin|enum|extension)\b');
  var inType = false;
  for (var i = 0; i < code.length; i++) {
    if (top.hasMatch(code[i])) inType = type.hasMatch(code[i]);
    bool starts(String l) => top.hasMatch(l) || inType && member.hasMatch(l);
    if (!starts(code[i])) continue;
    var end = i + 1;
    while (end < code.length && !starts(code[end])) {
      end++;
    }
    final body = code.sublist(i, end).join('\n');
    final name = RegExp(r'(\w+)(?:<[^(]*>)?\(').firstMatch(body)?.group(1) ?? body;
    bool calls(String f) => RegExp('(?<![\\w.])$f\\(').hasMatch(body) && name != f;
    // Asked and not looked at.
    bool discards(String f) => RegExp('[;{}]\\s*(?:unawaited\\()?(?:await )?$f\\(').hasMatch(body);
    if (calls('publishForAnswer') && (discards('publishForAnswer') || !body.contains('PublishAnswer.unknown'))) {
      out.add('$name: publishForAnswer');
    }
    // One that is passed on as it is needs no word.
    final passes = RegExp(r'(?:=>|return)\s+(?:await )?moveExclusive\(').hasMatch(body) && 'moveExclusive('.allMatches(body).length == 1 && !body.contains('MoveOutcome.');
    if (calls('moveExclusive') && (discards('moveExclusive') || !passes && !body.contains('MoveOutcome.unknown'))) {
      out.add('$name: moveExclusive');
    }
    // It throws: only a catch of everything that ends there drops it.
    final broad = RegExp(r'\bcatch \(|\bon (?:Object|Exception)\b|\.(?:catchError|onError|ignore)\b');
    final typed = body.replaceAll(RegExp(r'\bon (?!Object\b|Exception\b)\w+ catch \('), '');
    if (calls('publishNew') && broad.hasMatch(typed) && !body.contains('on PublicationUnconfirmed') && !body.contains('rethrow;')) out.add('$name: publishNew');
  }
  return out;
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

  test('every function that publishes or moves says what an unknown answer means', () {
    final found = {
      for (final e in lib.entries)
        for (final f in droppedUnknowns(e.value)) '${e.key} ${f.split(':').first}',
    };
    expect(found.difference(_unnamed.keys.toSet()), isEmpty, reason: 'it may have landed: say so, and never write again');
    expect(_unnamed.keys.toSet().difference(found), isEmpty, reason: 'no longer there: take it off the list');
  });

  test('the checks find what they are for', () {
    expect(yesNoPublishes('if (!await publishExclusive(tmp, path)) return false;'), hasLength(1));
    expect(yesNoPublishes('this.publish = publishExclusive,'), hasLength(1));
    expect(yesNoPublishes('// publishExclusive\nawait publishExclusiveIf(a, b);'), isEmpty);
    List<String> of(String body) => droppedUnknowns('class A {\n  Future<void> f() async {\n    $body\n  }\n}');
    expect(of('if (await publishForAnswer(a, b) == PublishAnswer.landed) return;'), ['f: publishForAnswer']);
    expect(of('await publishForAnswer(a, b);\n    PublishAnswer.unknown;'), ['f: publishForAnswer']);
    expect(of('final r = await publishForAnswer(a, b);\n    if (r == PublishAnswer.unknown) return;'), isEmpty);
    expect(of('if (await moveExclusive(a, b) == MoveOutcome.moved) {}'), ['f: moveExclusive']);
    expect(of('await moveExclusive(a, b);\n    MoveOutcome.unknown;'), ['f: moveExclusive']);
    expect(of('return moveExclusive(a, b);'), isEmpty);
    expect(of('return await moveExclusive(a, b) == MoveOutcome.moved;'), ['f: moveExclusive']);
    expect(of('try { await publishNew(a, b); } catch (_) {}'), ['f: publishNew']);
    expect(of('try { await publishNew(a, b); } on Object {}'), ['f: publishNew']);
    expect(of('await publishNew(a, b).catchError((_) => false);'), ['f: publishNew']);
    expect(of('try { await publishNew(a, b); } on FileSystemException catch (e) {}'), isEmpty);
    expect(of('try { await publishNew(a, b); } on PublicationUnconfirmed {} catch (_) {}'), isEmpty);
  });
}
