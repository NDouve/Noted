// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_steward/noted_box_steward.dart';
import 'package:noted_core/noted_core.dart';

const _a = '00000000000000a1';

Map<String, Object?> _code(String id) => StewardCode.entry(
  id: id,
  label: 'Mine',
  hash: aiKeyHash('k'),
  created: DateTime.utc(2026, 12, 6),
  binder: 'bdr',
  box: 'stw',
);

void main() {
  const codec = StewardBoxCodec();
  const inbox = StewardInboxCodec();

  test('the steward box round-trips, and its snapshot and AI text never hold a hash', () {
    final d = codec.create().withCode(_code(_a));
    final back = codec.decode(codec.encode(d), 1);
    expect(back.codes.single.id, _a);
    expect(codec.snapshotText(back), isNot(contains(aiKeyHash('k'))));
    expect((codec.aiExposure(back) as AiText).text, isNot(contains(aiKeyHash('k'))));
    expect(() => codec.decode({'codes': []}, 1), throwsFormatException);
  });

  test('codes, tombstones and closed writes are its settings: kept out of undo and stripped from copies', () {
    final d = codec.create().withCode(_code(_a)).withRevoked(['00000000000000b2']).withClosedWrites(true);
    final s = codec.boxSettings(d);
    expect(BoxSettings.read(s)!.access!.closedWritesSwitch, isTrue);
    final copy = codec.withBoxSettings(d, boxSettingsForCopy(s))!;
    expect(copy.codes, isEmpty);
    expect(copy.revoked, {'00000000000000b2'});
    expect(copy.closedWrites, isTrue, reason: 'a scalar is kept; the copy has no code to use it');
    final back = codec.withBoxSettings(codec.create(), s)!;
    expect(back.codes.single.id, _a);
  });

  test('a conflict choice keeps a tombstone from the dropped side', () {
    final live = codec.create().withCode(_code(_a));
    final revoked = live.withRevoked([_a]);
    final merged = mergeBoxSettingsTwoWay(codec.boxSettings(live), codec.boxSettings(revoked));
    expect(codec.withBoxSettings(live, merged.value)!.revoked, {_a});
  });

  test('the inbox shows a placeholder to page readers and merges without conflict', () {
    final d = inbox.create().withEntry({'id': 'e1', 'text': 'x', 'type': 'finding', 'status': 'open'});
    expect(inbox.aiExposure(d), isA<AiPlaceholder>());
    expect(inbox.snapshotText(d), '[finding] x');
    expect(inbox.merge(d, d.withStatus('e1', 'dismissed'), d.withStatus('e1', 'filed', filed: (page: 'p', box: null))), isA<Merged<StewardInboxData>>());
  });
}
