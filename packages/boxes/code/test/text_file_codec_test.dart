// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_box_code/noted_box_code.dart';
import 'package:noted_box_code/src/text_file_codec.dart' show debugBase64Encodes;
import 'package:noted_core/noted_core.dart';

void main() {
  const codec = TextFileCodec();

  AttachmentRef folderRef(String name, [String text = 'x']) {
    final bytes = Uint8List.fromList(utf8.encode(text));
    final hash = contentHash(bytes);
    return AttachmentRef(name: name, size: bytes.length, hash: hash, file: attachmentFileName(hash, 'txt'));
  }

  AttachmentRef embeddedRef(String name, String text) {
    final bytes = Uint8List.fromList(utf8.encode(text));
    return AttachmentRef(name: name, size: bytes.length, hash: contentHash(bytes), bytes: bytes);
  }

  TextFileData data({String name = 'a.txt', String text = 'x', String? draft, String? draftBy, Map<String, Object?> extra = const {}}) =>
      TextFileData(file: folderRef(name, text), preview: text, draft: draft, draftBy: draftBy, extra: extra);

  TextFileData merged(MergeResult<TextFileData> r) => (r as Merged<TextFileData>).data;

  test('the type, version, sizing and create', () {
    expect(codec.typeId, 'noted.textfile');
    expect(codec.dataVersion, 1);
    expect(codec.sizing, BoxSizing.fixed);
    expect(codec.apiVersion, boxApiVersion);
    final c = codec.create();
    expect(c.file.name, 'untitled.txt');
    expect(c.file.size, 0);
    expect(c.draft, isNull);
    expect(codec.decode(codec.encode(c), 1).file, c.file);
  });

  test('round trip, folder and embedded, with a draft', () {
    for (final ref in [folderRef('a.txt', 'hello'), embeddedRef('b.md', 'hello')]) {
      final d = TextFileData(file: ref, preview: 'hello', draft: 'hello!', draftBy: 'dev');
      final json = jsonDecode(jsonEncode(codec.encode(d))) as Map<String, Object?>;
      expect(json.keys, containsAll(['file', 'preview', 'draft', 'draftBy']));
      final back = codec.decode(json, 1);
      expect(back.file, ref);
      expect(back.preview, 'hello');
      expect(back.draft, 'hello!');
      expect(back.draftBy, 'dev');
    }
  });

  test('the draft keys are left out when there is no draft', () {
    final json = codec.encode(data()) as Map;
    expect(json.containsKey('draft'), isFalse);
    expect(json.containsKey('draftBy'), isFalse);
  });

  test('unknown keys are kept through decode, encode and a save', () {
    final src = {
      'file': codec.encode(data())! is Map ? (codec.encode(data())! as Map)['file'] : null,
      'preview': 'x',
      'x-keep': [1, 2],
      'y': {'z': true},
    };
    final d = codec.decode(src, 1);
    expect(d.extra, {'x-keep': [1, 2], 'y': {'z': true}});
    expect((codec.encode(d)! as Map)['x-keep'], [1, 2]);
    final saved = d.copyWith(file: folderRef('a.txt', 'new'), preview: 'new', clearDraft: true);
    expect((codec.encode(saved)! as Map)['y'], {'z': true});
    final typed = d.copyWith(draft: 'q', draftBy: 'dev');
    expect((codec.encode(typed)! as Map)['x-keep'], [1, 2]);
  });

  test('unreadable data throws', () {
    expect(() => codec.decode('x', 1), throwsFormatException);
    expect(() => codec.decode({'preview': 'x'}, 1), throwsFormatException);
  });

  group('snapshot', () {
    test('the name, a line break and the preview', () {
      expect(codec.snapshotText(data(text: 'hello')), '[text file: a.txt]\nhello');
    });

    test('the draft takes the place of the preview', () {
      expect(codec.snapshotText(data(text: 'old', draft: 'newer', draftBy: 'd')), '[text file: a.txt]\nnewer');
    });

    test('the name is cleaned as the file box cleans its label', () {
      expect(codec.snapshotText(data(name: 'a\u202eb.txt')), startsWith('[text file: a·b.txt]\n'));
    });

    test('a long draft is cut at 16 KiB with the size of the whole', () {
      final long = 'abcdefgh\n' * 5000;
      final s = codec.snapshotText(data(draft: long, draftBy: 'd'));
      final body = s.substring('[text file: a.txt]\n'.length);
      expect(body, endsWith('\n… (44 KB in all)'));
      final shown = body.substring(0, body.length - '\n… (44 KB in all)'.length);
      expect(utf8.encode(shown).length, lessThanOrEqualTo(16 * 1024));
      expect(utf8.encode(shown).length, greaterThan(16 * 1024 - 8));
    });

    test('a preview of a bigger file carries the size of the file', () {
      final ref = AttachmentRef(name: 'big.txt', size: 3 * 1024 * 1024, hash: 'h', file: 'f');
      final d = TextFileData(file: ref, preview: 'first lines');
      expect(codec.snapshotText(d), '[text file: big.txt]\nfirst lines\n… (3.0 MB in all)');
    });

    test('a cut never splits a character', () {
      final d = data(draft: '€' * 7000, draftBy: 'd'); // 3 bytes each
      final body = codec.snapshotText(d).split('\n')[1];
      expect(body.runes.every((r) => r == 0x20AC), isTrue);
      expect(utf8.encode(body).length, lessThanOrEqualTo(16 * 1024));
    });
  });

  test('textFilePreview is the first 16 KiB', () {
    expect(textFilePreview('short'), 'short');
    expect(utf8.encode(textFilePreview('é' * 20000)).length, 16 * 1024);
  });

  test('folderFiles lists the folder file, not an embedded one', () {
    final d = data();
    expect(codec.folderFiles(d), [d.file.file]);
    expect(codec.folderFiles(TextFileData(file: embeddedRef('e.txt', 'x'))), isEmpty);
  });

  group('its attachment (Box API 0.35)', () {
    final embedded = embeddedRef('e.txt', 'the text');
    final hash = embedded.hash;
    final bytes = embedded.bytes!;
    Map<String, Object?> stored(Map<String, Object?> file) => {
      'file': {'name': 'e.txt', 'size': bytes.length, 'hash': hash, ...file, 'later': 1},
      'preview': 'the text',
      'draft': 'more text',
      'draftBy': 'd',
      'later': 2,
    };

    test('is listed from the folder or embedded', () {
      final folder = codec.attachments(codec.decode(stored({'file': '$hash.txt'}), 1)).single;
      expect((folder.hash, folder.file, folder.bytes), (hash, '$hash.txt', null));
      final inPage = codec.attachments(TextFileData(file: embedded)).single;
      expect((inPage.hash, inPage.file), (hash, null));
      expect(inPage.bytes, bytes);
    });

    test('is embedded again with the draft and every unknown key kept', () {
      final folder = codec.decode(stored({'file': '$hash.txt'}), 1);
      expect(codec.encode(codec.embedAttachment(folder, hash, bytes)!), stored({'data': base64Encode(bytes)}));
      expect(codec.embedAttachment(folder, hash, Uint8List(3)), isNull);
      expect(codec.embedAttachment(folder, contentHash(Uint8List(3)), Uint8List(3)), isNull);
      expect(codec.embedAttachment(TextFileData(file: embedded), hash, bytes), isNull);
    });
  });

  test('isEmpty is false', () {
    expect(codec.isEmpty(codec.create()), isFalse);
  });

  test('the AI sees the snapshot; no AI or steward writes', () {
    final d = data(draft: 'dd', draftBy: 'x');
    final e = codec.aiExposure(d);
    expect(e, isA<AiText>());
    expect((e as AiText).text, codec.snapshotText(d));
    expect(codec.aiWrite(d, const AiWrite(connectionId: 'c', content: 'x', mode: AiWriteMode.append)), isNull);
    expect(codec.stewardWrite(d, const StewardWrite(content: 'x', mode: StewardWriteMode.append, code: 'c')), isNull);
  });

  test('the codec needs the attachments permission', () {
    expect(codec.permissions, {attachmentsPermission});
  });

  group('merge', () {
    final base = data(text: 'a');
    final saved = data(text: 'ab', name: 'a.txt');
    final draftA = base.copyWith(draft: 'a1', draftBy: 'dev-a');

    test('one side equal to the base takes the other', () {
      expect(merged(codec.merge(base, base, saved)).file, saved.file);
      expect(merged(codec.merge(base, draftA, base)).draft, 'a1');
    });

    test('both equal gives it', () {
      expect(merged(codec.merge(base, saved, data(text: 'ab'))).file, saved.file);
    });

    test('both changed differently is a conflict', () {
      expect(codec.merge(base, draftA, base.copyWith(draft: 'b1', draftBy: 'dev-b')), isA<Conflicted<TextFileData>>());
    });

    test('a draft against another device\'s save is a conflict', () {
      expect(codec.merge(base, draftA, saved), isA<Conflicted<TextFileData>>());
    });

    test('the file, preview, draft and draft owner merge as one unit', () {
      // The draft owner changes on one side, the preview on the other: field
      // by field they would merge, as one unit they conflict.
      final b = base.copyWith(draft: 'a1', draftBy: 'dev-a');
      expect(codec.merge(b, b.copyWith(draftBy: 'dev-b'), b.copyWith(preview: 'changed')),
          isA<Conflicted<TextFileData>>());
    });

    test('unknown keys merge one by one', () {
      final b = data(extra: {'k1': 1, 'k2': 1});
      final m = data(extra: {'k1': 2, 'k2': 1});
      final t = data(extra: {'k1': 1, 'k2': 3, 'k3': 'new'});
      final r = merged(codec.merge(b, m, t));
      expect(r.extra, {'k1': 2, 'k2': 3, 'k3': 'new'});
    });

    test('the same unknown key changed differently is a conflict; removed on one side is removed', () {
      final b = data(extra: {'k': 1});
      expect(codec.merge(b, data(extra: {'k': 2}), data(extra: {'k': 3})), isA<Conflicted<TextFileData>>());
      expect(merged(codec.merge(b, data(), data(extra: {'k': 1}))).extra, isEmpty);
    });
  });

  test('the base64 of an embedded file is encoded once per bytes object', () {
    final ref = embeddedRef('big.txt', 'x' * (1024 * 1024));
    final d = TextFileData(file: ref, preview: 'x');
    final before = debugBase64Encodes;
    final first = (codec.encode(d)! as Map)['file'] as Map;
    expect(debugBase64Encodes, before + 1);
    final second = (codec.encode(d.copyWith(draft: 'q', draftBy: 'd'))! as Map)['file'] as Map;
    expect(debugBase64Encodes, before + 1, reason: 'the second encode used the cache');
    expect(identical(first['data'], second['data']), isTrue, reason: 'the cached string');
    expect(first['data'], base64Encode(ref.bytes!));
  });

  test('a TextFileEdit swaps the data and returns its inverse', () {
    final before = data(text: 'a');
    final after = data(text: 'b');
    final (back, inverse) = TextFileEdit(before).apply(after);
    expect(back, same(before));
    final (again, _) = inverse.apply(back);
    expect(again, same(after));
  });
}
