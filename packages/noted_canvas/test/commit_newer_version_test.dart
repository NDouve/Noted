// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// `commit` and `editBox` leave a box saved at a newer data version than its
// codec reads as it is, for any module (run-diff-2 R-2): they used to stamp the
// codec's older version over it.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

class _Codec extends BoxCodec<String> {
  const _Codec();
  @override
  String get typeId => 'test.note';
  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  String create() => '';
  @override
  String decode(Object? json, int storedVersion) => json! as String;
  @override
  Object? encode(String data) => data;
  @override
  String snapshotText(String data) => data;
  @override
  AiExposure aiExposure(String data) => AiText(data);
}

class _Module extends BoxModule<String> {
  const _Module();
  @override
  BoxCodec<String> get codec => const _Codec();
  @override
  Widget buildEditor(BuildContext context, BoxContext<String> box) => Text(box.data);
  @override
  Widget buildView(BuildContext context, BoxContext<String> box) => Text(box.data);
}

class _SetText implements BoxEdit {
  const _SetText(this.before);
  final String before;
  @override
  (Object?, BoxEdit) apply(Object? data) => (before, _SetText(data! as String));
}

const _id = 'a000000000000001';

BoxRecord _read(int version) => readNode(
  RawJson.trusted(
    '{"id":"$_id","type":"text","x":50,"y":50,"width":200,"height":60,"text":"snap","noted":'
    '{"type":"test.note","v":$version,"rev":"r1","data":"stored"}}',
  ),
  fallbackId: _id,
) as BoxRecord;

CanvasController _controller(BoxRecord box, {void Function(NotedPage)? onChanged}) => CanvasController(
  NotedPage.create(PageMeta.create(id: 'p', title: 'T', order: 0)).insertNode(box),
  ModuleRegistry()..register(const _Module(), alwaysOn: true, isDefault: true),
  onChanged: onChanged,
);

void main() {
  group('a box saved at a newer data version than its codec reads', () {
    test('commit returns null and changes nothing', () {
      var saves = 0;
      final c = _controller(_read(2), onChanged: (_) => saves++);
      final before = c.page;
      expect(c.commit(_id, 'changed'), isNull);
      expect(identical(c.page, before), isTrue);
      expect(saves, 0);
    });

    test('editBox returns null: no change, no undo step', () {
      final c = _controller(_read(2));
      final before = c.page;
      expect(c.editBox(_id, 'changed', undo: const _SetText('stored')), isNull);
      expect(identical(c.page, before), isTrue);
      expect(c.canUndo, isFalse);
    });

    test('an older or the same version is written as before, at the codec\'s version', () {
      for (final v in [0, 1]) {
        final c = _controller(_read(v));
        final next = c.commit(_id, 'changed');
        expect(next, isNotNull);
        expect(next!.dataVersion, 1);
        final edited = _controller(_read(v)).editBox(_id, 'changed', undo: const _SetText('stored'));
        expect(edited!.dataVersion, 1);
      }
    });
  });
}
