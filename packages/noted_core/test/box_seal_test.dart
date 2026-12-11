// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Box labels and sealed boxes in the model (task 6): reading, the structural
// guard, copies, inert codes and the label undo step.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

class _Plain extends BoxCodec<String> {
  const _Plain();

  @override
  String get typeId => 'test.plain';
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
  String snapshotText(String data) => 'snap:$data';
  @override
  AiExposure aiExposure(String data) => AiText(data);
}

BoxRecord _read(String nodeText) => readNode(RawJson.trusted(nodeText), fallbackId: 'x') as BoxRecord;

String _nodeText({String id = 's', String type = 'test.plain', String data = '"one"', String rev = 's1', String extra = ''}) =>
    '{"id":"$id","type":"text","x":0,"y":0,"width":100,"height":50,"text":"snap:one",'
    '"noted":{"type":"$type","v":1,"rev":"$rev","data":$data$extra}}';

const _seal = '{"box":"s","rev":"s1","at":1000,"by":"steward","source":{"page":"p1","box":"b1","title":"Log"},'
    '"from":10,"to":20,"reason":"Stage 1","rollover":"0123456789abcdef","after":null,"future":[1, 2]}';

NotedPage _page(List<CanvasNode> nodes) {
  var p = NotedPage.create(PageMeta.create(id: 'p', title: 'T', order: 0));
  for (final n in nodes) {
    p = p.insertNode(n);
  }
  return p;
}

void main() {
  group('reading (codec)', () {
    test('label and seal read', () {
      final b = _read(_nodeText(extra: ',"label":"snapshot","seal":$_seal'));
      expect(b.label, BoxLabel.snapshot);
      expect(b.isSealed, isTrue);
      expect(b.changedAfterSealing, isFalse);
      expect(b.isCertifiedSeal, isTrue);
      final s = b.seal!;
      expect(s.box, 's');
      expect(s.rev, 's1');
      expect(s.at, 1000);
      expect(s.by, 'steward');
      expect(s.source!.page, 'p1');
      expect(s.source!.box, 'b1');
      expect(s.source!.title, 'Log');
      expect(s.from, 10);
      expect(s.to, 20);
      expect(s.reason, 'Stage 1');
      expect(s.rollover, '0123456789abcdef');
      expect(s.after, isNull);
      expect(s.raw.text, _seal);
    });

    test('rollover and after are optional', () {
      final s = _read(_nodeText(extra: ',"seal":{"box":"s","rev":"s1","at":1,"by":"user"}')).seal!;
      expect(s.rollover, isNull);
      expect(s.after, isNull);
      expect(s.source, isNull);
    });

    test('an unknown label shows none and round-trips byte for byte', () {
      final text = _nodeText(extra: ',"label":"chronicle"');
      final b = _read(text);
      expect(b.label, isNull);
      expect(b.rawLabel!.text, '"chronicle"');
      final page = readPage(writePage(_page([b])));
      expect((page.node('s')! as BoxRecord).toRaw().text, text);
      expect(identical(b.withLabel(null).rawLabel, null), isTrue, reason: 'picking none replaces it');
    });

    test('a malformed seal seals (fail closed)', () {
      for (final v in ['"yes"', '[1]', '{}', '{"rev":"s1"}', '{"box":7}', '{"box":null}', 'true']) {
        expect(_read(_nodeText(extra: ',"seal":$v')).isSealed, isTrue, reason: v);
      }
      expect(_read(_nodeText(extra: ',"seal":"yes"')).seal, isNull);
    });

    test('an unsupported or disallowed box keeps data and text byte for byte; a label change rewrites only the header', () {
      final data = '{"keep": [1,  2], "x": "\\u00e9"}';
      final text = _nodeText(type: 'test.unknown', data: data, extra: ',"label":"source","seal":{"box":"s2","rev":"z"}');
      final b = _read(text);
      final reloaded = readPage(writePage(_page([b]))).node('s')! as BoxRecord;
      expect(reloaded.toRaw().text, text);
      final relabelled = b.withLabel(BoxLabel.digest);
      expect(relabelled.data!.text, data);
      expect(relabelled.snapshotText, 'snap:one');
      expect(relabelled.rev, 's1');
      expect(relabelled.noted.remove('label').toRaw().text, b.noted.remove('label').toRaw().text);
      expect(relabelled.fields.remove('noted').toRaw().text, b.fields.remove('noted').toRaw().text);
    });
  });

  group('which record is sealed', () {
    test('a seal naming another id is an unsealed copy, showing the label only', () {
      final b = _read(_nodeText(id: 'c', extra: ',"label":"snapshot","seal":$_seal'));
      expect(b.isSealed, isFalse);
      expect(b.label, BoxLabel.snapshot);
      expect(b.seal, isNotNull);
      expect(sealRefusal(b), isNull);
    });

    test('a merge\'s withId(newId()) leaves an unsealed copy; a seal without box stays sealed', () {
      final sealed = _read(_nodeText(extra: ',"seal":$_seal'));
      expect(sealed.withId('other').isSealed, isFalse);
      final noBox = _read(_nodeText(extra: ',"seal":{"rev":"s1","at":1,"by":"user"}'));
      expect(noBox.isSealed, isTrue);
      expect(noBox.withId('other').isSealed, isTrue);
    });

    test('an older build\'s edit (rev differs from seal.rev) is changed after sealing and still sealed', () {
      final b = _read(_nodeText(rev: 's2', extra: ',"baseRev":"s1","seal":$_seal'));
      expect(b.isSealed, isTrue);
      expect(b.changedAfterSealing, isTrue);
      expect(b.isCertifiedSeal, isFalse);
    });
  });

  group('the structural guard', () {
    final sealed = _read(_nodeText(extra: ',"label":"snapshot","seal":$_seal'));

    test('withContent, withLabel (a change), withRawLabel and commitBox throw SealedBoxError', () {
      expect(
        () => sealed.withContent(data: RawJson.encode('x'), dataVersion: 1, snapshotText: 'x', newRev: 'n'),
        throwsA(isA<SealedBoxError>()),
      );
      expect(() => sealed.withLabel(BoxLabel.digest), throwsA(isA<SealedBoxError>()));
      expect(() => sealed.withLabel(null), throwsA(isA<SealedBoxError>()));
      expect(() => sealed.withRawLabel(null), throwsA(isA<SealedBoxError>()));
      expect(() => commitBox(sealed, const _Plain(), 'x'), throwsA(isA<SealedBoxError>()));
      expect(SealedBoxError('s'), isNot(isA<FormatException>()));
      expect(SealedBoxError('s'), isNot(isA<Exception>()));
    });

    test('the same label, geometry, conflicts, landed and withId are allowed', () {
      expect(identical(sealed.withLabel(BoxLabel.snapshot), sealed), isTrue);
      expect(sealed.withBounds(const Bounds(5, 5, 10, 10)).isSealed, isTrue);
      expect(sealed.withFixedHeight(true).fixedHeight, isTrue);
      expect(sealed.withConflict(BoxConflict.deleted(at: 1)).isConflicted, isTrue);
      expect(sealed.withLanded(BoxLanded(at: 1)).landed, isNotNull);
      expect(sealed.withId('n').id, 'n');
    });

    test('spliceBoxContent refuses a sealed record with SealedBoxError, not an unreadable page', () {
      final page = writePage(_page([sealed]));
      Object? out;
      try {
        out = spliceBoxContent(page, 's', data: RawJson.encode('x'), dataVersion: 1, snapshotText: 'x', newRev: 'n');
      } on SealedBoxError catch (e) {
        out = e;
      }
      expect(out, isA<SealedBoxError>());
      expect((out! as SealedBoxError).message, sealedBoxText);
      // An unsealed box still splices.
      final plain = writePage(_page([_read(_nodeText())]));
      expect(spliceBoxContent(plain, 's', data: RawJson.encode('x'), dataVersion: 1, snapshotText: 'x', newRev: 'n'), isNotNull);
    });

    test('spliceBoxLabel changes only the label, of any type; a sealed box refuses a change', () {
      // An unsupported type: its data stays byte for byte, rev and text too.
      final plain = writePage(_page([_read(_nodeText(data: '{"z":1,  "a":[2]}'))]));
      final out = spliceBoxLabel(plain, 's', BoxLabel.digest)!;
      final box = readPage(out).node('s')! as BoxRecord;
      expect(box.label, BoxLabel.digest);
      expect(box.rev, 's1');
      expect(box.data!.text, '{"z":1,  "a":[2]}');
      expect(out.replaceFirst(',"label":"digest"', ''), plain);
      expect(spliceBoxLabel(out, 's', BoxLabel.digest), out, reason: 'no change, same text');
      expect(spliceBoxLabel(plain, 'missing', BoxLabel.digest), isNull);
      final page = writePage(_page([sealed]));
      expect(() => spliceBoxLabel(page, 's', BoxLabel.source), throwsA(isA<SealedBoxError>()));
    });

    test('stewardLabelArg reads the three labels and "none"; anything else is refused', () {
      expect(stewardLabelArg('digest'), (ok: true, label: BoxLabel.digest));
      expect(stewardLabelArg('none'), (ok: true, label: null));
      expect(stewardLabelArg('DIGEST').ok, isFalse);
      expect(stewardLabelArg(3).ok, isFalse);
    });

    test('sealRefusal gives the refusal text for a sealed box only', () {
      expect(sealRefusal(sealed), 'This box is sealed, so it can only be read.');
      expect(sealRefusal(_read(_nodeText())), isNull);
    });
  });

  group('sealing and copies', () {
    test('withSeal fills in the record\'s own id and is applied last', () {
      final b = _read(_nodeText(extra: ',"label":"snapshot"'));
      final s = b.withSeal(BoxSeal(rev: b.rev, at: 5, by: 'steward', reason: 'r', rollover: 'aaaa', hasAfter: true));
      expect(s.isSealed, isTrue);
      expect(s.seal!.box, 's');
      expect(s.seal!.raw.text, '{"box":"s","rev":"s1","at":5,"by":"steward","reason":"r","rollover":"aaaa","after":null}');
      expect(() => b.withSeal(BoxSeal(box: 'other', rev: 's1', at: 5, by: 'user')), throwsArgumentError);
      expect(() => s.withSeal(BoxSeal(rev: 'z', at: 6, by: 'user')), throwsA(isA<SealedBoxError>()));
    });

    test('BoxRecord.unsealedCopy drops the seal and changes the id; the label stays', () {
      final sealed = _read(_nodeText(extra: ',"label":"snapshot","seal":$_seal'));
      final c = BoxRecord.unsealedCopy(sealed, newId: 'n');
      expect(c.id, 'n');
      expect(c.isSealed, isFalse);
      expect(c.noted.containsKey('seal'), isFalse);
      expect(c.label, BoxLabel.snapshot);
      expect(c.data!.text, sealed.data!.text);
      expect(() => BoxRecord.unsealedCopy(sealed, newId: 's'), throwsArgumentError);
    });

    test('no API unseals a record in place', () {
      final sealed = _read(_nodeText(extra: ',"seal":$_seal'));
      // Every same-id record a public method returns stays sealed.
      for (final r in [
        sealed.withBounds(const Bounds(1, 1, 1, 1)),
        sealed.withFixedHeight(true),
        sealed.withConflicts(const []),
        sealed.withoutConflicts(),
        sealed.withLanded(BoxLanded(at: 1)),
        sealed.withoutLanded(),
        sealed.withLabel(null),
        sealed.withSealOf(_read(_nodeText())),
      ]) {
        expect(r.isSealed, isTrue);
      }
    });
  });

  group('codes in a sealed box are inert', () {
    final settings = {
      'v': 1,
      'owner': {'kind': 'steward', 'code': 'stw'},
      'access': {
        'codes': [
          {'id': 'c1c1c1c1c1c1c1c1', 'role': 'writer', 'hash': 'h', 'box': 's', 'page': 'p'},
        ],
      },
      'steward': {
        'access': {'stw': 'organize'},
      },
    };
    BoxRecord aiBox({required bool sealed}) => _read(
      _nodeText(type: aiBoxTypeId, data: jsonEncode({'document': {}, 'settings': settings}), extra: sealed ? ',"seal":$_seal' : ''),
    );

    test('findDocCode finds no code in a sealed box', () {
      Object? settingsOf(BoxRecord b) => (b.data!.decode()! as Map)['settings'];
      expect(findDocCode(_page([aiBox(sealed: false)]), 'c1c1c1c1c1c1c1c1', settingsOf), hasLength(1));
      expect(findDocCode(_page([aiBox(sealed: true)]), 'c1c1c1c1c1c1c1c1', settingsOf), isEmpty);
    });

    test('grantingSettings gives a sealed box no steward level beyond Read', () {
      final open = aiBox(sealed: false), sealed = aiBox(sealed: true);
      expect(stewardLevelsFor(grantingSettings(open, settings), 'stw', StewardLevel.read).stored, StewardLevel.organize);
      expect(stewardLevelsFor(grantingSettings(sealed, settings), 'stw', StewardLevel.read).stored, StewardLevel.read);
      expect(
        stewardLevelsFor(grantingSettings(sealed, settings), 'stw', StewardLevel.organize).confirmed,
        StewardLevel.organize,
        reason: 'confirmed is this machine\'s; the stored level is what grants',
      );
    });
  });

  group('Keep the other version', () {
    test('keepOtherRefusal: sealed box, other not certified', () {
      final other = _read(_nodeText(rev: 'o1')).toRaw();
      final b = _read(_nodeText(extra: ',"seal":$_seal,"conflicts":[{"node":${other.text},"at":1}]'));
      expect(keepOtherRefusal(b, null), keepOtherSealedText);
      expect(keepOtherSealedText, 'Place both to keep the other version.');
      final open = _read(_nodeText(extra: ',"conflicts":[{"node":${other.text},"at":1}]'));
      expect(keepOtherRefusal(open, null), isNull);
    });
  });

  group('label undo step', () {
    test('a label change undoes and redoes; a box sealed since drops the step', () {
      final h = PageHistory();
      final b = _read(_nodeText());
      h.record(PageChange.label('s', b.rawLabel));
      final labelled = _page([b.withLabel(BoxLabel.digest)]);
      final undone = h.undo(labelled, CodecRegistry()).page!;
      expect((undone.node('s')! as BoxRecord).rawLabel, isNull);
      final redone = h.redo(undone, CodecRegistry()).page!;
      expect((redone.node('s')! as BoxRecord).label, BoxLabel.digest);

      final h2 = PageHistory();
      h2.record(PageChange.label('s', null));
      final sealedNow = _page([_read(_nodeText(extra: ',"label":"digest","seal":$_seal'))]);
      expect(h2.undo(sealedNow, CodecRegistry()).page, isNull);
      expect(h2.canUndo, isFalse);
      expect(h2.canRedo, isFalse);
    });

    test('an outside label change makes the step stale', () {
      final h = PageHistory();
      final b = _read(_nodeText());
      final mine = _page([b.withLabel(BoxLabel.digest)]);
      h.record(PageChange.label('s', null));
      final theirs = _page([b.withLabel(BoxLabel.source)]);
      h.changedElsewhere(mine, theirs);
      expect(h.undo(theirs, CodecRegistry()).isChangedElsewhere, isTrue);
    });
  });
}
