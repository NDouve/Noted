// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A listed page whose file is damaged or can't be read, opened from a note
// link, a box link, a pin, a search result and the kept changes notice: it is
// told in plain words, and the page the user was on is shown again.

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/home.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/notebook_link_host.dart';
import 'package:noted/src/save_trouble.dart' show KeptNotice;
import 'package:noted_box_map/map_model.dart' show MapCodec;
import 'package:noted_box_map/src/ui/map_box_view.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_box_note/src/note_link.dart' show openLink;
import 'package:noted_box_plan/noted_box_plan.dart';
import 'package:noted_box_plan/src/ui/plan_box_view.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/page_save.dart';
import 'support/real_io.dart';
import 'support/settle_saves.dart';
import 'support/shell_world.dart' show shellNote;
import 'support/trouble_world.dart' show FailStore, accessDenied;

const _here = '1000000000000001';
const _bad = '1000000000000002';
const _other = '1000000000000003';
const _planBox = 'b100000000000001';
const _badBox = 'b100000000000002';
const _edited = 'b100000000000003';
const _mapBox = 'b100000000000004';

const _damaged = "That page can't be opened: its file is damaged.";
const _locked = "That page can't be opened: its file can't be read (Access is denied).";
const _otherPage = "That page can't be opened: the page file holds a different page.";
const _downloading = 'That page is still downloading. Try again in a moment.';

/// A store that can't read the pages in [locked], nor those in [online], which
/// the cloud's client hasn't downloaded.
class _Store extends FailStore {
  _Store(super.directory);

  final Set<String> locked = {};
  final Set<String> online = {};

  @override
  Future<String> readText(String pageId) async {
    if (locked.contains(pageId)) throw accessDenied(pathFor(pageId));
    if (online.contains(pageId)) throw StorageBusy(StorageBusyReason.dataless, [pathFor(pageId)]);
    return super.readText(pageId);
  }
}

class _Notebook extends Notebook {
  _Notebook(super.store, super.modules, {super.recoveryDirectory, super.bindersFile})
    : super(
        saveDelay: const Duration(minutes: 10),
        backoffFirst: const Duration(hours: 1),
        backoffMax: const Duration(hours: 1),
      );

  final StreamController<KeptNotice> kept = StreamController.broadcast();

  /// Runs once, before the next open.
  void Function()? beforeOpen;

  @override
  Stream<KeptNotice> get keptNotices => kept.stream;

  @override
  Future<void> open(String id) {
    beforeOpen?.call();
    beforeOpen = null;
    return super.open(id);
  }
}

NotedPage _page(String id, String title, int order, List<BoxRecord> boxes) {
  var p = NotedPage.create(PageMeta.create(id: id, title: title, order: order));
  for (final b in boxes) {
    p = p.insertNode(b);
  }
  return p;
}

BoxRecord _plan() {
  const codec = PlanCodec();
  final data = codec.decode({
    'v': 1,
    'units': 'metric',
    'pins': [
      {
        'id': 'p',
        'at': [1, 1],
        'href': notedPageLink(_bad),
      },
    ],
  }, 1);
  return BoxRecord.create(
    id: _planBox,
    typeId: codec.typeId,
    dataVersion: 1,
    bounds: const Bounds(40, 200, 400, 300),
    data: RawJson.encode(codec.encode(data)),
    snapshotText: codec.snapshotText(data),
    rev: 'r',
  );
}

BoxRecord _map() {
  const codec = MapCodec();
  final data = codec.decode({
    'v': 1,
    'pins': [
      {'id': 'p', 'lon': -30.0, 'lat': 40.0, 'href': notedPageLink(_bad)},
    ],
  }, 1);
  return BoxRecord.create(
    id: _mapBox,
    typeId: codec.typeId,
    dataVersion: 1,
    bounds: const Bounds(600, 200, 400, 300),
    data: RawJson.encode(codec.encode(data)),
    snapshotText: codec.snapshotText(data),
    rev: 'r',
  );
}

void main() {
  late Directory root;
  late _Store store;
  late _Notebook nb;

  File file(String id) => File(store.pathFor(id));
  File recovery() => File('${root.path}/recovery');

  void damage(String id) => file(id).writeAsStringSync('{"nodes": [');

  Future<void> make({bool other = true, bool map = false}) async {
    root = await Directory.systemTemp.createTemp('noted_unreadable');
    store = _Store(await Directory('${root.path}/pages').create());
    await store.save(_page(_here, 'Here', 0, [_plan(), if (map) _map()]));
    await store.save(_page(_bad, 'Secret offer', 1, [shellNote(_badBox, 'Zebra')]));
    if (other) await store.save(_page(_other, 'Other', 2, []));
    nb = _Notebook(
      store,
      buildModules(),
      recoveryDirectory: Directory(recovery().path),
      bindersFile: File('${root.path}/binders.json'),
    );
    await nb.load();
    await nb.open(_here);
  }

  Future<void> remove() async {
    store.failWith = null;
    await nb.flush();
    nb.dispose();
    await deleteTestFolder(root);
  }

  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 8; i++) {
      await t.pump(const Duration(milliseconds: 100));
      await t.runAsync(() => realIoPause(30));
    }
  }

  Future<void> until(WidgetTester t, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await t.pump(const Duration(milliseconds: 50));
      await t.runAsync(() => realIoPause(30));
    }
    await settle(t);
  }

  Future<void> start(WidgetTester t, {bool map = false}) async {
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.runAsync(() => make(map: map));
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: noteLocalizationsDelegates,
        home: Home(notebook: nb),
      ),
    );
    await settle(t);
  }

  Future<void> finish(WidgetTester t) async {
    store.failWith = null;
    await t.pumpWidget(const SizedBox());
    await settleSaves(t, nb);
    await t.runAsync(() async {
      nb.dispose();
      await deleteTestFolder(root);
    });
  }

  Future<void> follow(WidgetTester t, String href) async {
    unawaited(openLink(href, context: t.element(find.byType(PageCanvas))));
    await settle(t);
  }

  Future<void> focusNote(WidgetTester t) async {
    expect(nb.current!.enterFocusView(_edited), isTrue);
    await settle(t);
  }

  Future<void> pressPin(WidgetTester t) async {
    expect(nb.current!.enterFocusView(_planBox), isTrue);
    await settle(t);
    final plan = t.state<PlanBoxViewState>(find.byType(PlanBoxView)).plan!..select(['p']);
    unawaited(plan.openLink());
    await settle(t);
  }

  Future<void> pressMapPin(WidgetTester t) async {
    expect(nb.current!.enterFocusView(_mapBox), isTrue);
    await settle(t);
    final map = t.state<MapBoxViewState>(find.byType(MapBoxView)).map!..selectPin('p');
    unawaited(map.openPinLink());
    await settle(t);
  }

  // Each place a page opens from. The page can be read until [harm].
  final places = <String, Future<void> Function(WidgetTester t, VoidCallback harm)>{
    'a note link': (t, harm) async {
      harm();
      await follow(t, notedPageLink(_bad));
    },
    'a box link': (t, harm) async {
      nb.beforeOpen = harm;
      await follow(t, notedBoxLink(_badBox));
    },
    'a note link in Focus view': (t, harm) async {
      await focusNote(t);
      harm();
      await follow(t, notedPageLink(_bad));
    },
    'a box link in Focus view': (t, harm) async {
      await focusNote(t);
      nb.beforeOpen = harm;
      await follow(t, notedBoxLink(_badBox));
    },
    'a pin': (t, harm) async {
      harm();
      await pressPin(t);
    },
    'a search result': (t, harm) async {
      await t.enterText(find.byKey(const ValueKey('search-field')), 'Zebra');
      final result = find.byKey(const ValueKey('search-result-$_bad-$_badBox'));
      await until(t, () => result.evaluate().isNotEmpty);
      harm();
      await t.tap(result);
      await settle(t);
    },
    'the kept changes notice': (t, harm) async {
      nb.kept.add(const KeptNotice(pageId: _bad, title: 'Secret offer', reason: 'it could not be saved'));
      await settle(t);
      harm();
      await t.tap(find.text('Show'));
      await settle(t);
    },
  };

  final harms = <String, (String, VoidCallback)>{
    'damaged': (_damaged, () => damage(_bad)),
    'locked': (_locked, () => store.locked.add(_bad)),
    'swapped': (_otherPage, () => file(_bad).writeAsStringSync(file(_other).readAsStringSync())),
    'downloading': (_downloading, () => store.online.add(_bad)),
  };

  for (final MapEntry(key: place, value: go) in places.entries) {
    for (final MapEntry(key: kind, value: (message, harm)) in harms.entries) {
      // The other two are read the same way from everywhere.
      if (place != 'a note link' && !const {'damaged', 'locked'}.contains(kind)) continue;
      testWidgets('$place to a $kind page tells it, and the page left is back with its edits', (t) async {
        await start(t);
        const edit = _edited;
        nb.current!.insertBox(shellNote(edit, 'Edited', at: const Bounds(600, 40, 300, 40)));
        await go(t, harm);
        final said = place == 'a pin' ? ActivePlan.linkNotice : message;
        await until(t, () => nb.currentId == _here && find.text(said).evaluate().isNotEmpty);
        expect(find.text(said), findsOneWidget);
        final bars = t.widgetList<Text>(find.descendant(of: find.byType(SnackBar), matching: find.byType(Text)));
        expect([for (final b in bars) b.data].join(), isNot(anyOf(contains(root.path), contains('Secret'))));
        expect(nb.currentId, _here);
        expect(nb.current!.page.node(edit), isA<BoxRecord>());
        expect(nb.current!.readOnly, isFalse);
        expect(find.byType(PageCanvas), findsOneWidget);
        expect(file(_here).readAsStringSync(), contains(edit));
        expect(t.takeException(), isNull);
        await finish(t);
      });
    }
  }

  for (final (kind, harm) in <(String, VoidCallback)>[
    ('missing', () => file(_bad).deleteSync()),
    ('damaged', () => damage(_bad)),
    ('denied', () => store.locked.add(_bad)),
  ]) {
    testWidgets('a pin says only that its page isn\'t available: $kind', (t) async {
      await start(t);
      harm();
      await pressPin(t);
      await until(t, () => nb.currentId == _here && find.byType(SnackBar).evaluate().isNotEmpty);
      final said = t.widgetList<Text>(find.descendant(of: find.byType(SnackBar), matching: find.byType(Text)));
      expect([for (final text in said) text.data], ["This page isn't available."]);
      expect(find.text(ActivePlan.linkNotice), findsOneWidget);
      expect(nb.currentId, _here);
      await finish(t);
    });

    testWidgets('a map pin says only that its page isn\'t available: $kind', (t) async {
      await start(t, map: true);
      harm();
      await pressMapPin(t);
      await until(t, () => nb.currentId == _here && find.byType(SnackBar).evaluate().isNotEmpty);
      final said = t.widgetList<Text>(find.descendant(of: find.byType(SnackBar), matching: find.byType(Text)));
      expect([for (final text in said) text.data], ["This page isn't available."]);
      expect(nb.currentId, _here);
      await finish(t);
    });
  }

  testWidgets('a link to a box that may be on a page that can\'t be read is not called gone', (t) async {
    await start(t);
    damage(_bad);
    await follow(t, notedBoxLink(_badBox));
    await until(t, () => find.byType(SnackBar).evaluate().isNotEmpty);
    expect(find.text(pageUnavailableNotice), findsOneWidget);
    expect(nb.currentId, _here);
    await finish(t);
  });

  for (final (place, go) in [
    ('a pin', pressPin),
    ('a note link', (WidgetTester t) => follow(t, notedPageLink(_bad))),
  ]) {
    testWidgets('staying on the page when asked says nothing: $place', (t) async {
      await start(t);
      var asked = 0;
      nb.questioner = (q, title) async {
        asked++;
        return false;
      };
      recovery().writeAsStringSync('in the way');
      store.failWith = accessDenied();
      const edit = 'b100000000000003';
        nb.current!.insertBox(shellNote(edit, 'Edited', at: const Bounds(600, 40, 300, 40)));
      await go(t);
      await until(t, () => asked > 0);
      expect(asked, 1);
      expect(nb.currentId, _here);
      expect(nb.current!.page.node(edit), isA<BoxRecord>());
      expect(find.byType(SnackBar), findsNothing);
      expect(find.text(ActivePlan.linkNotice), findsNothing);
      nb.current!.leaveFocusView();
      recovery().deleteSync();
      await finish(t);
    });
  }

  test('a link answers that the user stayed, for a page and for a box', () async {
    await make();
    addTearDown(remove);
    nb.questioner = (q, title) async => false;
    recovery().writeAsStringSync('in the way');
    store.failWith = accessDenied();
    nb.current!.insertBox(shellNote('b100000000000003', 'Edited'));
    final reveals = ValueNotifier<BoxRevealRequest?>(null);
    addTearDown(reveals.dispose);
    final problems = <String>[];
    final host = NotebookLinkHost(nb, reveals: reveals, onProblem: problems.add);
    for (final link in const [NotedLink(NotedLinkKind.page, _bad), NotedLink(NotedLinkKind.box, _badBox)]) {
      expect(await host.open(link), NotedLinkResult.cancelled, reason: link.href);
    }
    expect((nb.currentId, reveals.value), (_here, null));
    expect(problems, isEmpty);
    recovery().deleteSync();
  });

  group('the page left can\'t be opened again either', () {
    Matcher told(String message) => throwsA(isA<NotebookException>().having((e) => e.message, 'message', message));

    test('another page is shown', () async {
      await make();
      addTearDown(remove);
      damage(_bad);
      store.locked.add(_here);
      await expectLater(nb.open(_bad), told(_damaged));
      expect(nb.currentId, _other);
    });

    test('with no other page nothing is written, and the next open works', () async {
      await make(other: false);
      addTearDown(remove);
      damage(_bad);
      store.locked.add(_here);
      final names = [for (final f in store.directory.listSync()) f.path]..sort();
      await expectLater(nb.open(_bad), told(_damaged));
      expect(nb.current, isNull);
      expect([for (final f in store.directory.listSync()) f.path]..sort(), names);
      expect(file(_bad).readAsStringSync(), '{"nodes": [');
      await expectLater(nb.open(_bad), told(_damaged));
      store.locked.clear();
      await nb.open(_here);
      expect(nb.currentId, _here);
    });
  });

  test('a page opened while the page left is opened again keeps the screen', () async {
    await make();
    addTearDown(remove);
    damage(_bad);
    Future<void>? newer;
    var reads = 0;
    nb.syncHook = (point, path) async {
      if (point == 'open-read' && path == store.pathFor(_here) && reads++ == 0) newer = nb.open(_other);
    };
    await expectLater(nb.open(_bad), throwsA(isA<NotebookException>()));
    expect(newer, isNotNull);
    await newer;
    expect(nb.currentId, _other);
  });

  group('a page that fails to open while another open is under way', () {
    // Opens [first]; [then] runs once, when the file [at] has been read.
    Future<void> during(String first, String at, void Function() then) async {
      var ran = false;
      nb.syncHook = (point, path) async {
        if (ran || point != 'open-read' || path != store.pathFor(at)) return;
        ran = true;
        // Outside the job the read runs in.
        Zone.root.run(then);
      };
      await nb.open(first).catchError((Object _) {}, test: (e) => e is NotebookException);
      expect(ran, isTrue);
    }

    late Future<Object?> failed;
    Future<Object?> open(String id) => nb.open(id).then<Object?>((_) => null, onError: (Object e) => e);
    Future<void> isTold() async => expect('${await failed}', _damaged);

    setUp(() async {
      await make();
      damage(_bad);
    });
    tearDown(() => remove());

    test('brings back the page that was on screen', () async {
      nb.current!.insertBox(shellNote('b100000000000003', 'Edited'));
      await during(_other, _other, () => failed = open(_bad));
      await isTold();
      expect(nb.currentId, _here);
      expect(nb.current!.page.node('b100000000000003'), isA<BoxRecord>());
    });

    test('brings it back when it was being opened again', () async {
      damage(_other);
      await during(_other, _here, () => failed = open(_bad));
      await isTold();
      expect(nb.currentId, _here);
    });

    test('shows another page when that one can\'t be read any more', () async {
      await during(_other, _other, () {
        store.locked.add(_here);
        failed = open(_bad);
      });
      await isTold();
      expect(nb.currentId, _other);
    });

    test('shows another page when that one is deleted meanwhile', () async {
      late Future<void> deleted;
      await during(_other, _other, () {
        failed = open(_bad);
        deleted = nb.delete(_here);
      });
      await isTold();
      await deleted;
      expect(nb.currentId, _other);
    });

    test('leaves the screen to a newer open', () async {
      late Future<Object?> newest;
      await during(_other, _other, () {
        failed = open(_bad);
        newest = open(_other);
      });
      await failed;
      expect(await newest, isNull);
      expect(nb.currentId, _other);
    });
  });

  test('a page from a newer Noted is told as that', () async {
    await make();
    addTearDown(remove);
    final json = file(_bad).readAsStringSync();
    file(_bad).writeAsStringSync(json.replaceFirst('"format":$pageFormatVersion', '"format":${pageFormatVersion + 1}'));
    expect(file(_bad).readAsStringSync(), isNot(json));
    await expectLater(
      nb.open(_bad),
      throwsA(
        isA<NotebookException>().having((e) => e.message, 'message', 'That page is from a newer version of Noted.'),
      ),
    );
    expect(nb.currentId, _here);
  });
}
