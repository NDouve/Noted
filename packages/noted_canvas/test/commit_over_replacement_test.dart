// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A module commits before the build that would hand it a replaced box: the
// replacement and the commit are both kept (0051), whatever the replacement
// is and also when the commit comes while a frame is building.

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

final List<Object?> _decoded = [];
final List<int> _versions = [];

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
  String decode(Object? json, int storedVersion) {
    _decoded.add(json);
    _versions.add(storedVersion);
    return json! as String;
  }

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
  Widget buildEditor(BuildContext context, BoxContext<String> box) {
    _commits[box.boxId] = box.commit;
    return Text(box.data);
  }

  @override
  Widget buildView(BuildContext context, BoxContext<String> box) => Text(box.data);
}

class _SetText implements BoxEdit {
  const _SetText(this.before);
  final String before;
  @override
  (Object?, BoxEdit) apply(Object? data) => (before, _SetText(data! as String));
}

class _Untold implements BoxEdit {
  const _Untold();
  @override
  (Object?, BoxEdit) apply(Object? data) => throw StateError('untold');
}

// A box with settings, such as the codes of an AI box, in its data.
class _SettingsCodec extends BoxCodec<Map<String, Object?>> {
  const _SettingsCodec();
  @override
  String get typeId => 'test.settings';
  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  Map<String, Object?> create() => {'text': ''};
  @override
  Map<String, Object?> decode(Object? json, int storedVersion) => {...json! as Map<String, Object?>};
  @override
  Object? encode(Map<String, Object?> data) => data;
  @override
  String snapshotText(Map<String, Object?> data) => '${data['text']}';
  @override
  AiExposure aiExposure(Map<String, Object?> data) => AiText(snapshotText(data));
  @override
  bool get hasBoxSettings => true;
  @override
  Object? boxSettings(Map<String, Object?> data) => settingsOfData(data);
  @override
  Map<String, Object?>? withBoxSettings(Map<String, Object?> data, Object? settings) => dataWithSettings(data, settings);
  @override
  MergeResult<Map<String, Object?>> merge(
    Map<String, Object?> base,
    Map<String, Object?> mine,
    Map<String, Object?> theirs,
  ) {
    final m = mergeDataWithSettings(base, mine, theirs, (b, m, t) => '$b' == '$t' ? m : ('$b' == '$m' ? t : null));
    return m == null ? const Conflicted() : Merged(m);
  }
}

class _SettingsModule extends BoxModule<Map<String, Object?>> {
  const _SettingsModule();
  @override
  BoxCodec<Map<String, Object?>> get codec => const _SettingsCodec();
  @override
  Widget buildEditor(BuildContext context, BoxContext<Map<String, Object?>> box) => const SizedBox();
  @override
  Widget buildView(BuildContext context, BoxContext<Map<String, Object?>> box) => const SizedBox();
}

class _SetData implements BoxEdit {
  const _SetData(this.before);
  final Object? before;
  @override
  (Object?, BoxEdit) apply(Object? data) => (before, _SetData(data));
}

final Map<String, void Function(String)> _commits = {};

void _commit(String data, [String id = _id]) => _commits[id]!(data);

const _id = 'a000000000000001';
const _id2 = 'a000000000000002';

// A recorded version of a newer format, which this build can't read.
const _unreadable = ',"conflicts":[{"newer":"entry"}]';

BoxRecord _box(
  String data,
  String rev, {
  int version = 1,
  String type = 'test.note',
  String id = _id,
  bool unreadable = false,
  String header = '',
}) => readNode(
  RawJson.trusted(
    '{"id":"$id","type":"text","x":50,"y":50,"width":200,"height":60,"text":"$data","noted":'
    '{"type":"$type","v":$version,"rev":"$rev","data":"$data"${unreadable ? _unreadable : ''}$header}}',
  ),
  fallbackId: id,
) as BoxRecord;

void main() {
  late CanvasController c;
  late List<NotedPage> saved;
  late StateSetter rebuildShell;
  // Run once by the next build of the widget above the canvas, which comes
  // before the canvas's own.
  VoidCallback? inBuild;
  var closed = false;

  BoxRecord live() => c.page.node(_id)! as BoxRecord;
  String text(BoxRecord r) => r.data!.decode()! as String;

  // [page] holds [mine] with [theirs] as its one recorded version.
  void holdsBoth(NotedPage page, String mine, BoxRecord theirs) {
    final box = page.node(_id)! as BoxRecord;
    expect(text(box), mine);
    expect(box.conflicts, hasLength(1), reason: 'the replacement is kept');
    expect(box.conflicts.single.node, theirs.toRaw());
  }

  Future<void> open(WidgetTester t, {List<BoxRecord>? boxes}) async {
    saved = [];
    closed = false;
    inBuild = null;
    c = CanvasController(
      (boxes ?? [_box('one', 'r1')]).fold(
        NotedPage.create(PageMeta.create(id: 'p', title: 'T', order: 0)),
        (page, box) => page.insertNode(box),
      ),
      ModuleRegistry()
        ..register(const _Module(), alwaysOn: true, isDefault: true)
        ..register(const _SettingsModule(), alwaysOn: true),
      onChanged: saved.add,
    );
    final canvas = PageCanvas(controller: c);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              rebuildShell = setState;
              final run = inBuild;
              inBuild = null;
              run?.call();
              return closed ? const SizedBox() : canvas;
            },
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    _decoded.clear();
    _versions.clear();
  }

  void replace(BoxRecord theirs) => c.applyExternal(c.page.replaceNode(theirs), save: false);

  Future<void> buildWith(WidgetTester t, VoidCallback run) async {
    rebuildShell(() => inBuild = run);
    await t.pump();
    expect(inBuild, isNull);
  }

  for (final (name, theirs) in [
    ('of another type', _box('theirs', 'r2', type: 'test.other')),
    ('at a newer data version', _box('theirs', 'r2', version: 2)),
    ('at a newer data version with the same data', _box('one', 'r2', version: 2)),
  ]) {
    testWidgets('a replacement $name is recorded as it is, never decoded', (t) async {
      await open(t);
      replace(theirs);
      _commit('one t');
      _commit('one typed');
      holdsBoth(c.page, 'one typed', theirs);
      holdsBoth(saved.last, 'one typed', theirs);
      expect(live().typeId, 'test.note');
      expect(live().dataVersion, 1);
      await t.pumpAndSettle();
      holdsBoth(c.page, 'one typed', theirs);
      expect(_decoded, isNot(contains('theirs')));
      expect(_versions, everyElement(1));
      expect(t.takeException(), isNull);
    });
  }

  // The texts of the boxes beside the one at [_id].
  List<String> beside(NotedPage page) => [
    for (final n in page.nodes)
      if (n is BoxRecord && n.id != _id) text(n),
  ];

  for (final key in ['encrypted', 'cipher']) {
    for (final data in ['one', 'theirs']) {
      testWidgets('a replacement marked $key ($data) stays as it came, what is typed in one new box', (t) async {
        await open(t);
        final theirs = _box(data, 'r2', header: ',"$key":true', unreadable: true);
        replace(theirs);
        _commit('one t');
        _commit('one typed');
        expect(live().toRaw(), theirs.toRaw());
        expect(beside(c.page), ['one typed']);
        expect(beside(saved.last), ['one typed']);
        expect(_decoded, isNot(contains('theirs')));
        await t.pumpAndSettle();
        // What the editor still held as it closed goes in the same box.
        _commit('one typed on');
        await t.pumpAndSettle();
        expect(live().toRaw(), theirs.toRaw());
        expect(beside(c.page), ['one typed on']);
        expect(t.takeException(), isNull);
      });
    }

    test('commit, for a box marked $key, leaves it as it came', () {
      final marked = _box('theirs', 'r2', header: ',"$key":true');
      final c = CanvasController(
        NotedPage.create(PageMeta.create(id: 'p', title: 'T', order: 0)).insertNode(marked),
        ModuleRegistry()..register(const _Module(), alwaysOn: true, isDefault: true),
      );
      addTearDown(c.dispose);
      expect(c.commit(_id, 'theirs'), isNull);
      expect(c.page.nodes, hasLength(1), reason: 'nothing was typed');
      expect(c.commit(_id, 'typed', isEdit: false), isNull);
      expect(c.page.nodes, hasLength(1), reason: 'not an edit');
      expect(c.commit(_id, 't'), isNull);
      expect(c.commit(_id, 'typed'), isNull);
      expect((c.page.node(_id)! as BoxRecord).toRaw(), marked.toRaw());
      expect(beside(c.page), ['typed']);
    });

    test('replaceBoxData, for a box marked $key, leaves it as it came', () {
      final marked = _box('theirs', 'r2', header: ',"$key":true');
      final c = CanvasController(
        NotedPage.create(PageMeta.create(id: 'p', title: 'T', order: 0)).insertNode(marked),
        ModuleRegistry()..register(const _Module(), alwaysOn: true, isDefault: true),
      );
      addTearDown(c.dispose);
      expect(c.replaceBoxData({_id: 'typed'}), 0);
      expect((c.page.node(_id)! as BoxRecord).toRaw(), marked.toRaw());
    });

    test('a draft that answers a version marked $key is not merged into it', () {
      final c = CanvasController(
        NotedPage.create(PageMeta.create(id: 'p', title: 'T', order: 0)).insertNode(_box('one', 'r1')),
        ModuleRegistry()..register(const _Module(), alwaysOn: true, isDefault: true),
      );
      addTearDown(c.dispose);
      c.addEditorCommit(() => c.commit(_id, 'typed'), boxId: _id, beforeExternal: (_, _) => () => c.commit(_id, 'typed'));
      final marked = _box('one', 'r2', header: ',"$key":true');
      c.applyExternal(c.page.replaceNode(marked), save: false);
      expect((c.page.node(_id)! as BoxRecord).toRaw(), marked.toRaw());
      expect(beside(c.page), ['typed']);
    });
  }

  testWidgets('a replacement that only seals the box stays as it is, with the edit recorded', (t) async {
    await open(t);
    final sealed = _box('one', 'r1', header: ',"seal":{"rev":"r1","at":1,"by":"user"}');
    expect(sealed.isSealed, isTrue);
    replace(sealed);
    _commit('one typed');
    expect(live().isSealed, isTrue);
    expect(text(live()), 'one');
    final kept = readNode(live().conflicts.single.node!, fallbackId: _id) as BoxRecord;
    expect(text(kept), 'one typed');
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  });

  for (final data in ['certified', 'one']) {
    testWidgets('a replacement that is sealed stays as certified, with the edit recorded once ($data)', (t) async {
      await open(t);
      final box = _box(data, 'r2');
      final theirs = box.withSeal(BoxSeal(rev: box.rev, at: 5, by: 'steward'));
      replace(theirs);
      _commit('one t');
      _commit('one typed');
      await t.pumpAndSettle();
      expect((live().isCertifiedSeal, text(live())), (true, data));
      expect([for (final k in live().conflicts) text(readNode(k.node!, fallbackId: _id) as BoxRecord)], ['one typed']);
      expect(saved.last.node(_id)!.toRaw(), live().toRaw());
      expect(t.takeException(), isNull);
    });
  }

  // A record is kept without its own records, which go beside it (0320).
  testWidgets('a sealed replacement of a box with a recorded version: one record of what is typed, and that version', (t) async {
    final other = _box('other', 'r0');
    await open(t, boxes: [_box('one', 'r1').withConflict(BoxConflict.other(node: other.toRaw(), at: 1))]);
    List<String> recorded() => [for (final k in live().conflicts) text(readNode(k.node!, fallbackId: _id) as BoxRecord)];
    final box = _box('certified', 'r2');
    replace(box.withSeal(BoxSeal(rev: box.rev, at: 5, by: 'steward')).withConflict(BoxConflict.other(node: other.toRaw(), at: 1)));
    for (final typed in ['one t', 'one ty', 'one typed']) {
      _commit(typed);
      expect(recorded(), unorderedEquals(['other', typed]));
    }
    _commit('certified');
    expect(recorded(), ['other'], reason: 'the box holds what is typed');
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  });

  testWidgets('a sealed replacement that recorded what was typed whole keeps the version inside that record', (t) async {
    final other = _box('other', 'r0');
    final mine = _box('one', 'r1').withConflict(BoxConflict.other(node: other.toRaw(), at: 1));
    await open(t, boxes: [mine]);
    final box = _box('certified', 'r2');
    replace(box.withSeal(BoxSeal(rev: box.rev, at: 5, by: 'steward')).withConflict(BoxConflict.other(node: mine.toRaw(), at: 1)));
    _commit('certified');
    expect(live().conflicts.map((k) => k.node), [other.toRaw()]);
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  });

  for (final whole in [true, false]) {
    for (final typed in ['one typed', 'certified']) {
      testWidgets('a sealed replacement with the last commit (whole: $whole) beside an unreadable version keeps that one: $typed', (t) async {
        final other = _box('other', 'r0');
        final mine = _box('one', 'r1').withConflict(BoxConflict.other(node: other.toRaw(), at: 1));
        await open(t, boxes: [mine]);
        final box = _box('certified', 'r2');
        final last = BoxConflict.other(node: (whole ? mine : mine.withoutConflicts()).toRaw(), at: 1).raw.text;
        const unread = '{"newer":"entry", "a":1.0}';
        final fields = box.noted.set('conflicts', RawJson.trusted('[$unread,$last]'));
        final theirs = readNode(box.fields.set('noted', fields.toRaw()).toRaw(), fallbackId: _id) as BoxRecord;
        replace(theirs.withSeal(BoxSeal(rev: box.rev, at: 5, by: 'steward')));
        _commit(typed);
        await t.pumpAndSettle();
        final back = readPage(writePage(c.page));
        expect((back.node(_id)! as BoxRecord).noted['conflicts']?.text, startsWith('[$unread'), reason: 'as written');
        expect((back.node(_id)! as BoxRecord).isCertifiedSeal, isTrue);
        final all = writePage(back);
        expect(all, contains('"$typed"'));
        if (whole) expect(all, contains('"other"'));
        expect(t.takeException(), isNull);
      });
    }
  }

  testWidgets('a replacement that holds just what is typed is left as it is, with nothing recorded', (t) async {
    await open(t);
    final theirs = _box('one typed', 'r2');
    replace(theirs);
    _commit('one typed');
    expect(live().toRaw(), theirs.toRaw());
    expect(saved, isEmpty);
    await t.pumpAndSettle();
    _commit('one typed more');
    expect((text(live()), live().isConflicted), ('one typed more', false));
  });

  testWidgets('a sealed replacement the text goes back to records nothing', (t) async {
    await open(t);
    final box = _box('one', 'r2');
    final theirs = box.withSeal(BoxSeal(rev: box.rev, at: 5, by: 'steward'));
    replace(theirs);
    _commit('one');
    expect(live().toRaw(), theirs.toRaw());
    _commit('one t');
    expect(live().conflicts, hasLength(1));
    _commit('one');
    expect(live().toRaw(), theirs.toRaw());
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  });

  group('editBox with data made from the box as it was before', () {
    BoxRecord? edit(String before, String data) => c.editBox(_id, data, undo: _SetText(before));

    for (final key in ['encrypted', 'cipher']) {
      testWidgets('a replacement marked $key stays as it came, with nothing beside it', (t) async {
        await open(t);
        final theirs = _box('one', 'r2', header: ',"$key":true');
        replace(theirs);
        expect(edit('one', 'one typed'), isNull);
        expect((live().toRaw(), c.page.nodes.length, c.canUndo), (theirs.toRaw(), 1, false));
        await t.pumpAndSettle();
        expect(edit('one', 'one typed'), isNull, reason: 'drawn');
        expect((live().toRaw(), saved.length), (theirs.toRaw(), 0));
      });
    }

    testWidgets('a replacement of the same frame: both are kept, with one undo step', (t) async {
      await open(t);
      final theirs = _box('theirs', 'r2');
      replace(theirs);
      expect(edit('one', 'one typed'), isNotNull);
      holdsBoth(c.page, 'one typed', theirs);
      holdsBoth(saved.last, 'one typed', theirs);
      edit('one typed', 'one typed more');
      holdsBoth(c.page, 'one typed more', theirs);
      c.undo();
      expect(text(live()), 'one typed');
      expect(t.takeException(), isNull);
    });

    testWidgets('an edit, a change back to the content before it, then a commit of the module: both are kept', (t) async {
      await open(t);
      for (final byCommit in [false, true]) {
        final mine = byCommit ? 'two' : 'one typed';
        byCommit ? c.commit(_id, mine) : edit(text(live()), mine);
        final theirs = _box('one', byCommit ? 'r3' : 'r2');
        replace(theirs);
        _commit('$mine more');
        holdsBoth(c.page, '$mine more', theirs);
        replace(_box('one', 'r9'));
        await t.pumpAndSettle();
      }
    });

    testWidgets('an AI, steward or tracker write of the same frame: both are kept', (t) async {
      await open(t);
      expect(c.replaceBoxData({_id: 'AI text'}, keepStored: true), 1);
      final theirs = live();
      edit('one', 'one typed');
      await t.pumpAndSettle();
      holdsBoth(c.page, 'one typed', theirs);
      c.undo();
      expect(live().toRaw(), theirs.toRaw());
    });

    testWidgets('a write by whoever then edits, in one frame, is no conflict', (t) async {
      await open(t);
      c.replaceBoxData({_id: 'mine'});
      edit('mine', 'mine typed');
      expect((text(live()), live().isConflicted), ('mine typed', false));
      c.replaceBoxData({_id: 'mine typed'}); // the same content again
      edit('mine typed', 'mine typed more');
      expect((text(live()), live().isConflicted), ('mine typed more', false));
    });

    // The next save embeds the file again (putRepairedBoxes).
    testWidgets('a file embedded again in the same frame is no conflict', (t) async {
      await open(t);
      c.putRepairedBoxes([_box('one, embedded', 'r2')]);
      edit('one', 'one typed');
      expect((text(live()), live().isConflicted), ('one typed', false));
    });

    testWidgets('undo gives back the replacement as it came', (t) async {
      await open(t);
      final theirs = _box('theirs', 'r2');
      replace(theirs);
      edit('one', 'one typed');
      await t.pumpAndSettle();
      c.undo();
      expect(live().toRaw(), theirs.toRaw());
      c.redo();
      holdsBoth(c.page, 'one typed', theirs);
    });

    testWidgets('two replacements of the same frame: the edit is told from the last', (t) async {
      await open(t);
      replace(_box('two', 'r2'));
      final theirs = _box('three', 'r3');
      replace(theirs);
      edit('one', 'one typed');
      holdsBoth(c.page, 'one typed', theirs);
    });

    testWidgets('a seal of the same frame: the box stays as certified, with the edit recorded', (t) async {
      for (final data in ['certified', 'one']) {
        await open(t);
        final box = _box(data, 'r2');
        replace(box.withSeal(BoxSeal(rev: box.rev, at: 5, by: 'steward')));
        final record = edit('one', 'one typed');
        expect((record!.isCertifiedSeal, text(record)), (true, data));
        expect(text(readNode(live().conflicts.single.node!, fallbackId: _id) as BoxRecord), 'one typed');
        expect(saved.last.node(_id)!.toRaw(), live().toRaw());
        expect(c.canUndo, isFalse);
        await t.pumpAndSettle();
        await t.pumpWidget(const SizedBox());
      }
    });

    testWidgets('a newer data version: it is recorded as it is', (t) async {
      await open(t);
      final theirs = _box('theirs', 'r2', version: 2);
      replace(theirs);
      edit('one', 'one typed');
      holdsBoth(c.page, 'one typed', theirs);
    });

    testWidgets('an own commit since, or data made from the replacement: a plain edit', (t) async {
      await open(t);
      replace(_box('theirs', 'r2'));
      edit('theirs', 'theirs typed');
      expect((text(live()), live().isConflicted), ('theirs typed', false));
      c.undo();
      expect(text(live()), 'theirs');
      replace(_box('one', 'r3'));
      c.commit(_id, 'mine');
      edit('theirs', 'theirs again');
      expect((text(live()), live().isConflicted), ('theirs again', false));
    });

    testWidgets('an undo, a sync and typing in one frame: nothing is written over the sync', (t) async {
      await open(t);
      edit('one', 'two');
      await t.pumpAndSettle();
      c.undo();
      final theirs = _box('theirs', 'r2');
      replace(theirs);
      edit('two', 'two typed');
      holdsBoth(c.page, 'two typed', theirs);
      holdsBoth(saved.last, 'two typed', theirs);
      edit('two typed', 'two typed more');
      holdsBoth(c.page, 'two typed more', theirs);
    });

    testWidgets('a box deleted here that a sync brings back changed: nothing is written over it', (t) async {
      await open(t);
      final page = c.page;
      c.delete(_id);
      final theirs = _box('theirs', 'r2');
      c.applyExternal(page.replaceNode(theirs), save: false);
      edit('one', 'one typed');
      holdsBoth(c.page, 'one typed', theirs);
    });

    testWidgets('data whose version before can not be told: both are kept', (t) async {
      await open(t);
      final theirs = _box('theirs', 'r2');
      replace(theirs);
      c.editBox(_id, 'one typed', undo: const _Untold());
      holdsBoth(c.page, 'one typed', theirs);
    });

    testWidgets('while the app is hidden, one version of a box is remembered however often it is synced', (t) async {
      await open(t);
      for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden]) {
        t.binding.handleAppLifecycleStateChanged(s);
      }
      for (var i = 0; i < 20; i++) {
        replace(_box('sync $i', 's$i'));
      }
      expect(c.debugReplacedVersions, 1);
      for (final s in [AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        t.binding.handleAppLifecycleStateChanged(s);
      }
      // Typed before the first frame, in the version that was last shown.
      edit('one', 'one typed');
      holdsBoth(c.page, 'one typed', _box('sync 19', 's19'));
      await t.pumpAndSettle();
      expect(c.debugReplacedVersions, 0);
    });

    testWidgets('a view taken away in the frame writes its text after it: both are kept', (t) async {
      await open(t);
      final theirs = _box('theirs', 'r2');
      replace(theirs);
      WidgetsBinding.instance.addPostFrameCallback((_) => edit('one', 'one typed'));
      await t.pump();
      holdsBoth(c.page, 'one typed', theirs);
    });
  });

  group('a box an outside change removed, in the frame that still shows it:', () {
    void deleted(String mine) {
      expect(text(live()), mine);
      expect(live().conflicts.single.deleted, isTrue);
      expect(saved.last.node(_id)!.toRaw(), live().toRaw());
    }

    void remove() => c.applyExternal(c.page.removeNode(_id), save: false);

    // What the box holds, 'one' while it is off the page.
    String shown() => c.page.node(_id) == null ? 'one' : text(live());

    testWidgets('an edit puts it back, flagged, and the next edit goes on in it', (t) async {
      await open(t);
      remove();
      _commit('one t');
      deleted('one t');
      _commit('one typed');
      deleted('one typed');
      await t.pumpAndSettle();
      deleted('one typed');
      expect(find.text('one typed'), findsOneWidget);
      expect(t.takeException(), isNull);
    });

    testWidgets('an edit in the build that drops it puts it back', (t) async {
      await open(t);
      remove();
      await buildWith(t, () => _commit('one typed'));
      deleted('one typed');
      await t.pumpAndSettle();
      expect(find.text('one typed'), findsOneWidget);
      expect(t.takeException(), isNull);
    });

    testWidgets('removed during a build: an edit before the next frame puts it back', (t) async {
      await open(t);
      await buildWith(t, remove);
      _commit('one typed');
      deleted('one typed');
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
    });

    testWidgets('editBox puts it back, with one undo step', (t) async {
      await open(t);
      remove();
      expect(c.editBox(_id, 'one typed', undo: const _SetText('one')), isNotNull);
      deleted('one typed');
      c.undo();
      expect(text(live()), 'one');
    });

    testWidgets('an unchanged commit leaves it deleted', (t) async {
      await open(t);
      remove();
      _commit('one');
      expect(c.page.node(_id), isNull);
      expect(saved, isEmpty);
    });

    testWidgets('a commit after the frame leaves it deleted', (t) async {
      await open(t);
      remove();
      await t.pump();
      _commit('one typed');
      expect(c.page.node(_id), isNull);
    });

    for (final before in [true, false]) {
      testWidgets('a commit while the app is hidden leaves it deleted (removed ${before ? 'before' : 'after'} it was hidden)', (t) async {
        await open(t);
        addTearDown(() => t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
        void hide() {
          t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
          t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
          c.commitOpenEditors(); // as the notebook does
        }

        if (before) remove();
        hide();
        if (!before) remove();
        _commit('one typed');
        expect(c.page.node(_id), isNull);
        expect(saved, isEmpty);
      });
    }

    testWidgets('a draft committed because the app is hidden puts it back', (t) async {
      await open(t);
      remove();
      c.addEditorCommit(() => _commit('one typed'));
      addTearDown(() => t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      c.commitOpenEditors();
      deleted('one typed');
    });

    testWidgets('its recorded version this build cannot read is kept', (t) async {
      await open(t, boxes: [_box('one', 'r1', unreadable: true)]);
      remove();
      _commit('one typed');
      expect(text(live()), 'one typed');
      expect(writePage(c.page), contains('{"newer":"entry"}'));
      expect(live().conflicts.single.deleted, isTrue, reason: 'the deletion can still be chosen');
      expect(live().noted['conflicts']!.text, startsWith('[{"newer":"entry"},'));
    });

    for (final (how, edit) in <(String, void Function(String))>[
      ('a commit', _commit),
      ('editBox', (data) => c.editBox(_id, data, undo: _SetText(shown()))),
    ]) {
      testWidgets('recorded versions that are no list, $how: the deletion shows and the box as stored is recorded', (t) async {
        final stored = _box('one', 'r1', header: ',"conflicts":{"v":2}');
        await open(t, boxes: [stored]);
        remove();
        void holds(NotedPage page, String data) {
          final box = readPage(writePage(page)).node(_id)! as BoxRecord;
          expect(text(box), data);
          expect(box.conflicts.where((k) => k.deleted), hasLength(1), reason: 'the deletion is not lost');
          expect(box.conflicts.singleWhere((k) => !k.deleted).node, stored.toRaw(), reason: 'its field is as stored');
        }

        edit('one t');
        holds(saved.last, 'one t');
        await t.pumpAndSettle();
        edit('one typed');
        holds(saved.last, 'one typed');
        if (how == 'editBox') {
          c.undo();
          holds(saved.last, 'one t');
          c.undo();
          holds(saved.last, 'one');
          c.redo();
          c.redo();
          holds(saved.last, 'one typed');
        }
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
      });
    }

    testWidgets('what was added and moved meanwhile stays, unmarked', (t) async {
      await open(t, boxes: [_box('one', 'r1'), _box('two', 'q1', id: _id2)]);
      remove();
      c.requestBounds(_id2, const Bounds(300, 400, 200, 60));
      c.insertBox(_box('new', 'n1', id: 'a000000000000003'));
      _commit('one typed');
      deleted('one typed');
      final two = c.page.node(_id2)! as BoxRecord;
      expect((two.bounds.x, two.bounds.y), (300, 400));
      expect((c.page.node('a000000000000003')! as BoxRecord).landed, isNull);
    });
  });

  testWidgets('a box deleted here is not brought back by an edit of the same frame', (t) async {
    await open(t);
    c.delete(_id);
    _commit('one typed');
    expect(c.page.node(_id), isNull);
    // Nor when an outside change removed it before, and undo or a sync put it back.
    c.applyExternal(c.page.insertNode(_box('one', 'r1')), save: false);
    c.applyExternal(c.page.removeNode(_id), save: false);
    c.applyExternal(c.page.insertNode(_box('one', 'r1')), save: false);
    c.delete(_id);
    _commit('one typed');
    expect(c.page.node(_id), isNull);
  });

  testWidgets('commits while a frame is building are in the page and the save at once', (t) async {
    await open(t);
    final theirs = _box('theirs', 'r2');
    replace(theirs);
    await buildWith(t, () {
      expect(SchedulerBinding.instance.schedulerPhase, SchedulerPhase.persistentCallbacks);
      _commit('one t');
      _commit('one typed');
      holdsBoth(c.page, 'one typed', theirs);
      holdsBoth(saved.last, 'one typed', theirs);
    });
    holdsBoth(c.page, 'one typed', theirs);
    holdsBoth(saved.last, 'one typed', theirs);
    await t.pumpAndSettle();
    expect(find.text('one typed'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  // The save is told at once, so closing the page in the same frame loses
  // nothing, with a replacement as without one.
  for (final replaced in [false, true]) {
    testWidgets('a commit in the build that closes the page is saved (replaced: $replaced)', (t) async {
      await open(t);
      final theirs = _box('theirs', 'r2');
      if (replaced) replace(theirs);
      await buildWith(t, () {
        _commit('one typed');
        c.dispose();
        closed = true;
      });
      expect(saved, hasLength(1));
      if (replaced) {
        holdsBoth(saved.single, 'one typed', theirs);
      } else {
        expect(text(saved.single.node(_id)! as BoxRecord), 'one typed');
      }
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('two boxes that commit in the build that closes the page are both saved', (t) async {
    await open(t, boxes: [_box('one', 'r1'), _box('two', 'q1', id: _id2)]);
    replace(_box('theirs one', 'r2'));
    replace(_box('theirs two', 'q2', id: _id2));
    await buildWith(t, () {
      _commit('one typed');
      _commit('two typed', _id2);
      c.dispose();
      closed = true;
    });
    for (final (id, mine, theirs) in [(_id, 'one typed', 'theirs one'), (_id2, 'two typed', 'theirs two')]) {
      final box = saved.last.node(id)! as BoxRecord;
      expect(text(box), mine);
      expect(box.conflicts.single.node!.text, contains(theirs));
    }
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  });

  group('a conflict settled, and an edit made from the box before, in one frame:', () {
    final theirs = _box('theirs', 'x');
    BoxRecord? edit(String before, String data) => c.editBox(_id, data, undo: _SetText(before));

    Future<void> conflicted(WidgetTester t) =>
        open(t, boxes: [_box('one', 'r1').withConflict(BoxConflict.other(node: theirs.toRaw(), at: 1))]);

    final ways = <String, (void Function(), String)>{
      'keep theirs': (() => c.resolveKeepTheirs(_id), 'theirs'),
      'merged content': (
        () {
          final source = MergeSource.of(live(), theirs);
          expect(c.resolveWithData(_id, 'both merged', source: source), isTrue);
        },
        'both merged',
      ),
      'keep mine': (() => c.resolveKeepMine(_id), 'one'),
      'place both': (() => c.resolveKeepBoth(_id), 'one'),
    };
    ways.forEach((name, way) {
      final (settle, settled) = way;

      testWidgets('$name: what was settled on is kept', (t) async {
        await conflicted(t);
        settle();
        expect(text(live()), settled);
        edit('one', 'one typed');
        await t.pumpAndSettle();
        final all = [for (final n in c.page.nodes) n.toRaw().text].join();
        expect(all, allOf(contains('one typed'), contains(settled)));
        // Nothing but the settled version is recorded again.
        expect(live().conflicts, hasLength(settled == 'one' ? 0 : 1));
      });

      testWidgets('$name: with nothing typed there is no new conflict, nor when it is typed after it', (t) async {
        await conflicted(t);
        settle();
        c.commitOpenEditors();
        await t.pumpAndSettle();
        expect((text(live()), live().isConflicted), (settled, false));
        edit(settled, '$settled typed');
        await t.pumpAndSettle();
        expect((text(live()), live().isConflicted), ('$settled typed', false));
      });
    });

    // The kept box takes the settings of both versions (0239).
    for (final (name, settle) in [
      ('keep mine', () => c.resolveKeepMine(_id)),
      ('place both', () => c.resolveKeepBoth(_id)),
    ]) {
      testWidgets('$name: a code revoked in the other version stays revoked', (t) async {
        const code = '00000000000000a1';
        final settings = {
          'v': 1,
          'access': {
            'codes': [
              BoxSettingsCode.entry(
                id: code,
                role: AiCodeRole.writer,
                label: 'L',
                hash: aiKeyHash('key'),
                created: DateTime.utc(2026, 12),
                box: _id,
                page: 'p',
              ),
            ],
          },
        };
        BoxRecord box(String text, Object? settings) => BoxRecord.create(
          id: _id,
          typeId: 'test.settings',
          dataVersion: 1,
          bounds: const Bounds(50, 50, 200, 60),
          data: RawJson.encode({'text': text, 'settings': settings}),
          snapshotText: text,
          rev: 'r1',
        );
        final other = box('theirs', boxSettingsRevoke(settings, [code]));
        await open(t, boxes: [box('one', settings).withConflict(BoxConflict.other(node: other.toRaw(), at: 1))]);
        Map<String, Object?> data() => live().data!.decode()! as Map<String, Object?>;
        final shown = data();
        settle();
        c.editBox(_id, {...shown, 'text': 'one typed'}, undo: _SetData(shown));
        await t.pumpAndSettle();
        expect(data()['text'], 'one typed');
        expect('${data()['settings']}', contains('revoked: [$code]'));
        expect(live().isConflicted, isFalse);
      });
    }
  });

  // A box with a recorded version this build can't read stays as it is, and
  // the edit goes into a copy beside it.
  group('the copy beside a box with an unreadable record', () {
    List<String> texts() => [for (final n in c.page.nodes) text(n as BoxRecord)];
    BoxRecord copy() => c.page.nodes.singleWhere((n) => n.id != _id) as BoxRecord;

    Future<void> openMarked(WidgetTester t) async {
      await open(t, boxes: [_box('one', 'r1', unreadable: true)]);
      replace(_box('theirs', 'r2', unreadable: true));
    }

    testWidgets('of a commit during a build outlives the next replacement and commit', (t) async {
      await openMarked(t);
      await buildWith(t, () => _commit('first typed'));
      expect(texts(), ['theirs', 'first typed']);
      await t.pump();
      replace(_box('theirs2', 'r3', unreadable: true));
      _commit('second typed');
      expect(texts(), unorderedEquals(['theirs2', 'first typed', 'second typed']));
      await t.pumpAndSettle();
      expect(texts(), hasLength(3));
      expect(t.takeException(), isNull);
    });

    testWidgets('takes the next commit before a rebuild', (t) async {
      await openMarked(t);
      _commit('first');
      final id = copy().id;
      _commit('first typed');
      expect(texts(), ['theirs', 'first typed']);
      expect(copy().id, id);
    });

    testWidgets('is kept when the user edited it before the next commit', (t) async {
      await openMarked(t);
      _commit('first typed');
      c.commit(copy().id, 'edited copy');
      _commit('second typed');
      expect(texts(), unorderedEquals(['theirs', 'edited copy', 'second typed']));
    });

    testWidgets('is kept in its place when the user moved it before the next commit', (t) async {
      await openMarked(t);
      _commit('first typed');
      final moved = copy().id;
      c.requestBounds(moved, const Bounds(700, 500, 200, 60));
      _commit('second typed');
      expect(texts(), unorderedEquals(['theirs', 'first typed', 'second typed']));
      final at = c.page.node(moved)!.bounds!;
      expect((at.x, at.y), (700, 500));
    });
  });
}
