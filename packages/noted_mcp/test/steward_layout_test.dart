// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_mcp/noted_mcp.dart';

import 'ai_test.dart' show FakeNoted;
import 'closed_test.dart' show codeOf, idReader, idWriter, readLog, token, writeStore;
import 'fixture.dart';

// Steward pages use managed layout (run 2026-12-14-02, task 2) while Noted is
// closed: create_page makes a managed page, set_page_layout brings the steward's
// boxes into the layout in one publish-if-unchanged write, and move_box with an
// area brings one held box in. The server never reflows, so the bytes it writes
// must not hold new intersections.

const _id = '3200000000000001';

void main() {
  late Directory root;
  late Directory data;
  late String trips;
  late String binderId;

  setUp(() {
    root = Directory.systemTemp.createTempSync('noted_mcp_steward_layout');
    data = writeFixture(root);
    trips = '${root.path}/Trips';
    binderId = Binder.parse(File('$trips/$binderFileName').readAsStringSync()).id;
  });
  tearDown(() => root.deleteSync(recursive: true));

  NotedToolbox toolbox({
    Future<void> Function(int attempt)? beforeReplace,
    Future<void> Function(int attempt)? beforeRead,
  }) => NotedToolbox(
    data,
    session: 's',
    app: 'Test App',
    greetingTimeout: const Duration(milliseconds: 500),
    responseTimeout: const Duration(seconds: 5),
    beforeClosedReplace: beforeReplace,
    beforeClosedRead: beforeRead,
  );

  String pagePath(String id) => '$trips/$id.canvas';

  NotedPage load(String id) => readPage(File(pagePath(id)).readAsStringSync());

  void save(String id, NotedPage p) => File(pagePath(id)).writeAsStringSync(writePage(p));

  void install() {
    final steward = BoxRecord.create(
      id: 'stw',
      typeId: stewardBoxTypeId,
      dataVersion: 1,
      bounds: const Bounds(0, 200, 300, 100),
      data: RawJson.encode(
        StewardBoxData.empty()
            .withClosedWrites(true)
            .withCode(
              StewardCode.entry(
                id: _id,
                label: 'Steward',
                hash: aiKeyHash('abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ'),
                created: DateTime.utc(2026, 1, 1),
                binder: binderId,
                box: 'stw',
              ),
            )
            .json,
      ),
      snapshotText: '',
      rev: 'r-stw',
    );
    final inbox = BoxRecord.create(
      id: 'inb',
      typeId: stewardInboxTypeId,
      dataVersion: 1,
      bounds: const Bounds(320, 200, 300, 100),
      data: RawJson.encode(StewardInboxData.empty().json),
      snapshotText: '',
      rev: 'r-inb',
    );
    final page = load(Ids.binderPage);
    if (page.node('stw') == null) save(Ids.binderPage, page.insertNode(steward).insertNode(inbox));
  }

  void approve({List<(String, String, String)> levels = const []}) {
    File('${data.path}/ai-access.json').writeAsStringSync(
      jsonEncode({
        'format': 1,
        'codes': <Object?>[],
        'stewardApprovals': [
          {
            'code': _id,
            'binder': binderId,
            'box': 'stw',
            'approved': '2026-01-02T00:00:00.000Z',
            'grantedUnder': {'closedWrites': true},
            'autoCommitConfirmed': <Object?>[],
            'levelsConfirmed': [
              for (final (p, b, l) in levels) {'page': p, 'box': b, 'level': l},
            ],
          },
        ],
      }),
    );
  }

  setUp(() {
    install();
    approve();
  });

  Future<ToolOutput> call(String op, [Map<String, Object?> args = const {}, NotedToolbox? via]) =>
      (via ?? toolbox()).steward(op, code: token(_id), args: args);

  Map<String, Object?> json(ToolOutput o) => jsonDecode(o.text) as Map<String, Object?>;

  // A page the steward made, then switched back to free, so its boxes sit where
  // they are put.
  Future<String> freePage() async {
    final out = await call('create_page', {'title': 'Fresh'});
    expect(out.isError, isFalse, reason: out.text);
    final id = json(out)['page']! as String;
    final p = load(id);
    save(id, p.withMeta(p.meta.withManaged(false)));
    return id;
  }

  // A steward note at [at] on the free page [page]; its height is set as given.
  Future<String> note(String page, Bounds at, {String content = 'text'}) async {
    final out = await call('create_box', {'page_id': page, 'content': content, 'x': at.x, 'y': at.y, 'width': at.width});
    expect(out.isError, isFalse, reason: out.text);
    final id = json(out)['box']! as String;
    final p = load(page);
    save(page, p.replaceNode((p.node(id)! as BoxRecord).withBounds(at)));
    return id;
  }

  BoxRecord boxOf(String page, String id) => load(page).node(id)! as BoxRecord;

  bool intersects(Bounds a, Bounds b) => a.x < b.right && b.x < a.right && a.y < b.bottom && b.y < a.bottom;

  List<String> flow(NotedPage p) {
    final l = [
      for (final n in p.nodes)
        if (n is BoxRecord && n.layout != null && !n.layout!.pinned) n,
    ]..sort((a, b) {
        final c = compareOrderKeys(a.layout!.order, b.layout!.order);
        return c != 0 ? c : a.id.compareTo(b.id);
      });
    return [for (final b in l) b.id];
  }

  test('create_page makes a managed page, in its first bytes; a page the user made is not', () async {
    final out = await call('create_page', {'title': 'Fresh'});
    expect(out.isError, isFalse, reason: out.text);
    final id = json(out)['page']! as String;
    final text = File(pagePath(id)).readAsStringSync();
    expect(text, contains('"layout"'));
    expect(readPage(text).meta.isManaged, isTrue);
    // Guard: the pages already in the binder stay as the user made them.
    for (final p in [Ids.binderPage, Ids.binderPriv, Ids.binderGuarded]) {
      expect(load(p).meta.isManaged, isFalse, reason: p);
    }
  });

  test('set_page_layout: overlapping steward boxes get a layout, none intersect, and the order is (y, x, id)', () async {
    final page = await freePage();
    // Three share a y; all pile up at the same place.
    final c = await note(page, const Bounds(300, 100, 300, 200), content: 'c');
    final b = await note(page, const Bounds(100, 100, 300, 200), content: 'b');
    final a = await note(page, const Bounds(100, 100, 300, 200), content: 'a');
    final low = await note(page, const Bounds(10, 150, 300, 200), content: 'low');
    final before = File(pagePath(page)).readAsStringSync();
    final out = await call('set_page_layout', {'page_id': page, 'layout': 'managed'});
    expect(out.isError, isFalse, reason: out.text);
    expect(json(out), {'page': page, 'adopted': 4, 'held': 0, 'unconfirmed': 0, 'held_boxes': <Object?>[]});
    final p = load(page);
    expect(p.meta.isManaged, isTrue);
    // y first, then x, then id: a and b (same x) by id, then c, then low.
    final first3 = [a, b].toList()..sort();
    expect(flow(p), [...first3, c, low]);
    final boxes = p.nodes.whereType<BoxRecord>().toList();
    for (final x in boxes) {
      expect(layoutMismatch(x, x.layout!), isFalse);
      for (final y in boxes) {
        if (x.id != y.id) expect(intersects(x.bounds, y.bounds), isFalse, reason: '${x.id} and ${y.id}');
      }
    }
    expect(File(pagePath(page)).readAsStringSync(), isNot(before));
    expect(readLog(data).map((e) => e.op), contains('steward_set_page_layout'));
  });

  test('set_page_layout in a closed switch: the rows that keep their bytes, and the answer counts them', () async {
    final page = await freePage();
    final ok1 = await note(page, const Bounds(0, 0, 300, 100), content: 'one');
    final ok2 = await note(page, const Bounds(0, 20, 300, 100), content: 'two');
    final pinnedId = await note(page, const Bounds(0, 400, 300, 100), content: 'pinned');
    final sealedId = await note(page, const Bounds(0, 450, 300, 100), content: 'sealed');
    final malformedId = await note(page, const Bounds(0, 500, 300, 100), content: 'malformed');
    final conflictedId = await note(page, const Bounds(0, 550, 300, 100), content: 'conflicted');
    final unreadableId = await note(page, const Bounds(0, 575, 300, 100), content: 'unreadable version');
    final newerId = await note(page, const Bounds(0, 600, 300, 100), content: 'newer settings');
    final disallowedAi = await call('create_ai_box', {'page_id': page, 'x': 0, 'y': 650, 'width': 300, 'height': 100});
    final aiId = json(disallowedAi)['box']! as String;
    // The user's boxes: no steward level, Read, Write, and Organize not confirmed here.
    BoxRecord userNote(String id, Bounds at, {StewardLevel? level}) {
      var d = <String, Object?>{
        'document': {'type': 'page', 'children': <Object?>[]},
      };
      if (level != null) d = dataWithSettings(d, boxSettingsWithStewardLevel(settingsOfData(d), _id, level));
      return BoxRecord.create(
        id: id,
        typeId: 'noted.note',
        dataVersion: 1,
        bounds: at,
        data: RawJson.encode(d),
        snapshotText: id,
        rev: 'r-$id',
      );
    }

    var p = load(page);
    BoxRecord edit(String id, BoxRecord Function(BoxRecord) f) => f(p.node(id)! as BoxRecord);
    p = p.replaceNode(edit(pinnedId, (b) => b.withRawLayout(BoxLayout(area: LayoutArea.main, order: 'a', pinned: true).toRaw())));
    p = p.replaceNode(
      edit(
        sealedId,
        (b) => b.withSeal(BoxSeal(rev: b.rev, at: 1, by: 'steward', from: 0, to: 86400000)),
      ),
    );
    p = p.replaceNode(edit(malformedId, (b) => b.withRawLayout(RawJson.encode({'col': 99, 'span': 1, 'order': 'a'}))));
    p = p.replaceNode(edit(conflictedId, (b) => b.withConflict(BoxConflict.deleted(at: 5))));
    p = p.replaceNode(edit(unreadableId, withNewerRecord));
    p = p.replaceNode(
      edit(newerId, (b) {
        final d = (b.data!.decode()! as Map).cast<String, Object?>();
        final s = {...settingsOfData(d)! as Map<String, Object?>, 'v': 99};
        return b.withContent(
          data: RawJson.encode(dataWithSettings(d, s)),
          dataVersion: 1,
          snapshotText: b.snapshotText,
          newRev: 'r-newer',
        );
      }),
    );
    p = p
        .insertNode(userNote('userPlain', const Bounds(0, 700, 300, 100)))
        .insertNode(userNote('userRead', const Bounds(0, 720, 300, 100), level: StewardLevel.read))
        .insertNode(userNote('userWrite', const Bounds(0, 740, 300, 100), level: StewardLevel.write))
        .insertNode(userNote('userOrganize', const Bounds(0, 760, 300, 100), level: StewardLevel.organize))
        .insertNode(
          BoxRecord.create(
            id: 'enc',
            typeId: 'noted.encrypted',
            dataVersion: 1,
            bounds: const Bounds(0, 800, 300, 100),
            data: RawJson.encode({'cipher': 'x'}),
            snapshotText: '',
            rev: 'r-enc',
          ),
        )
        .insertNode(
          BoxRecord.create(
            id: 'unk',
            typeId: 'other.unknown',
            dataVersion: 7,
            bounds: const Bounds(0, 820, 300, 100),
            data: RawJson.encode({'a': 1}),
            snapshotText: 'unknown',
            rev: 'r-unk',
          ),
        )
        .insertNode(
          ForeignNode.read(
            RawJson.encode({'id': 'fx', 'type': 'text', 'x': 0, 'y': 840, 'width': 100, 'height': 40, 'text': 'foreign'}),
            fallbackId: 'fx',
          ),
        );
    // The AI box's type is disallowed on this page.
    p = p.withMeta(p.meta.withBoxType('noted.ai', false));
    save(page, p);
    final keep = ['pin', 'sealed', 'malformed', 'conflicted', 'unreadable', 'newer', 'userPlain', 'userRead', 'userWrite', 'userOrganize', 'enc', 'unk', 'fx', 'ai'];
    final ids = {
      'pin': pinnedId,
      'sealed': sealedId,
      'malformed': malformedId,
      'conflicted': conflictedId,
      'unreadable': unreadableId,
      'newer': newerId,
      'userPlain': 'userPlain',
      'userRead': 'userRead',
      'userWrite': 'userWrite',
      'userOrganize': 'userOrganize',
      'enc': 'enc',
      'unk': 'unk',
      'fx': 'fx',
      'ai': aiId,
    };
    final raw = {for (final k in keep) k: load(page).node(ids[k]!)!.toRaw().text};
    final out = await call('set_page_layout', {'page_id': page, 'layout': 'managed'});
    expect(out.isError, isFalse, reason: out.text);
    final after = load(page);
    for (final k in keep) {
      expect(after.node(ids[k]!)!.toRaw().text, raw[k], reason: '$k keeps its bytes');
    }
    expect(after.meta.isManaged, isTrue);
    for (final id in [ok1, ok2]) {
      expect(boxOf(page, id).layout, isNotNull, reason: id);
    }
    final answer = json(out);
    expect(answer['adopted'], 2);
    expect(answer['unconfirmed'], 1, reason: 'the user box with Organize that is not confirmed here');
    // Held: every Noted box but the two adopted and the pinned one.
    expect(answer['held'], (after.nodes.whereType<BoxRecord>().where((b) => b.layout == null)).length);
    expect(answer['held_boxes'], [malformedId], reason: 'move_box could bring only the malformed one in');
    // The adopted ones are placed clear of every obstacle at its file bounds.
    for (final id in [ok1, ok2]) {
      for (final n in after.nodes) {
        if (n.id == id || n.bounds == null || n is! BoxRecord && n.id != 'fx') continue;
        if (n is BoxRecord && n.layout != null && !n.layout!.pinned && n.id != id) continue;
        expect(intersects(boxOf(page, id).bounds, n.bounds!), isFalse, reason: '$id and ${n.id}');
      }
    }
  });

  test('a box whose data does not read as its module reads it (a null document, a wrong-typed one) keeps its bytes, closed: set_page_layout skips it and move_box with area refuses it', () async {
    final page = await freePage();
    final good = await note(page, const Bounds(0, 0, 300, 100), content: 'good');
    final nul = await note(page, const Bounds(10, 10, 300, 100), content: 'null document');
    final wrong = await note(page, const Bounds(20, 20, 300, 100), content: 'wrong type');
    // The settings stay intact, so only the document tells it can't be read.
    void corrupt(String id, Object? document) {
      final p = load(page);
      final b = p.node(id)! as BoxRecord;
      final data = Map<String, Object?>.from(b.data!.decode()! as Map)..['document'] = document;
      save(page, p.replaceNode(b.withContent(data: RawJson.encode(data), dataVersion: 1, snapshotText: b.snapshotText, newRev: 'r-bad-$id')));
    }

    corrupt(nul, null);
    corrupt(wrong, 'a string');
    final bytes = {for (final id in [nul, wrong]) id: boxOf(page, id).toRaw().text};
    final out = await call('set_page_layout', {'page_id': page, 'layout': 'managed'});
    expect(out.isError, isFalse, reason: out.text);
    expect(json(out)['adopted'], 1, reason: 'only the box that reads');
    expect(boxOf(page, good).layout, isNotNull);
    for (final id in [nul, wrong]) {
      expect(boxOf(page, id).toRaw().text, bytes[id], reason: '$id keeps its bytes');
      expect(boxOf(page, id).layout, isNull);
      final moved = await call('move_box', {'page_id': page, 'box_id': id, 'area': 'side'});
      expect(moved.isError, isTrue, reason: id);
      expect(moved.text, linkErrorOutput(AiLinkError(AiLinkCode.notWritable)).text, reason: id);
      expect(boxOf(page, id).toRaw().text, bytes[id], reason: '$id after move_box');
    }
  });

  test('refused where the tool says so: free layout, another binder\'s code and a code that is no steward code, each beside an accepted call', () async {
    final page = await freePage();
    final free = await call('set_page_layout', {'page_id': page, 'layout': 'free'});
    expect(free.isError, isTrue);
    expect(free.text, stewardLayoutFreeText);
    expect(stewardLayoutFreeText, 'Only the user can switch a page back to free layout, in Page settings.');
    expect(load(page).meta.isManaged, isFalse);
    // A code that is not a steward code of this binder: refused, nothing written.
    final stranger = await toolbox().steward('set_page_layout', code: token('3200000000000099'), args: {'page_id': page, 'layout': 'managed'});
    expect(stranger.isError, isTrue);
    expect(load(page).meta.isManaged, isFalse);
    // A page the code does not reach.
    final unreached = await call('set_page_layout', {'page_id': Ids.binderGuarded, 'layout': 'managed'});
    expect(unreached.isError, isTrue);
    expect(load(Ids.binderGuarded).meta.isManaged, isFalse);
    final ok = await call('set_page_layout', {'page_id': page, 'layout': 'managed'});
    expect(ok.isError, isFalse, reason: ok.text);
    expect(load(page).meta.isManaged, isTrue);
  });

  test('a Reader code, a Writer code and an Organize code of another binder are refused with their own texts, and nothing is written', () async {
    final page = await freePage();
    final before = File(pagePath(page)).readAsBytesSync();
    // The two box codes of the AI box phase and a steward code bound to another binder's steward box.
    writeStore(data, [
      codeOf(idReader, const AiCodeTarget.box('aiG', page: Ids.aiGuarded)),
      codeOf(idWriter, const AiCodeTarget.box('aiG', page: Ids.aiGuarded), role: 'writer'),
    ]);
    for (final id in [idReader, idWriter]) {
      for (final (op, args) in [
        ('set_page_layout', {'page_id': page, 'layout': 'managed'}),
        ('move_box', {'page_id': page, 'box_id': 'nobox', 'area': 'main'}),
      ]) {
        final out = await toolbox().steward(op, code: token(id), args: args);
        expect(out.isError, isTrue, reason: '$id $op');
        expect(out.text, startsWith('The code or alias is not valid'), reason: '$id $op');
      }
    }
    expect(File(pagePath(page)).readAsBytesSync(), before);
    // A steward code of another binder: valid in its own binder, so it reaches nothing here.
    final other = BoxRecord.create(
      id: 'stwo',
      typeId: stewardBoxTypeId,
      dataVersion: 1,
      bounds: const Bounds(0, 400, 300, 100),
      data: RawJson.encode(
        StewardBoxData.empty()
            .withClosedWrites(true)
            .withCode(
              StewardCode.entry(
                id: '3200000000000002',
                label: 'Other',
                hash: aiKeyHash('abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ'),
                created: DateTime.utc(2026, 1, 1),
                binder: 'other0000000000',
                box: 'stwo',
              ),
            )
            .json,
      ),
      snapshotText: '',
      rev: 'r-stwo',
    );
    save(Ids.binderPage, load(Ids.binderPage).insertNode(other));
    final out = await toolbox().steward('set_page_layout', code: token('3200000000000002'), args: {'page_id': page, 'layout': 'managed'});
    expect(out.isError, isTrue);
    expect(out.text, startsWith('The code or alias is not valid'));
    expect(File(pagePath(page)).readAsBytesSync(), before);
  });

  test('an already managed page is unchanged and answers the same way', () async {
    final out = await call('create_page', {'title': 'Fresh'});
    final id = json(out)['page']! as String;
    final n = await call('create_box', {'page_id': id, 'content': 'x'});
    expect(n.isError, isFalse);
    final before = File(pagePath(id)).readAsBytesSync();
    // An old mtime: a republish would bring a new one.
    final old = DateTime.utc(2020, 1, 1);
    File(pagePath(id)).setLastModifiedSync(old);
    final names = Directory(trips).listSync().map((e) => e.path).toList()..sort();
    final again = await call('set_page_layout', {'page_id': id, 'layout': 'managed'});
    expect(again.isError, isFalse, reason: again.text);
    expect(json(again), {'page': id, 'adopted': 0, 'held': 0, 'unconfirmed': 0, 'held_boxes': <Object?>[]});
    expect(File(pagePath(id)).readAsBytesSync(), before);
    expect(File(pagePath(id)).lastModifiedSync().toUtc(), old, reason: 'nothing was written');
    expect(Directory(trips).listSync().map((e) => e.path).toList()..sort(), names, reason: 'no aside, no new file');
  });

  test('a save between the read and the publish: both survive (publish-if-unchanged); two changes are busy and nothing is lost', () async {
    final page = await freePage();
    final a = await note(page, const Bounds(0, 0, 300, 100), content: 'a');
    await note(page, const Bounds(0, 20, 300, 100), content: 'b');
    // A save by the app: a user's note appears, once.
    void userSave(String id) {
      final p = load(page);
      save(
        page,
        p.insertNode(
          BoxRecord.create(
            id: id,
            typeId: 'noted.note',
            dataVersion: 1,
            bounds: const Bounds(0, 900, 100, 40),
            data: RawJson.encode({
              'document': {'type': 'page', 'children': <Object?>[]},
            }),
            snapshotText: id,
            rev: 'r-$id',
          ),
        ),
      );
    }

    var saved = false;
    final out = await call('set_page_layout', {'page_id': page, 'layout': 'managed'}, toolbox(
      beforeReplace: (attempt) async {
        if (saved) return;
        saved = true;
        userSave('saved1');
      },
    ));
    expect(out.isError, isFalse, reason: out.text);
    final p = load(page);
    expect(p.node('saved1'), isNotNull, reason: 'the save survives');
    expect(p.meta.isManaged, isTrue);
    expect(boxOf(page, a).layout, isNotNull);
    expect(json(out)['adopted'], 2);

    // Another page, changed under both tries: busy, and what the others wrote stays.
    final page2 = await freePage();
    await note(page2, const Bounds(0, 0, 300, 100));
    var n = 0;
    final busy = await call('set_page_layout', {'page_id': page2, 'layout': 'managed'}, toolbox(
      beforeReplace: (attempt) async {
        final q = load(page2);
        save(
          page2,
          q.insertNode(
            BoxRecord.create(
              id: 'again${n++}',
              typeId: 'noted.note',
              dataVersion: 1,
              bounds: const Bounds(0, 900, 100, 40),
              data: RawJson.encode({
                'document': {'type': 'page', 'children': <Object?>[]},
              }),
              snapshotText: 'x',
              rev: 'r-again$n',
            ),
          ),
        );
      },
    ));
    expect(busy.isError, isTrue);
    expect(busy.text, contains('busy'));
    final q = load(page2);
    expect(q.node('again0'), isNotNull);
    expect(q.node('again1'), isNotNull);
    expect(q.meta.isManaged, isFalse, reason: 'nothing of the switch was written');
  });

  test('move_box with an area brings a held box into the layout, closed; refused where move_box is refused', () async {
    final created = await call('create_page', {'title': 'Fresh'});
    final page = json(created)['page']! as String;
    final one = json(await call('create_box', {'page_id': page, 'content': 'one'}))['box']! as String;
    final held = json(await call('create_box', {'page_id': page, 'content': 'held'}))['box']! as String;
    // The user dragged `held` out: no layout, its own place.
    var p = load(page);
    final h = p.node(held)! as BoxRecord;
    p = p.replaceNode(h.withLayoutChange(null, newRev: 'dragged').withBounds(const Bounds(30, 20, 200, 60)));
    save(page, p);
    final oldRev = (load(page).node(held)! as BoxRecord).rev;
    final out = await call('move_box', {'page_id': page, 'box_id': held, 'area': 'side', 'y': 0});
    expect(out.isError, isFalse, reason: out.text);
    final b = boxOf(page, held);
    expect(b.layout!.area, LayoutArea.side);
    expect(b.bounds.x, LayoutArea.side.x);
    expect(b.bounds.width, LayoutArea.side.width);
    expect(b.rev, isNot(oldRev));
    expect(b.layout!.estimated, isTrue, reason: 'a note whose width changed');
    expect(boxOf(page, one).layout!.area, LayoutArea.main, reason: 'no other box moves');
    // The same refusals as a move: a box the steward has no Organize in.
    p = load(page).insertNode(
      BoxRecord.create(
        id: 'user',
        typeId: 'noted.note',
        dataVersion: 1,
        bounds: const Bounds(0, 400, 100, 40),
        data: RawJson.encode({
          'document': {'type': 'page', 'children': <Object?>[]},
        }),
        snapshotText: 'u',
        rev: 'r-u',
      ),
    );
    save(page, p);
    final denied = await call('move_box', {'page_id': page, 'box_id': 'user', 'area': 'main'});
    expect(denied.isError, isTrue);
    expect(boxOf(page, 'user').layout, isNull);
    // On a page that isn't managed, an area alone places nothing.
    final free = await freePage();
    final fb = await note(free, const Bounds(0, 0, 300, 100));
    final noXy = await call('move_box', {'page_id': free, 'box_id': fb, 'area': 'main'});
    expect(noXy.isError, isTrue);
    expect(noXy.text, stewardMoveNeedsXyText);
    expect(boxOf(free, fb).layout, isNull);
  });

  group('an older app while Noted runs', () {
    Future<FakeNoted> fake() async {
      final f = await FakeNoted.start(data);
      addTearDown(f.close);
      return f;
    }

    test('set_page_layout: its own text for an app that does not know the op', () async {
      final f = await fake();
      f.answer = (r) => AiLinkResponse.error(AiLinkCode.badRequest, aiLinkStewardOpUnknownText).encode();
      final out = await call('set_page_layout', {'page_id': Ids.binderPriv, 'layout': 'managed'});
      expect(out.isError, isTrue);
      expect(out.text, stewardLayoutOlderText);
      expect(stewardLayoutOlderText, "Noted is older than its AI server and can't change a page's layout. Update Noted.");
      expect(f.requests.cast<AiLinkSteward>().map((r) => r.stewardOp), ['set_page_layout']);
    });

    test('move_box with an area: an answer without it, or the old refusal for x and y, is the placement text', () async {
      final created = await call('create_page', {'title': 'Fresh'});
      final page = json(created)['page']! as String;
      final box = json(await call('create_box', {'page_id': page, 'content': 'one'}))['box']! as String;
      final f = await fake();
      final args = {'page_id': page, 'box_id': box, 'area': 'side'};
      // A box with a layout: an older app moves it and answers {page, box}, which is not older.
      expect(load(page).node(box)! is BoxRecord && (load(page).node(box)! as BoxRecord).layout != null, isTrue);
      f.answer = (r) => AiLinkStewardDone({'page': page, 'box': box}).encode();
      var out = await call('move_box', args);
      expect(out.isError, isFalse, reason: out.text);
      expect(json(out), {'page': page, 'box': box});
      f.answer = (r) => AiLinkResponse.error(AiLinkCode.badRequest, stewardMoveNeedsXyOlderText).encode();
      out = await call('move_box', args);
      expect(out.text, isNot(stewardPlaceOlderText), reason: 'a layout box is not held');
      // A held box (a box the layout does not hold: no layout on a managed page).
      final p0 = load(page);
      save(page, p0.replaceNode((p0.node(box)! as BoxRecord).withRawLayout(null)));
      // An app that moved nothing in the layout: no area in the answer.
      f.answer = (r) => AiLinkStewardDone({'page': page, 'box': box}).encode();
      out = await call('move_box', args);
      expect(out.isError, isTrue);
      expect(out.text, stewardPlaceOlderText);
      expect(stewardPlaceOlderText, "Noted is older than its AI server and didn't place the box in the layout. Update Noted.");
      // An app that asked for x and y.
      f.answer = (r) => AiLinkResponse.error(AiLinkCode.badRequest, stewardMoveNeedsXyOlderText).encode();
      out = await call('move_box', args);
      expect(out.text, stewardPlaceOlderText);
      // An app that placed it.
      f.answer = (r) => AiLinkStewardDone({'page': page, 'box': box, 'area': 'side'}).encode();
      out = await call('move_box', args);
      expect(out.isError, isFalse, reason: out.text);
      expect(json(out)['area'], 'side');
      // Without an area nothing is asked of the answer.
      f.answer = (r) => AiLinkStewardDone({'page': page, 'box': box}).encode();
      out = await call('move_box', {'page_id': page, 'box_id': box, 'x': 1, 'y': 2});
      expect(out.isError, isFalse, reason: out.text);
      // A page whose saved file is not managed: the app took x and y, and area places nothing.
      final p = load(page);
      save(page, p.withMeta(p.meta.withManaged(false)));
      f.answer = (r) => AiLinkStewardDone({'page': page, 'box': box}).encode();
      out = await call('move_box', {...args, 'x': 1, 'y': 2});
      expect(out.isError, isFalse, reason: out.text);
    });
  });
}
