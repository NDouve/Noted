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
      ModuleRegistry()..register(const _Module(), alwaysOn: true, isDefault: true),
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
    ('with only an encryption mark', _box('one', 'r2', header: ',"encrypted":true')),
  ]) {
    testWidgets('a replacement $name is recorded as it is, never decoded', (t) async {
      await open(t);
      replace(theirs);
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

  testWidgets('a replacement at a newer data version that shares the raw data is not shown as this build reads it', (t) async {
    await open(t);
    replace(live().withContent(data: live().data!, dataVersion: 2, snapshotText: 'one', newRev: 'r2'));
    _commits.clear();
    await t.pumpAndSettle();
    expect(_commits, isEmpty, reason: 'the module gets no box of a version it may not decode');
    expect(t.takeException(), isNull);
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
