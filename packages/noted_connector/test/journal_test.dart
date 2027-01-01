// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_connector/src/data_folder.dart';
import 'package:noted_connector/src/journal.dart';
import 'package:noted_connector/src/store.dart';
import 'package:noted_connector/src/tokens.dart';

import 'support/faulty_files.dart';

void main() {
  late Directory temp;
  late DataFolder folder;
  late FaultyFiles files;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('noted_connector_journal');
    folder = DataFolder.open('${temp.path}/data', create: true);
    files = FaultyFiles(folder);
  });
  tearDown(() {
    folder.close();
    temp.deleteSync(recursive: true);
  });

  String text(String name) => folder.file(name).readAsStringSync();
  void put(String name, String text) => folder.file(name).writeAsStringSync(text);

  /// A journal of `init`, `a`, `b`, not compacted.
  Journal three() => Journal.create(files, 'init', {'n': 0})
    ..append('a', {'n': 1})
    ..append('b', {'n': 2});

  List<String> events() => [for (final r in Journal.open(files, (_) {}).$2) r.event];

  void expectRefusedUntouched() {
    final before = filesOf(folder.path);
    expect(() => Journal.open(files, (_) {}), throwsA(isA<StoreUnavailable>()));
    expect(filesOf(folder.path), before, reason: 'nothing is written into a store that is refused');
  }

  test('what was appended is read back, and the next change continues the chain', () {
    three();
    final (journal, rows) = Journal.open(files, (_) {});
    expect([for (final r in rows) (r.seq, r.event, r.data['n'])], [(1, 'init', 0), (2, 'a', 1), (3, 'b', 2)]);
    journal.append('c', {'n': 3});
    expect(events(), ['init', 'a', 'b', 'c']);
  });

  test('a row is written before its head, and both before the change returns', () {
    final journal = three();
    files.done.clear();
    journal.append('c', const {});
    expect(files.done, ['append ${Journal.stateName}', 'append ${Journal.headsName}']);
  });

  group('state write', () {
    test('a full disk in a row: the change fails, nothing more is written, and a restart keeps the confirmed rows', () {
      final journal = three();
      files
        ..failAt = ((op) => op == 'append ${Journal.stateName}')
        ..written = 40;
      expect(() => journal.append('c', const {}), throwsA(isA<StoreUnavailable>()));
      files.failAt = null;
      expect(journal.isBroken, isTrue);
      final torn = text(Journal.stateName);
      expect(() => journal.append('d', const {}), throwsA(isA<StoreUnavailable>()));
      expect(text(Journal.stateName), torn, reason: 'a second change isn\'t written after a torn row');

      expect(events(), ['init', 'a', 'b']);
      expect(text('state.v1.damaged-1.jsonl'), torn, reason: 'the damaged file is kept');
      expect(events(), ['init', 'a', 'b'], reason: 'and the repaired one opens');
    });

    test('a second torn row keeps the first damaged file', () {
      three();
      put(Journal.stateName, '${text(Journal.stateName)}{"v":1');
      Journal.open(files, (_) {});
      put(Journal.stateName, '${text(Journal.stateName)}{"v":1,"seq"');
      Journal.open(files, (_) {});
      expect(text('state.v1.damaged-1.jsonl'), endsWith('{"v":1'));
      expect(text('state.v1.damaged-2.jsonl'), endsWith('{"v":1,"seq"'));
    });
  });

  group('head write', () {
    test('a stop between a row and its head: the row continues the chain and is accepted', () {
      final journal = three();
      files.failAt = (op) => op == 'append ${Journal.headsName}';
      expect(() => journal.append('c', const {}), throwsA(isA<StoreUnavailable>()));
      files.failAt = null;
      expect(events(), ['init', 'a', 'b', 'c']);
      expect(const LineSplitter().convert(text(Journal.headsName)), hasLength(4), reason: 'it is confirmed now');
    });

    test('a torn head is left out of a new file, the damaged one is kept, and its complete row is accepted', () {
      final journal = three();
      files
        ..failAt = ((op) => op == 'append ${Journal.headsName}')
        ..written = 5;
      expect(() => journal.append('c', const {}), throwsA(isA<StoreUnavailable>()));
      files.failAt = null;
      final torn = text(Journal.headsName);
      expect(events(), ['init', 'a', 'b', 'c']);
      expect(text('heads.v1.damaged-1.jsonl'), torn);
      expect(events(), ['init', 'a', 'b', 'c']);
    });
  });

  group('refused, with every file as it was:', () {
    test('a missing state file', () {
      three();
      folder.file(Journal.stateName).deleteSync();
      expectRefusedUntouched();
    });
    test('a missing heads file', () {
      three();
      folder.file(Journal.headsName).deleteSync();
      expectRefusedUntouched();
    });
    test('a confirmed row that is gone, or torn', () {
      three();
      final all = text(Journal.stateName);
      put(Journal.stateName, all.substring(0, all.lastIndexOf('{"v"')));
      expectRefusedUntouched();
      put(Journal.stateName, all.substring(0, all.length - 1));
      expectRefusedUntouched();
    });
    test('a changed row, whether or not its own hash fits', () {
      three();
      final all = text(Journal.stateName);
      put(Journal.stateName, all.replaceFirst('"n":1', '"n":7'));
      expectRefusedUntouched();
      // The same change with a good hash of its own: the chain and the head catch it.
      final other = Directory('${temp.path}/other');
      final f = DataFolder.open(other.path, create: true);
      Journal.create(StoreFiles(f), 'init', {'n': 0})
        ..append('a', {'n': 7})
        ..append('b', {'n': 2});
      final forged = f.file(Journal.stateName).readAsStringSync();
      f.close();
      put(Journal.stateName, forged);
      expectRefusedUntouched();
    });
    test('a last row that doesn\'t continue the chain, though its own hash fits', () {
      three();
      final f = DataFolder.open('${temp.path}/other', create: true);
      Journal.create(StoreFiles(f), 'init', {'n': 9})
        ..append('a', const {})
        ..append('b', const {})
        ..append('c', const {});
      final foreign = f.file(Journal.stateName).readAsStringSync();
      f.close();
      put(Journal.stateName, text(Journal.stateName) + foreign.substring(foreign.lastIndexOf('{"v"')));
      expectRefusedUntouched();
    });
    test('a complete last row that isn\'t a row', () {
      three();
      put(Journal.stateName, '${text(Journal.stateName)}{"v":1}\n');
      expectRefusedUntouched();
    });
    test('a head that is wrong, out of order or beyond the rows', () {
      three();
      final heads = text(Journal.headsName);
      put(Journal.headsName, heads.replaceFirst('"hash":"', '"hash":"0'));
      expectRefusedUntouched();
      put(Journal.headsName, '$heads{"seq":9,"hash":"${'0' * 64}"}\n');
      expectRefusedUntouched();
      put(Journal.headsName, '${heads}x\n');
      expectRefusedUntouched();
      // Each of these is a confirmed row's own head.
      final [one, two, last] = const LineSplitter().convert(heads);
      for (final lines in [
        [one, last],
        [two, one, last],
        [one, two, two, last],
      ]) {
        put(Journal.headsName, '${lines.join('\n')}\n');
        expectRefusedUntouched();
      }
      put(Journal.headsName, '');
      put(Journal.stateName, '');
      expectRefusedUntouched();
    });
    test('a snapshot with confirmed changes missing before it', () {
      three().compact({'all': 1});
      put(Journal.headsName, '${const LineSplitter().convert(text(Journal.previousHeads)).first}\n');
      expectRefusedUntouched();
    });
    group('a store of the older format', () {
      const older = 'This connector store uses an older permission format. Start with a new data folder. Nothing was changed.';
      void refused(String says, {String? reason}) {
        final before = filesOf(folder.path);
        expect(() => ConnectorStore.open(files), throwsA(isA<StoreUnavailable>().having((e) => e.message, 'message', says)), reason: reason);
        expect(filesOf(folder.path), before, reason: reason);
      }

      const damaged = 'The store is damaged or was changed by something else. Nothing was changed. Restore the whole data folder, or start with a new one.';
      setUp(() {
        three();
        writeAsVersion(folder.path, 1);
      });

      test('says so and stays as it is, torn at its end too', () {
        refused(older);
        final state = text(Journal.stateName), heads = text(Journal.headsName);
        put(Journal.stateName, '$state{"v":1,"se');
        refused(older, reason: 'a torn row');
        put(Journal.stateName, state);
        put(Journal.headsName, heads.substring(0, heads.length - 9));
        refused(older, reason: 'a torn head');
      });

      test('that is damaged says that instead', () {
        final state = text(Journal.stateName);
        put(Journal.stateName, state.replaceFirst('"n":1', '"n":7'));
        refused(damaged, reason: 'a changed row');
        put(Journal.stateName, state);
        put(Journal.headsName, '{"seq":1,"hash":"${'0' * 64}"}\n');
        refused(damaged, reason: 'another head');
      });

      test('with a row of this one, or this one with a row of it, is damaged', () {
        for (final version in [2, 3]) {
          writeAsVersion(folder.path, 1);
          writeAsVersion(folder.path, version, at: 2);
          refused(damaged, reason: '$version among 1');
        }
        writeAsVersion(folder.path, 2);
        writeAsVersion(folder.path, 1, at: 3);
        refused(damaged, reason: '1 among 2');
      });
    });
    test('a row of a later format', () {
      Journal.create(files, 'init', {'n': 0});
      final line = text(Journal.stateName).trim();
      final body = '${line.substring(0, line.indexOf(',"hash":'))}}';
      expect(line, contains(hashOf(body)));
      final later = body.replaceFirst('{"v":2,', '{"v":3,'), hash = hashOf(later);
      expect(later, isNot(body));
      put(Journal.stateName, '${later.substring(0, later.length - 1)},"hash":"$hash"}\n');
      put(Journal.headsName, '{"seq":1,"hash":"$hash"}\n');
      expectRefusedUntouched();
    });
    test('a change this version doesn\'t know', () {
      ConnectorStore.create(files);
      Journal.open(files, (_) {}).$1.append('something_new', const {});
      final before = filesOf(folder.path);
      expect(() => ConnectorStore.open(files), throwsA(isA<StoreUnavailable>()));
      expect(filesOf(folder.path), before);
    });
    test('a change this version doesn\'t know, when the files need a repair too', () {
      void refused(String reason) {
        final before = filesOf(folder.path);
        expect(() => ConnectorStore.open(files), throwsA(isA<StoreUnavailable>()), reason: reason);
        expect(filesOf(folder.path), before, reason: reason);
      }

      // Complete, but its head was never written, or only a part of it.
      ConnectorStore.create(files);
      final journal = Journal.open(files, (_) {}).$1;
      files.failAt = (op) => op == 'append ${Journal.headsName}';
      expect(() => journal.append('something_new', const {}), throwsA(isA<StoreUnavailable>()));
      files.failAt = null;
      refused('no head');
      final heads = text(Journal.headsName);
      put(Journal.headsName, '$heads{"seq":2');
      refused('a torn head');
      // Known to a head, and something torn after it.
      put(Journal.headsName, heads);
      put(Journal.stateName, '${text(Journal.stateName)}{"v":1');
      refused('no head, a torn row after it');
    });
  });

  test('a new journal is never made over one that is there', () {
    three();
    final before = filesOf(folder.path);
    expect(() => Journal.create(files, 'init', const {}), throwsA(isA<StoreUnavailable>()));
    expect(filesOf(folder.path), before);
  });

  test('something else wrote the file: the change is refused and its bytes stay', () {
    final journal = three();
    put(Journal.stateName, '${text(Journal.stateName)}other\n');
    final before = filesOf(folder.path);
    expect(() => journal.append('c', const {}), throwsA(isA<StoreUnavailable>()));
    expect(filesOf(folder.path), before);
  });

  group('compaction', () {
    test('one row holds everything, the previous files are kept, and the chain goes on', () {
      final journal = three();
      final before = filesOf(folder.path);
      journal.compact({'all': 1});
      expect(text(Journal.previousState), before[Journal.stateName]);
      expect(text(Journal.previousHeads), before[Journal.headsName]);
      journal.append('c', const {});
      expect([for (final r in Journal.open(files, (_) {}).$2) (r.seq, r.event)], [(4, 'snapshot'), (5, 'c')]);
    });

    test('a stop or a full disk at every step leaves a journal that opens with nothing lost', () {
      // Every operation of one compaction.
      three().compact({'all': 1});
      final steps = files.done.skipWhile((o) => !o.contains('previous')).toList();
      expect(steps, isNotEmpty);
      for (var at = 0; at < steps.length; at++) {
        for (final name in filesOf(folder.path).keys) {
          if (name != DataFolder.lockName) folder.file(name).deleteSync();
        }
        final journal = three();
        var n = 0;
        files.failAt = (_) => n++ == at;
        files.written = 3;
        expect(() => journal.compact({'all': 1}), throwsA(isA<StoreUnavailable>()), reason: steps[at]);
        files.failAt = null;
        expect(() => journal.append('c', const {}), throwsA(isA<StoreUnavailable>()), reason: steps[at]);
        final found = events();
        expect(found, anyOf(equals(['init', 'a', 'b']), equals(['snapshot'])), reason: steps[at]);
        // And it can be used and compacted again.
        Journal.open(files, (_) {}).$1
          ..append('d', const {})
          ..compact({'all': 2});
        expect(events(), ['snapshot'], reason: steps[at]);
      }
    });
  });
}
