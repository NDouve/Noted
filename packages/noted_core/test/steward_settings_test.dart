// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

// The steward's settings in the binder file (curator stage 1; design
// 2026-12-08-02 task 4, revision 3): migration, the effective steward (rules
// 2 to 6), the inbox's new entry keys and the File marker.

const _k1 = '00000000000000a1';
const _k2 = '00000000000000b2';
const _k3 = '00000000000000c3';

Map<String, Object?> _code(
  String id, {
  String binder = 'bdr',
  String box = 'stw',
}) => StewardCode.entry(
  id: id,
  label: 'L$id',
  hash: aiKeyHash('k$id'),
  created: DateTime.utc(2026, 12, 8),
  binder: binder,
  box: box,
);

StewardBoxData _boxData() => StewardBoxData.empty()
    .withRules({
      'document': {
        'type': 'page',
        'children': [
          {
            'type': 'paragraph',
            'data': {
              'delta': [
                {'insert': 'File decisions under Plans.'},
              ],
            },
          },
        ],
      },
    })
    .withCode(_code(_k1))
    .withCode(_code(_k2))
    .withRevoked([_k2])
    .withClosedWrites(true);

BoxRecord _stewardBox(
  StewardBoxData d, {
  String id = 'stw',
  String rev = 'r',
  int version = stewardBoxVersion,
}) => BoxRecord.create(
  id: id,
  typeId: stewardBoxTypeId,
  dataVersion: version,
  bounds: const Bounds(0, 0, 100, 50),
  data: RawJson.encode(d.json),
  snapshotText: '',
  rev: rev,
);

NotedPage _page(List<CanvasNode> nodes, {String id = 'p1'}) {
  var p = NotedPage.create(PageMeta.create(id: id, title: 'T', order: 0));
  for (final n in nodes) {
    p = p.insertNode(n);
  }
  return p;
}

Binder _binder() =>
    Binder.create(id: 'bdr', title: 'Work', color: binderPalette.first);

StewardPageFile _file(NotedPage p, {String? path, bool allowed = true}) =>
    StewardPageFile.read(
      path ?? '${p.id}.canvas',
      p,
      stewardTypeAllowed: allowed,
    );

Binder _migrated(StewardBoxData d, {String id = 'stw'}) => _binder()
    .withSteward(stewardMigration(existing: null, boxId: id, versions: [d])!);

/// [b] with its `conflicts` written as [field].
BoxRecord _recorded(BoxRecord b, String field) {
  final fields = b.fields.set('noted', b.noted.set('conflicts', RawJson.trusted(field)).toRaw());
  return BoxRecord.tryRead(fields, fields.toRaw())!;
}

/// Counts what it decodes.
class _CountingCodec extends BoxCodec<Object?> {
  _CountingCodec([this.typeId = stewardBoxTypeId]);

  var decoded = 0;

  @override
  final String typeId;
  @override
  int get dataVersion => 1;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  Object? create() => null;
  @override
  Object? decode(Object? json, int storedVersion) {
    decoded++;
    return json;
  }

  @override
  Object? encode(Object? data) => data;
  @override
  String snapshotText(Object? data) => '';
  @override
  AiExposure aiExposure(Object? data) => const AiText('');
}

void main() {
  group('a recorded version with a field twice', () {
    final d = _boxData();
    final revoking = _stewardBox(d.withRevoked([_k1]), rev: 'r2').toRaw().text;
    final repeats = {
      'the entry': '[{"node":$revoking,"at":1,"at":1}]',
      'its box': '[{"node":${revoking.replaceFirst('{', '{"id":"stw",')},"at":1}]',
    };
    for (final MapEntry(key: name, value: field) in repeats.entries) {
      test('$name: its tombstones can\'t be told, so nothing is authorized, in the binder file or in the box', () {
        final box = _recorded(_stewardBox(d), field);
        expect(box.conflicts, isEmpty, reason: 'the entry is refused');
        expect(stewardBoxVersionsOf(box).unreadable, isTrue);
        for (final binder in [_migrated(d), _binder()]) {
          final e = effectiveSteward(binder: binder, copies: const [], files: [_file(_page([box]))]);
          expect(e, isA<StewardBlocked>(), reason: 'member: ${binder.hasStewardMember}');
          expect((e as StewardBlocked).reason, stewardVersionRefusedText);
        }
      });
    }

    test('a recorded version of a newer format: the box is not read as the settings to mirror to (area 2 R-6)', () {
      StewardInBinder of(BoxRecord box) =>
          effectiveSteward(binder: _migrated(d), copies: const [], files: [_file(_page([box]))]) as StewardInBinder;
      expect(of(_stewardBox(d)).boxData, isNotNull);
      expect(of(_recorded(_stewardBox(d), '[{"at":5,"variant":{}}]')).boxData, isNull);
    });

    test('inside another recorded version: blocked too; a readable one there blocks nothing', () {
      String around(String entry) => '[{"node":${_recorded(_stewardBox(d, rev: 'r3'), '[$entry]').toRaw().text},"at":1}]';
      EffectiveSteward of(String field) =>
          effectiveSteward(binder: _migrated(d), copies: const [], files: [_file(_page([_recorded(_stewardBox(d), field)]))]);
      final e = of(around('{"node":$revoking,"at":1,"at":1}'));
      expect(e, isA<StewardBlocked>());
      expect((e as StewardBlocked).reason, stewardVersionRefusedText);
      expect(of(around('{"node":$revoking,"at":1}')), isA<StewardInBinder>());
      expect(of(around('{"at":5,"variant":{"text":"only here"}}')), isA<StewardInBinder>());
    });

    // Review 2026-12-26, run-diff R-1.
    test('inside another recorded version: what it restricts counts at any depth, what it grants never does', () {
      String entry(BoxRecord b) => '{"node":${b.toRaw().text},"at":1}';
      BoxRecord under(BoxRecord b, int levels) => levels == 0
          ? _recorded(_stewardBox(d), '[${entry(b)}]')
          : under(_recorded(_stewardBox(d, rev: 'r-$levels'), '[${entry(b)}]'), levels - 1);
      final inner = _stewardBox(d.withRevoked([_k1]).withCode(_code(_k3)).withClosedWrites(false), rev: 'r-in');
      for (final levels in [1, 2, 40]) {
        final box = under(inner, levels);
        expect(stewardBoxVersionsOf(box).versions, hasLength(levels + 2));
        expect(stewardBoxVersionsOf(box).unreadable, isFalse);
        final e = effectiveSteward(binder: _migrated(d), copies: const [], files: [_file(_page([box]))]) as StewardInBinder;
        expect(e.data.revoked, containsAll([_k1, _k2]), reason: '$levels');
        expect(e.data.closedWrites, isFalse, reason: '$levels');
        expect(e.code(_k3, 'bdr'), isNull, reason: 'its code grants nothing');
      }
      // On while the binder file has it off: stays off.
      final on = under(_stewardBox(d, rev: 'r-in'), 1);
      final off = effectiveSteward(binder: _migrated(d.withClosedWrites(false)), copies: const [], files: [_file(_page([on]))]);
      expect((off as StewardInBinder).data.closedWrites, isFalse);
      // One that doesn't decode is told, as an outer one is.
      expect(stewardBoxVersionsOf(under(_stewardBox(d, rev: 'r-in', version: 2), 1)).unreadable, isTrue);
      // Deeper than is read: nothing is authorized.
      final deep = effectiveSteward(binder: _migrated(d), copies: const [], files: [_file(_page([under(inner, 64)]))]);
      expect((deep as StewardBlocked).reason, stewardVersionRefusedText);
    });

    test('a conflict copy that holds it blocks too', () {
      final e = effectiveSteward(
        binder: _migrated(d),
        copies: const [],
        files: [
          _file(_page([_stewardBox(d)])),
          _file(_page([_recorded(_stewardBox(d), repeats.values.first)]), path: 'p1-HOST.canvas'),
        ],
      );
      expect(e, isA<StewardBlocked>());
    });

    test('a box whose type is off, a foreign box and a newer entry block nothing', () {
      final box = _recorded(_stewardBox(d), repeats.values.first);
      EffectiveSteward of(BoxRecord b, {bool allowed = true, List<CanvasNode> more = const []}) =>
          effectiveSteward(binder: _migrated(d), copies: const [], files: [_file(_page([b, ...more]), allowed: allowed)]);
      expect(of(box, allowed: false), isA<StewardInBinder>());
      final foreign = _recorded(_stewardBox(d, id: 'f'), repeats.values.first);
      expect(of(_stewardBox(d), more: [foreign]), isA<StewardInBinder>());
      expect(of(_recorded(_stewardBox(d), '[{"at":5,"variant":{"text":"only here"}}]')), isA<StewardInBinder>());
    });
  });

  // Invariants 2026-12-23, R-2.
  group('a steward box marked encrypted, its data readable-looking', () {
    final d = _boxData();
    BoxRecord marked(BoxRecord b, String mark) {
      final fields = b.fields.set('noted', b.noted.set(mark, const RawJson.trusted('true')).toRaw());
      return BoxRecord.tryRead(fields, fields.toRaw())!;
    }

    String entry(BoxRecord b, [String more = '']) => '{"node":${b.toRaw().text},"at":1$more}';
    final other = _stewardBox(d.withRevoked([_k1]), rev: 'r2');
    // [b]'s node as one Noted doesn't own: a header field is missing.
    String foreign(BoxRecord b, String field) {
      final fields = field == 'type'
          ? b.fields.set('noted', b.noted.remove(field).toRaw())
          : b.fields.remove(field);
      final node = readNode(fields.toRaw(), fallbackId: 'stw') as ForeignNode;
      return '{"node":${node.raw.text},"at":1}';
    }

    final boxes = {
      for (final mark in ['encrypted', 'cipher']) ...{
        'the box ($mark)': marked(_stewardBox(d), mark),
        'a recorded version ($mark)': _recorded(_stewardBox(d), '[${entry(marked(other, mark))}]'),
        'a version inside a recorded one ($mark)': _recorded(
          _stewardBox(d),
          '[${entry(_recorded(other, '[${entry(marked(other, mark))}]'))}]',
        ),
        'a recorded version with a field twice ($mark)': _recorded(_stewardBox(d), '[${entry(marked(other, mark), ',"at":1')}]'),
        // Discovery 2026-12-26, r3-nested R-1.
        for (final field in ['x', 'id', 'type'])
          'a version inside a foreign one without $field ($mark)': _recorded(
            _stewardBox(d),
            '[${foreign(_recorded(other, '[${entry(marked(other, mark))}]'), field)}]',
          ),
        'a version inside a foreign one inside a recorded one ($mark)': _recorded(
          _stewardBox(d),
          '[${entry(_recorded(other, '[${foreign(_recorded(other, '[${entry(marked(other, mark))}]'), 'x')}]'))}]',
        ),
        'a foreign recorded version ($mark)': _recorded(_stewardBox(d), '[${foreign(marked(other, mark), 'x')}]'),
      },
      'a recorded version of an encrypted type': _recorded(
        _stewardBox(d),
        '[${entry(other).replaceFirst('"$stewardBoxTypeId"', '"noted.encrypted"')}]',
      ),
    };

    for (final MapEntry(key: name, value: box) in boxes.entries) {
      test('$name: none of it is decoded, and nothing is authorized', () {
        final r = stewardBoxVersionsOf(box);
        expect(r.versions, isEmpty);
        expect(r.unreadable, isTrue);
        final codec = _CountingCodec();
        final codecs = CodecRegistry()..register(codec);
        expect(codecs.resolve(_stewardBox(d)), isA<LiveBox>(), reason: 'the control');
        expect(codec.decoded, 1);
        final resolved = codecs.resolve(box);
        expect(codec.decoded, 1, reason: 'never decoded');
        expect((resolved as UnsupportedBox).reason, UnsupportedReason.unreadable);
        for (final binder in [_migrated(d), _binder()]) {
          for (final files in [
            [_file(_page([box]))],
            [_file(_page([_stewardBox(d)])), _file(_page([box]), path: 'p1-HOST.canvas')],
          ]) {
            final e = effectiveSteward(binder: binder, copies: const [], files: files);
            expect(e, isA<StewardBlocked>(), reason: 'member: ${binder.hasStewardMember}');
            expect((e as StewardBlocked).reason, stewardVersionRefusedText);
          }
        }
      });
    }

    test('one whose type is off, or that is foreign, blocks nothing; of other types only the marked version is not decoded', () {
      final box = boxes.values.first;
      expect(
        effectiveSteward(binder: _migrated(d), copies: const [], files: [_file(_page([box]), allowed: false)]),
        isA<StewardInBinder>(),
      );
      final foreign = marked(_stewardBox(d, id: 'f'), 'encrypted');
      expect(
        effectiveSteward(binder: _migrated(d), copies: const [], files: [_file(_page([_stewardBox(d), foreign]))]),
        isA<StewardInBinder>(),
      );
      BoxResolution resolved(String name, String type) {
        final x = RawJson.trusted(boxes[name]!.toRaw().text.replaceAll('"$stewardBoxTypeId"', '"$type"'));
        return (CodecRegistry()..register(_CountingCodec(type))).resolve(readNode(x, fallbackId: 'stw') as BoxRecord);
      }

      expect(resolved('the box (encrypted)', 'noted.x'), isA<UnsupportedBox>());
      expect(resolved('a recorded version (encrypted)', 'noted.x'), isA<LiveBox>());
      expect(resolved('the box (encrypted)', 'noted.encrypted'), isA<LiveBox>(), reason: 'it reads its own data');
    });
  });

  group('migration', () {
    test('a box with two codes, one revoked, closed writes on and rules migrates to an equal steward; a second run is a no-op', () {
      final d = _boxData();
      final box = _stewardBox(d);
      final before = box.toRaw().text;
      final member = stewardMigration(
        existing: null,
        boxId: 'stw',
        versions: stewardBoxVersionsOf(box).versions,
      )!;
      final s = StewardSettings.tryRead(member)!;
      expect(s.id, 'stw');
      expect(s.data.codes.map((c) => c.id), [_k1, _k2]);
      expect(s.data.revoked, {_k2});
      expect(s.data.closedWrites, isTrue);
      expect(stewardJsonEquals(s.data.rules, d.rules), isTrue);
      expect(s.migratedFrom!.box, 'stw');
      expect(s.migratedFrom!.closedWrites, isTrue);
      expect(s.migratedFrom!.retired, isFalse);
      expect(s.migratedFrom!.rulesHash, stewardRulesHash(d.rules));
      // The second run writes nothing.
      final binder = _binder().withSteward(member);
      final text = binder.write();
      expect(
        stewardMigration(
          existing: binder.stewardJson,
          boxId: 'stw',
          versions: [d],
        ),
        isNull,
      );
      expect(Binder.parse(text).write(), text);
      // The box is never written by migration.
      expect(box.toRaw().text, before);
    });

    test('an existing member takes only the box\'s restrictions', () {
      final d = _boxData();
      final binder = _migrated(d);
      // An older build revoked K1 and turned closed writes off in the box.
      final older = d
          .withRevoked([_k1])
          .withClosedWrites(false)
          .withCode(_code(_k3));
      final next = StewardSettings.tryRead(
        stewardMigration(
          existing: binder.stewardJson,
          boxId: 'stw',
          versions: [older],
        ),
      )!;
      expect(next.data.revoked, {_k1, _k2});
      expect(next.data.closedWrites, isFalse);
      expect(
        next.data.code(_k3),
        isNull,
        reason: 'codes in the box are never used after migration',
      );
      expect(next.migratedFrom!.rulesHash, stewardRulesHash(d.rules));
    });
  });

  group('the effective steward', () {
    test('rule 3: a revocation and closed writes off only in a conflict version are honoured (R-1)', () {
      final d = _boxData();
      final binder = _migrated(d);
      final theirs = _stewardBox(
        d.withRevoked([_k1]).withClosedWrites(false),
        rev: 'r2',
      );
      final box = _stewardBox(d)
          .withConflicts([BoxConflict.other(node: theirs.toRaw(), at: 1)]);
      final e = effectiveSteward(
        binder: binder,
        copies: const [],
        files: [
          _file(_page([box])),
        ],
      ) as StewardInBinder;
      expect(e.data.revoked, containsAll([_k1, _k2]));
      expect(e.data.closedWrites, isFalse);
      expect(
        e.code(_k1, 'bdr'),
        isNotNull,
        reason: 'found, but its revocation refuses it',
      );
      expect(e.data.revoked.contains(_k1), isTrue);
    });

    test('rule 3: an older build\'s code in the box is not used', () {
      final d = _boxData();
      final binder = _migrated(d);
      final box = _stewardBox(d.withCode(_code(_k3)));
      final e = effectiveSteward(
        binder: binder,
        copies: const [],
        files: [
          _file(_page([box])),
        ],
      ) as StewardInBinder;
      expect(e.code(_k3, 'bdr'), isNull);
    });

    test('rule 3: an ambiguous page id reads every file; the second file unreadable blocks (B1)', () {
      final d = _boxData();
      final binder = _migrated(d);
      final first = _file(_page([_stewardBox(d)]));
      final second = _file(
        _page([
          _stewardBox(d.withRevoked([_k1]), rev: 'r9'),
        ]),
        path: 'p1-OTHER.canvas',
      );
      final e = effectiveSteward(
        binder: binder,
        copies: const [],
        files: [first, second],
      ) as StewardInBinder;
      expect(e.data.revoked, contains(_k1));
      final blocked = effectiveSteward(
        binder: binder,
        copies: const [],
        files: [
          first,
          const StewardPageFile.unreadable('p1-OTHER.canvas', mayBe: {'p1'}),
        ],
      );
      expect(blocked, isA<StewardBlocked>());
    });

    test('rule 3: a rules change by an older build is shown, never used', () {
      final d = _boxData();
      final binder = _migrated(d);
      final changed = d.withRules({
        'document': {'type': 'page', 'children': <Object?>[]},
      });
      final e = effectiveSteward(
        binder: binder,
        copies: const [],
        files: [
          _file(_page([_stewardBox(changed)])),
        ],
      ) as StewardInBinder;
      expect(e.rulesChanged, isTrue);
      expect(stewardJsonEquals(e.data.rules, d.rules), isTrue);
    });

    test('rule 2: a copy with a migrated steward revoking K refuses K over a file without a steward member (R-2)', () {
      final d = _boxData();
      final copy = _migrated(d.withRevoked([_k1]));
      final e = effectiveSteward(
        binder: _binder(),
        copies: [StewardCopy.readable('noted-binder-PC.json', copy)],
        files: [
          _file(_page([_stewardBox(d)])),
        ],
      ) as StewardInBox;
      expect(e.apply('stw', d).revoked, contains(_k1));
      expect(e.apply('other', d).revoked, isNot(contains(_k1)));
    });

    test('rule 2: an unavailable or unparseable copy blocks; one showing another binderId does not', () {
      final binder = _migrated(_boxData());
      final files = [
        _file(_page([_stewardBox(_boxData())])),
      ];
      expect(
        effectiveSteward(
          binder: binder,
          copies: [const StewardCopy.unusable('noted-binder (1).json')],
          files: files,
        ),
        isA<StewardBlocked>(),
      );
      expect(
        effectiveSteward(
          binder: binder,
          copies: [
            stewardCopyOf(
              'noted-binder-x.json',
              utf8.encode('{"binderId":"bdr", oops'),
            ),
          ],
          files: files,
        ),
        isA<StewardBlocked>(),
      );
      expect(
        effectiveSteward(
          binder: binder,
          copies: [
            stewardCopyOf(
              'noted-binder-x.json',
              utf8.encode('{"binderId":"else", oops'),
            ),
          ],
          files: files,
        ),
        isA<StewardInBinder>(),
      );
      final other = Binder.create(
        id: 'else',
        title: 'X',
        color: binderPalette.first,
      ).withSteward(StewardSettings.fresh('z').withRevoked([_k1]).json);
      final e = effectiveSteward(
        binder: binder,
        copies: [StewardCopy.readable('noted-binder-y.json', other)],
        files: files,
      ) as StewardInBinder;
      expect(e.data.revoked, isNot(contains(_k1)));
    });

    test('rule 2: a copy with steward settings and no box to tell blocks', () {
      final copy = _migrated(_boxData());
      expect(
        effectiveSteward(
          binder: _binder(),
          copies: [StewardCopy.readable('noted-binder-PC.json', copy)],
          files: const [],
        ),
        isA<StewardBlocked>(),
      );
    });

    test('rule 4: deleted by an older build refuses every code and turns closed writes off; retired does not', () {
      final d = _boxData();
      final binder = _migrated(d);
      final gone = effectiveSteward(
        binder: binder,
        copies: const [],
        files: [_file(_page(const []))],
      ) as StewardInBinder;
      expect(gone.deletedByOlder, isTrue);
      expect(gone.code(_k1, 'bdr'), isNull);
      expect(gone.data.closedWrites, isFalse);
      final s = binder.steward!;
      final retired = binder.withSteward(
        s.withMigratedFrom(s.migratedFrom!.withRetired(true)).json,
      );
      final ok = effectiveSteward(
        binder: retired,
        copies: const [],
        files: [_file(_page(const []))],
      ) as StewardInBinder;
      expect(ok.deletedByOlder, isFalse);
      expect(ok.code(_k1, 'bdr'), isNotNull);
      // Missing with a page that can't be read: blocked.
      expect(
        effectiveSteward(
          binder: binder,
          copies: const [],
          files: [const StewardPageFile.unreadable('x.canvas')],
        ),
        isA<StewardBlocked>(),
      );
      // Present while retired: shown so the flag is cleared.
      final back = effectiveSteward(
        binder: retired,
        copies: const [],
        files: [
          _file(_page([_stewardBox(d)])),
        ],
      ) as StewardInBinder;
      expect(back.retiredButPresent, isTrue);
    });

    test('rule 6: noted.steward disallowed at the binder turns the steward off; a type-disallowed box contributes nothing', () {
      final d = _boxData();
      final binder = _migrated(d);
      expect(
        effectiveSteward(
          binder: binder.withBoxType(stewardBoxTypeId, false),
          copies: const [],
          files: const [],
        ),
        isA<StewardSwitchedOff>(),
      );
      final off = _file(
        _page([
          _stewardBox(d.withRevoked([_k1])),
        ]),
        allowed: false,
      );
      final e = effectiveSteward(
        binder: binder,
        copies: const [],
        files: [off],
      ) as StewardInBinder;
      expect(e.data.revoked, isNot(contains(_k1)));
      expect(e.deletedByOlder, isFalse, reason: 'it counts as present');
    });

    test('a foreign box grants nothing: its codes are bound elsewhere', () {
      final d = _boxData();
      final binder = _migrated(d);
      final foreign = _stewardBox(
        StewardBoxData.empty().withCode(_code(_k3, box: 'f')),
        id: 'f',
      );
      final e = effectiveSteward(
        binder: binder,
        copies: const [],
        files: [
          _file(_page([_stewardBox(d), foreign])),
        ],
      ) as StewardInBinder;
      expect(e.code(_k3, 'bdr'), isNull);
    });

    test('verification never reads defaultLevel', () {
      final binder = _migrated(_boxData());
      final w = binder.withSteward(
        binder.steward!.withDefaultLevel(StewardLevel.write).json,
      );
      final a = effectiveSteward(
        binder: binder,
        copies: const [],
        files: [
          _file(_page([_stewardBox(_boxData())])),
        ],
      ) as StewardInBinder;
      final b = effectiveSteward(
        binder: w,
        copies: const [],
        files: [
          _file(_page([_stewardBox(_boxData())])),
        ],
      ) as StewardInBinder;
      expect(
        stewardJsonEquals(a.data.json['codes'], b.data.json['codes']),
        isTrue,
      );
      expect(a.data.revoked, b.data.revoked);
      expect(a.data.closedWrites, b.data.closedWrites);
    });
  });

  test(
    'an older binder codec changing the title keeps steward byte for byte',
    () {
      final binder = _migrated(_boxData());
      final raw = binder.fields[stewardMemberKey]!.text;
      final renamed = Binder.parse(binder.write()).withTitle('Renamed');
      expect(renamed.fields[stewardMemberKey]!.text, raw);
      expect(Binder.parse(renamed.write()).fields[stewardMemberKey]!.text, raw);
    },
  );

  test('default level: written into boxes with no level for the code, never over a stored one or an owner', () {
    expect(
      BoxSettings.read(
        boxSettingsWithDefaultLevel(null, [_k1], StewardLevel.write),
      )!.stewardLevel(_k1),
      StewardLevel.write,
    );
    final explicitRead = {
      'v': 1,
      'steward': {
        'access': {_k1: 'read'},
      },
    };
    expect(
      boxSettingsWithDefaultLevel(explicitRead, [_k1], StewardLevel.write),
      isNull,
    );
    final owned = {
      'v': 1,
      'owner': {'kind': 'steward', 'code': _k1},
    };
    expect(
      boxSettingsWithDefaultLevel(owned, [_k1], StewardLevel.write),
      isNull,
    );
    expect(
      boxSettingsWithDefaultLevel({'v': 99}, [_k1], StewardLevel.write),
      isNull,
    );
  });

  group('the inbox', () {
    Map<String, Object?> entry(String id, String text) =>
        StewardEntry.bySteward(
          id: id,
          code: _k1,
          label: 'L',
          text: text,
          type: 'decision',
          commitment: 'decided',
          reason: 'r',
          source: 's',
          created: DateTime.utc(2026, 12, 8),
        );

    test('route, defer and handled merge per key; handled stays dismissed in an older merge', () {
      final base = StewardInboxData.empty()
          .withEntry(entry('e1', 'a'))
          .withEntry(entry('e2', 'b'));
      final mine = base.withRoute('e1', 'pg').markHandled('e2');
      final theirs = base.withDefer('e1', DateTime.utc(2027));
      final m = mergeStewardInbox(base, mine, theirs);
      expect(m.findEntry('e1')!.route!.page, 'pg');
      expect(m.findEntry('e1')!.deferUntil, DateTime.utc(2027));
      expect(m.findEntry('e2')!.status, 'dismissed');
      expect(m.findEntry('e2')!.outcome, 'handled');
      // An older merge knows only the status rank.
      expect(theirs.withStatus('e2', 'open').findEntry('e2')!.status, 'open');
      expect(m.withStatus('e2', 'open').findEntry('e2')!.status, 'dismissed');
    });

    test('a filed entry keeps no filing; the badge counts open, undeferred entries', () {
      final now = DateTime.utc(2026, 12, 8, 12);
      var d = StewardInboxData.empty()
          .withEntry(entry('e1', 'a'))
          .withEntry(entry('e2', 'b'))
          .withEntry(entry('e3', 'c'));
      d = d.withFiling('e1', 'p', 'b').finishFiled('e1', 'p', 'b');
      expect(d.findEntry('e1')!.filing, isNull);
      expect(d.findEntry('e1')!.status, 'filed');
      d = d.withDefer('e2', now.add(const Duration(days: 1)));
      expect(d.openCountAt(now), 1);
      expect(d.openCountAt(now.add(const Duration(days: 2))), 2);
    });

    test('File blocks carry the marker on the first block; a title is the first heading', () {
      final e = StewardEntry(entry('e1', 'intro\n\n## Plan\n\nmore'));
      expect(e.title, 'Plan');
      final blocks = stewardEntryBlocks(e);
      expect((blocks.first['data']! as Map)[stewardEntryAttribute], 'e1');
      expect(
        blocks
            .skip(1)
            .every((b) => (b['data'] as Map?)?[stewardEntryAttribute] == null),
        isTrue,
      );
      final doc = {
        'type': 'page',
        'children': [...blocks],
      };
      expect(noteDocumentHasEntry(doc, 'e1'), isTrue);
      expect(noteDocumentHasEntry(doc, 'e2'), isFalse);
    });
  });
}
