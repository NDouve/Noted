// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_core/noted_core.dart';

import 'image_page.dart';

void main() {
  final codecs = <String, BoxCodec<Object?>>{'image': const ImageCodec(), 'file': const FileCodec()};

  group('two different unreadable records are both kept (area R-4)', () {
    for (final MapEntry(:key, value: codec) in codecs.entries) {
      // The hash is lost, the bytes are not.
      BoxRecord damaged(String bytes, String rev) => recordOf(codec, {
        key: {'name': 'x', 'size': 1, 'data': base64Encode(utf8.encode(bytes))},
      }, rev: rev);

      test('in a merge of a page with an $key box', () {
        final base = damaged('base', 'r-1');
        final mine = damaged('mine', 'r-2');
        final theirs = damaged('theirs', 'r-3');
        final merged = mergePage(
          pageOf([base]),
          pageOf([mine]),
          pageOf([theirs]),
          attachmentModules().codecs,
          theirsTime: 1,
        );
        final box = merged.page.node('b')! as BoxRecord;
        expect(box.data!.text, mine.data!.text);
        expect(box.isConflicted, isTrue);
        final other = readNode(box.conflicts.single.node!, fallbackId: 'b') as BoxRecord;
        expect(other.data!.text, theirs.data!.text);
      });

      test('identical unreadable $key records stay as they are', () {
        final both = damaged('both', 'r-2');
        final merged = mergePage(
          pageOf([damaged('base', 'r-1')]),
          pageOf([both]),
          pageOf([both]),
          attachmentModules().codecs,
          theirsTime: 1,
        );
        expect((merged.page.node('b')! as BoxRecord).toRaw().text, both.toRaw().text);
      });
    }
  });
}
