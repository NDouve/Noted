// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The rule of PageLine (0315), case by case: which version a box of an arriving
// file is merged from. The first case that fits decides.

import 'dart:math';

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/merge/merge_rules.dart' as rules;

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
    });

    test('an edit nobody here has seen, made from a plain version: shown, the encrypted one recorded in it', () {
      for (final saved in [true, false]) {
        for (final twice in [true, false]) {
          a = Device(pageOf([para(['0'], rev: 'r0', at: 0)]))..save();
          final v0 = a.saved('1');
          a.put(cipher.withLayoutRestored(null, rev: 'k1', baseRev: a.box().rev));
          if (saved) a.save();
          if (twice) a.put(edited(a.box(), ['later ciphertext'], rev: 'k2', at: 10 * minute));
          if (saved) a.save();
          final kept = a.box();
          final b = Device(v0, name: 'B')
            ..save()
            ..clock = 60 * minute;
          final m = a.take(b.saved('B'));
          final reason = 'saved $saved, twice $twice';
          expect(m.conflictedIds, {'b'}, reason: reason);
          expect(texts(a.page), [
            ['0', '1', 'B'],
            linesOf(kept),
          ], reason: reason);
          expect(a.box().conflicts.single.node, kept.toRaw(), reason: 'as stored');
          a.save();
          expect(b.take(a.file).page.node('b')!.toRaw(), a.box().toRaw(), reason: reason);
          b.save();
          expect(a.take(b.file).differs, isFalse, reason: reason);
          // Settled to the encrypted one: no plain text stays.
          a.page = keepOther(a.page, 'b');
          a.save();
          expect(a.forgot, isTrue);
          expect('${a.line.toJson()}', isNot(contains('"B"')));
          b.take(a.file);
          expect(b.forgot, isTrue);
          expect(texts(b.page), [linesOf(kept)]);
          expect('${b.line.toJson()}', isNot(contains('"B"')));
        }
      }
    });

    test('the same plain text with a new layout: dropped too', () {
      a
        ..put(cipher.withLayoutRestored(null, rev: 'k1', baseRev: a.box().rev))
        ..save();
      final layout = RawJson.parse('{"col":0,"span":4,"order":"a"}');
      a.take(reread(plain.replaceNode(boxOf(plain).withLayoutChange(layout, newRev: 'l'))));
      expect(texts(a.page), [
        ['ciphertext'],
      ]);
      expect(a.box().rawLayout, layout, reason: 'control');
    });

    test('the plain version recorded in the encrypted one, chosen elsewhere: taken, with no conflict', () {
      final noted = para(['noted'], rev: 'n', at: 2);
      a = Device(pageOf([cipher.withConflict(BoxConflict.other(node: noted.toRaw(), at: 3))]))..save();
      final chosen = para(['noted'], rev: 'n2', at: 9 * minute).withLayoutRestored(null, rev: 'n2', baseRev: 'unseen');
      expect(a.take(pageOf([chosen])).conflictedIds, isEmpty);
      expect(texts(a.page), [
        ['noted'],
      ]);
    });

    test('what is here stays, also when it reads as an earlier version did', () {
      a.clock = 60 * minute;
      a.put(edited(a.box(), ['0'], rev: 'back', at: 60 * minute));
      a.save();
      a.take(reread(plain.replaceNode(cipher)));
      expect(texts(a.page), [
        ['0'],
        ['ciphertext'],
      ]);
    });

    test('text that the encrypted version was not made from, with a new layout: shown, the encrypted one recorded', () {
      final other = para(['other'], rev: 'o1', at: 2 * minute);
      a
        ..put(a.box().withConflict(BoxConflict.other(node: other.toRaw(), at: 3)))
        ..save();
      final secret = a.box().withoutConflicts();
      a.take(pageOf([cipher.withLayoutRestored(null, rev: 'k1', baseRev: 'o1')]));
      expect(texts(a.page), [
        ['ciphertext'],
      ], reason: 'control');
      final layout = RawJson.parse('{"col":0,"span":4,"order":"a"}');
      a.take(pageOf([secret.withLayoutChange(layout, newRev: 'l')]));
      expect(texts(a.page), [
        ['0', 'secret'],
        ['ciphertext'],
      ]);
    });

    test('made plain again elsewhere: taken, with no conflict', () {
      a
        ..put(cipher.withLayoutRestored(null, rev: 'k1', baseRev: a.box().rev))
        ..save();
      final m = a.take(reread(a.file.replaceNode(edited(a.box(), ['plain'], rev: 'p', at: 10 * minute, type: 'x.none'))));
      expect(m.conflictedIds, isEmpty);
      expect(texts(a.page), [
        ['plain'],
      ]);
    });

    test('encrypted elsewhere: the plain bytes are forgotten, and the older ones not recorded', () {
      a.take(reread(plain.replaceNode(cipher.withLayoutRestored(null, rev: 'k1', baseRev: a.box().rev))));
      expect(a.forgot, isTrue);
      expect('${a.line.toJson()}', isNot(contains('secret')));
      a.take(plain);
      expect(writePage(a.page), isNot(contains('secret')));
    });

    test('encrypted elsewhere well before an edit here: the edit stays, the encrypted one recorded in it', () {
      a = Device(plain)..clock = 60 * minute;
      a.saved('later');
      final m = a.take(reread(plain.replaceNode(cipher)));
      expect(m.conflictedIds, {'b'});
      expect(texts(a.page), [
        ['0', 'secret', 'later'],
        ['ciphertext'],
      ]);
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

  group('a copy that Place both made', () {
    // A and B edit box b, and A places both; box c is elsewhere on the page.
    (Device, Device, String) placed({String type = 'x.none'}) {
      final first = pageOf([para(['0'], rev: 'r0', at: 0), para(['z'], id: 'c', rev: 'c0', at: 0)]);
      final a = Device(first)..save(), b = Device(first, name: 'B')..save();
      a.saved('fromA');
      a.take(b.saved('fromB'));
      a.save();
      a.page = placeBoth(a.page, 'b');
      a.save();
      return (a, b, a.page.nodes[1].id);
    }

    test('a file from before the choice, with something new in it: the copy stays, unmarked', () {
      for (final typed in [true, false]) {
        final (a, b, copy) = placed();
        if (typed) {
          a.type('more of it', id: copy);
          a.save();
        }
        final m = a.take(b.saved('new', id: 'c'));
        expect(m.conflictedIds, isEmpty);
        expect(texts(a.page), [
          ['0', 'fromA'],
        ]);
        expect(texts(a.page, copy), [
          ['0', 'fromB', if (typed) 'more of it'],
        ]);
        expect(texts(a.page, 'c'), [
          ['z', 'new'],
        ]);
        b.take(a.save());
        expect(writePage(b.page), writePage(a.page));
      }
    });

    test('also when it shows the version that was kept', () {
      final (a, _, copy) = placed();
      final c = Device(pageOf([para(['0'], rev: 'r0', at: 0), para(['z'], id: 'c', rev: 'c0', at: 0)]), name: 'C')..save();
      c.put(edited(c.box(), ['0', 'fromA'], rev: 'A0', at: minute));
      c.save();
      a.take(c.saved('new', id: 'c'));
      expect(texts(a.page, copy), [
        ['0', 'fromB'],
      ]);
    });

    test('also when the choice was never saved by itself, or the other one was typed on', () {
      for (final typedThere in [false, true]) {
        final first = pageOf([para(['0'], rev: 'r0', at: 0), para(['z'], id: 'c', rev: 'c0', at: 0)]);
        final a = Device(first)..save(), b = Device(first, name: 'B')..save();
        a.saved('fromA');
        b.saved('first');
        b.saved('fromB');
        a.put(a.box().withConflict(BoxConflict.other(node: b.box().toRaw(), at: 5)));
        a.save();
        a.page = placeBoth(a.page, 'b');
        final copy = a.page.nodes[1].id;
        if (!typedThere) a.type('typed');
        a.save();
        if (typedThere) b.type('on it');
        a.take(b.saved('new', id: 'c'));
        expect(texts(a.page, copy), [
          ['0', 'first', 'fromB'],
        ], reason: 'typed there $typedThere');
      }
    });

    test('deleted by a device that saw the choice: deleted', () {
      final (a, b, copy) = placed();
      b.take(a.file);
      a.saved('later');
      b.page = b.page.removeNode(copy);
      a.take(b.saved('new', id: 'c'));
      expect(a.page.node(copy), isNull);
      expect(linesOf(a.box()), ['0', 'fromA', 'later']);
    });

    test('another box that such a file lacks: deleted, as before', () {
      final (a, b, _) = placed();
      a.page = a.page.insertNode(para(['d'], id: 'd', rev: 'd0', at: 0));
      a.save();
      a.take(b.saved('new', id: 'c'));
      expect(a.page.node('d'), isNull);
    });
  });

  test('an earlier version back in a box deleted here and not saved: the newer one is still the newer', () {
    final a = Device(pageOf([para(['0'], rev: 'r0', at: 0), para(['z'], id: 'c', rev: 'c0', at: 0)]));
    final older = a.save(), newer = a.saved('1');
    a.page = a.page.removeNode('b');
    a.take(older);
    expect(texts(a.page).first, ['0'], reason: 'control');
    a.save();
    a.take(newer);
    expect(texts(a.page).first, ['0', '1']);
  });

  test('an earlier version shown again by a file: a version made from it is the newer one here too', () {
    final first = pageOf([para(['0'], rev: 'r0', at: 0), para(['z'], id: 'c', rev: 'c0', at: 0)]);
    final a = Device(first)..save(), b = Device(first, name: 'B')..save();
    final earlier = a.saved('1');
    b.take(earlier);
    final typed = a.saved('2');
    a.put(a.box().withConflict(BoxConflict.other(node: boxOf(earlier).toRaw(), at: 5)));
    a.save();
    a.take(b.saved('y', id: 'c'));
    expect(texts(a.page).first, ['0', '1'], reason: 'control');
    a.take(b.file.replaceNode(boxOf(typed)));
    expect(texts(a.page).first, ['0', '1', '2']);
  });

  group('the header of a file of before', () {
    // The access, the title, a setting and a key Noted doesn't know.
    NotedPage headed(NotedPage p, String title, AiAccess access, String unknown) {
      final fields = p.meta.withTitle(title).withAiAccess(access).withManaged(access == AiAccess.guarded).fields;
      return p.withMeta(PageMeta.tryRead(fields.set('later', RawJson.parse(unknown)))!);
    }

    String headOf(NotedPage p) => p.meta.fields.toRaw().text;
    List<String> order(NotedPage p) => [for (final n in p.nodes) n.id];

    late Device a;
    late NotedPage older;
    setUp(() {
      final first = pageOf([para(['0'], rev: 'r0', at: 0), para(['z'], id: 'c', rev: 'c0', at: 0)]);
      a = Device(headed(first, 'Old', AiAccess.open, '{ "a": 1.0 }'))..save();
      older = a.file;
      a.page = headed(a.page, 'New', AiAccess.guarded, '{ "a": 2.50 }').moveNode('c', 0);
      a.type('PRIVATE');
    });

    void isWhole(NotedPage before, {String? reason}) {
      expect(headOf(a.page), headOf(before), reason: reason);
      expect(a.page.meta.aiAccess, AiAccess.guarded, reason: reason);
      expect(order(a.page), order(before), reason: reason);
      expect(linesOf(a.box()), ['0', 'PRIVATE'], reason: reason);
    }

    test('open, saved or not, and after a restart: the newer one stays whole', () {
      for (final restart in [false, true]) {
        a.save();
        if (restart) a.line = PageLine.tryRead(jsonDecode(jsonEncode(a.line.toJson())))!;
        final before = a.page;
        a.take(older);
        isWhole(before, reason: 'restart $restart');
      }
    });

    test('changed and not saved yet: it stays too', () {
      final before = a.page;
      a.saved('PRIVATE2');
      a.page = a.page.withMeta(a.page.meta.withTitle('Newer'));
      a.take(older);
      expect((a.page.meta.title, a.page.meta.aiAccess), ('Newer', AiAccess.guarded));
      expect(order(a.page), order(before));
    });

    test('a page that is not open, also after a restart', () {
      a.save();
      final line = PageLine.tryRead(jsonDecode(jsonEncode(a.line.toJson())))!;
      final m = line.repair(older, a.codecs, fileTime: 7)!;
      expect(m.page.meta.fields.toRaw(), a.page.meta.fields.toRaw());
      expect(order(m.page), order(a.page));
      expect(m.differs, isTrue);
    });

    test('a file written while the page was closed is known too', () {
      a.save();
      final written = a.file.withMeta(a.file.meta.withAiAccess(AiAccess.open));
      a.line.wrote(a.file, written, at: a.clock);
      a = Device(written)
        ..line = a.line
        ..clock = a.clock;
      a.page = a.page.withMeta(a.page.meta.withAiAccess(AiAccess.guarded));
      a.saved('more');
      a.take(written);
      expect(a.page.meta.aiAccess, AiAccess.guarded);
      expect(linesOf(a.box()), ['0', 'PRIVATE', 'more']);
    });

    Device again(NotedPage file) =>
        Device(a.file)
          ..line = PageLine.tryRead(jsonDecode(jsonEncode(a.line.toJson())))!
          ..take(file);

    test('an edit made elsewhere from the older file, of another box or of this one: the header stays whole', () {
      a.save();
      for (final (id, text) in [('c', 'z'), ('b', '0')]) {
        final d = again(older.replaceNode(edited(boxOf(older, id), [text, 'there'], rev: 'n', at: 9 * minute)));
        expect(headOf(d.page), headOf(a.page), reason: id);
        expect(texts(d.page, id).expand((x) => x), contains('there'), reason: id);
        expect(texts(d.page).expand((x) => x), contains('PRIVATE'), reason: id);
      }
    });

    test('another title there, with the access of before: the title is taken, the looser access is not', () {
      a.save();
      final edit = older.replaceNode(edited(boxOf(older, 'c'), ['z', 'there'], rev: 'n', at: 9 * minute));
      final d = again(edit.withMeta(edit.meta.withTitle('Theirs')));
      expect((d.page.meta.title, d.page.meta.aiAccess), ('Theirs', AiAccess.guarded));
      // An access this page never had is one chosen there.
      final chosen = again(edit.withMeta(edit.meta.withAiAccess(AiAccess.privileged)));
      expect(chosen.page.meta.aiAccess, AiAccess.privileged);
    });

    test('set back to the stricter access there, beside an older box: the stricter one', () {
      a.save();
      for (final AiAccess now in [AiAccess.open, AiAccess.privileged]) {
        final file = a.file;
        final d = Device(file)..line = PageLine.tryRead(jsonDecode(jsonEncode(a.line.toJson())))!;
        d.page = d.page.withMeta(d.page.meta.withTitle('Loose').withAiAccess(now));
        d.save();
        final there = older.withMeta(file.meta);
        d.take(there);
        expect((d.page.meta.title, d.page.meta.aiAccess), ('Loose', AiAccess.guarded));
        expect(linesOf(d.box()), ['0', 'PRIVATE']);
      }
    });

    test('no box goes back with it: as mergePage does it', () {
      a.save();
      final onlyHeader = headed(a.file, 'Old', AiAccess.open, '{ "a": 1.0 }');
      final news = onlyHeader.replaceNode(edited(boxOf(a.file, 'c'), ['z', 'there'], rev: 'n', at: 9 * minute));
      for (final file in [onlyHeader, news]) {
        final d = again(file);
        expect((d.page.meta.title, d.page.meta.aiAccess), ('Old', AiAccess.open));
      }
    });
  });

  group('a box that another program edited, its revision left as it was', () {
    final first = pageOf([para(['0'], rev: 'r0', at: 0), para(['z'], id: 'c', rev: 'c0', at: 0)]);
    late Device a;
    late NotedPage edit;
    setUp(() {
      a = Device(first)..save();
      a.saved('1');
      edit = a.file.replaceNode(unstamped(a.box(), ['0', '1', 'outside']));
    });

    test('the text here is still that version: taken, and a file with the text before is older', () {
      final before = a.file;
      final m = a.take(edit);
      expect(m.conflictedIds, isEmpty);
      expect(texts(a.page), [
        ['0', '1', 'outside'],
      ]);
      expect((a.box().rev == 'A0', a.box().baseRev), (false, 'A0'));
      expect(m.differs, isTrue, reason: 'the revision is written');
      a.save();
      final kept = (a.line.toJson()!['boxes']! as Map)['b'] as Map;
      expect([for (final x in kept['past'] as List) if ((x as Map)['node'] case final String n) linesOf(boxOf(pageOf([readNode(RawJson.parse(n), fallbackId: 'b')])))],
          contains(equals(['0', '1'])), reason: 'the text before can be had back');
      for (final older in [before, edit, first]) {
        a.take(older);
        expect(texts(a.page).first, ['0', '1', 'outside']);
        a.save();
      }
    });

    test('the same version on every device', () {
      final b = Device(first, name: 'B')..save();
      b.take(a.file);
      b.save();
      b.take(edit);
      a.take(edit);
      expect(writePage(b.page), writePage(a.page));
    });

    test('typed on here, saved or not: both are kept', () {
      for (final saved in [true, false]) {
        final d = Device(first)..save();
        d.take(a.file);
        d.save();
        d.put(edited(d.box(), ['0', '1', 'here'], rev: 'h', at: 9 * minute));
        if (saved) d.save();
        d.take(edit);
        expect(texts(d.page), unorderedEquals([
          ['0', '1', 'here'],
          ['0', '1', 'outside'],
        ]), reason: 'saved $saved');
      }
    });

    test('no codec merges it, once it has a revision neither: that sees the data alone', () {
      final base = para(['0'], type: 'x.para', rev: 'r0', at: 0);
      final d = Device(pageOf([base]))..save();
      d.type('here');
      d.save();
      d.take(pageOf([unstamped(base, ['0', 'outside'])]));
      expect(texts(d.page), [
        ['0', 'here'],
        ['0', 'outside'],
      ]);
    });

    test('one device saw the edit first and the other the text before: it ends, with both kept', () {
      final b = Device(first, name: 'B')..save();
      final before = a.file;
      a.take(edit);
      a.save();
      b.take(edit);
      b.save();
      b.take(before);
      b.save();
      for (var i = 0; i < 6 && writePage(a.file) != writePage(b.file); i++) {
        a.take(b.file);
        a.save();
        b.take(a.file);
        b.save();
      }
      expect(writePage(a.file), writePage(b.file));
      expect(texts(a.page), unorderedEquals([
        ['0', '1'],
        ['0', '1', 'outside'],
      ]));
    });

    test('its file again, once the edit is recorded here: the header stays too', () {
      a.type('here');
      a.save();
      a.take(edit);
      expect(a.box().conflicts, hasLength(1));
      a.page = a.page.withMeta(a.page.meta.withTitle('Newer').withAiAccess(AiAccess.guarded));
      a.save();
      final before = a.page;
      a.take(edit);
      expect(writePage(a.page), writePage(before));
    });

    test('a sealed box: as mergePage does it', () {
      final sealed = a.box().withSeal(BoxSeal(rev: a.box().rev, at: 5, by: 'steward'));
      final d = Device(a.file.replaceNode(sealed))..save();
      final file = d.file.replaceNode(unstamped(sealed, ['0', '1', 'outside']));
      final today = mergePage(d.file, d.page, file, d.codecs, theirsTime: 7).page;
      d.take(file);
      expect(writePage(d.page), writePage(today));
    });

    test('sealed here or there since: as mergePage does it', () {
      BoxRecord seal(BoxRecord b) => b.withSeal(BoxSeal(rev: b.rev, at: 5, by: 'steward'));
      final here = Device(a.file)..line = PageLine.tryRead(jsonDecode(jsonEncode(a.line.toJson())))!;
      here.put(seal(here.box()));
      final there = Device(a.file)..line = PageLine.tryRead(jsonDecode(jsonEncode(a.line.toJson())))!;
      for (final (d, file) in [(here, edit), (there, edit.replaceNode(seal(boxOf(edit))))]) {
        final today = mergePage(d.file, d.page, file, d.codecs, theirsTime: 7).page;
        d.take(file);
        expect(writePage(d.page), writePage(today));
      }
    });
  });

  test('two recorded versions that read alike: settling one leaves the other', () {
    // Recorded here under r1 and shown under r2, when someone chose a third.
    final third = para(['u'], rev: 'u', at: 3 * minute);
    final live = para(['t'], rev: 'r2', at: 2 * minute)
        .withConflict(BoxConflict.other(node: para(['t'], rev: 'r1', at: minute).toRaw(), at: 3))
        .withConflict(BoxConflict.other(node: third.toRaw(), at: 4));
    final a = Device(pageOf([third, para(['z'], id: 'c', rev: 'c0', at: 0)]))..save();
    a.put(live.withoutConflicts());
    a.save();
    a.put(live);
    a.save();
    a.take(pageOf([third, para(['z', 'new'], id: 'c', rev: 'c1', at: 4 * minute)]));
    final revs = [for (final c in a.box().conflicts) (readNode(c.node!, fallbackId: 'b') as BoxRecord).rev];
    expect(revs, unorderedEquals(['r1', 'r2']));
    a.page = keepMine(a.page, 'b', conflict: a.box().conflicts.first);
    expect(texts(a.page), [
      ['u'],
      ['t'],
    ]);
  });

  test('a merge of the same two revisions, one with text by another program there: both are kept', () {
    final v0 = para(['0'], type: 'x.para', rev: 'v0', at: 0);
    final r3 = edited(v0, ['0', '2'], rev: 'r3', at: minute), r7 = edited(v0, ['0', '6'], rev: 'r7', at: 2 * minute);
    final b = Device(pageOf([v0]), name: 'B')..save();
    b.take(pageOf([r3]));
    b.save();
    b.take(pageOf([r7]));
    b.save();
    // The other device never had r3, so it can't tell that this isn't its text.
    final a = Device(pageOf([v0]))..save();
    a.take(pageOf([r7]));
    a.save();
    // The one with the higher revision gives way: some of these do, some don't.
    for (final extra in [for (var i = 10; i < 30; i++) '$i']) {
      final d = Device(a.file)..line = PageLine.tryRead(jsonDecode(jsonEncode(a.line.toJson())))!;
      d.take(pageOf([unstamped(r3, ['0', '2', extra])]));
      d.save();
      final mine = Device(b.file, name: 'B')..line = PageLine.tryRead(jsonDecode(jsonEncode(b.line.toJson())))!;
      mine.take(d.file);
      expect(texts(mine.page).expand((x) => x), contains(extra));
    }
  });

  group('the text shown here arrives under another revision', () {
    late Device a;
    late BoxRecord older;
    setUp(() {
      older = para(['new'], rev: 'n');
      a = Device(pageOf([older]))..save();
      a.put(edited(older, ['later'], rev: 'l'));
      a.save();
      final later = a.box().toRaw();
      a.put(edited(older, ['kept'], rev: 'k1').withConflict(BoxConflict.other(node: later, at: 1)));
      a.save();
    });

    test('not made from the version here: what is recorded here stays, on both devices', () {
      final file = pageOf([edited(older, ['kept'], rev: 'k2')]);
      final b = Device(file, name: 'B')..save();
      a.take(file);
      expect(texts(a.page), [
        ['kept'],
        ['later'],
      ]);
      a.save();
      b.take(a.file);
      expect(writePage(b.page), writePage(a.file));
    });

    test('the same text made from the newest one, over an older file: taken, and it ends', () {
      final v0 = para(['0'], rev: 'v0');
      final b = Device(pageOf([v0]), name: 'B')..save();
      final r3 = v0.withLayoutChange(v0.rawLayout, newRev: 'r3'), r6 = r3.withLayoutChange(r3.rawLayout, newRev: 'r6');
      b.put(r3);
      b.save();
      b.take(pageOf([v0]));
      expect(b.box().rev, 'r3', reason: 'control');
      b.take(pageOf([r6]));
      expect(b.box().rev, 'r6');
    });

    test('made from it, which has another version recorded only here: that stays', () {
      final file = a.file.replaceNode(a.box().withoutConflicts());
      final d = Device(file)..line = PageLine.tryRead(jsonDecode(jsonEncode(a.line.toJson())))!;
      d.page = a.page;
      d.take(file.replaceNode(d.box().withoutConflicts().withLayoutChange(null, newRev: 'next')));
      expect(d.box().rev, 'next');
      expect(texts(d.page), [
        ['kept'],
        ['later'],
      ]);
    });

    test('made from it, or from one not known here: settled there', () {
      final once = keepMine(a.file, 'b'), chosen = boxOf(once);
      final twice = once.replaceNode(edited(chosen, ['kept'], rev: 'again'));
      // The other version chosen first, then this one, which is one from before.
      a.save();
      final before = a.file.replaceNode(edited(older, ['new'], rev: 'n2').withConflicts(a.box().conflicts));
      final back = pageOf([edited(older, ['new'], rev: 'n3')]);
      for (final (from, file) in [(a.file, once), (a.file, twice), (before, back)]) {
        final d = Device(a.file)..line = PageLine.tryRead(jsonDecode(jsonEncode(a.line.toJson())))!;
        d.page = from;
        d.save();
        d.take(file);
        expect(d.box().conflicts, isEmpty);
      }
    });
  });

  test('a choice made from the newest version here: taken, whatever else had an earlier revision', () {
    final old = para(['0'], rev: 'r0', at: 0);
    final a = Device(pageOf([old]))..save();
    a.saved('1');
    // Another program gave r0 other text, recorded here and settled.
    a.put(a.box().withConflict(BoxConflict.other(node: unstamped(old, ['x']).toRaw(), at: 1)));
    a.save();
    a.page = keepMine(a.page, 'b');
    a.save();
    a.put(a.box().withConflict(BoxConflict.other(node: old.toRaw(), at: 2)));
    a.save();
    expect(a.take(keepOther(a.page, 'b')).conflictedIds, isEmpty);
    expect(texts(a.page), [
      ['0'],
    ]);
  });

  group('after two lines met', () {
    late Device a, b;
    late NotedPage start;
    void meet(String type) {
      start = pageOf([para(['0'], type: type, rev: 'r0', at: 0)]);
      a = Device(start)..save();
      b = Device(start, name: 'B')..save();
      b.put(edited(b.box(), ['0', 'b1'], rev: 'b1', at: 2 * minute));
      b.save();
      b.put(edited(b.box(), ['0', 'b1', 'b2'], rev: 'b2', at: 5 * minute));
      b.save();
    }

    test('this device\'s own older file brings nothing', () {
      for (final type in ['x.none', 'x.para']) {
        meet(type);
        final a1 = a.saved('a1');
        a.put(edited(a.box(), ['0', 'a1', 'mine'], rev: 'a2', at: 10 * minute));
        a.save();
        a.take(b.file);
        a.save();
        expect(texts(a.page).expand((x) => x), containsAll(['b2', 'mine']), reason: 'control');
        for (final older in [start, a1]) {
          a.line = PageLine.tryRead(jsonDecode(jsonEncode(a.line.toJson())))!;
          a.take(older);
          a.save();
          expect(texts(a.page).first, contains('b2'), reason: type);
          expect(texts(a.page).expand((x) => x), contains('mine'), reason: type);
        }
        b.take(a.file);
        expect(texts(b.page).first, contains('b2'), reason: type);
      }
    });

    test('encrypted here: its own file again leaves the text shown and the one recorded', () {
      meet('x.none');
      a.put(edited(a.box(), ['CIPHER'], rev: 'k1', at: 10 * minute, type: 'noted.encrypted'));
      final own = a.save();
      a.take(b.file);
      a.save();
      a.take(own);
      expect(texts(a.page), unorderedEquals([
        ['0', 'b1', 'b2'],
        ['CIPHER'],
      ]));
    });
  });

  test('recorded here, and live there all along: nobody chose it, both stay', () {
    final start = pageOf([para(['0'], rev: 'r0', at: 0), para(['z'], id: 'z', rev: 'z0', at: 0)]);
    final a = Device(start)..save(), b = Device(start, name: 'B')..save();
    b.saved('t4');
    b.saved('t8');
    a
      ..put(edited(a.box(), ['0', 't2'], rev: 'a1', at: minute))
      ..take(b.file)
      ..save();
    expect(texts(a.page).first, ['0', 't2'], reason: 'control');
    a.take(b.saved('z1', id: 'z'));
    expect(texts(a.page), [
      ['0', 't2'],
      ['0', 't4', 't8'],
    ]);
    expect(linesOf(a.box('z')), ['z', 'z1']);
    b.take(a.save());
    b.save();
    expect(writePage(b.file), writePage(a.file));
  });

  test('recorded here, and live there with a record that is new here: that one stays too', () {
    final start = pageOf([para(['0'], rev: 'r0', at: 0)]);
    final a = Device(start)..save(), b = Device(start, name: 'B')..save();
    b.saved('t4');
    b.saved('t8');
    a
      ..put(edited(a.box(), ['0', 't2'], rev: 'a1', at: minute))
      ..take(b.file)
      ..save();
    b.put(b.box().withConflict(BoxConflict.other(node: para(['c'], rev: 'c1').toRaw(), at: 5)));
    a.take(b.save());
    expect(texts(a.page), [
      ['0', 't2'],
      ['0', 't4', 't8'],
      ['c'],
    ]);
  });

  test('a box deleted here that comes back: a file with the text of before the deletion is an old one', () {
    final start = pageOf([para(['0'], rev: 'r0', at: 0), para(['z'], id: 'z', rev: 'z0', at: 0)]);
    final a = Device(start)..save(), d = Device(start, name: 'D')..save();
    a.saved('t2');
    a.saved('t4');
    final own = d.saved('t6');
    d.page = d.page.removeNode('b');
    d
      ..save()
      ..take(a.file)
      ..save();
    expect(texts(d.page), [
      ['0', 't2', 't4'],
    ], reason: 'control');
    d.take(own);
    expect(texts(d.page), [
      ['0', 't2', 't4'],
      ['0', 't6'],
    ]);
  });

  test('a box deleted by a device that is behind on another box: it goes', () {
    final start = pageOf([para(['0'], rev: 'r0', at: 0), para(['z'], id: 'z', rev: 'z0', at: 0)]);
    final a = Device(start)..save(), b = Device(start, name: 'B')..save();
    b.take(a.saved('1'));
    b.save();
    a.saved('z1', id: 'z');
    b.page = b.page.removeNode('b');
    a.take(b.save());
    expect(a.page.node('b'), isNull);
    expect(linesOf(boxOf(a.page, 'z')), ['z', 'z1']);
  });

  group('choices made without knowing of each other, or of all here', () {
    test('an earlier text chosen again by someone who had more than is known here: taken', () {
      final p0 = pageOf([para(['0'], rev: 'r0', at: 0)]);
      BoxRecord chosen(int at) {
        final text = para(['0'], rev: '', at: at);
        return text.withLayoutRestored(null, rev: rules.mergedRev('u', 'A0', rules.contentHash(text)), baseRev: 'A0');
      }

      for (final (at, taken) in [(2 * minute, true), (minute, false)]) {
        final a = Device(p0)..save();
        a.saved('1');
        a.saved('2');
        a.take(pageOf([chosen(at)]));
        expect(texts(a.page), [
          if (!taken) ['0', '1', '2'],
          ['0'],
        ], reason: 'at $at');
      }
    });

    test('the opposite choice: no merge of the same two, so it is taken as before', () {
      final x = para(['x'], rev: 'x', at: 1), y = para(['y'], rev: 'y', at: 2);
      final page = pageOf([x.withConflict(BoxConflict.other(node: y.toRaw(), at: 3))]);
      for (final (mine, theirs, text) in [(keepMine, keepOther, 'y'), (keepOther, keepMine, 'x')]) {
        final a = Device(page)..save();
        a.page = mine(a.page, 'b');
        a.save();
        a.take(theirs(page, 'b'));
        expect(texts(a.page), [
          [text],
        ]);
      }
    });
  });

  group('what a save and a merge hash', () {
    // 100 boxes of about 10 kB; the first is typed in.
    final text = 'lorem ipsum ' * 800;
    final first = pageOf([for (var i = 0; i < 100; i++) para([text, '$i'], id: 'b$i', rev: 'r$i', at: 0)]);
    late Device a;
    late NotedPage was, next;
    int hashed(void Function() f) {
      final before = rules.hashedLength;
      f();
      return rules.hashedLength - before;
    }

    // What one box takes: its text is in the data and in the saved text.
    final box = boxOf(first, 'b0').toRaw().text.length;
    final small = box ~/ 4;
    setUp(() {
      a = Device(first);
      a.line.saved(first, first, at: 1);
      was = a.page;
      a.type('typed', id: 'b0');
      next = a.page;
    });

    test('a save: the boxes that changed, once each', () {
      expect(hashed(() => a.line.saved(was, next, at: 2)), inInclusiveRange(box ~/ 2, box + small));
      expect(hashed(() => a.line.saved(next, next, at: 3)), lessThan(small));
    });

    test('a save of pages read anew: the boxes that changed, once each', () {
      expect(hashed(() => a.line.saved(reread(was), reread(next), at: 2)), lessThan(box + small));
      a.type('more', id: 'b0');
      expect(hashed(() => a.line.wrote(reread(next), reread(a.page), at: 3)), lessThan(2 * box + small));
    });

    test('a file with one older box: that box once, and nothing again when it is taken', () {
      a.line.saved(was, next, at: 2);
      final file = reread(first);
      late LineMerge m;
      expect(hashed(() => m = a.line.merge(next, next, file, a.codecs, theirsTime: 7)), lessThan(box + small));
      expect(linesOf(boxOf(m.page, 'b0')), contains('typed'), reason: 'control');
      // The box with the older one recorded in it.
      expect(hashed(() => a.line.took(m, at: 9)), lessThan(3 * box + small));
    });

    test('a file with every box older: the file once', () {
      final all = pageOf([for (final n in first.nodes) edited(n as BoxRecord, ['new'], rev: '${n.rev}n', at: 5)]);
      a.line = PageLine()
        ..saved(first, first, at: 1)
        ..saved(first, all, at: 2);
      expect(hashed(() => a.line.merge(all, all, reread(first), a.codecs, theirsTime: 7)), lessThan(100 * box + 40 * small));
    });

    test('an unknown version of a box with a long line: a few of its versions', () {
      var p = pageOf([para(['0'], rev: 'v0', at: 0)]);
      final line = PageLine()..saved(p, p, at: 0);
      for (var i = 1; i <= 500; i++) {
        final n = p.replaceNode(edited(boxOf(p), ['$i'], rev: 'v$i', at: i));
        line.saved(p, n, at: i);
        p = n;
      }
      final file = pageOf([edited(edited(boxOf(p), ['u'], rev: 'u', at: 600), ['w'], rev: 'w', at: 700)]);
      late LineMerge m;
      expect(hashed(() => m = line.merge(p, p, file, a.codecs, theirsTime: 7)), lessThan(6000));
      expect(hashed(() => line.took(m, at: 701)), lessThan(6000));
    });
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

    test('content that arrives is no save: beside a version from elsewhere those before it stay known', () {
      final v1 = a.saved('1');
      a.take(reread(v1.replaceNode(para(['u'], rev: 'u'))));
      expect((knows(boxOf(v0)), knows(boxOf(v1))), (true, false), reason: 'no order is known of the newest and that one');
      a.take(v0);
      expect(texts(a.page).first, ['u']);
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
