// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'context_menu_world.dart' show TModule, tbox, tpage;

final class _SetText implements BoxEdit {
  const _SetText(this.before);
  final String before;
  @override
  (Object?, BoxEdit) apply(Object? data) => (before, _SetText(data! as String));
}

// The canvas-level "commit open editors" hook: a module registers a commit
// while it holds a draft; the host calls it before it saves and closes a page.
void main() {
  // removeEditorCommit schedules a post-frame notification.
  TestWidgetsFlutterBinding.ensureInitialized();

  CanvasController make({bool readOnly = false}) => CanvasController(
    NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)),
    ModuleRegistry(),
    readOnly: readOnly,
  );

  test('commitOpenEditors calls every registered commit once', () {
    final c = make();
    addTearDown(c.dispose);
    var a = 0, b = 0;
    void ca() => a++;
    void cb() => b++;
    c.addEditorCommit(ca);
    c.addEditorCommit(ca); // the same one twice is one registration
    c.addEditorCommit(cb);
    c.commitOpenEditors();
    expect((a, b), (1, 1));
    c.removeEditorCommit(ca);
    c.removeEditorCommit(ca); // not registered: no effect
    c.commitOpenEditors();
    expect((a, b), (1, 2));
  });

  test('a commit that throws loses only its own draft', () {
    final c = make();
    addTearDown(c.dispose);
    var after = 0;
    void bad() => throw StateError('draft');
    void good() => after++;
    c.addEditorCommit(bad);
    c.addEditorCommit(good);
    expect(c.commitOpenEditors, returnsNormally);
    expect(after, 1);
  });

  test('a commit registered while they run, as by the note a dialog writes to, runs too', () {
    final c = make();
    addTearDown(c.dispose);
    final ran = <String>[];
    void session() {
      ran.add('session');
      c.removeEditorCommit(session);
    }

    void dialog() {
      ran.add('dialog');
      c.removeEditorCommit(dialog);
      c.addEditorCommit(session, boxId: 'n');
    }

    c.addEditorCommit(dialog, boxId: 'n');
    c.commitOpenEditors();
    expect((ran.join(' '), c.hasOpenEditorCommits), ('dialog session', false));
  });

  test(
    'a commit that unregisters itself or another doesn\'t break the walk',
    () {
      final c = make();
      addTearDown(c.dispose);
      var other = 0;
      void second() => other++;
      void first() {
        c.removeEditorCommit(first);
        c.removeEditorCommit(second);
      }

      c.addEditorCommit(first);
      c.addEditorCommit(second);
      c.commitOpenEditors();
      c.commitOpenEditors();
      expect(
        other,
        1,
        reason: 'the walk is over a copy; the second pass finds none',
      );
    },
  );

  test('a read-only or disposed canvas commits nothing', () {
    final ro = make(readOnly: true);
    addTearDown(ro.dispose);
    var n = 0;
    ro.addEditorCommit(() => n++);
    ro.commitOpenEditors();
    final gone = make()..addEditorCommit(() => n++);
    gone.dispose();
    gone.commitOpenEditors();
    expect(n, 0);
  });

  group('a commit registered with its box', () {
    const type = 'test.text', other = 'test.other';
    late CanvasController c;
    late List<NotedPage> saved;
    String? textOf(String id) => (c.page.node(id) as BoxRecord?)?.data!.decode() as String?;

    /// The boxes `a` and `b`, and `o` of another type, each with a draft open.
    void open({String? Function(String id)? boxId, String Function(String id)? draft, bool drafts = true}) {
      saved = [];
      c = CanvasController(
        tpage([
          tbox('a', type, const Bounds(0, 0, 100, 40), 'alpha'),
          tbox('b', type, const Bounds(0, 100, 100, 40), 'bravo'),
          tbox('o', other, const Bounds(0, 200, 100, 40), 'oscar'),
        ]),
        ModuleRegistry()
          ..register(const TModule(type), isDefault: true)
          ..register(const TModule(other)),
        onChanged: saved.add,
      );
      addTearDown(c.dispose);
      if (!drafts) return;
      for (final id in ['a', 'b', 'o']) {
        c.addEditorCommit(() => c.commit(id, draft == null ? 'draft $id' : draft(id)), boxId: boxId == null ? id : boxId(id));
      }
    }

    test('is made when an outside change deletes the box, and only then: the draft wins', () {
      open();
      c.applyExternal(c.page.removeNode('a').replaceNode(tbox('b', type, const Bounds(0, 100, 100, 40), 'synced')));
      expect((textOf('a'), textOf('b'), textOf('o')), ('draft a', 'synced', 'oscar'));
      expect((c.page.node('a')! as BoxRecord).conflicts.single.deleted, isTrue);
      expect(saved, hasLength(1), reason: 'only the merged page is told');
      expect(c.focusViewId, isNull);
    });

    test('that merges into a box replaced under its editor tells only the merged page too', () {
      open();
      // The box host commits this way when the box changed since its build.
      c.addEditorCommit(() => c.commitMerged(c.page.replaceNode(tbox('b', type, const Bounds(0, 100, 100, 40), 'merged b'))), boxId: 'b');
      c.applyExternal(c.page.removeNode('b'));
      expect(c.page.node('b'), isNotNull);
      expect(saved, hasLength(1), reason: 'the page in between is not told');
    });

    test('two boxes deleted at once are both kept', () {
      open();
      c.applyExternal(c.page.removeNode('a').removeNode('o'), save: false);
      expect((textOf('a'), textOf('o')), ('draft a', 'draft o'));
    });

    group('is made when an outside change shuts the box to its editor:', () {
      BoxRecord box(String id) => c.page.node(id)! as BoxRecord;
      String? textIn(RawJson? raw) => (readNode(raw!, fallbackId: 'a') as BoxRecord).data!.decode() as String?;

      BoxRecord newer(String id) => BoxRecord.create(
        id: id,
        typeId: type,
        dataVersion: 9,
        bounds: const Bounds(0, 0, 100, 40),
        data: RawJson.encode('from v9'),
        snapshotText: '',
        rev: 'r9',
      );

      test('sealed, it stays as certified with the draft recorded', () {
        open();
        final sealed = box('a').withSeal(BoxSeal(rev: box('a').rev, at: 5, by: 'steward'));
        c.applyExternal(c.page.replaceNode(sealed), save: false);
        expect((box('a').isCertifiedSeal, textOf('a')), (true, 'alpha'));
        expect(textIn(box('a').conflicts.single.node), 'draft a');
        expect((textOf('b'), textOf('o')), ('bravo', 'oscar'), reason: 'their editors go on');
        expect(saved.last.node('a')!.toRaw(), box('a').toRaw(), reason: 'a save is asked for');
      });

      test('at a newer data version, which is recorded as it is', () {
        open();
        final v9 = newer('a');
        c.applyExternal(c.page.replaceNode(v9), save: false);
        expect(textOf('a'), 'draft a');
        expect(box('a').conflicts.single.node, v9.toRaw());
        expect(saved.last.node('a')!.toRaw(), box('a').toRaw());
      });

      test('the box is told when that is a newer version, and what its commit adds beside it is kept', () {
        open();
        final told = <bool>[];
        void beside(String id) {
          told.add(c.isBeingOutdated(id));
          if (told.last) c.insertBox(tbox('n', type, const Bounds(0, 400, 100, 40), 'refused'));
        }

        c.addEditorCommit(() => beside('a'), boxId: 'a');
        c.addEditorCommit(() => beside('b'), boxId: 'b');
        final v9 = newer('a'), sealed = box('b').withSeal(BoxSeal(rev: box('b').rev, at: 5, by: 'steward'));
        c.applyExternal(c.page.replaceNode(v9).replaceNode(sealed), save: false);
        expect(told, [true, false], reason: 'b came sealed');
        expect(c.isBeingOutdated('a'), isFalse);
        expect((textOf('n'), box('a').conflicts.single.node), ('refused', v9.toRaw()));
        expect(saved.last.node('n')!.toRaw(), c.page.node('n')!.toRaw());
      });

      test('while another box is deleted: both drafts are kept', () {
        open();
        final sealed = box('a').withSeal(BoxSeal(rev: box('a').rev, at: 5, by: 'steward'));
        c.applyExternal(c.page.replaceNode(sealed).removeNode('b'), save: false);
        expect((box('a').isCertifiedSeal, textIn(box('a').conflicts.single.node)), (true, 'draft a'));
        expect((textOf('b'), box('b').conflicts.single.deleted), ('draft b', true));
      });

      test('it is no undo step, which could never be undone', () {
        open();
        c.addEditorCommit(() => c.editBox('b', 'typed', undo: _SetText('bravo')), boxId: 'b');
        c.applyExternal(c.page.replaceNode(box('b').withSeal(BoxSeal(rev: box('b').rev, at: 5, by: 'steward'))), save: false);
        expect((textIn(box('b').conflicts.single.node), c.canUndo), ('typed', false));
      });

      test('a draft that changed nothing records nothing', () {
        open(draft: (id) => id == 'a' ? 'alpha' : 'draft $id');
        final sealed = box('a').withSeal(BoxSeal(rev: box('a').rev, at: 5, by: 'steward'));
        c.applyExternal(c.page.replaceNode(sealed), save: false);
        expect((textOf('a'), box('a').hasRecordedConflicts, box('a').isCertifiedSeal), ('alpha', false, true));
        expect(saved, isEmpty);
      });
    });

    test('one that didn\'t say its box lets the box go, as before', () {
      open(boxId: (_) => null);
      c.applyExternal(c.page.removeNode('a'), save: false);
      expect((c.page.node('a'), textOf('b')), (null, 'bravo'));
    });

    test('is made before a page that disallows its type is taken in, and no other type\'s is', () {
      open();
      final before = c.page;
      final theirs = tbox('o', other, const Bounds(0, 200, 100, 40), 'synced');
      c.applyExternal(
        before.withMeta(before.meta.withBoxType(other, false)).replaceNode(theirs),
        save: false,
      );
      expect((textOf('a'), textOf('b'), textOf('o')), ('alpha', 'bravo', 'draft o'));
      expect((c.page.node('o')! as BoxRecord).conflicts.single.node, theirs.toRaw());
      expect(c.page.meta.boxTypeChoice(other), isFalse);
    });

    test('is made before its type is disallowed, and no other type\'s is', () {
      open();
      c.disallowedTypes = {other};
      expect((textOf('a'), textOf('o')), ('alpha', 'draft o'));
    });

    test('is made for the types asked for only', () {
      open();
      c.commitOpenEditorsOf({other});
      expect((textOf('a'), textOf('b'), textOf('o')), ('alpha', 'bravo', 'draft o'));
    });

    test('one that didn\'t say its box is made for the type of the one in Focus view only', () {
      open(boxId: (_) => null);
      c.commitOpenEditorsOf({type, other});
      expect((textOf('a'), textOf('b'), textOf('o')), ('alpha', 'bravo', 'oscar'));
      c.enterFocusView('a');
      expect(c.focusViewId, 'a');
      c.commitOpenEditorsOf({other});
      expect(textOf('o'), 'oscar');
      c.commitOpenEditorsOf({type});
      expect(textOf('a'), 'draft a');
    });

    test('is made before the page turns read-only, once, and nothing after', () {
      open();
      var told = 0;
      c.addListener(() {
        if (c.readOnly) told++;
      });
      c.readOnly = true;
      expect([for (final id in ['a', 'b', 'o']) textOf(id)], ['draft a', 'draft b', 'draft o']);
      expect((c.readOnly, told, saved.length), (true, 1, 3));
      c.commit('a', 'later');
      expect(textOf('a'), 'draft a');
    });

    test('that sets readOnly again: the newest value counts', () {
      open();
      var runs = 0;
      c.addEditorCommit(() {
        runs++;
        c.readOnly = true;
        c.readOnly = false;
      }, boxId: 'a');
      c.readOnly = true;
      expect((c.readOnly, runs), (false, 1));
      c.readOnly = true;
      expect((c.readOnly, runs), (false, 2), reason: 'the guard is over after each');
    });

    test('that disposes the controller: nothing more is set', () {
      final gone = CanvasController(tpage([]), ModuleRegistry());
      gone.addEditorCommit(gone.dispose);
      gone.readOnly = true;
      expect(gone.readOnly, isFalse);
    });

    group('that is asked first (Box API 0.31):', () {
      late List<(String, Object?)> asked, ran;

      /// Every box's draft is asked. The answer writes `kept <id>`, for a version
      /// that says `clash`, or a box that goes when [gone].
      void openAsked({bool gone = false}) {
        open(drafts: false);
        asked = [];
        ran = [];
        for (final id in ['a', 'b', 'o']) {
          c.addEditorCommit(
            () {
              ran.add((id, 'commit'));
              c.commit(id, 'draft $id');
            },
            boxId: id,
            beforeExternal: (current, incoming) {
              expect(current, same(c.page.node(id)));
              final text = incoming?.data!.decode();
              asked.add((id, text));
              if (incoming == null ? !gone : text != 'clash') return null;
              return () {
                ran.add((id, 'answer'));
                c.commit(id, 'kept $id');
              };
            },
          );
        }
      }

      CanvasNode version(String id, String text) {
        final box = c.page.node(id)! as BoxRecord;
        return tbox(id, box.typeId, box.bounds, text);
      }

      test('only the draft that collides is written; the others stay open', () {
        openAsked();
        c.applyExternal(c.page.replaceNode(version('a', 'clash')).replaceNode(version('b', 'synced')));
        expect(asked, [('a', 'clash'), ('b', 'synced')], reason: 'the box that stays as it is isn\'t asked about');
        expect(ran, [('a', 'answer')]);
        expect((textOf('a'), textOf('b'), textOf('o')), ('kept a', 'synced', 'oscar'));
        final conflict = (c.page.node('a')! as BoxRecord).conflicts.single;
        expect((readNode(conflict.node!, fallbackId: 'a') as BoxRecord).data!.decode(), 'clash');
        expect(saved, [c.page], reason: 'the page with the draft alone is never told');
      });

      test('a box that is only moved, or has the same data, isn\'t asked about', () {
        openAsked();
        final a = c.page.node('a')! as BoxRecord;
        c.applyExternal(c.page.replaceNode(a.withBounds(const Bounds(50, 50, 100, 40))).replaceNode(version('b', 'bravo')));
        expect([asked, ran], [isEmpty, isEmpty]);
        expect((c.page.node('a')! as BoxRecord).bounds.x, 50);
      });

      test('a box of another type, sealed or of another version is, with the same data too', () {
        openAsked();
        final a = c.page.node('a')! as BoxRecord;
        CanvasNode having(String field) => readNode(
          RawJson.trusted(a.toRaw().text.replaceFirst('"noted":{', '"noted":{$field,')),
          fallbackId: 'a',
        );
        final sealed = having('"seal":1'), marked = having('"encrypted":true');
        expect(((sealed as BoxRecord).isSealed, hasEncryptionMark(marked as BoxRecord)), (true, true));
        final newer = a.withContent(data: a.data!, dataVersion: 9, snapshotText: '', device: '', at: 1, newRev: 'n');
        for (final next in [tbox('a', other, a.bounds, 'alpha'), sealed, marked, newer]) {
          asked.clear();
          c.applyExternal(c.page.replaceNode(next), save: false);
          expect(asked, [('a', 'alpha')]);
          c.applyExternal(c.page.replaceNode(a), save: false);
        }
        expect(ran, isEmpty);
      });

      test('a box that goes, or is of a type that is disallowed: the answer, or the ordinary commit', () {
        for (final gone in [false, true]) {
          openAsked(gone: gone);
          final page = c.page.removeNode('a');
          c.applyExternal(page.withMeta(page.meta.withBoxType(other, false)), save: false);
          final (how, text) = gone ? ('answer', 'kept') : ('commit', 'draft');
          expect(asked, [('a', null), ('o', null)]);
          expect(ran, [('a', how), ('o', how)]);
          expect((textOf('a'), textOf('b'), textOf('o')), ('$text a', 'bravo', '$text o'));
        }
      });

      test('a type disallowed on this device, or by the notebook\'s merge: the same', () {
        for (final gone in [false, true]) {
          for (final disallow in <void Function()>[
            () => c.disallowedTypes = {other},
            () => c.commitOpenEditorsOf({other}),
          ]) {
            openAsked(gone: gone);
            disallow();
            expect(asked, [('o', null)]);
            expect((textOf('o'), textOf('a')), (gone ? 'kept o' : 'draft o', 'alpha'));
          }
        }
      });

      test('a page that is left, or turns read-only: the same, each asked in its turn', () {
        for (final gone in [false, true]) {
          for (final close in <void Function()>[() => c.commitOpenEditors(), () => c.readOnly = true]) {
            openAsked(gone: gone);
            close();
            final (how, text) = gone ? ('answer', 'kept') : ('commit', 'draft');
            expect(asked, [('a', null), ('b', null), ('o', null)]);
            expect(ran, [('a', how), ('b', how), ('o', how)]);
            expect((textOf('a'), textOf('b'), textOf('o')), ('$text a', '$text b', '$text o'));
          }
        }
      });

      test('Undo asks none: each has its ordinary commit run', () {
        openAsked(gone: true);
        c.undo();
        expect([asked, ran], [
          isEmpty,
          [('a', 'commit'), ('b', 'commit'), ('o', 'commit')],
        ]);
        expect((textOf('a'), textOf('b'), textOf('o')), ('draft a', 'draft b', 'draft o'));
      });

      test('an ask that throws has the ordinary commit run, and the page is taken in', () {
        open(drafts: false);
        c.addEditorCommit(
          () => c.commit('a', 'draft a'),
          boxId: 'a',
          beforeExternal: (_, _) => throw StateError('ask'),
        );
        c.applyExternal(c.page.replaceNode(version('a', 'synced')));
        expect(textOf('a'), 'draft a');
        expect((c.page.node('a')! as BoxRecord).conflicts, hasLength(1));
      });

      test('one that is removed isn\'t asked, and a new one without the question replaces it', () {
        openAsked();
        void commit() => c.commit('a', 'draft a');
        var questions = 0;
        c.addEditorCommit(commit, boxId: 'a', beforeExternal: (_, _) {
          questions++;
          return null;
        });
        c.removeEditorCommit(commit);
        c.applyExternal(c.page.replaceNode(version('a', 'one')), save: false);
        c.addEditorCommit(commit, boxId: 'a');
        c.applyExternal(c.page.replaceNode(version('a', 'two')), save: false);
        expect((questions, textOf('a')), (0, 'two'));
      });

      test('on a read-only page nothing is asked', () {
        openAsked();
        c.readOnly = true;
        asked.clear();
        c.applyExternal(c.page.replaceNode(version('a', 'clash')), save: false);
        expect([asked, textOf('a')], [isEmpty, 'clash']);
      });

      test('the notebook has the drafts written before it merges again, and only those', () {
        openAsked();
        final page = c.page;
        expect(c.commitEditorsBefore(page.replaceNode(version('b', 'synced'))), isFalse);
        expect((c.page, saved.length), (page, 0));
        expect(c.commitEditorsBefore(page.replaceNode(version('a', 'clash'))), isTrue);
        expect((textOf('a'), textOf('b')), ('kept a', 'bravo'));
        expect(c.commitEditorsBefore(c.page), isFalse);
        final gone = CanvasController(tpage([]), ModuleRegistry())..dispose();
        expect(gone.commitEditorsBefore(page), isFalse);
      });
    });
  });

  group('an empty box whose editor lost the keyboard', () {
    const type = 'test.text';
    late CanvasController c;
    late void Function() a, b;

    void open() {
      c = CanvasController(
        tpage([tbox('a', type, const Bounds(0, 0, 100, 40), '')]),
        ModuleRegistry()..register(const TModule(type), isDefault: true),
      );
      addTearDown(c.dispose);
      a = () {};
      b = () {};
      c.addEditorCommit(a, boxId: 'a');
      c.addEditorCommit(b, boxId: 'a');
      c.setEditing('a', true);
      c.setEditing('a', false);
    }

    testWidgets('stays while a draft in it is open, and goes with the last one', (t) async {
      open();
      expect(c.page.node('a'), isNotNull);
      c.removeEditorCommit(a);
      await t.pump();
      expect(c.page.node('a'), isNotNull, reason: 'the other draft is open');
      c.removeEditorCommit(b);
      expect(c.page.node('a'), isNotNull, reason: 'never at once: the editor may still write');
      await t.pump();
      expect((c.page.node('a'), c.selectedId), (null, null));
    });

    testWidgets('stays once a draft was written, or while it is edited again', (t) async {
      open();
      c.removeEditorCommit(a);
      c.setEditing('a', true);
      c.removeEditorCommit(b);
      await t.pump();
      expect(c.page.node('a'), isNotNull, reason: 'it is edited');
      c.addEditorCommit(a, boxId: 'a');
      c.setEditing('a', false);
      c.removeEditorCommit(a);
      c.commit('a', 'text');
      await t.pump();
      expect(c.page.node('a'), isNotNull, reason: 'it has a text');
    });

    testWidgets('stays when another device emptied it, not the draft', (t) async {
      c = CanvasController(
        tpage([tbox('a', type, const Bounds(0, 0, 100, 40), 'text')]),
        ModuleRegistry()..register(const TModule(type), isDefault: true),
      );
      addTearDown(c.dispose);
      c.addEditorCommit(a = () {}, boxId: 'a');
      c.setEditing('a', true);
      c.setEditing('a', false);
      c.applyExternal(c.page.replaceNode(tbox('a', type, const Bounds(0, 0, 100, 40), '')), save: false);
      c.removeEditorCommit(a);
      await t.pump();
      expect(c.page.node('a'), isNotNull);
    });

    testWidgets('goes at once when the only draft is in another box', (t) async {
      open();
      c.removeEditorCommit(a);
      c.removeEditorCommit(b);
      c.addEditorCommit(a, boxId: 'other');
      c.setEditing('a', false);
      expect(c.page.node('a'), isNull);
    });
  });

  group('hasOpenEditorCommits (Box API 0.24)', () {
    test('add notifies only from none to one', () {
      final c = make();
      addTearDown(c.dispose);
      var told = 0;
      c.addListener(() => told++);
      expect(c.hasOpenEditorCommits, isFalse);
      void a() {}
      void b() {}
      c.addEditorCommit(a);
      expect((c.hasOpenEditorCommits, told), (true, 1));
      c.addEditorCommit(b);
      c.addEditorCommit(a);
      expect(told, 1);
    });

    testWidgets('remove never notifies at once; emptying schedules one notify after the frame', (t) async {
      final c = make();
      addTearDown(c.dispose);
      void a() {}
      void b() {}
      c.addEditorCommit(a);
      c.addEditorCommit(b);
      var told = 0;
      c.addListener(() => told++);
      c.removeEditorCommit(a);
      expect(told, 0, reason: 'one commit is still registered');
      c.removeEditorCommit(b);
      expect((c.hasOpenEditorCommits, told), (false, 0), reason: 'never synchronously');
      await t.pump();
      expect(told, 1);
      c.removeEditorCommit(b); // not registered: nothing scheduled
      await t.pump();
      expect(told, 1);
    });

    testWidgets('a controller disposed before the frame is not notified', (t) async {
      final c = make();
      void a() {}
      c.addEditorCommit(a);
      c.removeEditorCommit(a);
      c.dispose();
      await t.pump();
      expect(t.takeException(), isNull);
    });
  });

  group('recordContentStep (Box API 0.24)', () {
    testWidgets('records a step with no page change and no onChanged, also read-only', (t) async {
      final box = BoxRecord.create(
        id: 'b',
        typeId: 'test.text',
        dataVersion: 1,
        bounds: const Bounds(0, 0, 100, 40),
        data: RawJson.encode('x'),
        snapshotText: 'x',
        rev: 'r',
      );
      var saved = 0;
      final c = CanvasController(
        NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(box),
        ModuleRegistry(),
        readOnly: true,
        onChanged: (_) => saved++,
      );
      addTearDown(c.dispose);
      final before = c.page;
      var told = 0;
      c.addListener(() => told++);
      expect(c.recordContentStep('b', const _Noop()), isTrue);
      expect(identical(c.page, before), isTrue);
      expect(saved, 0);
      expect(told, 1);
      expect(c.canUndo, isTrue);
      expect(c.recordContentStep('gone', const _Noop()), isFalse);
    });
  });
}

class _Noop implements BoxEdit {
  const _Noop();
  @override
  (Object?, BoxEdit) apply(Object? data) => (data, this);
}
