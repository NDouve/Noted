// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_code/noted_box_code.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

void main() {
  const codec = CodeCodec();

  CodeData merged(MergeResult<CodeData> r) => (r as Merged<CodeData>).data;

  test('the type, version and sizing', () {
    expect(codec.typeId, 'noted.code');
    expect(codec.dataVersion, 1);
    expect(codec.sizing, BoxSizing.fixed);
    expect(codec.apiVersion, boxApiVersion);
    expect(codec.create().text, '');
    expect(codec.create().language, 'plain');
  });

  test('round trip', () {
    const d = CodeData(language: 'dart', text: 'void main() {}\n');
    final json = codec.encode(d);
    expect(json, {'language': 'dart', 'text': 'void main() {}\n'});
    final back = codec.decode(json, 1);
    expect(back.language, 'dart');
    expect(back.text, d.text);
  });

  test('unknown keys are kept through decode, encode, a save and a language change', () {
    final d = codec.decode({'language': 'dart', 'text': 'a', 'x-keep': [1, 2], 'y': {'z': true}}, 1);
    expect(codec.encode(d), {'language': 'dart', 'text': 'a', 'x-keep': [1, 2], 'y': {'z': true}});
    final typed = d.copyWith(text: 'ab');
    expect((codec.encode(typed)! as Map)['x-keep'], [1, 2]);
    final lang = typed.copyWith(language: 'python');
    expect(codec.encode(lang), {'language': 'python', 'text': 'ab', 'x-keep': [1, 2], 'y': {'z': true}});
    // A save: the box record's data.
    final box = commitBox(createBox(codec, const Bounds(0, 0, 10, 10)), codec, lang);
    expect(codec.encode(codec.decode(box.data!.decode(), 1)), codec.encode(lang));
  });

  test('an unknown language is kept as written and shown as plain', () {
    final d = codec.decode({'language': 'klingon', 'text': 'q'}, 1);
    expect(codec.encode(d), {'language': 'klingon', 'text': 'q'});
    expect(codeLanguageFor('klingon').id, 'plain');
    expect(codeLanguageFor('klingon').name, 'Plain text');
  });

  test('every listed language has an id, a name and an extension', () {
    expect(codeLanguages.map((l) => l.id), [
      'plain', 'dart', 'python', 'javascript', 'typescript', 'json', 'yaml', 'markdown', 'html', 'css', 'sql',
      'shell', 'powershell', 'c', 'cpp', 'csharp', 'java', 'kotlin', 'swift', 'go', 'rust', 'xml', 'csv',
    ]);
    expect(codeLanguageFor('plain').extension, 'txt');
    expect(codeLanguageFor('dart').extension, 'dart');
  });

  test('unreadable data throws', () {
    expect(() => codec.decode('x', 1), throwsFormatException);
    expect(() => codec.decode({'language': 'dart'}, 1), throwsFormatException);
  });

  group('snapshot', () {
    String snap(String text, [String language = 'plain']) =>
        codec.snapshotText(CodeData(language: language, text: text));

    test('plain has no language after the fence', () {
      expect(snap('a'), '```\na\n```');
    });

    test('the language follows the opening fence', () {
      expect(snap('a', 'dart'), '```dart\na\n```');
    });

    test('the fence is one backtick longer than the longest run, at least three', () {
      expect(snap('a `b` c'), '```\na `b` c\n```');
      expect(snap('x ``` y'), '````\nx ``` y\n````');
      expect(snap('`````'), '``````\n`````\n``````');
      expect(snap('`` ` ```'), '````\n`` ` ```\n````');
    });

    test('an unknown language id with a space or backtick is left out', () {
      expect(snap('a', 'not ok'), '```\na\n```');
      expect(snap('a', 'klingon'), '```klingon\na\n```');
    });
  });

  test('isEmpty is false, even for an empty block', () {
    expect(codec.isEmpty(const CodeData()), isFalse);
  });

  test('the AI sees the snapshot', () {
    const d = CodeData(language: 'dart', text: 'a');
    final e = codec.aiExposure(d);
    expect(e, isA<AiText>());
    expect((e as AiText).text, codec.snapshotText(d));
  });

  test('no AI or steward writes', () {
    const d = CodeData(text: 'a');
    expect(
      codec.aiWrite(d, const AiWrite(connectionId: 'c', content: 'x', mode: AiWriteMode.append)),
      isNull,
    );
    expect(codec.stewardWrite(d, const StewardWrite(content: 'x', mode: StewardWriteMode.append, code: 'c')), isNull);
    expect(codec.folderFiles(d), isEmpty);
  });

  group('merge', () {
    const base = CodeData(text: 'a');
    const edited = CodeData(text: 'ab');
    const lang = CodeData(language: 'dart', text: 'a');

    test('one side equal to the base takes the other', () {
      expect(merged(codec.merge(base, base, edited)).text, 'ab');
      expect(merged(codec.merge(base, edited, base)).text, 'ab');
      expect(merged(codec.merge(base, lang, base)).language, 'dart');
    });

    test('both equal gives it', () {
      expect(merged(codec.merge(base, edited, const CodeData(text: 'ab'))).text, 'ab');
    });

    test('both changed differently is a conflict, a language change included', () {
      expect(codec.merge(base, edited, const CodeData(text: 'ac')), isA<Conflicted<CodeData>>());
      expect(codec.merge(base, edited, lang), isA<Conflicted<CodeData>>());
    });

    test('an unknown key counts as a change', () {
      final withKey = codec.decode({'language': 'plain', 'text': 'a', 'k': 1}, 1);
      expect(merged(codec.merge(base, base, withKey)).extra, {'k': 1});
      expect(codec.merge(base, withKey, edited), isA<Conflicted<CodeData>>());
    });
  });

  test('CodeEdit swaps the data and returns its inverse', () {
    const before = CodeData(text: 'a');
    const after = CodeData(language: 'dart', text: 'ab');
    final (back, inverse) = const CodeEdit(before).apply(after);
    expect(back, same(before));
    final (again, _) = inverse.apply(back);
    expect(again, same(after));
  });

  group('export', () {
    const module = CodeModule();
    ExportContext ctx() => const ExportContext(size: Size(480, 240));

    test('text, with the language\'s extension', () async {
      expect(module.exportFormats(const CodeData(language: 'python')).single.extension, 'py');
      expect(module.exportFormats(const CodeData()).single.extension, 'txt');
      expect(module.exportFormats(const CodeData(language: 'klingon')).single.extension, 'txt');
    });

    test('exactly the text', () async {
      const text = 'a\r\n  b\n\n';
      final f = await module.export(const CodeData(language: 'python', text: text), module.exportFormats(const CodeData(language: 'python')).single, ctx());
      expect(utf8.decode(f!.bytes), text);
    });
  });
}
