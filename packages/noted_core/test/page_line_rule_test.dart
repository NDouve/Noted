// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The rule of PageLine (0315), case by case: which version a box of an arriving
// file is merged from. The first case that fits decides.

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

import 'support/line_support.dart';

// The random runs of the doubled paragraph; more with --dart-define=OLDER_SEEDS.
const _olderSeeds = int.fromEnvironment('OLDER_SEEDS', defaultValue: 400);

BoxRecord _sealed(BoxRecord b) =>
    b.withSeal(BoxSeal.tryRead(RawJson.parse('{"box":"${b.id}","rev":"${b.rev}","at":1,"by":"steward"}'))!);

void main() {
  for (final type in ['x.none', 'x.para']) {
    group(type, () {
      late NotedPage v0, v1, v2;
      late Device a;

      // The file held ['0'], then ['0','1'], then ['0','1','2'], each saved here.
      setUp(() {
        a = Device(pageOf([para(['0'], type: type, rev: 'r0', at: 0), para(['z'], id: 'c', type: type, rev: 'c0')]));
        v0 = a.save();
        v1 = a.saved('1');
        v2 = a.saved('2');
      });

      // Another device's edit of the box in [file].
      NotedPage elsewhere(NotedPage file, String text, {String rev = 'e', int? at, String id = 'b'}) {
        final b = boxOf(file, id);
        return reread(file.replaceNode(edited(b, [...linesOf(b), text], rev: rev, at: at ?? a.clock + minute)));
      }

      void sameAsMergePage(NotedPage file) {
        final want = mergePage(a.file, a.page, file, a.codecs, theirsTime: 7).page;
        final got = a.line.merge(a.file, a.page, file, a.codecs, theirsTime: 7).page;
        // The codec's merge mints a random revision.
        String masked(NotedPage p) => writePage(p).replaceAll(RegExp('"rev":"[0-9a-f]{16}"'), '');
        expect(masked(got), masked(want));
      }

      test('no line: as mergePage', () {
        a.line = PageLine();
        a.type('x');
        sameAsMergePage(v0);
      });

      test('sealed in the file, or here: as mergePage, and the line ends', () {
        sameAsMergePage(reread(v0.replaceNode(_sealed(boxOf(v0)))));
        a
          ..put(_sealed(a.box()))
          ..save();
        sameAsMergePage(v0);
        expect(a.forgot, isTrue);
        expect('${a.line.toJson()!['boxes']}', isNot(contains('b:')));
      });

      test("the file's box is the version it had: as mergePage, records too", () {
        final recorded = reread(v2.replaceNode(boxOf(v2).withConflict(BoxConflict.other(node: boxOf(v0).toRaw(), at: 3))));
        a.take(recorded);
        a.save();
        expect(texts(a.page), hasLength(2), reason: 'control');
        // Settled by a build that kept the revision.
        a.take(v2);
        expect(texts(a.page), [linesOf(boxOf(v2))]);
      });

      test('it records ours: its choice counts', () {
        final chosen = boxOf(v0).withConflict(BoxConflict.other(node: boxOf(v2).toRaw(), at: 3));
        a.take(reread(v2.replaceNode(chosen)));
        expect(texts(a.page), [
          ['0'],
          ['0', '1', '2'],
        ]);
      });

      test('ours records it, nothing changed here and the file is not old: it goes live, ours is recorded', () {
        a
          ..take(v0)
          ..save();
        expect(texts(a.page), hasLength(2), reason: 'control');
        final other = BoxConflict.other(node: para(['q'], type: type, rev: 'q').toRaw(), at: 3);
        a
          ..put(a.box().withConflict(other))
          ..save();
        final moved = boxOf(v0).withBounds(const Bounds(50, 0, 10, 10));
        a.take(reread(v0.replaceNode(moved)));
        expect(texts(a.page).first, ['0']);
        expect(texts(a.page).skip(1), unorderedEquals([['0', '1', '2'], ['q']]), reason: 'and its other records');
      });

      test('ours records it, but something is typed: what is typed stays', () {
        a
          ..take(v0)
          ..save()
          ..type('typed');
        a.take(reread(v0.replaceNode(boxOf(v0).withBounds(const Bounds(50, 0, 10, 10)))));
        expect(texts(a.page).first, ['0', '1', '2', 'typed']);
        expect(a.box().bounds.x, 50);
      });

      test('the newest version, after an older file: merged from itself, both sides records', () {
        a.take(v0);
        final other = BoxConflict.other(node: para(['q'], type: type, rev: 'q').toRaw(), at: 3);
        a
          ..type('typed')
          ..take(reread(v2.replaceNode(boxOf(v2).withConflict(other))));
        expect(texts(a.page).first, ['0', '1', '2', 'typed']);
        expect(texts(a.page).skip(1), unorderedEquals([['0'], ['q']]));
      });

      test('the newest version, moved there after an older file: the move counts', () {
        a
          ..take(v0)
          ..take(reread(v2.replaceNode(boxOf(v2).withBounds(const Bounds(70, 0, 10, 10)))));
        expect(a.box().bounds.x, 70);
        expect(texts(a.page).first, ['0', '1', '2']);
      });

      test('an older version in an old file: ours stays and it is recorded, at its own time', () {
        a.take(v1);
        expect(texts(a.page), [
          ['0', '1', '2'],
          ['0', '1'],
        ]);
        expect(a.box().conflicts.single.at, boxOf(v1).editedAt);
        expect(texts(a.page, 'c'), [
          ['z'],
        ]);
      });

      test('an older version moved there: the newer content, the new place, no record', () {
        a.take(reread(v1.replaceNode(boxOf(v1).withBounds(const Bounds(30, 0, 10, 10)))));
        expect(a.box().bounds.x, 30);
        expect(texts(a.page), [
          ['0', '1', '2'],
        ]);
      });

      test('an older version, another box moved there, or edited: no record', () {
        final file = reread(v1.replaceNode(boxOf(v1, 'c').withBounds(const Bounds(30, 0, 10, 10))));
        a.take(file);
        expect(boxOf(a.page, 'c').bounds.x, 30);
        expect(texts(a.page), hasLength(1));
        a.save();
        a.take(elsewhere(v1, 'e', id: 'c', rev: 'e2'));
        expect(texts(a.page), hasLength(1));
        expect(texts(a.page, 'c').first, ['z', 'e']);
      });

      test('an older version with a record of its own that this device never had: the record is kept', () {
        final other = BoxConflict.other(node: para(['q'], type: type, rev: 'q').toRaw(), at: 3);
        a.take(reread(v1.replaceNode(boxOf(v1).withConflict(other))));
        expect(texts(a.page), [
          ['0', '1', '2'],
          ['q'],
        ]);
      });

      test('made from the newest version, after an older file: taken', () {
        a.take(v0);
        a.take(elsewhere(v2, 'e'));
        expect(texts(a.page).first, ['0', '1', '2', 'e']);
      });

      test('made from an older version: both changes, or a conflict', () {
        a.take(elsewhere(v1, 'e'));
        expect(texts(a.page), [
          if (type == 'x.para') ['0', '1', '2', 'e'] else ...[
            ['0', '1', '2'],
            ['0', '1', 'e'],
          ],
        ]);
      });

      test('settled elsewhere: no conflict here', () {
        a
          ..take(v0)
          ..save();
        final file = a.file;
        for (final settle in [keepMine, keepOther]) {
          final b = Device(file)..line = PageLine.tryRead(a.line.toJson())!;
          final m = b.take(reread(settle(file, 'b')));
          expect(texts(b.page), hasLength(1), reason: '$settle');
          expect(m.differs, isFalse);
        }
      });

      test('made from an older version whose bytes are not held: ours stays, it is recorded', () {
        for (var i = 0; i < PageLine.bytesLimit; i++) {
          a.saved('more $i');
        }
        a.take(elsewhere(v1, 'e'));
        expect(texts(a.page), hasLength(2));
        expect(texts(a.page)[0], hasLength(3 + PageLine.bytesLimit));
        expect(texts(a.page)[1], ['0', '1', 'e']);
      });

      test('made from a revision two versions have: ours stays, it is recorded', () {
        final twin = boxOf(v1).withContent(
          data: RawJson.encode(['twin']),
          dataVersion: 1,
          snapshotText: 'twin',
          newRev: boxOf(v1).rev!,
        );
        a
          ..put(twin.withLayoutRestored(null, rev: twin.rev, baseRev: 'r0'))
          ..save()
          ..saved('last')
          ..take(elsewhere(v1, 'e'));
        expect(texts(a.page), [
          ['twin', 'last'],
          ['0', '1', 'e'],
        ]);
      });

      test('unknown and more than 2 minutes older: taken, and ours is recorded', () {
        a.clock = 10 * minute;
        final last = a.saved('3');
        a.take(reread(last.replaceNode(para(['u'], type: type, rev: 'u', at: a.clock - 2 * minute))));
        expect(texts(a.page), [
          ['u'],
        ], reason: 'the clocks of two devices may differ');
        a = Device(last)..clock = 10 * minute;
        a.saved('4');
        a.take(reread(last.replaceNode(para(['u'], type: type, rev: 'u', at: a.clock - 2 * minute - 1))));
        expect(texts(a.page), [
          ['u'],
          ['0', '1', '2', '3', '4'],
        ]);
      });

      test('anything else: as mergePage', () {
        sameAsMergePage(reread(v2.replaceNode(para(['u'], type: type, rev: 'u', at: a.clock + 9 * minute))));
        a.type('typed');
        sameAsMergePage(reread(v2.replaceNode(para(['u'], type: type, rev: 'u', at: a.clock + 9 * minute))));
      });

      test('an old file without a box: it stays, flagged; only once, and in both devices alike', () {
        a.page = a.page.insertNode(para(['n'], id: 'n', type: type, rev: 'n0', at: 5));
        final last = a.save();
        final b = Device(last)..line = PageLine.tryRead(a.line.toJson())!;
        for (final d in [a, b]) {
          d.take(v1);
          expect(texts(d.page, 'n'), [
            ['n'],
            ['(deleted)'],
          ]);
        }
        expect(writePage(b.page), writePage(a.page));
        a
          ..save()
          ..take(v1);
        expect(texts(a.page, 'n'), hasLength(2));
      });

      test('a file that only lacks a box: it is deleted, as before', () {
        a.page = a.page.insertNode(para(['n'], id: 'n', type: type, rev: 'n0', at: 5));
        a.save();
        a.take(v2);
        expect(a.page.node('n'), isNull);
        expect(texts(a.page), hasLength(1));
      });

      test('a box deleted here comes back with an old file, as before', () {
        a
          ..page = a.page.removeNode('b')
          ..save()
          ..take(v1);
        expect(texts(a.page), [
          ['0', '1'],
        ]);
      });

      test('a box typed and never saved is not flagged by an old file', () {
        a
          ..page = a.page.insertNode(para(['n'], id: 'n', type: type, rev: 'n0'))
          ..take(v1);
        expect(texts(a.page, 'n'), hasLength(1));
      });
    });
  }

  test('a page this device did not tell the line of is merged as mergePage does', () {
    final a = Device(pageOf([para(['0'], rev: 'r0')]));
    final v0 = a.save();
    final v1 = a.saved('1');
    // Read-only, or closed: the older file is on screen as it is.
    a
      ..file = v0
      ..page = v0;
    a.take(v1);
    expect(texts(a.page), [
      ['0', '1'],
    ]);
  });

  test('a settled version, then the same text under its old revision: the other device still takes the choice', () {
    final first = pageOf([para(['0'], rev: 'r0', at: 0)]);
    final a = Device(first), b = Device(first, name: 'B');
    a.save();
    b.save();
    // The choice made on A: A0 again, under a revision of its own.
    final v1 = a.saved('1');
    final settled = reread(v1.replaceNode(boxOf(v1).withLayoutRestored(null, rev: 's', baseRev: 'A0')));
    a
      ..page = settled
      ..save();
    b
      ..take(settled)
      ..take(v1);
    expect(b.box().rev, 'A0', reason: 'control');
    a.take(b.file);
    b.take(a.file = reread(a.page));
    expect(b.box().rev, 's');
    expect(writePage(b.page), writePage(a.page));
  });

  test('the same two versions merged here and there: each paragraph once, and both keep one of the two', () {
    final first = pageOf([para(['0'], type: 'x.para', rev: 'r0', at: 0)]);
    final a = Device(first), b = Device(first, name: 'B');
    for (final d in [a, b]) {
      d
        ..save()
        ..saved(d.name);
    }
    final fa = a.file;
    a
      ..take(b.file)
      ..save();
    b
      ..take(fa)
      ..save();
    expect(linesOf(a.box()), ['0', 'A', 'B'], reason: 'control');
    expect(linesOf(b.box()), ['0', 'B', 'A'], reason: 'control');
    final mergedA = a.file, mergedB = b.file;
    a.take(mergedB);
    b.take(mergedA);
    expect(writePage(a.page), writePage(b.page));
    // Its own merge again, or the other's.
    for (final f in [mergedA, mergedB]) {
      a.take(f);
      expect(texts(a.page), texts(b.page));
      expect(texts(a.page), hasLength(1));
    }
    a.saved('later');
    a.take(mergedB);
    expect(linesOf(a.box()).toSet(), {'0', 'A', 'B', 'later'});
    expect(linesOf(a.box()), hasLength(4));
  });

  group('never plain text under an encrypted box', () {
    late NotedPage plain, older;
    late Device a;
    final cipher = para(['ciphertext'], type: 'noted.encrypted', rev: 'k1', at: 9 * minute);
    setUp(() {
      a = Device(pageOf([para(['0'], rev: 'r0', at: 0)]));
      older = a.save();
      plain = a.saved('secret');
    });

    test('encrypted here: an older plain version is dropped, not recorded', () {
      a
        ..put(cipher.withLayoutRestored(null, rev: 'k1', baseRev: a.box().rev))
        ..save();
      expect(a.forgot, isTrue, reason: 'its bytes must leave the store at once');
      expect('${a.line.toJson()}', isNot(contains('secret')));
      for (final file in [plain, older]) {
        a.take(file);
        expect(texts(a.page), [
          ['ciphertext'],
        ]);
        expect(writePage(a.page), isNot(contains('secret')));
      }
      // Edited from a plain version elsewhere.
      final b = boxOf(plain);
      a.take(reread(plain.replaceNode(edited(b, ['secret', 'e'], rev: 'e', at: 10 * minute))));
      expect(writePage(a.page), isNot(contains('secret')));
      expect('${a.line.toJson()}', isNot(contains('secret')));
    });

    test('encrypted elsewhere: the plain bytes are forgotten, and the older ones not recorded', () {
      a.take(reread(plain.replaceNode(cipher.withLayoutRestored(null, rev: 'k1', baseRev: a.box().rev))));
      expect(a.forgot, isTrue);
      expect('${a.line.toJson()}', isNot(contains('secret')));
      a.take(plain);
      expect(writePage(a.page), isNot(contains('secret')));
      // With a time before ours: ours is not recorded under it.
      a = Device(plain)..clock = 60 * minute;
      a.saved('secret 2');
      a.take(reread(plain.replaceNode(cipher)));
      expect(writePage(a.page), isNot(contains('secret')));
    });

    test('an older encrypted version is recorded, as stored', () {
      a
        ..put(cipher.withLayoutRestored(null, rev: 'k1', baseRev: a.box().rev))
        ..save();
      final first = a.file;
      a
        ..put(edited(a.box(), ['ciphertext 2'], rev: 'k2', at: 11 * minute))
        ..save()
        ..take(first);
      expect(texts(a.page), [
        ['ciphertext 2'],
        ['ciphertext'],
      ]);
    });
  });

  group('a doubled paragraph (older file, then the newer one, with typing)', () {
    for (final type in ['x.para', 'x.none']) {
      group(type, () {
        late Device a;
        setUp(() {
          a = Device(pageOf([para(const [], type: type, rev: 'r0')]));
          a.save();
        });
        NotedPage elsewhere(NotedPage file, String text) =>
            reread(file.replaceNode(edited(boxOf(file), [...linesOf(boxOf(file)), text], rev: 'phone', at: a.clock + 1)));
        // Every paragraph on the page, shown or recorded, and how the box shows them.
        void holds(List<String> want) {
          a.save();
          if (type == 'x.para') expect(linesOf(a.box()), want);
          expect({for (final t in texts(a.page)) ...t}, {...want});
          for (final t in texts(a.page)) {
            for (final w in t.toSet()) {
              expect(t.where((x) => x == w).length, lessThanOrEqualTo(want.where((x) => x == w).length));
            }
          }
        }

        test('the older version, then the one with the paragraph: it is there once', () {
          final v1 = a.saved('one'), v2 = a.saved('two');
          a
            ..type('typed')
            ..take(v1)
            ..take(v2);
          holds(['one', 'two', 'typed']);
        });
        test('every version again, in order', () {
          final v = [a.saved('one'), a.saved('two'), a.saved('three')];
          a.type('typed');
          v.forEach(a.take);
          holds(['one', 'two', 'three', 'typed']);
        });
        test('the older version, then one another device wrote after the paragraph', () {
          final v1 = a.saved('one'), v2 = a.saved('two');
          a
            ..type('typed')
            ..take(v1)
            ..take(elsewhere(v2, 'phone'));
          holds(['one', 'two', 'typed', 'phone']);
        });
        test('the older version, then one another device wrote after that: both additions stay', () {
          final v1 = a.saved('one');
          a
            ..saved('two')
            ..type('typed')
            ..take(v1)
            ..take(elsewhere(v1, 'phone'));
          holds(['one', 'two', 'typed', 'phone']);
        });
        test('a paragraph written twice on purpose stays twice', () {
          final v = [a.saved('one'), a.saved('two'), a.saved('two')];
          a.type('two');
          v.forEach(a.take);
          holds(['one', 'two', 'two', 'two']);
        });
        test('the same words written on another device after the older version stay beside ours', () {
          final v1 = a.saved('one');
          a
            ..saved('two')
            ..type('typed')
            ..take(v1)
            ..take(elsewhere(v1, 'two'));
          holds(['one', 'two', 'typed', 'two']);
        });
        test('text taken away by an older file, with nothing typed, comes back with the newer', () {
          final v1 = a.saved('one'), v2 = a.saved('two');
          a
            ..take(v1)
            ..type('typed')
            ..take(v2);
          holds(['one', 'two', 'typed']);
        });
        test('random versions back and forth, with typing: once each, and nothing goes', () {
          for (var seed = 0; seed < _olderSeeds; seed++) {
            final r = Random(seed);
            a = Device(pageOf([para(const [], type: type, rev: 'r0')]));
            a.save();
            final versions = [for (var i = 0; i < 2 + r.nextInt(4); i++) a.saved('$i')];
            final want = [...linesOf(a.box())];
            void typed(String text) {
              a.type(text);
              want.add(text);
            }

            typed('typed');
            var at = r.nextInt(versions.length - 1);
            while (true) {
              a.take(versions[at]);
              if (r.nextInt(3) == 0) typed('more $at');
              if (at == versions.length - 1) break;
              at += 1 + r.nextInt(versions.length - 1 - at);
            }
            if (r.nextBool()) {
              a.take(elsewhere(versions.last, 'phone'));
              want.add('phone');
            }
            holds(want);
          }
        });
      });
    }
  });

  group('what joins the line', () {
    late Device a;
    late NotedPage v0;
    setUp(() {
      a = Device(pageOf([para(['0'], rev: 'r0', at: 0)]));
      v0 = a.save();
    });

    // Whether [version], put back, is known as one before what is here.
    bool knows(BoxRecord version) {
      final past = (a.line.toJson()!['boxes']! as Map)['b']! as Map;
      return (past['past']! as List).any((x) => (x as Map)['rev'] == version.rev);
    }

    test('a save: the version it replaced, unless the box still records it', () {
      final u = para(['u'], rev: 'u', at: a.clock + 5 * minute);
      a
        ..type('1')
        ..take(reread(v0.replaceNode(u)))
        ..save();
      expect(texts(a.page), hasLength(2), reason: 'control');
      expect(knows(boxOf(v0)), isTrue);
      expect(knows(u), isFalse, reason: 'recorded');
    });

    test('both versions of a settled conflict, with their bytes', () {
      for (final settle in [keepMine, keepOther]) {
        a = Device(v0)..type('1');
        final u = para(['u'], rev: 'u', at: a.clock + 5 * minute);
        a
          ..take(reread(v0.replaceNode(u)))
          ..save();
        final mine = a.box();
        a
          ..page = settle(a.page, 'b')
          ..save();
        expect(knows(u) && knows(mine), isTrue, reason: '$settle');
        final [live] = texts(a.page);
        for (final x in [u, mine]) {
          a.take(reread(a.file.replaceNode(edited(x, [...linesOf(x), 'e'], rev: 'e ${x.rev}', at: a.clock))));
          // From the version it was made from: a change to what is shown is taken.
          expect(texts(a.page).expand((t) => t), containsAll([...live, 'e']));
        }
      }
    });

    test('a write to a closed page made from the newest version counts as a save', () {
      final w = reread(v0.replaceNode(edited(boxOf(v0), ['0', 'ai'], rev: 'w', at: 3)));
      a.line.wrote(v0, w, at: 3);
      final repair = a.line.repair(v0, a.codecs, fileTime: 9)!;
      expect(texts(repair.page), [
        ['0', 'ai'],
        ['0'],
      ]);
      expect(a.line.repair(w, a.codecs, fileTime: 9)!.differs, isFalse);
    });

    for (final (name, from) in [('an older file', false), ('a version this device never had', true)]) {
      test('a write made from $name never takes over: the repair merges it, also after a restart', () {
        a.saved('1');
        final unknown = reread(v0.replaceNode(para(['u'], rev: 'u', at: a.clock + 9 * minute)));
        final file = from ? unknown : v0;
        final w = reread(file.replaceNode(edited(boxOf(file), [...linesOf(boxOf(file)), 'ai'], rev: 'w', at: a.clock + 10 * minute)));
        a.line.wrote(file, w, at: 5);
        for (final line in [a.line, PageLine.tryRead(a.line.toJson())!]) {
          final repair = line.repair(w, a.codecs, fileTime: 9)!;
          expect(repair.lost, isNull);
          expect(texts(repair.page), [
            ['0', '1'],
            linesOf(boxOf(w)),
          ]);
          line.took(repair, at: 9, written: true);
          expect(line.repair(reread(repair.page), a.codecs, fileTime: 9)!.differs, isFalse);
          expect(line.toJson(), isNot(anyOf(contains('behind'), contains('lacked'))));
        }
      });
    }

    test('a write made from a file without the records here: they stay', () {
      for (final other in [false, true]) {
        a = Device(pageOf([para(['0'], rev: 'r0', at: 0), para(['z'], id: 'c', rev: 'c0')]));
        final first = a.save();
        final v1 = a.saved('1');
        a
          ..take(first)
          ..save();
        expect(texts(a.page), hasLength(2), reason: 'control');
        final w = reread(v1.replaceNode(edited(boxOf(v1, other ? 'c' : 'b'), ['ai'], rev: 'w', at: a.clock + minute)));
        a.line.wrote(v1, w, at: 5);
        final page = a.line.repair(w, a.codecs, fileTime: 9)!.page;
        expect(texts(page), [
          if (other) ['0', '1'] else ['ai'],
          ['0'],
        ]);
        if (other) expect(texts(page, 'c').first, ['ai']);
      }
    });

    test('taken only as the later one: what is made from the one before is a conflict, not a removal', () {
      a = Device(pageOf([para(['0'], type: 'x.para', rev: 'r0', at: 0)]));
      final v1 = a.saved('1');
      a.take(reread(v1.replaceNode(para(['u'], type: 'x.para', rev: 'u', at: 9 * minute))));
      for (final line in [a.line, PageLine.tryRead(a.line.toJson())!]) {
        a.line = line;
        final m = line.merge(
          a.file,
          a.page,
          reread(v1.replaceNode(edited(boxOf(v1), ['0', '1', 'e'], rev: 'e', at: 10 * minute))),
          a.codecs,
          theirsTime: 9,
        );
        expect(texts(m.page), [
          ['u'],
          ['0', '1', 'e'],
        ]);
      }
    });

    test('a write made from an older file: a box the file lacked stays, flagged; one the write removed goes', () {
      a.page = a.page.insertNode(para(['c'], id: 'c', rev: 'c0', at: 1));
      final both = a.save();
      a.page = a.page.insertNode(para(['n'], id: 'n', rev: 'n0', at: 2));
      a.saved('1');
      final w = reread(both.removeNode('c').insertNode(para(['ai'], id: 'x', rev: 'x0', at: 3)));
      a.line.wrote(both, w, at: 5);
      final line = PageLine.tryRead(a.line.toJson())!;
      final repair = line.repair(w, a.codecs, fileTime: 9)!;
      expect(texts(repair.page, 'n'), [
        ['n'],
        ['(deleted)'],
      ]);
      expect(repair.page.node('c'), isNull);
      expect(texts(repair.page, 'x'), [
        ['ai'],
      ]);
      expect(texts(repair.page), [
        ['0', '1'],
      ]);
      line.took(repair, at: 9, written: true);
      // From now on a file that lacks it deletes it.
      final page = reread(repair.page);
      expect(line.repair(page.removeNode('n'), a.codecs, fileTime: 9)!.page.node('n'), isNull);
    });

    test('content that arrives is no save: a version it brings from elsewhere starts the line again', () {
      final v1 = a.saved('1');
      a.take(reread(v1.replaceNode(para(['u'], rev: 'u'))));
      expect(knows(boxOf(v1)), isFalse);
      a.take(v1);
      expect(texts(a.page), [
        ['0', '1'],
      ]);
    });

    test('taken from the file: the newest joins when it is made from one here, or is the later', () {
      for (final (what, u) in [
        ('made from it', edited(boxOf(v0), ['u'], rev: 'u')),
        ('later', para(['u'], rev: 'u', at: 9 * minute)),
      ]) {
        a = Device(v0);
        final v1 = a.saved('1');
        a.take(reread(v1.replaceNode(what == 'later' ? u : edited(a.box(), ['u'], rev: 'u'))));
        expect(knows(boxOf(v1)), isTrue, reason: what);
        a.take(v1);
        expect(texts(a.page), [
          ['u'],
          ['0', '1'],
        ], reason: what);
      }
    });

    test('taken from the file: later, but one here was made from it: the line starts again', () {
      final v1 = a.saved('1');
      // Its time says later (a clock that is wrong), its revision that ours is from it.
      final odd = boxOf(v0).withContent(
        data: RawJson.encode(['odd']),
        dataVersion: 1,
        snapshotText: 'odd',
        newRev: 'r0',
        at: 9 * minute,
      );
      a.take(reread(v1.replaceNode(odd.withLayoutRestored(null, rev: 'r0', baseRev: null))));
      expect(knows(boxOf(v1)), isFalse);
    });

    test('a box deleted here keeps no bytes', () {
      a.saved('secret');
      a
        ..page = a.page.removeNode('b')
        ..save();
      expect(a.forgot, isTrue);
      expect('${a.line.toJson()}', isNot(contains('secret')));
    });
  });
}
