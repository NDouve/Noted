// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_test_support.dart';

const String _code = 'c0de0000c0de0000';

Map<String, Object?> _settings({List<String> revoked = const []}) => {
  'v': 1,
  'owner': {'kind': 'steward', 'code': _code},
  'access': {
    'codes': [
      {'id': _code, 'role': 'writer', 'hash': 'h', 'box': 'f000000000000001', 'page': 'p'},
    ],
    'revoked': revoked,
  },
  'steward': {
    'autoCommit': [_code],
    'text': 'h',
  },
};

void main() {
  const codec = FlowCodec();
  FlowData withSettings(FlowData d, Object? s) => codec.withBoxSettings(d, s)!;

  test('the codec reads and writes the top-level settings', () {
    expect(codec.hasBoxSettings, isTrue);
    final d = withSettings(sampleFlow(), _settings());
    expect(codec.boxSettings(d), _settings());
    expect(codec.boxSettings(withSettings(d, null)), isNull);
  });

  test('a merge with settings changed on both sides follows mergeBoxSettings and never conflicts over a revoke', () {
    final base = withSettings(sampleFlow(), _settings());
    final mine = withSettings(base, _settings(revoked: [_code]));
    final theirs = withSettings(base, _settings(revoked: ['other0000000000']));
    final r = codec.merge(base, mine, theirs);
    expect(r, isA<Merged<FlowData>>());
    final merged = codec.boxSettings((r as Merged<FlowData>).data);
    final expected = mergeBoxSettings(_settings(), _settings(revoked: [_code]), _settings(revoked: ['other0000000000']));
    expect(jsonEncode(merged), jsonEncode(expected.value));
    expect(BoxSettings.read(merged)!.access!.revoked, {_code, 'other0000000000'});
  });

  test('settings are absent from the snapshot and the AI text', () {
    final d = withSettings(sampleFlow(), _settings());
    expect(codec.snapshotText(d), codec.snapshotText(sampleFlow()));
    expect((codec.aiExposure(d) as AiText).text, isNot(contains('settings')));
    expect((codec.aiExposure(d) as AiText).text, isNot(contains(_code)));
  });

  test('undo of a FlowEdit that restores the top, after a revoke, keeps the revoke', () {
    final start = withSettings(sampleFlow(), _settings());
    // The edit changes an item and an unknown top-level key, so its inverse
    // holds a FlowRestoreTopOp (the case where a graft could bring settings
    // back).
    final edit = applyFlowOps(start.withTop({'x-top': 1}), [FlowWireOp.updateItem('a', {'title': 'Renamed'})]);
    final edited = (edit as FlowOpsApplied).data;
    final inverse = FlowEdit(flowInverse(start, edited));
    expect(inverse.ops.whereType<FlowRestoreTopOp>(), hasLength(1));
    final revoked = withSettings(edited, _settings(revoked: [_code]));
    final (undone, _) = inverse.apply(revoked);
    final u = undone! as FlowData;
    expect(u.itemsById['a']!.title, 'Design');
    expect(u.top.containsKey('x-top'), isFalse);
    expect(BoxSettings.read(codec.boxSettings(u))!.access!.revoked, {_code});
  });

  test('keep both strips the copy\'s codes, owner and auto-commit', () {
    final mine = commitBox(createBox(codec, const Bounds(0, 0, 700, 300)), codec, withSettings(sampleFlow(), _settings()));
    final theirsData = withSettings(applyFlowOpsOrThrow(sampleFlow(), [FlowWireOp.removeItem('c')]), _settings());
    final theirs = commitBox(mine, codec, theirsData);
    final conflicted = mine.withConflicts([BoxConflict.other(node: theirs.toRaw(), at: 1)]);
    final page = NotedPage.create(PageMeta.create(id: 'p', title: 'P', order: 0)).insertNode(conflicted);
    final placed = placeBoth(page, mine.id, codec: codec);
    final copy = placed.nodes.whereType<BoxRecord>().firstWhere((b) => b.id != mine.id);
    final s = BoxSettings.read(codec.boxSettings(codec.decode(copy.data!.decode(), 1)))!;
    expect(s.ownerCode, isNull);
    expect(s.access!.codes, isEmpty);
    expect(s.autoCommit, isEmpty);
    expect(s.stewardText, isNull);
  });

  test('encoding the decoded data gives the same bytes with settings present', () {
    final d = withSettings(sampleFlow(), _settings());
    final text = jsonEncode(codec.encode(d));
    expect(jsonEncode(codec.encode(codec.decode(jsonDecode(text), 1))), text);
  });

  test('stewardWrite takes ops only; a refused op list gives null', () {
    final d = stewardNewFlowData([
      {'op': 'addItem', 'id': 'p1', 'title': 'Core'},
    ], code: _code);
    final data = (d as FlowOpsApplied).data;
    const md = StewardWrite(content: 'x', mode: StewardWriteMode.append, code: _code);
    expect(codec.stewardWrite(data, md), isNull);
    final next = codec.stewardWrite(
      data,
      const StewardWrite(
        content: '',
        mode: StewardWriteMode.append,
        code: _code,
        ops: [
          {'op': 'addItem', 'id': 's1', 'parent': 'p1', 'title': 'Step'},
        ],
      ),
    );
    expect(next!.itemsById['s1']!.parent, 'p1');
    expect(
      codec.stewardWrite(
        data,
        const StewardWrite(
          content: '',
          mode: StewardWriteMode.append,
          code: _code,
          ops: [
            {'op': 'addItem', 'id': 'p1'},
          ],
        ),
      ),
      isNull,
      reason: 'the id is in use',
    );
  });
}

FlowData applyFlowOpsOrThrow(FlowData d, List<FlowOp> ops) => (applyFlowOps(d, ops) as FlowOpsApplied).data;
