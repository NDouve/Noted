// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Two devices erase from one drawing, and their pages merge as sync merges
// them: a local Undo gives back what only this device erased, and never takes back
// what the other one erased.

import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_drawing/noted_box_drawing.dart';
import 'package:noted_box_drawing/src/merge_notes.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

const _codec = DrawingCodec();

class _Ctx implements ToolContext {
  _Ctx(this.controller);
  @override
  final CanvasController controller;
  @override
  double get scale => 1;
  @override
  Brightness get brightness => Brightness.light;
  @override
  NotedColors get colors => NotedColors.light;
  @override
  void repaintOverlay() {}
}

ToolPointer _at(double y) => ToolPointer(position: Offset(200, y), kind: PointerDeviceKind.mouse, time: Duration.zero);

Stroke _line(String id, double y) =>
    Stroke(id: id, points: Float64List.fromList([10, y, 0.5, 0, 190, y, 0.5, 10]));

/// One device with the page open.
class _Device {
  _Device(NotedPage page) {
    c = CanvasController(page, ModuleRegistry()..register(drawing))..onHistoryRefused = refused.add;
  }

  final drawing = DrawingModule();
  final refused = <bool>[];
  late final CanvasController c;

  DrawingData get data => _codec.decode((c.page.node('a')! as BoxRecord).data!.decode(), 1);
  Set<String> get ink => {for (final s in data.strokes) s.id};

  /// Drags the eraser down x = 200 through every y of [path]; [during] runs after
  /// the point with its index.
  void erase(List<double> path, {Map<int, void Function()> during = const {}}) {
    c.beginToolMark();
    final s = drawing.eraser.start(_Ctx(c), _at(path.first))!;
    c.beginToolSession();
    for (final (i, y) in path.indexed) {
      if (i > 0) s.update(_at(y));
      during[i]?.call();
    }
    s.end();
    c.endToolSession();
  }

  void add(Stroke s) => c.editBox(
    'a',
    data.copyWith(strokes: [...data.strokes, s]),
    undo: StrokeEdit(remove: {s.id}),
  );

  /// Takes in [theirs], both having started from [base].
  void merge(NotedPage base, NotedPage theirs, {Set<String> conflicts = const {}}) {
    final r = mergePage(base, c.page, theirs, CodecRegistry()..register(_codec), theirsTime: 5);
    expect(r.conflictedIds, conflicts);
    c.applyExternal(r.page);
  }
}

void main() {
  late NotedPage base;
  late _Device here, there;

  // One drawing at y 100 with S at 120, T at 150, U at 180 and a stroke that
  // nothing erases at 290.
  setUp(() {
    final box = createBox(_codec, const Bounds(100, 100, 200, 200)).withId('a');
    base = NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(
      commitBox(box, _codec, DrawingData(strokes: [_line('S', 20), _line('T', 50), _line('U', 80), _line('rest', 190)])),
    );
    here = _Device(base);
    there = _Device(base);
  });

  /// Undo says "Not undone" and changes nothing, and there is no Redo of it.
  void refuses() {
    final before = here.c.page;
    here.c.undo();
    expect(here.refused, [false]);
    expect(identical(here.c.page, before), isTrue);
    expect(here.c.canRedo, isFalse);
  }

  group('both erase S, and theirs merges during the drag:', () {
    test('with a stroke they added', () {
      there
        ..erase([110, 130])
        ..add(_line('m', 140));
      here.erase([110, 130, 131], during: {1: () => here.merge(base, there.c.page)});
      refuses();
      expect(here.c.canUndo, isFalse);
      here.c.redo();
      expect(here.ink, {'T', 'U', 'rest', 'm'});
      expect(here.data.erased, {'S'});
      // So the other device doesn't get it back either.
      there.merge(base, here.c.page);
      expect(there.ink, {'T', 'U', 'rest', 'm'});
    });

    test('with nothing else in it', () {
      there.erase([110, 130]);
      here.erase([110, 130, 131], during: {1: () => here.merge(base, there.c.page)});
      refuses();
      expect(here.ink, {'T', 'U', 'rest'});
      expect(here.data.erased, {'S'});
    });

    test('of several strokes, those they did not erase come back', () {
      there
        ..erase([110, 130])
        ..add(_line('m', 140));
      // S and T before the merge, U after.
      here.erase([110, 165, 195], during: {1: () => here.merge(base, there.c.page)});
      expect(here.ink, {'rest', 'm'});
      refuses();
      for (var again = 0; again < 2; again++) {
        here.c.undo();
        expect(here.ink, {'T', 'U', 'rest', 'm'});
        expect(here.data.erased, {'S'});
        expect(here.c.canUndo, isFalse);
        here.c.redo();
        expect(here.ink, {'rest', 'm'});
        expect(here.data.erased, {'S', 'T', 'U'});
      }
      expect(here.refused, [false]);
    });

    test('another box of the drag comes back on the next press', () {
      final b = createBox(_codec, const Bounds(100, 400, 200, 100)).withId('b');
      base = base.insertNode(commitBox(b, _codec, DrawingData(strokes: [_line('b', 20)])));
      here = _Device(base);
      there = _Device(base)..erase([110, 130]);
      here.erase([110, 130, 230, 430], during: {1: () => here.merge(base, there.c.page)});
      // U and T went after the merge, and so did b, which is deleted.
      expect(here.c.page.node('b'), isNull);
      refuses();
      here.c.undo();
      expect(here.c.page.node('b')!.toRaw(), base.node('b')!.toRaw());
      expect(here.ink, {'T', 'U', 'rest'});
      expect(here.c.canUndo, isFalse);
    });

    test('while the type is disallowed', () {
      there.erase([110, 130]);
      here.erase([110, 130, 131], during: {
        1: () {
          here.c.disallowedTypes = {_codec.typeId};
          here.merge(base, there.c.page);
        },
      });
      here.c.disallowedTypes = const {};
      refuses();
      expect(here.ink, {'T', 'U', 'rest'});
    });
  });

  group('both erase S, and theirs merges after the drag, before Undo:', () {
    for (final added in [true, false]) {
      test(added ? 'with a stroke they added' : 'with nothing else in it', () {
        there.erase([110, 130]);
        if (added) there.add(_line('m', 140));
        here.erase([110, 130]);
        here.merge(base, there.c.page);
        refuses();
        expect(here.ink, {'T', 'U', 'rest', if (added) 'm'});
        expect(here.data.erased, {'S'});
      });
    }

    test('undone already, Redo is refused', () {
      here.erase([110, 130]);
      here.c.undo();
      there.erase([110, 130]);
      here.merge(base, there.c.page);
      here.c.redo();
      expect(here.refused, [true]);
      expect(here.ink, {'T', 'U', 'rest'});
    });
  });

  group('the other device erases S and undoes it:', () {
    setUp(() => there.erase([110, 130]));

    test('only that: its drawing is as it was, and S was erased here only', () {
      there.c.undo();
      here.erase([110, 130, 131], during: {1: () => here.merge(base, there.c.page)});
      expect(here.ink, {'T', 'U', 'rest'});
      here.c.undo();
      expect(here.refused, isEmpty);
      expect(here.ink, {'S', 'T', 'U', 'rest'});
      here.c.redo();
      expect(here.ink, {'T', 'U', 'rest'});
    });

    test('and adds a stroke: S was erased here only, and comes back beside it', () {
      there.c.undo();
      there.add(_line('m', 140));
      here.erase([110, 130, 131], during: {1: () => here.merge(base, there.c.page)});
      here.c.undo();
      expect(here.refused, isEmpty);
      expect(here.ink, {'S', 'T', 'U', 'rest', 'm'});
      expect(here.data.erased, isEmpty);
    });

    test('and both arrive during the drag, with more erased here: what they have last counts', () {
      final theirs = there.c.page;
      here.erase([110, 130, 165, 166], during: {
        1: () => here.merge(base, there.c.page),
        2: () {
          there.c.undo();
          here.merge(theirs, there.c.page);
        },
      });
      expect(here.ink, {'U', 'rest'});
      here.c.undo();
      expect(here.refused, isEmpty);
      expect(here.ink, {'S', 'T', 'U', 'rest'});
    });

    test('and both arrive during the drag, one after the other: S is there, and nothing to undo', () {
      final theirs = there.c.page;
      here.erase([110, 130, 131], during: {
        1: () => here.merge(base, there.c.page),
        2: () {
          there.c.undo();
          here.merge(theirs, there.c.page);
        },
      });
      expect(here.ink, {'S', 'T', 'U', 'rest'});
      expect(here.c.canUndo, isFalse);
    });
  });

  group('only this device erases S:', () {
    void givesBack(Set<String> ink) {
      here.c.undo();
      expect(here.refused, isEmpty);
      expect(here.ink, ink);
      expect(here.c.canUndo, isFalse);
    }

    test('they add a stroke during the drag', () {
      there.add(_line('m', 140));
      here.erase([110, 130, 131], during: {1: () => here.merge(base, there.c.page)});
      givesBack({'S', 'T', 'U', 'rest', 'm'});
      there.merge(base, here.c.page);
      expect(there.ink, {'S', 'T', 'U', 'rest', 'm'});
    });

    test('they add one, and erase S before the second merge: refused', () {
      there.add(_line('m', 140));
      late NotedPage first;
      here.erase([110, 130, 131, 132], during: {
        1: () => here.merge(base, first = there.c.page),
        2: () {
          there.erase([110, 130]);
          here.merge(first, there.c.page);
        },
      });
      refuses();
      expect(here.ink, {'T', 'U', 'rest', 'm'});
    });

    for (final last in ['erased', 'undone']) {
      test('two merges between two moves of the pointer, S $last there in the second', () {
        there.add(_line('m', 140));
        if (last == 'undone') there.erase([110, 130]);
        final first = there.c.page;
        last == 'undone' ? there.c.undo() : there.erase([110, 130]);
        there.add(_line('n', 110));
        // U goes here too, so that each merge is the codec's.
        here.erase([195, 175, 140, 110, 109], during: {
          3: () => here
            ..merge(base, first)
            ..merge(first, there.c.page),
        });
        if (last == 'erased') {
          refuses();
          here.c.undo();
          return expect(here.ink, {'T', 'U', 'rest', 'm', 'n'});
        }
        givesBack({'S', 'T', 'U', 'rest', 'm', 'n'});
      });
    }

    test('S drawn here after the base, which they never had', () {
      here.add(_line('mine', 110));
      there.add(_line('m', 190));
      here.erase([205, 210, 211], during: {1: () => here.merge(base, there.c.page)});
      expect(here.ink, {'S', 'T', 'U', 'rest', 'm'});
      here.c.undo();
      expect(here.refused, isEmpty);
      expect(here.ink, {'S', 'T', 'U', 'rest', 'm', 'mine'});
    });

    test('the same, with two merges between two moves of the pointer', () {
      here.add(_line('mine', 110));
      there.add(_line('m', 190));
      final first = there.c.page;
      there.add(_line('n', 150));
      here.erase([205, 210, 211], during: {
        1: () => here
          ..merge(base, first)
          ..merge(first, there.c.page),
      });
      here.c.undo();
      expect(here.refused, isEmpty);
      expect(here.ink, {'S', 'T', 'U', 'rest', 'm', 'n', 'mine'});
    });

    test('saved during the drag, and they draw on what was saved: the page takes theirs whole', () {
      here.erase([110, 130, 131], during: {
        1: () {
          final saved = here.c.page;
          there = _Device(saved)..add(_line('m', 140));
          here.merge(saved, there.c.page);
        },
      });
      givesBack({'S', 'T', 'U', 'rest', 'm'});
    });

    test('a merge without a base records theirs beside it', () {
      there.add(_line('m', 140));
      here.erase([110, 130, 131], during: {
        1: () => here.merge(NotedPage.create(base.meta), there.c.page, conflicts: {'a'}),
      });
      givesBack({'S', 'T', 'U', 'rest'});
      expect((here.c.page.node('a')! as BoxRecord).conflicts, hasLength(1));
    });

    test('a merge that was worked out and not applied says nothing', () {
      there.erase([110, 130]);
      here.erase([110, 130, 131], during: {
        1: () {
          mergePage(base, here.c.page, there.c.page, CodecRegistry()..register(_codec), theirsTime: 5);
          final m = _Device(base)..add(_line('m', 140));
          here.merge(base, m.c.page);
        },
      });
      givesBack({'S', 'T', 'U', 'rest', 'm'});
    });
  });

  group('saved during the drag, and theirs is not made from that:', () {
    test('taken whole without S: it may be erased there, so Undo is refused', () {
      there
        ..erase([110, 130])
        ..add(_line('m', 140));
      here.erase([110, 130, 131], during: {1: () => here.merge(here.c.page, there.c.page)});
      refuses();
      expect(here.ink, {'T', 'U', 'rest', 'm'});
    });

    test('merged without S: only S is refused', () {
      there
        ..erase([110, 130])
        ..add(_line('m', 140));
      late NotedPage saved;
      here.erase([110, 130, 165, 166], during: {
        1: () => saved = here.c.page,
        2: () => here.merge(saved, there.c.page),
      });
      refuses();
      here.c.undo();
      expect(here.ink, {'T', 'U', 'rest', 'm'});
      expect(here.data.erased, {'S'});
    });
  });

  group('the same strokes as here are no proof that nothing came in:', () {
    test('saved during the drag, and theirs erased S only, not made from that', () {
      there.erase([110, 130]);
      here.erase([110, 130, 131], during: {1: () => here.merge(here.c.page, there.c.page)});
      refuses();
      expect(here.ink, {'T', 'U', 'rest'});
    });

    for (final seen in [true, false]) {
      test('after a merge that had S still${seen ? '' : ', both between two moves of the pointer'}', () {
        there.add(_line('m', 140));
        void second() {
          // Saved here; then their own erase of S, made without that.
          there.erase([110, 130]);
          here.merge(here.c.page, there.c.page);
        }

        here.erase([110, 130, 131, 132], during: {
          1: () {
            here.merge(base, there.c.page);
            if (!seen) second();
          },
          if (seen) 2: second,
        });
        refuses();
        expect(here.ink, {'T', 'U', 'rest', 'm'});
      });
    }

    test('only its layout changed there: S comes back', () {
      final box = base.node('a')! as BoxRecord;
      final theirs = base.replaceNode(box.withLayoutChange(RawJson.encode({'pinned': true}), newRev: newId()));
      late String? was;
      here.erase([110, 130, 131], during: {
        1: () {
          was = (here.c.page.node('a')! as BoxRecord).rev;
          here.merge(base, theirs);
          expect((here.c.page.node('a')! as BoxRecord).rev, isNot(was));
        },
      });
      here.c.undo();
      expect(here.refused, isEmpty);
      expect(here.ink, {'S', 'T', 'U', 'rest'});
    });
  });

  group('a merge that is not applied, with the same strokes and S still in theirs, hides no erase:', () {
    // A version with S that differs from the base in the colour of a stroke only.
    NotedPage stale(NotedPage page) => page.replaceNode(
      commitBox(page.node('a')! as BoxRecord, _codec, DrawingData(strokes: [
        for (final s in _codec.decode((page.node('a')! as BoxRecord).data!.decode(), 1).strokes)
          if (s.id == 'rest') Stroke(id: 'rest', points: s.points, color: 0xFF123456) else s,
      ])),
    );
    void workOut(NotedPage base, NotedPage mine, NotedPage theirs) {
      final r = mergePage(base, mine, theirs, CodecRegistry()..register(_codec), theirsTime: 5);
      expect(r.conflictedIds, isEmpty);
    }

    setUp(() => there.erase([110, 130]));

    test('an older version of theirs, after the merge', () {
      here.erase([110, 130, 131], during: {
        1: () {
          here.merge(base, there.c.page);
          workOut(base, here.c.page, stale(base));
        },
      });
      refuses();
      expect(here.ink, {'T', 'U', 'rest'});
    });

    test('an older version of theirs, before the merge is applied', () {
      here.erase([110, 130, 131], during: {
        1: () {
          final mine = here.c.page;
          final r = mergePage(base, mine, there.c.page, CodecRegistry()..register(_codec), theirsTime: 5);
          workOut(base, mine, stale(base));
          here.c.applyExternal(r.page);
        },
      });
      refuses();
      expect(here.ink, {'T', 'U', 'rest'});
    });

    test('the same page copied in another binder', () {
      final copy = _Device(base)..erase([110, 130]);
      here.erase([110, 130, 131], during: {
        1: () {
          here.merge(base, there.c.page);
          workOut(base, copy.c.page, stale(base));
        },
      });
      refuses();
      expect(here.ink, {'T', 'U', 'rest'});
    });

    // The other way round: what such a merge says of S doesn't count either.
    for (final what in ['an older version of this page', 'another page']) {
      test('nor does one of $what refuse S, erased here only', () {
        here.erase([110, 130, 131], during: {
          1: () {
            if (what == 'another page') {
              workOut(base, stale(base), there.c.page);
            } else {
              workOut(base, here.c.page, stale(there.c.page));
              final box = here.c.page.node('a')! as BoxRecord;
              final pinned = box.withLayoutChange(RawJson.encode({'pinned': true}), newRev: newId());
              here.c.applyExternal(here.c.page.replaceNode(pinned));
            }
            here.merge(base, stale(base));
          },
        });
        here.c.undo();
        expect(here.refused, isEmpty);
        expect(here.ink, {'S', 'T', 'U', 'rest'});
      });
    }
  });

  for (final saved in [false, true]) {
    test('S gone from theirs without its id among the erased${saved ? ', after a save here' : ''}: refused', () {
      there.c.editBox(
        'a',
        there.data.copyWith(strokes: [for (final s in there.data.strokes) if (s.id != 'S') s, _line('m', 140)]),
      );
      var from = base;
      // S before the save, T after it, so that the codec merges.
      here.erase([110, 130, 165, 166], during: {
        1: () => from = saved ? here.c.page : base,
        2: () => here.merge(from, there.c.page),
      });
      refuses();
      here.c.undo();
      expect(here.ink, {'T', 'U', 'rest', 'm'});
      expect(here.data.erased, {'S'});
    });
  }

  test('the merges are noted only while a drag runs', () {
    there.add(_line('m', 140));
    here.erase([110, 130, 131], during: {
      1: () {
        expect(MergeNotes.openCount, 1);
        here.merge(base, there.c.page);
      },
    });
    expect(MergeNotes.openCount, 0);
    final s = here.drawing.eraser.start(_Ctx(here.c), _at(300))!;
    expect(MergeNotes.openCount, 1);
    s.cancel();
    expect(MergeNotes.openCount, 0);
  });

  test('a stroke that came back and is erased again is this drag\'s own', () {
    there.add(_line('m', 140));
    here.erase([110, 130, 131, 110], during: {
      1: () => here.merge(base, there.c.page),
      // Another editor puts S back as it was.
      2: () {
        final box = here.c.page.node('a')! as BoxRecord;
        here.c.applyExternal(
          here.c.page.replaceNode(
            commitBox(box, _codec, here.data.copyWith(strokes: [...here.data.strokes, _line('S', 20)], erased: const {})),
          ),
        );
      },
    });
    expect(here.ink, {'T', 'U', 'rest', 'm'});
    here.c.undo();
    expect(here.refused, isEmpty);
    expect(here.ink, {'S', 'T', 'U', 'rest', 'm'});
  });

  test('they only move the box: S comes back, where they put it', () {
    there.c
      ..beginGesture('a')
      ..updateGesture('a', const Bounds(140, 160, 200, 200))
      ..endGesture('a');
    here.erase([110, 130, 131], during: {1: () => here.merge(base, there.c.page)});
    here.c.undo();
    expect(here.refused, isEmpty);
    expect(here.ink, {'S', 'T', 'U', 'rest'});
    expect(here.c.page.node('a')!.bounds, const Bounds(140, 160, 200, 200));
  });
}
