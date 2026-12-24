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
    _commit = box.commit;
    return Text(box.data);
  }

  @override
  Widget buildView(BuildContext context, BoxContext<String> box) => Text(box.data);
}

late void Function(String) _commit;

const _id = 'a000000000000001';

BoxRecord _box(String data, String rev, {int version = 1, String type = 'test.note'}) => readNode(
  RawJson.trusted(
    '{"id":"$_id","type":"text","x":50,"y":50,"width":200,"height":60,"text":"$data","noted":'
    '{"type":"$type","v":$version,"rev":"$rev","data":"$data"}}',
  ),
  fallbackId: _id,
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

  Future<void> open(WidgetTester t) async {
    saved = [];
    closed = false;
    inBuild = null;
    c = CanvasController(
      NotedPage.create(PageMeta.create(id: 'p', title: 'T', order: 0)).insertNode(_box('one', 'r1')),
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
  ]) {
    testWidgets('a replacement $name is recorded as it is, never decoded', (t) async {
      await open(t);
      replace(theirs);
      _commit('one typed');
      holdsBoth(c.page, 'one typed', theirs);
      expect(live().typeId, 'test.note');
      expect(live().dataVersion, 1);
      await t.pumpAndSettle();
      holdsBoth(c.page, 'one typed', theirs);
      expect(_decoded, isNot(contains('theirs')));
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('commits while a frame is building are merged once, after it', (t) async {
    await open(t);
    final theirs = _box('theirs', 'r2');
    replace(theirs);
    final before = c.page;
    await buildWith(t, () {
      expect(SchedulerBinding.instance.schedulerPhase, SchedulerPhase.persistentCallbacks);
      _commit('one t');
      _commit('one typed');
      expect(identical(c.page, before), isTrue, reason: 'the model does not change during a build');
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
}
