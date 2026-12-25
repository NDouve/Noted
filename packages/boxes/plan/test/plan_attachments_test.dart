// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_plan/plan_model.dart';
import 'package:noted_core/noted_core.dart';

// BoxCodec.attachments and embedAttachment (Box API 0.35) of the Plan box: its
// tracing image, usable or not.
void main() {
  const codec = PlanCodec();
  final bytes = Uint8List.fromList(utf8.encode('the picture'));
  final other = Uint8List.fromList(utf8.encode('some other'));
  final hash = contentHash(bytes);

  Map<String, Object?> json(Map<String, Object?> file, {Map<String, Object?> more = const {}}) => {
    ...codec.encode(PlanData.empty())! as Map<String, Object?>,
    'image': {
      'file': {'name': 'a.png', 'size': bytes.length, 'hash': hash, ...file, 'later': 1},
      'width': 3,
      'height': 2,
      'x': 0,
      'y': 0,
      'metersPerPixel': 1,
      ...more,
    },
  };
  PlanData plan(Map<String, Object?> file, {Map<String, Object?> more = const {}}) =>
      codec.decode(json(file, more: more), 1);

  test('the tracing image is listed from the folder or embedded', () {
    final folder = codec.attachments(plan({'file': '$hash.png'})).single;
    expect((folder.hash, folder.file, folder.bytes), (hash, '$hash.png', null));
    final embedded = codec.attachments(plan({'data': base64Encode(bytes)})).single;
    expect((embedded.hash, embedded.file), (hash, null));
    expect(embedded.bytes, bytes);
    expect(codec.attachments(PlanData.empty()), isEmpty);
  });

  test('a refused name and damaged data are held nowhere', () {
    for (final file in [
      {'file': '../a.png'},
      {'data': base64Encode(other)},
      {'data': 'not base64'},
    ]) {
      final a = codec.attachments(plan(file)).single;
      expect((a.hash, a.file, a.bytes), (hash, null, null), reason: '$file');
    }
  });

  test('it is embedded again with everything else kept, also in an image this version can\'t use', () {
    for (final more in [
      {'locked': true, 'later': 2},
      {'width': 'x'},
    ]) {
      final before = plan({'file': '$hash.png'}, more: more);
      final after = codec.embedAttachment(before, hash, bytes)!;
      expect(codec.encode(after), json({'data': base64Encode(bytes)}, more: more));
      expect(codec.attachments(after).single.bytes, bytes);
      expect(codec.encode(before), json({'file': '$hash.png'}, more: more));
    }
  });

  test('nothing is embedded for another file, other bytes, or where a stored value would go', () {
    final folder = plan({'file': '$hash.png'});
    expect(codec.embedAttachment(folder, contentHash(other), other), isNull);
    expect(codec.embedAttachment(folder, hash, other), isNull);
    expect(codec.embedAttachment(plan({'data': base64Encode(bytes)}), hash, bytes), isNull);
    expect(codec.embedAttachment(plan({'file': '$hash.png', 'data': base64Encode(other)}), hash, bytes), isNull);
    expect(codec.embedAttachment(plan({'file': 5}), hash, bytes), isNull);
    expect(codec.embedAttachment(PlanData.empty(), hash, bytes), isNull);
  });
}
