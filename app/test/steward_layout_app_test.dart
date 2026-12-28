// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_mcp/noted_mcp.dart';

import 'support/notebook_folder.dart';

// Steward pages use managed layout (run 2026-12-14-02, task 2) through the
// running app: create_page makes a managed page, set_page_layout brings the
// steward's boxes in (page open and page closed), and move_box with an area
// brings in one held box.

void main() {
  late Directory root;
  late Directory data;
  late Notebook nb;
  late AiAccessService service;
  late String binderPath;
  late String code;
  late String pageS; // the steward page
  var disposed = false;

  Future<AiLinkResponse> tool(String op, [Map<String, Object?> args = const {}, String? as]) =>
      nb.handleAiLink(AiLinkSteward(code: as ?? code, session: 's', app: 'Test', stewardOp: op, args: args));

  Future<Map<String, Object?>> ok(String op, [Map<String, Object?> args = const {}]) async {
    final r = await tool(op, args);
    expect(r, isA<AiLinkStewardDone>(), reason: '$op: $r');
    return (r as AiLinkStewardDone).result;
  }

  Notebook newNotebook() => Notebook(
    PageStore(Directory('${data.path}/pages')..createSync(recursive: true)),
    buildModules(aiAccess: service),
    saveDelay: Duration.zero,
    bindersFile: File('${data.path}/binders.json'),
    aiAccess: service,
  );

  setUp(() async {
    disposed = false;
    root = await Directory.systemTemp.createTemp('noted_steward_layout');
    data = await Directory('${root.path}/data').create();
    service = AiAccessService(dataFolder: data);
    nb = newNotebook();
    nb.aiApprover = (r) async => true;
    await nb.load();
    final folder = await Directory('${root.path}/Work').create();
    binderPath = (await nb.addBinder(folder.path)).path;
    await nb.setBinderAiAccess(binderPath, AiAccess.open);
    pageS = await nb.createPage(binderPath: binderPath);
    await nb.open(pageS);
    await nb.insertSteward();
    final stewardBox = nb.current!.page.nodes.whereType<BoxRecord>().firstWhere((n) => n.typeId == stewardBoxTypeId).id;
    code = await nb.connectSteward(stewardBox, 'Mine');
    final info = await tool('steward_info');
    expect(info.ok, isTrue, reason: '$info');
    await nb.setStewardClosedWrites(stewardBox, true);
    await nb.flush();
  });
  tearDown(() async {
    if (!disposed) {
      await nb.flush();
      nb.dispose();
    }
    service.dispose();
    await deleteTestFolder(root);
  });


  File fileOf(String id) => File('$binderPath/$id.canvas');

  NotedPage onDisk(String id) => readPage(fileOf(id).readAsStringSync());

  bool intersects(Bounds a, Bounds b) => a.x < b.right && b.x < a.right && a.y < b.bottom && b.y < a.bottom;

  void expectNoOverlap(NotedPage p, String why) {
    final boxes = p.nodes.whereType<BoxRecord>().toList();
    for (final x in boxes) {
      for (final y in boxes) {
        if (x.id != y.id) expect(intersects(x.bounds, y.bounds), isFalse, reason: '$why: ${x.snapshotText} and ${y.snapshotText}');
      }
    }
  }

  // A page the user made, with steward notes at the given bounds (a note's
  // height is set as given); closed again: the steward page is open.
  Future<(String, Map<String, String>)> freePageWith(List<(String, Bounds)> boxes, {bool keepOpen = false}) async {
    final page = await nb.createPage(binderPath: binderPath);
    await nb.open(page);
    final ids = <String, String>{};
    for (final (label, b) in boxes) {
      final made = await ok('create_box', {'page_id': page, 'content': label, 'x': b.x, 'y': b.y, 'width': b.width});
      final id = made['box']! as String;
      nb.current!.requestBounds(id, b);
      ids[label] = id;
    }
    await nb.flush();
    if (!keepOpen) await nb.open(pageS);
    return (page, ids);
  }

  String content(BoxRecord b) => b.snapshotText;

  // label -> (area, x, y, width, height), and the flow's order of labels.
  Map<String, Object?> shape(NotedPage p) {
    final boxes = p.nodes.whereType<BoxRecord>().toList();
    final flow = [for (final b in boxes) if (b.layout != null && !b.layout!.pinned) b]
      ..sort((a, b) {
        final c = compareOrderKeys(a.layout!.order, b.layout!.order);
        return c != 0 ? c : a.id.compareTo(b.id);
      });
    return {
      'managed': p.meta.isManaged,
      'order': [for (final b in flow) content(b)],
      'boxes': {
        for (final b in boxes)
          content(b): [b.layout?.area?.name, b.layout?.estimated, b.bounds.x, b.bounds.y, b.bounds.width, b.bounds.height],
      },
    };
  }

  // The overlapping fixture of the three paths: three boxes that share a y,
  // and two between two layout boxes the page already had.
  Future<String> fixturePage() async {
    final created = await ok('create_page', {'title': 'Fix'});
    final page = created['page']! as String;
    await ok('create_box', {'page_id': page, 'content': 'e1'});
    await ok('create_box', {'page_id': page, 'content': 'e2'});
    // The page turns free again (the user's choice), then more boxes land on it.
    await nb.open(page);
    nb.current!.setManaged(false);
    await nb.flush();
    final specs = <(String, Bounds)>[
      ('t3', const Bounds(300, 300, 280, 120)),
      ('t1', const Bounds(100, 300, 280, 120)),
      ('t2', const Bounds(200, 300, 280, 120)),
      ('n2', const Bounds(30, 30, 300, 100)),
      ('n1', const Bounds(10, 20, 300, 100)),
      ('wide', const Bounds(40, 700, 900, 60)),
      ('far', const Bounds(800, 100, 300, 90)),
      ('mm', const Bounds(0, 900, 760, 40)),
    ];
    for (final (label, b) in specs) {
      final made = await ok('create_box', {'page_id': page, 'content': label, 'x': b.x, 'y': b.y, 'width': b.width});
      nb.current!.requestBounds(made['box']! as String, b);
    }
    await nb.flush();
    // What a page that was managed, then free, holds: a steward box that grew, one
    // that no longer matches its columns, and a layout box of the user.
    var p = onDisk(page);
    BoxRecord byText(String t) => p.nodes.whereType<BoxRecord>().firstWhere((b) => b.snapshotText == t);
    final grown = byText('e2');
    final mismatched = byText('mm');
    p = p
        .replaceNode(grown.withBounds(Bounds(grown.bounds.x, grown.bounds.y, grown.bounds.width, 260)))
        .replaceNode(mismatched.withRawLayout(BoxLayout(area: LayoutArea.main, order: 'zz').toRaw()).withBounds(const Bounds(50, 900, 700, 40)))
        .insertNode(
          BoxRecord.create(
            id: 'userlayout',
            typeId: 'noted.note',
            dataVersion: 1,
            bounds: Bounds(LayoutArea.side.x, 0, LayoutArea.side.width, 80),
            data: RawJson.encode({
              'document': {'type': 'page', 'children': <Object?>[]},
            }),
            snapshotText: 'ub',
            rev: 'r-ub',
          ).withRawLayout(BoxLayout(area: LayoutArea.side, order: 'm').toRaw()),
        );
    fileOf(page).writeAsStringSync(writePage(p));
    await nb.open(pageS);
    return page;
  }

  group('create_page', () {
    test('a page a steward makes is managed in its first bytes, with the page open or not; one the user makes is not', () async {
      for (final open in [pageS, null]) {
        if (open == null) {
          final other = await nb.createPage(binderPath: binderPath);
          await nb.open(other);
        }
        final made = await ok('create_page', {'title': 'From a steward'});
        final text = fileOf(made['page']! as String).readAsStringSync();
        expect(readPage(text).meta.isManaged, isTrue, reason: 'in the file as first written, open: $open');
      }
      final user = await nb.createPage(binderPath: binderPath);
      await nb.flush();
      expect(onDisk(user).meta.isManaged, isFalse, reason: 'guard: a page the user makes stays free');
    });
  });

  group('set_page_layout over the link', () {
    for (final open in [true, false]) {
      test('page ${open ? 'open' : 'closed'}: overlapping steward boxes do not intersect in the written bytes, nor after measuring and a reload', () async {
        final (page, ids) = await freePageWith([
          ('a', const Bounds(10, 10, 300, 200)),
          ('b', const Bounds(20, 20, 300, 200)),
          ('c', const Bounds(30, 30, 300, 200)),
          ('d', const Bounds(900, 0, 200, 120)),
        ], keepOpen: open);
        final r = await ok('set_page_layout', {'page_id': page, 'layout': 'managed'});
        expect(r, {'page': page, 'adopted': 4, 'held': 0, 'unconfirmed': 0, 'held_boxes': <Object?>[]});
        await nb.flush();
        final written = onDisk(page);
        expect(written.meta.isManaged, isTrue);
        expectNoOverlap(written, 'written bytes');
        // Measuring: the app learns the real heights, larger and smaller than the estimate.
        await nb.open(page);
        final rnd = Random(open ? 1 : 2);
        for (final id in ids.values) {
          final b = (nb.current!.page.node(id)! as BoxRecord).bounds;
          nb.current!.requestBounds(id, Bounds(b.x, b.y, b.width, 40.0 + rnd.nextInt(400)));
        }
        expectNoOverlap(nb.current!.page, 'after measuring');
        await nb.flush();
        expectNoOverlap(onDisk(page), 'after measuring, saved');
        final fresh = newNotebook();
        await fresh.load();
        await fresh.open(page);
        expectNoOverlap(fresh.current!.page, 'reloaded');
        await fresh.flush();
        fresh.dispose();
      });
    }

    test('the open page, the closed page and the closed server give the same flow order, columns and bounds', () async {
      final a = await fixturePage(), b = await fixturePage(), c = await fixturePage();
      await nb.open(a);
      await ok('set_page_layout', {'page_id': a, 'layout': 'managed'});
      await nb.open(pageS);
      await ok('set_page_layout', {'page_id': b, 'layout': 'managed'});
      await nb.flush();
      nb.dispose();
      disposed = true;
      // The closed server: nothing running, the lock file the app would leave.
      File('${data.path}/noted-running.lock').writeAsStringSync('');
      final out = await NotedToolbox(
        data,
        session: 's',
        app: 'Test App',
        greetingTimeout: const Duration(milliseconds: 500),
        responseTimeout: const Duration(seconds: 5),
      ).steward('set_page_layout', code: code, args: {'page_id': c, 'layout': 'managed'});
      expect(out.isError, isFalse, reason: out.text);
      final shapes = [shape(onDisk(a)), shape(onDisk(b)), shape(onDisk(c))];
      expect(shapes[0]['managed'], isTrue);
      // The user's own layout box (ub) takes its turn wherever its order key falls.
      expect((shapes[0]['order']! as List).where((l) => l != 'ub'), ['e1', 'n1', 'n2', 'e2', 'far', 't1', 't2', 't3', 'wide', 'mm']);
      expect((shapes[0]['boxes']! as Map)['e2'], isNotNull);
      expect(shapes[1], shapes[0], reason: 'closed page through the app');
      expect(shapes[2], shapes[0], reason: 'closed server');
      // (y, x, id): the three that share a y by x; the two new ones between e1 and e2.
      final order = shapes[0]['order']! as List;
      expect(order.indexOf('e1') < order.indexOf('n1'), isTrue);
      expect(order.indexOf('n1') < order.indexOf('n2'), isTrue);
      expect(order.indexOf('n2') < order.indexOf('e2'), isTrue);
      expect([order.indexOf('t1'), order.indexOf('t2'), order.indexOf('t3')], isNotEmpty);
      expect(order.indexOf('t1') < order.indexOf('t2') && order.indexOf('t2') < order.indexOf('t3'), isTrue);
    });
  });

  group('the open page', () {
    // A page that was managed, then free: a user's layout box, a steward box that
    // grew, one that no longer matches its columns, a fixed-height one that is held.
    Future<(String, Map<String, String>)> mixedPage() async {
      final (page, ids) = await freePageWith([
        ('grown', const Bounds(0, 0, 760, 40)),
        ('moved', const Bounds(0, 100, 760, 40)),
        ('fixed', const Bounds(30, 500, 300, 60)),
        ('held', const Bounds(60, 520, 300, 60)),
      ]);
      var p = onDisk(page);
      final user = BoxRecord.create(
        id: 'userbox',
        typeId: 'noted.note',
        dataVersion: 1,
        bounds: Bounds(LayoutArea.side.x, 0, LayoutArea.side.width, 80),
        data: RawJson.encode({
          'document': {'type': 'page', 'children': <Object?>[]},
        }),
        snapshotText: 'the user',
        rev: 'r-user',
      ).withRawLayout(BoxLayout(area: LayoutArea.side, order: 'm').toRaw());
      // A well-formed layout of the user that no longer matches its columns: the
      // reflow moves it, so undo must give back the box as it was before the reflow.
      final odd = BoxRecord.create(
        id: 'userodd',
        typeId: 'noted.note',
        dataVersion: 1,
        bounds: const Bounds(123, 700, 111, 50),
        data: RawJson.encode({
          'document': {'type': 'page', 'children': <Object?>[]},
        }),
        snapshotText: 'the odd one',
        rev: 'r-odd',
      ).withRawLayout(BoxLayout(area: LayoutArea.main, order: 'n').toRaw());
      BoxRecord at(String label) => p.node(ids[label]!)! as BoxRecord;
      p = p
          .insertNode(user)
          .insertNode(odd)
          .replaceNode(at('grown').withRawLayout(BoxLayout(area: LayoutArea.main, order: 'a').toRaw()).withBounds(const Bounds(0, 0, 760, 300)))
          .replaceNode(at('moved').withRawLayout(BoxLayout(area: LayoutArea.main, order: 'b').toRaw()).withBounds(const Bounds(50, 100, 700, 40)))
          .replaceNode(at('fixed').withFixedHeight(true));
      fileOf(page).writeAsStringSync(writePage(p));
      return (page, ids);
    }

    Map<String, Object?> state(NotedPage p) => {
      'header': p.meta.rawLayoutMode?.text,
      'boxes': {
        for (final b in p.nodes.whereType<BoxRecord>())
          b.id: [b.bounds.toString(), b.rawLayout?.text, b.fixedHeight],
      },
    };

    test('the switch is one undo step: the header, every y and every layout come back, a fixedHeight box keeps it; redo and reload agree', () async {
      final (page, ids) = await mixedPage();
      // The page reads from disk again: nothing of it is cached.
      await nb.open(page);
      final c = nb.current!;
      final before = state(c.page);
      final userBytes = c.page.node('userbox')!.toRaw().text;
      expect(await ok('set_page_layout', {'page_id': page, 'layout': 'managed'}), containsPair('adopted', 3));
      final after = state(c.page);
      expect(after['header'], isNotNull);
      expect(c.page.node('userbox')!.toRaw().text, userBytes, reason: 'the user\'s layout box keeps its bytes');
      expect((c.page.node(ids['fixed']!)! as BoxRecord).fixedHeight, isTrue);
      expect((c.page.node(ids['fixed']!)! as BoxRecord).layout!.estimated, isFalse, reason: 'a fixedHeight box is never marked');
      expect((c.page.node(ids['moved']!)! as BoxRecord).layout!.order, isNot('b'), reason: 'a layout that no longer matches is a new one');
      await nb.flush();
      expect(state(onDisk(page)), after, reason: 'saved');
      expectNoOverlap(c.page, 'after the switch');

      c.undo();
      expect(state(c.page), before, reason: 'undo: the header, every y, every layout, fixedHeight');
      await nb.flush();
      expect(state(onDisk(page)), before, reason: 'undo, saved');
      final reloaded = newNotebook();
      await reloaded.load();
      await reloaded.open(page);
      expect(state(reloaded.current!.page), before, reason: 'undo, reloaded');
      await reloaded.flush();
      reloaded.dispose();
      c.redo();
      expect(state(c.page), after, reason: 'redo');
      await nb.flush();
      final fresh = newNotebook();
      await fresh.load();
      await fresh.open(page);
      expect(state(fresh.current!.page), after, reason: 'redo, reloaded');
      await fresh.flush();
      fresh.dispose();
    });

    test('undo after one box was changed by another device: the others come back and that one stays', () async {
      final (page, ids) = await mixedPage();
      await nb.open(page);
      final c = nb.current!;
      final before = state(c.page);
      await ok('set_page_layout', {'page_id': page, 'layout': 'managed'});
      // Another device resized `held` (a real change, taken in as an outside edit).
      final theirs = (c.page.node(ids['held']!)! as BoxRecord);
      final changed = theirs.withBounds(Bounds(theirs.bounds.x, theirs.bounds.y, theirs.bounds.width, theirs.bounds.height + 77));
      c.applyExternal(c.page.replaceNode(changed));
      // The first press drops the steps that went stale; the second undoes the rest.
      c.undo();
      c.undo();
      final now = state(c.page);
      expect((now['boxes']! as Map)[ids['grown']!], (before['boxes']! as Map)[ids['grown']!]);
      expect((now['boxes']! as Map)[ids['moved']!], (before['boxes']! as Map)[ids['moved']!]);
      expect(now['header'], before['header']);
      expect((c.page.node(ids['held']!)! as BoxRecord).bounds.height, changed.bounds.height, reason: 'what the other device changed stays');
      await nb.flush();
      expect(state(onDisk(page)), now);
    });

    test('busy, and nothing changes, during a drag, during a pen stroke and while an adoptable box is edited', () async {
      final (page, ids) = await freePageWith([('a', const Bounds(0, 0, 300, 100)), ('b', const Bounds(10, 10, 300, 100))], keepOpen: true);
      final c = nb.current!;
      final before = writePage(c.page);
      Future<void> busy(String why) async {
        final r = await tool('set_page_layout', {'page_id': page, 'layout': 'managed'});
        expect(r, isA<AiLinkError>(), reason: why);
        expect((r as AiLinkError).code, AiLinkCode.busy, reason: why);
        expect(writePage(c.page), before, reason: '$why: nothing changed');
        expect(c.page.meta.isManaged, isFalse);
      }

      c.beginGesture(ids['a']!);
      await busy('a drag');
      c.endGesture(ids['a']!);
      c.beginToolSession();
      await busy('a pen stroke');
      c.endToolSession();
      c.setEditing(ids['b']!, true);
      await busy('an adoptable box is edited');
      c.setEditing(ids['b']!, false);
      final r = await tool('set_page_layout', {'page_id': page, 'layout': 'managed'});
      expect(r, isA<AiLinkStewardDone>(), reason: '$r');
    });

    test('a box the switch would not take, edited, does not stop it', () async {
      final (page, ids) = await freePageWith([('a', const Bounds(0, 0, 300, 100))], keepOpen: true);
      final c = nb.current!;
      c.insertBox(
        createBox(nb.modules.codecs.codecFor('noted.note')!, const Bounds(400, 0, 200, 100)).withId('usersbox'),
      );
      c.setEditing('usersbox', true);
      final r = await tool('set_page_layout', {'page_id': page, 'layout': 'managed'});
      expect(r, isA<AiLinkStewardDone>(), reason: '$r');
      expect((c.page.node('usersbox')! as BoxRecord).layout, isNull);
      expect((c.page.node(ids['a']!)! as BoxRecord).layout, isNotNull);
    });
  });

  group('refusals', () {
    test('free layout and the page checks, each beside an accepted call; an already managed page is unchanged', () async {
      final (page, _) = await freePageWith([('a', const Bounds(0, 0, 300, 100))]);
      final free = await tool('set_page_layout', {'page_id': page, 'layout': 'free'});
      expect(free, isA<AiLinkError>());
      expect((free as AiLinkError).code, AiLinkCode.badRequest);
      expect(free.message, stewardLayoutFreeText);
      expect(onDisk(page).meta.isManaged, isFalse);
      // A page this steward doesn't reach.
      await nb.setAiAccess(page, AiAccess.guarded);
      final unreached = await tool('set_page_layout', {'page_id': page, 'layout': 'managed'});
      expect(unreached, isA<AiLinkError>());
      expect(onDisk(page).meta.isManaged, isFalse);
      await nb.setAiAccess(page, null);
      // A code that is not this binder's steward code: a Writer code of an AI box.
      final created = await ok('create_ai_box', {'page_id': pageS});
      final aiBox = created['box']! as String;
      final writer = await service.connect(aiBox, role: AiCodeRole.writer, label: 'w');
      final reader = await service.connect(aiBox, role: AiCodeRole.reader, label: 'r');
      for (final other in [writer, reader, 'noted_${'0' * 16}_${'x' * 43}']) {
        final r = await tool('set_page_layout', {'page_id': page, 'layout': 'managed'}, other);
        expect(r, isA<AiLinkError>(), reason: other);
        expect((r as AiLinkError).code, AiLinkCode.badCode, reason: '$other: no steward code');
        expect(r.message, AiLinkCode.badCode.defaultMessage);
        final m = await tool('move_box', {'page_id': page, 'box_id': 'nobox', 'area': 'main'}, other);
        expect(m, isA<AiLinkError>(), reason: other);
        expect((m as AiLinkError).code, AiLinkCode.badCode, reason: '$other: move_box');
        expect(onDisk(page).meta.isManaged, isFalse, reason: other);
      }
      // An Organize code of another binder: valid there, it reaches nothing here.
      final folder2 = await Directory('${root.path}/Other').create();
      final binder2 = (await nb.addBinder(folder2.path)).path;
      await nb.setBinderAiAccess(binder2, AiAccess.open);
      final page2 = await nb.createPage(binderPath: binder2);
      await nb.open(page2);
      await nb.insertSteward();
      final box2 = nb.current!.page.nodes.whereType<BoxRecord>().firstWhere((x) => x.typeId == stewardBoxTypeId).id;
      final code2 = await nb.connectSteward(box2, 'Other');
      expect((await tool('steward_info', const {}, code2)).ok, isTrue);
      await nb.flush();
      await nb.open(pageS);
      final foreign = await tool('set_page_layout', {'page_id': page, 'layout': 'managed'}, code2);
      expect(foreign, isA<AiLinkError>());
      expect((foreign as AiLinkError).code, AiLinkCode.noBox, reason: foreign.message);
      expect(onDisk(page).meta.isManaged, isFalse);
      final accepted = await ok('set_page_layout', {'page_id': page, 'layout': 'managed'});
      expect(accepted['adopted'], 1);
      // Already managed: nothing changes and the answer is the same.
      await nb.flush();
      final bytes = fileOf(page).readAsBytesSync();
      final again = await ok('set_page_layout', {'page_id': page, 'layout': 'managed'});
      expect(again, {'page': page, 'adopted': 0, 'held': 0, 'unconfirmed': 0, 'held_boxes': <Object?>[]});
      await nb.flush();
      expect(fileOf(page).readAsBytesSync(), bytes);
    });
  });

  group('move_box with an area', () {
    // A managed page with a steward note the user dragged out.
    Future<(String, String, String)> heldOnManaged({required bool open}) async {
      final made = await ok('create_page', {'title': 'M'});
      final page = made['page']! as String;
      final one = (await ok('create_box', {'page_id': page, 'content': 'one'}))['box']! as String;
      final held = (await ok('create_box', {'page_id': page, 'content': 'held'}))['box']! as String;
      await nb.open(page);
      final c = nb.current!;
      c.beginGesture(held);
      c.updateGesture(held, const Bounds(30, 20, 200, 60));
      c.endGesture(held);
      expect((c.page.node(held)! as BoxRecord).layout, isNull);
      await nb.flush();
      if (!open) await nb.open(pageS);
      return (page, one, held);
    }

    for (final open in [true, false]) {
      test('page ${open ? 'open' : 'closed'}: brings a held box in under a fresh rev; the answer names the area${open ? ', and undo makes it held again' : ''}', () async {
        final (page, one, held) = await heldOnManaged(open: open);
        final oldRev = (onDisk(page).node(held)! as BoxRecord).rev;
        final r = await ok('move_box', {'page_id': page, 'box_id': held, 'area': 'side', 'y': 0});
        expect(r['area'], 'side');
        await nb.flush();
        final b = onDisk(page).node(held)! as BoxRecord;
        expect(b.layout!.area, LayoutArea.side);
        expect(b.bounds.x, LayoutArea.side.x);
        expect(b.rev, isNot(oldRev));
        expect((onDisk(page).node(one)! as BoxRecord).layout!.area, LayoutArea.main);
        if (open) {
          final c = nb.current!;
          c.undo();
          expect((c.page.node(held)! as BoxRecord).layout, isNull);
          expect((c.page.node(held)! as BoxRecord).bounds.x, 30);
        }
      });
    }

    for (final open in [true, false]) {
      test('page ${open ? 'open' : 'closed'}: a held box with y between two flow boxes takes its place between them', () async {
        final made = await ok('create_page', {'title': 'H'});
        final page = made['page']! as String;
        final one = (await ok('create_box', {'page_id': page, 'content': 'one'}))['box']! as String;
        final two = (await ok('create_box', {'page_id': page, 'content': 'two'}))['box']! as String;
        final held = (await ok('create_box', {'page_id': page, 'content': 'held'}))['box']! as String;
        await nb.open(page);
        final c = nb.current!;
        // The user drags it far below: its own y would put it last.
        c.beginGesture(held);
        c.updateGesture(held, const Bounds(30, 5000, 200, 60));
        c.endGesture(held);
        expect((c.page.node(held)! as BoxRecord).layout, isNull);
        await nb.flush();
        if (!open) await nb.open(pageS);
        final y1 = (onDisk(page).node(one)! as BoxRecord).bounds.y;
        final y2 = (onDisk(page).node(two)! as BoxRecord).bounds.y;
        expect(y2, greaterThan(y1));
        final r = await ok('move_box', {'page_id': page, 'box_id': held, 'area': 'main', 'y': y1 + 1});
        expect(r['area'], 'main');
        await nb.flush();
        final p = onDisk(page);
        expect(shape(p)['order'], ['one', 'held', 'two'], reason: 'its place is the hint, not its own y');
        expectNoOverlap(p, 'after the hint');
      });
    }

    for (final open in [true, false]) {
      test('page ${open ? 'open' : 'closed'}: a held box in conflict is not_writable${open ? ', one being edited busy' : ''}', () async {
        final (page, _, held) = await heldOnManaged(open: true);
        Future<AiLinkCode> refusal() async =>
            ((await tool('move_box', {'page_id': page, 'box_id': held, 'area': 'side'})) as AiLinkError).code;
        final c = nb.current!;
        if (open) {
          c.setEditing(held, true);
          expect(await refusal(), AiLinkCode.busy);
          c.setEditing(held, false);
        }
        final box = c.page.node(held)! as BoxRecord;
        c.delete(held);
        c.insertBox(box.withConflict(BoxConflict.deleted(at: 5)));
        await nb.flush();
        if (!open) await nb.open(pageS);
        expect(await refusal(), AiLinkCode.notWritable);
        await nb.flush();
        expect((onDisk(page).node(held)! as BoxRecord).layout, isNull);
      });
    }

    test('refused where move_box is refused, and a layout box is still placed with its area in the answer', () async {
      final (page, one, held) = await heldOnManaged(open: false);
      // The user's own box: no Organize in it.
      await nb.open(page);
      nb.current!.insertBox(
        createBox(nb.modules.codecs.codecFor('noted.note')!, const Bounds(600, 600, 200, 100)).withId('usersbox'),
      );
      await nb.flush();
      await nb.open(pageS);
      final denied = await tool('move_box', {'page_id': page, 'box_id': 'usersbox', 'area': 'main'});
      expect(denied, isA<AiLinkError>());
      expect((denied as AiLinkError).code, AiLinkCode.notPermitted);
      expect((onDisk(page).node('usersbox')! as BoxRecord).layout, isNull);
      final placed = await ok('move_box', {'page_id': page, 'box_id': one, 'area': 'side'});
      expect(placed['area'], 'side');
      // Free page, area alone: its own refusal, not the older app's.
      final (free, ids) = await freePageWith([('a', const Bounds(0, 0, 300, 100))]);
      final r = await tool('move_box', {'page_id': free, 'box_id': ids['a'], 'area': 'main'});
      expect(r, isA<AiLinkError>());
      expect((r as AiLinkError).message, stewardMoveNeedsXyText);
      expect(held, isNotEmpty);
    });
  });

  group('growing boxes over MCP', () {
    // Note and AI boxes written alternately while Noted runs and while it is
    // closed, in random sizes and order, never intersect once the app measures them.
    for (final seed in [11, 12, 13]) {
      test('seed $seed: never intersect after the app measures them', () async {
        final rnd = Random(seed);
        final made = await ok('create_page', {'title': 'Grows'});
        final page = made['page']! as String;
        await nb.flush();
        var running = true;
        for (var round = 0; round < 6; round++) {
          for (var i = 0; i < 3; i++) {
            final kind = rnd.nextInt(3);
            final area = ['main', 'side', 'full'][rnd.nextInt(3)];
            final text = 'w' * (1 + rnd.nextInt(400));
            final args = <String, Object?>{'page_id': page, 'area': area, 'y': rnd.nextInt(600).toDouble()};
            if (running) {
              if (kind == 0) {
                await ok('create_ai_box', args);
              } else {
                await ok('create_box', {...args, 'content': text});
              }
            } else {
              final out = await _closed(data, code).steward(kind == 0 ? 'create_ai_box' : 'create_box', code: code, args: {...args, if (kind != 0) 'content': text});
              expect(out.isError, isFalse, reason: out.text);
            }
          }
          if (running) {
            await nb.flush();
            nb.dispose();
            disposed = true;
            File('${data.path}/noted-running.lock').writeAsStringSync('');
          } else {
            nb = newNotebook();
            nb.aiApprover = (r) async => true;
            await nb.load();
            await nb.open(pageS);
            disposed = false;
          }
          running = !running;
        }
        if (disposed) {
          nb = newNotebook();
          await nb.load();
          disposed = false;
        }
        // Noted opens the page and measures every box: the real height is whatever.
        await nb.open(page);
        final c = nb.current!;
        for (final b in c.page.nodes.whereType<BoxRecord>().toList()) {
          c.requestBounds(b.id, Bounds(b.bounds.x, b.bounds.y, b.bounds.width, 24.0 + rnd.nextInt(500)));
        }
        expectNoOverlap(c.page, 'seed $seed, after measuring');
        await nb.flush();
        expectNoOverlap(onDisk(page), 'seed $seed, saved');
      }, timeout: const Timeout(Duration(minutes: 3)));
    }
  });

  group('the growing types', () {
    test('layoutGrowingTypeIds are the note and AI boxes, which the codecs say grow with their content; no adoptable type grows without being listed', () {
      final grows = {
        for (final c in nb.modules.codecs.codecs)
          if (c.sizing == BoxSizing.growsWithContent) c.typeId,
      };
      expect(layoutGrowingTypeIds, {'noted.note', 'noted.ai'});
      expect(grows.containsAll(layoutGrowingTypeIds), isTrue);
      // The other types that grow are the steward's own boxes and the encrypted
      // box: a steward never moves those.
      final others = grows.difference(layoutGrowingTypeIds);
      for (final t in others) {
        expect(t == stewardBoxTypeId || t == stewardInboxTypeId || t.contains('encrypt'), isTrue, reason: '$t grows but is not listed');
      }
    });
  });

  group('decodable', () {
    test('boxDataReads (the closed server\'s check) agrees with the codecs the app asks, for each supported type', () {
      final stroke = {'id': 's', 'tool': 'pen', 'color': '#ff000000', 'size': 2, 'pts': [0, 0, 1, 1]};
      final cases = <String, List<Object?>>{
        'noted.note': [
          {'document': {'type': 'page', 'children': <Object?>[]}},
          {'document': null},
          {'document': 'text'},
          {'document': <Object?>[]},
          <String, Object?>{},
          null,
          'x',
          5,
        ],
        'noted.ai': [
          {'document': {'type': 'page', 'children': <Object?>[]}},
          {'document': null},
          {'document': 'text'},
          null,
        ],
        'noted.drawing': [
          {'origin': [0, 0], 'strokes': [stroke]},
          {'origin': [0, 0], 'strokes': <Object?>[]},
          {'origin': [0], 'strokes': <Object?>[]},
          {'origin': [0, 0], 'strokes': 'no'},
          {'origin': [0, 0], 'strokes': [{...stroke, 'pts': [0, 0, 1]}]},
          {'origin': [0, 0], 'strokes': [{...stroke, 'color': 5}]},
          {'origin': [0, 0], 'strokes': [stroke], 'erased': [1]},
          {'origin': [0, 0], 'strokes': [{...stroke, 'id': 5}]},
          {'origin': [0, 0], 'strokes': [{...stroke}..remove('id')]},
          {'origin': [0, 0], 'strokes': [{...stroke, 'tool': 5}]},
          {'origin': [0, 0], 'strokes': [{...stroke, 'color': 'zz'}]},
          {'origin': [0, 0], 'strokes': [{...stroke, 'size': 'big'}]},
          {'origin': [0, 0], 'strokes': [{...stroke}..remove('size')]},
          {'origin': [0, 0], 'strokes': [{...stroke, 't0': 'x'}]},
          {'origin': [0, 0], 'strokes': [{...stroke, 'pts': [0, 0, 1, 'a']}]},
          {'origin': ['a', 0], 'strokes': <Object?>[]},
          {'origin': [0, 'a'], 'strokes': <Object?>[]},
          {'origin': [0, 0], 'strokes': [5]},
          null,
        ],
        'noted.flow': [
          <String, Object?>{},
          {'items': 'no'},
          {'items': [5]},
          null,
          'x',
        ],
        'noted.image': [null, <String, Object?>{}, 'x'],
        'noted.file': [null, <String, Object?>{}, 'x'],
      };
      for (final e in cases.entries) {
        for (final json in e.value) {
          final box = BoxRecord.create(
            id: 'b',
            typeId: e.key,
            dataVersion: 1,
            bounds: const Bounds(0, 0, 100, 100),
            data: RawJson.encode(json),
            snapshotText: '',
            rev: 'r',
          );
          expect(boxDataReads(e.key, json), nb.modules.codecs.resolve(box) is LiveBox, reason: '${e.key} $json');
        }
      }
    });
  });
}

NotedToolbox _closed(Directory data, String code) => NotedToolbox(
  data,
  session: 's',
  app: 'Test App',
  greetingTimeout: const Duration(milliseconds: 500),
  responseTimeout: const Duration(seconds: 5),
);
