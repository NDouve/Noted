// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_core/src/storage/dataless.dart' show debugDatalessPaths, debugMarkDataless, stubNameOf;
import 'package:noted_core/src/storage/drop_verified.dart' show noStampsHere;
import 'package:noted_core/src/storage/exclusive_publish.dart' show debugFileIdError, debugPublishAsAndroid, nonLinkPublisher;
import 'package:noted_mcp/noted_mcp.dart';
import 'package:noted_mcp/src/rollover_plan.dart';

import 'closed_test.dart' show token;
import 'fixture.dart';
import 'slow_compare.dart';

// rollover_box while Noted is closed (task 8, 0244, 0249): copy to a sealed
// archive box, verify from a fresh read, then clear the verified blocks, under
// one hold. Every race the design names is a hook between two of the steps.

const _id = '3200000000000001';
const _log = 'logbox';

Map<String, Object?> _para(String t) => {
  'type': 'paragraph',
  'data': {
    'delta': [
      {'insert': t},
    ],
  },
};

// What every refusal says once the archive copy was made or found.
const notClearedText = 'A copy may be on the archive page: check it before trying again. The live entries were not cleared.';

void main() {
  late Directory root;
  late Directory data;
  late String trips;
  late String binderId;

  setUp(() {
    root = Directory.systemTemp.createTempSync('noted_mcp_rollover');
    data = writeFixture(root);
    trips = '${root.path}/Trips';
    binderId = Binder.parse(File('$trips/$binderFileName').readAsStringSync()).id;
  });
  tearDown(() => root.deleteSync(recursive: true));

  String pagePath(String id) => '$trips/$id.canvas';
  final livePage = Ids.binderPage;
  final archivePage = Ids.binderPriv;

  void install() {
    final stewardData = StewardBoxData.empty()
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
        );
    final steward = BoxRecord.create(
      id: 'stw',
      typeId: stewardBoxTypeId,
      dataVersion: 1,
      bounds: const Bounds(0, 200, 300, 100),
      data: RawJson.encode(stewardData.json),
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
    final page = readPage(File(pagePath(livePage)).readAsStringSync());
    File(pagePath(livePage)).writeAsStringSync(writePage(page.insertNode(steward).insertNode(inbox)));
  }

  void approve() {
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
            'levelsConfirmed': <Object?>[],
          },
        ],
      }),
    );
  }

  Map<String, Object?> settings({String? mode = 'steward', int? limitKb, Map<String, Object?>? steward, bool owner = true, Map<String, Object?>? extra}) => {
    'v': 1,
    if (owner) 'owner': {'kind': 'steward', 'code': _id},
    'access': {
      'codes': [
        {'id': 'w1', 'role': 'writer'},
      ],
    },
    'steward': ?steward,
    'rollover': {'mode': ?mode, 'limitKb': ?limitKb, ...?extra},
  };

  // Puts (or replaces) the live box on the live page.
  void putLive(List<String> blocks, {Map<String, Object?>? settingsMap, String type = 'noted.note', String id = _log}) {
    final d = {
      'document': {'type': 'page', 'children': [for (final b in blocks) _para(b)]},
      'settings': settingsMap ?? settings(),
    };
    final b = BoxRecord.create(
      id: id,
      typeId: type,
      dataVersion: 1,
      bounds: const Bounds(40, 400, 360, 200),
      data: RawJson.encode(d),
      snapshotText: blocks.join('\n'),
      rev: 'r-$id',
    );
    final file = File(pagePath(livePage));
    var page = readPage(file.readAsStringSync());
    page = page.node(id) == null ? page.insertNode(b) : page.replaceNode(b);
    file.writeAsStringSync(writePage(page));
  }

  NotedPage read(String id) => readPage(File(pagePath(id)).readAsStringSync());
  BoxRecord liveBox() => read(livePage).node(_log)! as BoxRecord;
  List<BoxRecord> copies() => [for (final n in read(archivePage).nodes) if (n is BoxRecord && n.isSealed) n];
  List<String> texts(BoxRecord b) => [for (final x in rolloverBlocksOf(b.data)!) aiBlockText(x as Map)];

  // Rewrites the live box's blocks (an AI or user edit landing on disk).
  void editLive(List<Map<String, Object?>> Function(List<Map<String, Object?>> kids) change, {Map<String, Object?> Function(Map<String, Object?>)? onSettings}) {
    final b = liveBox();
    final d = (b.data!.decode()! as Map).cast<String, Object?>();
    final doc = Map<String, Object?>.from(d['document']! as Map);
    doc['children'] = change([for (final k in doc['children']! as List) (k as Map).cast<String, Object?>()]);
    var next = {...d, 'document': doc};
    if (onSettings != null) next = {...next, 'settings': onSettings((d['settings']! as Map).cast<String, Object?>())};
    final file = File(pagePath(livePage));
    file.writeAsStringSync(
      writePage(read(livePage).replaceNode(b.withContent(data: RawJson.encode(next), dataVersion: 1, snapshotText: b.snapshotText, newRev: 'r-edit${b.rev}'))),
    );
  }

  void appendLive(String t) => editLive((k) => [...k, _para(t)]);

  Map<String, Object?> args({String? reason = 'stage closed', String? archive}) => {
    'page_id': livePage,
    'box_id': _log,
    'reason': ?reason,
    'archive_page': archive ?? archivePage,
  };

  // The hold's own limit (5 s) is what a slow machine crosses: only a test that
  // gives [limit] is about it.
  Future<ToolOutput> roll({Map<String, Object?>? a, Future<void> Function(String, ClosedWriter)? seam, Duration? limit}) =>
      NotedToolbox(
        data,
        session: 's',
        app: 'Test App',
        greetingTimeout: const Duration(milliseconds: 500),
        responseTimeout: const Duration(seconds: 5),
        closedHoldLimit: limit ?? const Duration(seconds: 60),
        closedRolloverSeam: seam,
      ).steward('rollover_box', code: token(_id), args: a ?? args());

  Map<String, Object?> json(ToolOutput o) => jsonDecode(o.text) as Map<String, Object?>;

  List<String> strays(String pageId) => [
    for (final f in Directory(trips).listSync())
      if (f is File && f.path.contains(pageId) && !f.path.endsWith('$pageId.canvas') && !f.path.endsWith('.tmp')) f.path,
  ];

  void replaceArchive(NotedPage Function(NotedPage p) change) {
    File(pagePath(archivePage)).writeAsStringSync(writePage(change(read(archivePage))));
  }

  setUp(() {
    install();
    approve();
    putLive(['one', 'two', 'three']);
  });

  group('the rollover', () {
    test('copies to a sealed SNAPSHOT, verifies, clears; reloads equal; no stray file', () async {
      final before = liveBox();
      final out = await roll();
      expect(out.isError, isFalse, reason: out.text);
      expect(json(out)['archive_page'], archivePage);
      final c = copies().single;
      expect(c.label, BoxLabel.snapshot);
      expect(c.changedAfterSealing, isFalse, reason: 'seal.rev is the published rev');
      expect(texts(c), ['one', 'two', 'three']);
      expect(c.data!.text, isNot(contains('owner')));
      expect(c.data!.text, isNot(contains('"codes"')));
      expect(c.seal!.source?.box, _log);
      expect(c.seal!.reason, 'stage closed');
      final live = liveBox();
      expect(live.id, before.id);
      expect(texts(live), ['']);
      final s = (live.data!.decode()! as Map)['settings']! as Map;
      expect(s['owner'], (before.data!.decode()! as Map)['settings']['owner']);
      expect(s['access'], (before.data!.decode()! as Map)['settings']['access']);
      expect((s['rollover']! as Map)['last']['id'], c.seal!.rollover);
      expect((s['rollover']! as Map)['last']['at'], c.seal!.to, reason: 'last.at is the copy\'s seal.to');
      expect(strays(livePage), isEmpty);
      expect(strays(archivePage), isEmpty);
      for (final id in [livePage, archivePage]) {
        final p = readPage(File(pagePath(id)).readAsStringSync());
        final again = readPage(writePage(p));
        expect([for (final n in again.nodes) n.toRaw().text], [for (final n in p.nodes) n.toRaw().text], reason: 'reload equivalence of $id');
      }
    });

    test('a managed archive page: the sealed copy gets its layout before it is sealed', () async {
      final path = pagePath(archivePage);
      final archive = readPage(File(path).readAsStringSync());
      File(path).writeAsStringSync(writePage(archive.withMeta(archive.meta.withManaged(true))));
      final out = await roll();
      expect(out.isError, isFalse, reason: out.text);
      final c = copies().single;
      expect(c.layout, isNotNull);
      expect(c.layout!.area, LayoutArea.main);
      expect(c.bounds.x, 0);
      expect(c.bounds.y % 8, 0);
      expect(c.isCertifiedSeal, isTrue);
      expect(c.changedAfterSealing, isFalse);
    });

    // A box of the main area on the managed archive page, placed as a writer
    // that doesn't run the reflow places it.
    BoxRecord mainBoxOn(NotedPage p) {
      final placed = placeManagedNew(p, area: LayoutArea.main, height: 120);
      return BoxRecord.create(
        id: 'first',
        typeId: 'noted.note',
        dataVersion: 1,
        bounds: placed.bounds,
        data: RawJson.encode({
          'document': {'type': 'page', 'children': [_para('first')]},
        }),
        snapshotText: 'first',
        rev: 'r-first',
      ).withRawLayout(placed.layout.toRaw());
    }

    Future<BoxRecord> rollOntoManagedArchive() async {
      final path = pagePath(archivePage);
      final archive = readPage(File(path).readAsStringSync()).withMeta(readPage(File(path).readAsStringSync()).meta.withManaged(true));
      File(path).writeAsStringSync(writePage(archive.insertNode(mainBoxOn(archive))));
      final out = await roll();
      expect(out.isError, isFalse, reason: out.text);
      return copies().single;
    }

    test('a managed archive page: the copy sits below a main-area box already there', () async {
      final c = await rollOntoManagedArchive();
      final first = read(archivePage).node('first')! as BoxRecord;
      expect(c.layout!.area, LayoutArea.main);
      expect(c.bounds.y, greaterThanOrEqualTo(first.bounds.bottom + 24));
    });

    test('a managed archive page: a copy wider than the live box is marked as an estimated height', () async {
      final c = await rollOntoManagedArchive();
      expect(liveBox().bounds.width, isNot(LayoutArea.main.width));
      expect(c.layout!.estimated, isTrue, reason: 'the area is wider than the live box; the first measurement may shrink it');
    });

    test('a managed archive page: a live box whose height was never measured gives an estimated copy at the same width', () async {
      final lp = read(livePage);
      final placed = placeManagedNew(lp.withMeta(lp.meta.withManaged(true)), area: LayoutArea.main, height: liveBox().bounds.height, estimated: true);
      final live = liveBox().withBounds(placed.bounds).withRawLayout(placed.layout.toRaw());
      File(pagePath(livePage)).writeAsStringSync(writePage(lp.replaceNode(live)));
      expect(liveBox().bounds.width, LayoutArea.main.width);
      expect(liveBox().layout!.estimated, isTrue);
      final c = await rollOntoManagedArchive();
      expect(c.layout!.estimated, isTrue, reason: 'the live box\'s height is itself an estimate');
    });

    test('a second rollover of the emptied box is refused, and nothing is lost', () async {
      expect((await roll()).isError, isFalse);
      final again = await roll();
      expect(again.isError, isTrue);
      expect(again.text, 'This box is empty.');
      expect(copies(), hasLength(1));
    });

    test('entries added since stay after the removed prefix, and a second rollover moves them', () async {
      expect((await roll()).isError, isFalse);
      appendLive('later');
      expect(texts(liveBox()), ['', 'later']);
      editLive((k) => [k.last]);
      expect((await roll()).isError, isFalse);
      expect(copies(), hasLength(2));
    });

    test('steward_info lists a box over its size limit as rollover_due; a sealed box is not', () async {
      putLive(['x' * 3000], settingsMap: settings(mode: 'size', limitKb: 2));
      final info = json(await NotedToolbox(data, session: 's', app: 'T', greetingTimeout: const Duration(milliseconds: 500), responseTimeout: const Duration(seconds: 5)).steward('steward_info', code: token(_id)));
      final due = [for (final b in info['boxes']! as List) if ((b as Map)['rollover_due'] == true) b['box']];
      expect(due, [_log]);
      expect((await roll()).isError, isFalse);
      final after = json(await NotedToolbox(data, session: 's', app: 'T', greetingTimeout: const Duration(milliseconds: 500), responseTimeout: const Duration(seconds: 5)).steward('steward_info', code: token(_id)));
      expect([for (final b in after['boxes']! as List) if ((b as Map)['rollover_due'] == true) b['box']], isEmpty);
    });
  });

  group('the grants it rests on are changed (discovery R-3)', () {
    // As [roll], under a name the grants gave; at [step] they are gone.
    Future<ToolOutput> rollGranted(String? step) async {
      final file = File('${root.path}/$localGrantsFileName');
      final grants = LocalGrants(revision: 'r' * 43, salt: newProjectSalt(), grants: const []);
      file.writeAsStringSync(grants.write());
      final call = LocalCall(
        await LocalView.of(grants, null, ProjectKeys()),
        AliasReader(null),
        LocalGrantReader(root),
      )..restsOnGrants = true;
      if (step == 'start') file.deleteSync();
      return runZoned(
        () => roll(
          seam: (s, _) async {
            if (s == step) file.deleteSync();
          },
        ),
        zoneValues: call.zoneValues,
      );
    }

    test('before the copy is made: nothing is written', () async {
      final live = File(pagePath(livePage)).readAsStringSync();
      final archive = File(pagePath(archivePage)).readAsStringSync();
      expect(await rollGranted('start'), (text: localGrantsChangedText, isError: true));
      expect(File(pagePath(livePage)).readAsStringSync(), live);
      expect(File(pagePath(archivePage)).readAsStringSync(), archive);
    });

    test('before the box is cleared: the box is as it was, and the copy is not looked up', () async {
      final live = File(pagePath(livePage)).readAsStringSync();
      expect(await rollGranted('beforeClear'), (text: localGrantsChangedCopyText, isError: true));
      expect(File(pagePath(livePage)).readAsStringSync(), live);
      expect(texts(copies().single), ['one', 'two', 'three']);
    });

    test('before the box is cleared, the copy found from one cut short: the same', () async {
      await expectLater(roll(seam: (step, w) async => step == 'copied' ? throw StateError('crash') : null), throwsStateError);
      expect(await rollGranted('beforeClear'), (text: localGrantsChangedCopyText, isError: true));
      expect(texts(copies().single), ['one', 'two', 'three']);
      expect(texts(liveBox()), ['one', 'two', 'three']);
    });

    test('not changed: rolled over', () async {
      expect((await rollGranted(null)).isError, isFalse);
      expect(texts(liveBox()), ['']);
    });
  });

  group('the append race', () {
    test('an entry appended after verify and before the clear stays; the copy holds the original blocks', () async {
      final out = await roll(
        seam: (step, w) async {
          if (step == 'verified') appendLive('appended');
        },
      );
      expect(out.isError, isFalse, reason: out.text);
      expect(texts(copies().single), ['one', 'two', 'three']);
      expect(texts(liveBox()), ['appended']);
    });

    // Windows only: this process holds the live page open, so its move aside
    // fails with a sharing violation. The archive file has changed by then, so
    // the hold's time limit no longer applies (0144) even though it has passed:
    // the retry goes on and the rollover lands, rather than answering busy.
    test('a sharing violation on the live page after the archive landed and the limit passed is retried', () async {
      const limit = Duration(seconds: 2);
      RandomAccessFile? holder;
      Timer? release;
      addTearDown(() {
        release?.cancel();
        try {
          holder?.closeSync();
        } on FileSystemException {
          // Already closed.
        }
      });
      final out = await roll(
        limit: limit,
        seam: (step, w) async {
          if (step != 'live-writer') return;
          await Future<void>.delayed(limit + const Duration(milliseconds: 300));
          holder = File(pagePath(livePage)).openSync();
          release = Timer(const Duration(milliseconds: 400), holder!.closeSync);
        },
      );
      expect(out.isError, isFalse, reason: out.text);
      expect(copies(), hasLength(1));
      expect(texts(liveBox()), ['']);
    }, skip: !Platform.isWindows);

    test('a resumed rollover whose clear is tried again after the limit passed is busy: nothing had changed yet', () async {
      await expectLater(
        roll(
          seam: (step, w) async {
            if (step == 'copied') throw StateError('the server ends here');
          },
        ),
        throwsStateError,
      );
      expect(copies(), hasLength(1));
      const limit = Duration(seconds: 3);
      final clock = Stopwatch()..start();
      var clears = 0;
      final out = await roll(
        limit: limit,
        seam: (step, w) async {
          if (step == 'beforeClear' && ++clears == 2) {
            await Future<void>.delayed(limit + const Duration(milliseconds: 300) - clock.elapsed);
          }
          // The live page changes after its first look: the move aside is
          // committed, then put back.
          if (step == 'live-writer' && clears == 1) w.beforeAside = () async => appendLive('late');
        },
      );
      expect(clears, 2, reason: 'the clear was tried again');
      expect(out.isError, isTrue);
      expect(out.text, contains(notClearedText));
      expect(texts(liveBox()), ['one', 'two', 'three', 'late'], reason: 'nothing written after the limit');
      expect(copies(), hasLength(1));
    });

    test('an entry appended while the live publish prepares (the file changes under it) is retried', () async {
      var appended = false;
      final out = await roll(
        seam: (step, w) async {
          if (step == 'live-writer' && !appended) {
            appended = true;
            w.beforeAside = () async => appendLive('mid-publish');
          }
        },
      );
      expect(out.isError, isFalse, reason: out.text);
      expect(texts(liveBox()), ['mid-publish']);
      expect(copies(), hasLength(1), reason: 'the copy is not redone');
    });
  });

  group('verify before clear', () {
    test('the archive replaced without the copy: no clear, the live bytes unchanged', () async {
      final archiveBefore = File(pagePath(archivePage)).readAsStringSync();
      final liveBefore = File(pagePath(livePage)).readAsStringSync();
      final out = await roll(
        seam: (step, w) async {
          if (step == 'copied') File(pagePath(archivePage)).writeAsStringSync(archiveBefore);
        },
      );
      expect(out.isError, isTrue);
      expect(out.text, contains('could not be verified'));
      expect(File(pagePath(livePage)).readAsStringSync(), liveBefore);
    });

    test('the copy with a changed block: no clear', () async {
      final liveBefore = File(pagePath(livePage)).readAsStringSync();
      final out = await roll(
        seam: (step, w) async {
          if (step != 'copied') return;
          final c = copies().single;
          final d = (c.data!.decode()! as Map).cast<String, Object?>();
          final doc = Map<String, Object?>.from(d['document']! as Map);
          doc['children'] = [_para('changed'), ...(doc['children']! as List).skip(1)];
          replaceArchive((p) => p.replaceNode(_resealed(c, {...d, 'document': doc})));
        },
      );
      expect(out.isError, isTrue);
      expect(out.text, contains('could not be verified'));
      expect(File(pagePath(livePage)).readAsStringSync(), liveBefore);
    });

    test('2b: the archive replaced without the copy after verify, while the live replace prepares: no clear', () async {
      final archiveBefore = File(pagePath(archivePage)).readAsStringSync();
      final liveBefore = File(pagePath(livePage)).readAsStringSync();
      final out = await roll(
        seam: (step, w) async {
          if (step == 'live-writer') w.beforeAside = () async => File(pagePath(archivePage)).writeAsStringSync(archiveBefore);
        },
      );
      expect(out.isError, isTrue);
      expect(File(pagePath(livePage)).readAsStringSync(), liveBefore);
      expect(strays(livePage), isEmpty);
    });

    test('2c: the archive replaced after the live publish, before retirement: the old bytes are kept (nothing lost)', () async {
      final archiveBefore = File(pagePath(archivePage)).readAsStringSync();
      final out = await roll(
        seam: (step, w) async {
          if (step == 'live-writer') w.beforeAsideDelete = (aside) async => File(pagePath(archivePage)).writeAsStringSync(archiveBefore);
        },
      );
      expect(out.isError, isFalse, reason: out.text);
      expect(texts(liveBox()), ['']);
      final kept = strays(livePage);
      expect(kept, hasLength(1), reason: 'the old live bytes stay as a conflict copy');
      final keptBox = readPage(File(kept.single).readAsStringSync()).node(_log)! as BoxRecord;
      expect(texts(keptBox), ['one', 'two', 'three']);
    });

    test('2c-prime: the archive replaced at the drop\'s final read: the set-aside is kept', () async {
      final archiveBefore = File(pagePath(archivePage)).readAsStringSync();
      final out = await roll(
        seam: (step, w) async {
          if (step == 'live-writer') w.afterFinalRead = (p) async => File(pagePath(archivePage)).writeAsStringSync(archiveBefore);
        },
      );
      expect(out.isError, isFalse, reason: out.text);
      expect(strays(livePage), hasLength(1));
    });

    // Verification R-1 (V-1): the older archive renamed over its path while
    // the drop's own archive read is under way (on POSIX the open handle still
    // gives the copy): the read's identity bracket sees the replace.
    test('V-1: the archive replaced during the drop\'s archive read itself: the set-aside is kept', () async {
      final archiveBefore = File(pagePath(archivePage)).readAsStringSync();
      var replaced = false;
      addTearDown(() => ClosedWriter.archiveReadHookForTest = null);
      final out = await roll(
        seam: (step, w) async {
          if (step != 'live-writer') return;
          w.afterFinalRead = (p) async {
            // The next archive read is stillRedundant's, inside the drop.
            ClosedWriter.archiveReadHookForTest = (path) {
              ClosedWriter.archiveReadHookForTest = null;
              final older = File('$path.older')..writeAsStringSync(archiveBefore);
              older.renameSync(path);
              replaced = true;
            };
          };
        },
      );
      expect(replaced, isTrue, reason: 'the archive was replaced during its read');
      expect(out.isError, isFalse, reason: out.text);
      final kept = strays(livePage);
      expect(kept, hasLength(1), reason: 'the old live bytes stay as a conflict copy');
      final keptBox = readPage(File(kept.single).readAsStringSync()).node(_log)! as BoxRecord;
      expect(texts(keptBox), ['one', 'two', 'three']);
    });

    // Verification 2, R-1 (VR-1): the identity brackets the validation too.
    test('VR-1: the archive replaced while its bytes are validated, after the read: the set-aside is kept', () async {
      final archiveBefore = File(pagePath(archivePage)).readAsStringSync();
      var replaced = false;
      addTearDown(() => ClosedWriter.archiveValidatedHookForTest = null);
      final out = await roll(
        seam: (step, w) async {
          if (step != 'live-writer') return;
          w.afterFinalRead = (p) async {
            // The next archive check is stillRedundant's, inside the drop.
            ClosedWriter.archiveValidatedHookForTest = (path) {
              ClosedWriter.archiveValidatedHookForTest = null;
              final older = File('$path.older')..writeAsStringSync(archiveBefore);
              older.renameSync(path);
              replaced = true;
            };
          };
        },
      );
      expect(replaced, isTrue, reason: 'the archive was replaced during its validation');
      expect(out.isError, isFalse, reason: out.text);
      final kept = strays(livePage);
      expect(kept, hasLength(1), reason: 'the old live bytes stay as a conflict copy');
      final keptBox = readPage(File(kept.single).readAsStringSync()).node(_log)! as BoxRecord;
      expect(texts(keptBox), ['one', 'two', 'three']);
    });

    test('a volume with no file stamps: the rollover lands and leaves no conflict copy', () async {
      debugFileIdError = 87;
      addTearDown(() => debugFileIdError = null);
      final out = await roll();
      expect(out.isError, isFalse, reason: out.text);
      expect(texts(liveBox()), ['']);
      expect(copies(), hasLength(1));
      expect(strays(livePage), isEmpty);
      expect(strays(archivePage), isEmpty);
    });

    test('the archive\'s identity in doubt at the drop: the set-aside is kept', () async {
      addTearDown(() => debugFileIdError = null);
      final out = await roll(
        seam: (step, w) async {
          if (step != 'live-writer') return;
          // The live page's own answers stay clear; only the archive's fail.
          w.stampOf = (_) => noStampsHere;
          w.afterFinalRead = (_) async => debugFileIdError = 5;
        },
      );
      expect(debugFileIdError, 5);
      // The live page's folder can't be told then either: not counted as saved.
      expect(out.isError, isTrue);
      expect(out.text, contains('may have been saved'));
      expect(strays(livePage), hasLength(1));
    });

    // The publish of the page [id] [installs] its new text or not, then fails.
    // [first] runs as it starts, after the writer last asked.
    void failPublishOf(String id, {required bool installs, void Function()? first}) {
      addTearDown(() {
        debugPublishAsAndroid = null;
        nonLinkPublisher = null;
      });
      debugPublishAsAndroid = true;
      nonLinkPublisher = (from, to, hook, {retainLink = false}) {
        hook?.call();
        final e = FileSystemException('failed', to, OSError('', Platform.isWindows ? 5 : 13));
        final ours = from.endsWith('.tmp') && to.endsWith('$id.canvas');
        if (ours) first?.call();
        if (ours && !installs) throw e;
        if (File(to).existsSync()) return false;
        File(from).renameSync(to);
        if (ours) throw e;
        return true;
      };
    }

    test('the archive copy is installed, then its publish fails: it may have been saved, and nothing is cleared', () async {
      failPublishOf(archivePage, installs: true);
      final out = await roll();
      expect(copies(), hasLength(1));
      expect(texts(liveBox()), ['one', 'two', 'three']);
      expect(out.text, aiPublicationUnsureText);
    });

    test('the system refuses the archive copy: nothing was changed', () async {
      failPublishOf(archivePage, installs: false);
      final out = await roll();
      expect(copies(), isEmpty);
      expect(texts(liveBox()), ['one', 'two', 'three']);
      expect(out.text, contains('Nothing was changed'));
    });

    test('the copy is made and the system refuses the clear: never "nothing was changed"', () async {
      failPublishOf(livePage, installs: false);
      final out = await roll();
      expect(copies(), hasLength(1));
      expect(texts(liveBox()), ['one', 'two', 'three']);
      expect(out.text, 'Noted could not save the change. $notClearedText');
    });

    test('the clear is installed, then its publish fails: it may have been saved, and the copy stays', () async {
      failPublishOf(livePage, installs: true);
      final out = await roll();
      expect(copies(), hasLength(1));
      expect(out, (text: '$aiPublicationUnsureText $aiRolloverCopyText', isError: true));
    });

    test('the clear is refused or may have been saved, and the copy goes: it is not said to stay', () async {
      for (final installs in [false, true]) {
        failPublishOf(livePage, installs: installs, first: () => replaceArchive((p) => p.removeNode(copies().single.id)));
        final out = await roll();
        expect(copies(), isEmpty);
        expect(
          out.text,
          installs ? '$aiPublicationUnsureText $aiRolloverCopyText' : 'Noted could not save the change. $notClearedText',
        );
      }
    });

    test('2d:after a race and a crash every removed entry is in a file on disk', () async {
      final archiveBefore = File(pagePath(archivePage)).readAsStringSync();
      await roll(
        seam: (step, w) async {
          if (step == 'live-writer') w.beforeAsideDelete = (aside) async => File(pagePath(archivePage)).writeAsStringSync(archiveBefore);
        },
      );
      final every = StringBuffer()..write(File(pagePath(livePage)).readAsStringSync());
      for (final f in [...strays(livePage), pagePath(archivePage)]) {
        every.write(File(f).readAsStringSync());
      }
      for (final t in ['one', 'two', 'three']) {
        expect(every.toString(), contains('"$t"'));
      }
    });
  });

  group('crash and resume', () {
    test('a crash after the copy: the rerun resumes it, one copy, the clear completes', () async {
      await expectLater(
        roll(
          seam: (step, w) async {
            if (step == 'copied') throw StateError('crash');
          },
        ),
        throwsStateError,
      );
      expect(copies(), hasLength(1));
      expect(texts(liveBox()), ['one', 'two', 'three'], reason: 'nothing cleared yet');
      final out = await roll();
      expect(out.isError, isFalse, reason: out.text);
      expect(copies(), hasLength(1), reason: 'resumed, not copied again');
      expect(texts(liveBox()), ['']);
    });

    test('a copy whose after is stale is a duplicate: a new copy is made', () async {
      // An unfinished copy from an older rollover (it names another last id).
      final live = liveBox();
      final stale = buildArchiveCopy(
        live: live,
        newBoxId: 'oldcopy',
        bounds: const Bounds(0, 900, 360, 200),
        rolloverId: 'aaaaaaaaaaaaaaaa',
        after: 'zzzzzzzzzzzzzzzz',
        from: null,
        to: 1,
        reason: 'old',
        sourcePage: livePage,
        rev: 'oldrev',
      )!;
      replaceArchive((p) => p.insertNode(stale.box));
      final out = await roll();
      expect(out.isError, isFalse, reason: out.text);
      expect(copies(), hasLength(2));
      expect(texts(liveBox()), ['']);
    });
  });

  // Area invariants R-4: the archive's restrictions count from the moment they
  // are on disk, at each step between the copy and the removal. An AI box: a note's
  // type can't be turned off (0111).
  group('the archive page no longer allows the type, so the copy is not decoded', () {
    const parent = 'a300000000000002';
    final ways = <String, void Function()>{
      'its own header': () => replaceArchive((p) => p.withMeta(p.meta.withBoxType(aiBoxTypeId, false))),
      'a page above': () => File(pagePath(parent)).writeAsStringSync(
        writePage(read(parent).withMeta(read(parent).meta.withBoxType(aiBoxTypeId, false))),
      ),
      'the binder': () {
        final f = File('$trips/$binderFileName');
        f.writeAsStringSync(Binder.parse(f.readAsStringSync()).withBoxType(aiBoxTypeId, false).write());
      },
    };
    // A file that isn't downloaded says nothing, and is not asked for.
    final unread = <String, void Function()>{
      'a page above, not downloaded': () => debugMarkDataless(pagePath(parent)),
      'a page above, only its stub there': () => File(pagePath(parent)).renameSync('$trips/${stubNameOf('$parent.canvas')}'),
      'the binder, not downloaded': () => debugMarkDataless('$trips/$binderFileName'),
    };
    late int decoded;
    setUp(() {
      decoded = 0;
      putLive(['one', 'two', 'three'], type: aiBoxTypeId);
      File(pagePath(parent)).writeAsStringSync(writePage(page(parent, 'Parent', ai: 'open')));
      replaceArchive((p) => p.withMeta(p.meta.withPlacement(parentId: parent, order: 1)));
    });
    tearDown(() {
      archiveDecodeHookForTest = null;
      debugDatalessPaths = null;
    });

    // Turns the type off by [way] and counts the decodes from then on.
    void turnOff(String way) {
      (ways[way] ?? unread[way])!();
      archiveDecodeHookForTest = (_) => decoded++;
    }

    for (final way in ways.keys) {
      for (final at in ['copied', 'verified', 'beforeClear']) {
        test('$way, at $at: nothing leaves the live box', () async {
          final before = File(pagePath(livePage)).readAsBytesSync();
          final out = await roll(seam: (step, w) async => step == at ? turnOff(way) : null);
          expect(out.isError, isTrue);
          // From the clear on, the live page is asked first: the binder is above both.
          final why = way == 'the binder' && at != 'copied' ? 'This box does not take writes' : 'The archive page does not allow this kind of box.';
          expect(out.text, allOf(startsWith(why), endsWith(notClearedText)));
          expect(decoded, 0);
          archiveDecodeHookForTest = null;
          expect(File(pagePath(livePage)).readAsBytesSync(), before);
          expect(copies().single.typeId, aiBoxTypeId);
          expect(texts(copies().single), ['one', 'two', 'three']);
        });
      }
    }

    for (final way in [...ways.keys, ...unread.keys]) {
      test('$way, right before the live file is replaced: nothing leaves the live box', () async {
        final before = File(pagePath(livePage)).readAsBytesSync();
        final out = await roll(seam: (step, w) async => step == 'live-writer' ? turnOff(way) : null);
        expect(out.isError, isTrue);
        expect(out.text, endsWith(notClearedText));
        expect(decoded, 0);
        expect(File(pagePath(livePage)).readAsBytesSync(), before);
        expect(strays(livePage), isEmpty);
      });

      test('$way, once the live file is replaced: the old bytes are kept', () async {
        final before = File(pagePath(livePage)).readAsBytesSync();
        final out = await roll(
          seam: (step, w) async {
            if (step == 'live-writer') w.beforeAsideDelete = (_) async => turnOff(way);
          },
        );
        expect(out.isError, isFalse, reason: out.text);
        expect(decoded, 0);
        expect(File(strays(livePage).single).readAsBytesSync(), before);
      });
    }

    // What the library loaded last doesn't say: the files do.
    const other = 'a300000000000003';
    void restricted(String id) => File(pagePath(id)).writeAsStringSync(
      writePage(page(id, 'Off', ai: 'open').withMeta(page(id, 'Off', ai: 'open').meta.withBoxType(aiBoxTypeId, false))),
    );
    void liveUnder(String parentId) => File(pagePath(livePage)).writeAsStringSync(
      writePage(read(livePage).withMeta(read(livePage).meta.withPlacement(parentId: parentId, order: 1))),
    );
    for (final (name, change) in <(String, void Function())>[
      ('the archive page moved under a page that turns the type off', () => replaceArchive((p) => p.withMeta(p.meta.withPlacement(parentId: other, order: 1)))),
      ('the page above the archive page gone', () => File(pagePath(parent)).deleteSync()),
      ('the page above the live page turning the type off', () => restricted('a300000000000004')),
    ]) {
      test('$name, right before the live file is replaced: nothing leaves the live box', () async {
        restricted(other);
        File(pagePath('a300000000000004')).writeAsStringSync(writePage(page('a300000000000004', 'Above', ai: 'open')));
        liveUnder('a300000000000004');
        final before = File(pagePath(livePage)).readAsBytesSync();
        final out = await roll(
          seam: (step, w) async {
            if (step != 'live-writer') return;
            change();
            if (!name.contains('live page')) archiveDecodeHookForTest = (_) => decoded++;
          },
        );
        expect(out.isError, isTrue);
        expect(out.text, endsWith(notClearedText));
        expect(decoded, 0);
        archiveDecodeHookForTest = null;
        expect(File(pagePath(livePage)).readAsBytesSync(), before);
        expect(strays(livePage), isEmpty);
        expect(texts(copies().single), ['one', 'two', 'three']);
      });
    }

    test('a page above the archive page held by two files: nothing is written', () async {
      File('$trips/copy.canvas').writeAsStringSync(writePage(page(parent, 'Parent', ai: 'open')));
      final before = [for (final id in [livePage, archivePage]) File(pagePath(id)).readAsBytesSync()];
      expect((await roll()).isError, isTrue);
      expect([for (final id in [livePage, archivePage]) File(pagePath(id)).readAsBytesSync()], before);
    });

    test('a page above with a copy in another folder is not read as the one above', () async {
      Future<bool> allowed() async {
        final library = await NotedLibrary.load(data);
        LibraryPage at(String id) => library.pages.singleWhere((p) => p.id == id);
        final plan = RolloverPlan(library: library, live: at(livePage), archive: at(archivePage), boxId: _log, reason: '', rolloverId: 'r', copyId: 'c');
        return plan.allowedOnDisk(at(archivePage).page.meta, aiBoxTypeId);
      }

      expect(await allowed(), isTrue, reason: 'control');
      File('${data.path}/pages/copy.canvas').writeAsStringSync(writePage(page(parent, 'Parent', ai: 'open')));
      expect(await allowed(), isFalse);
    });
  });

  group('aborts at the clear leave the live box untouched', () {
    test('an early entry edited mid-flight', () async {
      final out = await roll(
        seam: (step, w) async {
          if (step == 'verified') editLive((k) => [_para('ONE'), ...k.skip(1)]);
        },
      );
      expect(out.isError, isTrue);
      expect(texts(liveBox()), ['ONE', 'two', 'three']);
      expect(copies(), hasLength(1), reason: 'the copy stays, complete and unfinished');
    });

    test('the level is lowered between the copy and the clear', () async {
      final out = await roll(
        seam: (step, w) async {
          if (step == 'verified') {
            editLive((k) => k, onSettings: (s) => {...s, 'steward': {'access': {_id: 'write'}}});
          }
        },
      );
      expect(out.isError, isTrue);
      expect(texts(liveBox()), ['one', 'two', 'three']);
    });

    test('the box type disallowed in the live page header between the copy and the clear: nothing is cleared (R-1)', () async {
      final out = await roll(
        seam: (step, w) async {
          if (step != 'verified') return;
          final f = File(pagePath(livePage));
          final p = readPage(f.readAsStringSync());
          f.writeAsStringSync(writePage(p.withMeta(p.meta.withBoxType('noted.note', false))));
        },
      );
      expect(out.isError, isTrue);
      expect(texts(liveBox()), ['one', 'two', 'three']);
    });

    for (final (name, id) in [('live', livePage), ('archive', archivePage)]) {
      test('the $name page comes under a page with a field twice that turns the box type off, between the copy and the clear: nothing is cleared (discovery R-3)', () async {
        const parent = 'a300000000000001';
        final out = await roll(
          seam: (step, w) async {
            if (step != 'verified') return;
            final p = page(parent, 'Parent', ai: 'open');
            final text = writePage(p.withMeta(p.meta.withBoxType('noted.note', false))).trimRight();
            File(pagePath(parent)).writeAsStringSync('${text.substring(0, text.length - 1)},"nodes":[]}');
            final under = read(id);
            File(pagePath(id)).writeAsStringSync(writePage(under.withMeta(under.meta.withPlacement(parentId: parent, order: 1))));
          },
        );
        expect(out.isError, isTrue);
        expect(texts(liveBox()), ['one', 'two', 'three']);
      });
    }

    test('rollover turned off between the copy and the clear', () async {
      final out = await roll(
        seam: (step, w) async {
          if (step == 'verified') editLive((k) => k, onSettings: (s) => {...s, 'rollover': {'mode': 'off'}});
        },
      );
      expect(out.isError, isTrue);
      expect(texts(liveBox()), ['one', 'two', 'three']);
    });

    test('the box becomes conflicted between the copy and the clear', () async {
      final out = await roll(
        seam: (step, w) async {
          if (step != 'verified') return;
          final b = liveBox();
          final other = b.withContent(data: b.data!, dataVersion: 1, snapshotText: 'x', newRev: 'other');
          File(pagePath(livePage)).writeAsStringSync(
            writePage(read(livePage).replaceNode(b.withConflicts([BoxConflict.other(node: other.toRaw(), at: 1)]))),
          );
        },
      );
      expect(out.isError, isTrue);
      expect(texts(liveBox()), ['one', 'two', 'three']);
    });

    test('the box gets an unreadable recorded version between the copy and the clear (area 2 R-6)', () async {
      final out = await roll(
        seam: (step, w) async {
          if (step == 'verified') recordNewerVersion(pagePath(livePage), _log);
        },
      );
      expect(out.isError, isTrue);
      expect(texts(liveBox()), ['one', 'two', 'three']);
    });

    test('a rollover by someone else meanwhile (last.id moved): nothing removed', () async {
      final out = await roll(
        seam: (step, w) async {
          if (step == 'verified') {
            editLive((k) => k, onSettings: (s) => {...s, 'rollover': {'mode': 'steward', 'last': {'id': 'ffffffffffffffff', 'at': 5}}});
          }
        },
      );
      expect(out.isError, isTrue);
      expect(texts(liveBox()), ['one', 'two', 'three']);
    });
  });

  // Each way the clear is refused once the archive copy is there, whether this
  // rollover made it or found it from one that was cut short.
  group('once the copy is made, a refusal says that a copy may be there and nothing was cleared (RA-1, R-11, R-14):', () {
    void onLivePage(NotedPage Function(NotedPage p) change) =>
        File(pagePath(livePage)).writeAsStringSync(writePage(change(read(livePage))));
    void changeSteward(Map<String, Object?> Function(Map<String, Object?> d) change) => onLivePage((p) {
      final b = p.node('stw')! as BoxRecord;
      final d = (b.data!.decode()! as Map).cast<String, Object?>();
      return p.replaceNode(b.withContent(data: RawJson.encode(change(d)), dataVersion: 1, snapshotText: '', newRev: 'r-stw2'));
    });

    final sites = <String, (String, void Function(), String)>{
      'the live page can\'t be read': ('beforeClear', () => File(pagePath(livePage)).writeAsStringSync('{'), 'No such box'),
      'the live page is gone': ('beforeClear', () => File(pagePath(livePage)).deleteSync(), 'No such box'),
      'the box is gone': ('beforeClear', () => onLivePage((p) => p.removeNode(_log)), 'No such box'),
      'the live page turns the box type off': (
        'beforeClear',
        () => onLivePage((p) => p.withMeta(p.meta.withBoxType('noted.note', false))),
        'does not take writes',
      ),
      'rollover is off': (
        'beforeClear',
        () => editLive((k) => k, onSettings: (s) => {...s, 'rollover': {'mode': 'off'}}),
        rolloverOffText,
      ),
      'the entries changed': ('beforeClear', () => editLive((k) => [_para('ONE'), ...k.skip(1)]), rolloverPrefixText),
      'the last check, no longer approved': ('beforeClear', () => File('${data.path}/ai-access.json').deleteSync(), 'Approve this code'),
      'the last check, the code is revoked': (
        'beforeClear',
        () => changeSteward((d) => {...d, 'codes': <Object?>[]}),
        'not valid',
      ),
      'the last check, closed writes are off': (
        'beforeClear',
        () => changeSteward((d) => {...d, 'closedWrites': false}),
        stewardClosedOffText,
      ),
      'the last check, the archive page is gone': ('beforeClear', () => File(pagePath(archivePage)).deleteSync(), 'No such page'),
      'the last check, the archive page can\'t be read': (
        'beforeClear',
        () => File(pagePath(archivePage)).writeAsStringSync('{'),
        'No such page',
      ),
      'the entries changed, and the copy is gone': (
        'beforeClear',
        () {
          editLive((k) => [_para('ONE'), ...k.skip(1)]);
          replaceArchive((p) => p.removeNode(copies().single.id));
        },
        rolloverPrefixText,
      ),
      'the live page is gone, and the archive page with it': (
        'beforeClear',
        () {
          File(pagePath(livePage)).deleteSync();
          File(pagePath(archivePage)).deleteSync();
        },
        'No such box',
      ),
      'the last check, the archive page turns the box type off': (
        'beforeClear',
        () => replaceArchive((p) => p.withMeta(p.meta.withBoxType('noted.note', false))),
        'does not allow this kind of box',
      ),
      'the copy can\'t be verified': (
        'copied',
        () => replaceArchive((p) => p.removeNode(copies().single.id)),
        'could not be verified',
      ),
    };
    for (final resumed in [false, true]) {
      for (final MapEntry(key: name, value: (at, change, why)) in sites.entries) {
        test('$name${resumed ? ', the copy found' : ''}', () async {
          if (resumed) {
            await expectLater(roll(seam: (step, w) async => step == 'copied' ? throw StateError('crash') : null), throwsStateError);
          }
          final cleared = <String>[];
          final out = await roll(
            seam: (step, w) async {
              if (step == at) change();
              if (step == 'live-writer') cleared.add(step);
            },
          );
          expect(cleared, isEmpty, reason: 'the clear was not begun');
          expect(out.isError, isTrue);
          expect(out.text.toLowerCase(), isNot(contains('nothing was changed')));
          expect(out.text, allOf(contains(why), endsWith(' $notClearedText')));
          expect(out.text, isNot(contains('stays')));
        });
      }
    }

    // Codex 2026-12-29 R-14: the answer looked the copy up, and decoded it.
    for (final inherited in [false, true]) {
      test('an AI box, and ${inherited ? 'a page above the archive page' : 'the archive page'} turns AI boxes off: the copy is not read again', () async {
        putLive(['one', 'two', 'three'], type: 'noted.ai');
        const above = 'd000000000000009';
        void saveAbove(bool allowed) {
          final p = readPage(File(pagePath(archivePage)).readAsStringSync().replaceAll(archivePage, above));
          final empty = [for (final n in p.nodes) if (n is BoxRecord) n.id].fold(p, (q, id) => q.removeNode(id));
          final meta = empty.meta.withParent(null);
          File(pagePath(above)).writeAsStringSync(writePage(empty.withMeta(allowed ? meta : meta.withBoxType('noted.ai', false))));
        }

        if (inherited) {
          saveAbove(true);
          replaceArchive((p) => p.withMeta(p.meta.withParent(above)));
        }
        final live = File(pagePath(livePage)).readAsStringSync();
        var archive = '';
        final looked = <String>[];
        addTearDown(() => ClosedWriter.archiveReadHookForTest = null);
        final out = await roll(
          seam: (step, w) async {
            if (step != 'beforeClear') return;
            inherited ? saveAbove(false) : replaceArchive((p) => p.withMeta(p.meta.withBoxType('noted.ai', false)));
            archive = File(pagePath(archivePage)).readAsStringSync();
            // Called between a read of the copy and its decoding.
            ClosedWriter.archiveReadHookForTest = looked.add;
          },
        );
        expect(looked, isEmpty, reason: 'nothing of the archive page is read or decoded for the refusal');
        expect(out, (text: 'The archive page does not allow this kind of box. $aiRolloverNotClearedText', isError: true));
        expect(File(pagePath(livePage)).readAsStringSync(), live);
        expect(File(pagePath(archivePage)).readAsStringSync(), archive);
      });
    }

    test('the time limit passed, the copy found', () async {
      await expectLater(roll(seam: (step, w) async => step == 'copied' ? throw StateError('crash') : null), throwsStateError);
      const limit = Duration(seconds: 2);
      final out = await roll(
        limit: limit,
        seam: (step, w) async {
          if (step == 'beforeClear') await Future<void>.delayed(limit + const Duration(milliseconds: 300));
        },
      );
      expect(out.text, allOf(startsWith('Noted is busy'), endsWith(notClearedText), isNot(contains('othing was changed'))));
      expect(texts(liveBox()), ['one', 'two', 'three']);
    });

    test('the page keeps changing', () async {
      final out = await roll(
        seam: (step, w) async {
          if (step == 'live-writer') w.beforeAside = () async => appendLive('more');
        },
      );
      expect(out.text, 'The page keeps changing. Try again. $notClearedText');
      expect(texts(liveBox()), ['one', 'two', 'three', 'more', 'more', 'more']);
    });

    test('the page keeps changing, and the copy goes', () async {
      var tries = 0;
      final out = await roll(
        seam: (step, w) async {
          if (step != 'live-writer') return;
          tries++;
          w.beforeAside = () async => appendLive('more');
          if (tries == 3) w.afterAside = (_) async => replaceArchive((p) => p.removeNode(copies().single.id));
        },
      );
      expect(out.text, 'The page keeps changing. Try again. $notClearedText');
      expect(texts(liveBox()), ['one', 'two', 'three', 'more', 'more', 'more']);
    });

    test('the time limit passed, and the copy is gone', () async {
      const limit = Duration(seconds: 2);
      await expectLater(roll(seam: (step, w) async => step == 'copied' ? throw StateError('crash') : null), throwsStateError);
      final out = await roll(
        limit: limit,
        seam: (step, w) async {
          if (step != 'beforeClear') return;
          await Future<void>.delayed(limit + const Duration(milliseconds: 300));
          replaceArchive((p) => p.removeNode(copies().single.id));
        },
      );
      expect(out.text, allOf(startsWith('Noted is busy'), endsWith(notClearedText)));
      expect(texts(liveBox()), ['one', 'two', 'three']);
    });

    test('the copy goes while the clear prepares: it could not be verified', () async {
      final out = await roll(
        seam: (step, w) async {
          if (step == 'live-writer') w.beforeAside = () async => replaceArchive((p) => p.removeNode(copies().single.id));
        },
      );
      expect(out.text, 'The archive copy could not be verified. $notClearedText');
      expect(texts(liveBox()), ['one', 'two', 'three']);
    });

    test('a code used by its name: revoked and expired read alike (0272)', () async {
      final said = <String>{};
      final before = File(pagePath(livePage)).readAsStringSync();
      for (final expired in [true, false]) {
        File(pagePath(livePage)).writeAsStringSync(before);
        final out = await runZoned(
          () => roll(
            seam: (step, w) async {
              if (step != 'beforeClear') return;
              changeSteward(
                (d) => {
                  ...d,
                  'codes': [
                    if (expired)
                      for (final c in d['codes']! as List) {...(c as Map).cast<String, Object?>(), 'expires': '2026-01-03T00:00:00.000Z'},
                  ],
                },
              );
            },
          ),
          zoneValues: {viaAliasKey: true},
        );
        said.add(out.text);
      }
      expect(said, {'$badCodeText $notClearedText'});
    });
  });

  group('two rollovers on stale bytes', () {
    // Another writer's whole rollover (copy, then clear, with its own id).
    void otherRollover() {
      final live = read(livePage);
      final b = live.node(_log)! as BoxRecord;
      final c = buildArchiveCopy(
        live: b,
        newBoxId: 'aaaaaaaaaaaaaaaa',
        bounds: const Bounds(40, 900, 360, 200),
        rolloverId: 'aaaaaaaaaaaaaaaa',
        after: null,
        from: null,
        to: 5000,
        reason: 'other',
        sourcePage: livePage,
        rev: 'aaaaaaaaaaaaaaab',
      )!;
      File(pagePath(archivePage)).writeAsStringSync(writePage(read(archivePage).insertNode(c.box)));
      final cleared = clearRolledBlocks(b, c.blocks, rolloverId: 'aaaaaaaaaaaaaaaa', after: null, at: 5000, mode: RolloverMode.steward, newRev: 'aaaaaaaaaaaaaaac');
      File(pagePath(livePage)).writeAsStringSync(writePage(live.replaceNode(cleared.box!)));
    }

    test('A clears while B holds its copy: B\'s clear is refused, B reruns with a fresh copy, nothing is lost', () async {
      final b1 = await roll(
        seam: (step, w) async {
          if (step == 'verified') otherRollover();
        },
      );
      expect(b1.isError, isTrue);
      expect(texts(liveBox()), ['']);
      expect(copies(), hasLength(2), reason: 'A\'s copy and B\'s unfinished copy');
      appendLive('later');
      final b2 = await roll();
      expect(b2.isError, isFalse, reason: b2.text);
      expect(copies(), hasLength(3), reason: 'a fresh copy: B\'s stale one is not resumed');
      expect(texts(liveBox()), ['']);
      expect({for (final c in copies()) ...texts(c)}, containsAll(['one', 'two', 'three', 'later']));
    });

    test('A cleared and the same entries are back: B\'s clear reaches the last.id check and is refused', () async {
      final out = await roll(
        seam: (step, w) async {
          if (step != 'verified') return;
          otherRollover();
          editLive((k) => [_para('one'), _para('two'), _para('three')]);
        },
      );
      expect(out.isError, isTrue);
      expect(out.text, contains(rolloverMovedText));
      expect(texts(liveBox()), ['one', 'two', 'three'], reason: 'the entries are still there: the prefix matched, last.id did not');
    });
  });

  group('steward.text', () {
    String hashOf(List<String> t) => stewardDocumentHash({'type': 'page', 'children': [for (final b in t) _para(b)]});

    test('follows when it matched the document being replaced', () async {
      putLive(['one', 'two', 'three'], settingsMap: settings(steward: {'text': hashOf(['one', 'two', 'three'])}));
      expect((await roll()).isError, isFalse);
      final st = ((liveBox().data!.decode()! as Map)['settings']! as Map)['steward']! as Map;
      expect(
        st['text'],
        stewardDocumentHash({'type': 'page', 'children': [{'type': 'paragraph', 'data': {'delta': <Object?>[]}}]}),
        reason: 'the empty paragraph a cleared box holds',
      );
    });

    test('a mid-flight append is decided on the re-read bytes: the hash no longer matches, so it is left', () async {
      final old = hashOf(['one', 'two', 'three']);
      putLive(['one', 'two', 'three'], settingsMap: settings(steward: {'text': old}));
      final out = await roll(
        seam: (step, w) async {
          if (step == 'verified') appendLive('appended');
        },
      );
      expect(out.isError, isFalse, reason: out.text);
      final st = ((liveBox().data!.decode()! as Map)['settings']! as Map)['steward']! as Map;
      expect(st['text'], old);
    });
  });

  group('refusals', () {
    Future<void> refused(Future<ToolOutput> r, {String? text}) async {
      final before = File(pagePath(livePage)).readAsStringSync();
      final archiveBefore = File(pagePath(archivePage)).readAsStringSync();
      final out = await r;
      expect(out.isError, isTrue, reason: out.text);
      if (text != null) expect(out.text, contains(text));
      expect(File(pagePath(livePage)).readAsStringSync(), before);
      expect(File(pagePath(archivePage)).readAsStringSync(), archiveBefore, reason: 'the server never changes the archive on a refusal');
    }

    test('a disallowed type is refused before any decode of the box (0166): an unreadable box says so as unavailable', () async {
      // A box whose data can't be read (no document), its type switched off by the binder.
      putLive(['one'], settingsMap: settings());
      final f = File(pagePath(livePage));
      final p = readPage(f.readAsStringSync());
      final b = p.node(_log)! as BoxRecord;
      f.writeAsStringSync(writePage(p.replaceNode(b.withContent(data: RawJson.encode({'settings': settings()}), dataVersion: 1, snapshotText: '', newRev: 'nodoc'))));
      final bf = File('$trips/$binderFileName');
      bf.writeAsStringSync(Binder.parse(bf.readAsStringSync()).withBoxType('noted.note', false).write());
      final out = await roll();
      expect(out.isError, isTrue);
      expect(out.text, isNot(contains("can't be read")), reason: 'availability first, no decode');
    });

    test('no archive page, the live page as archive, an unknown or unreached page', () async {
      final a = args()..remove('archive_page');
      await refused(roll(a: a), text: rolloverNoArchiveText);
      await refused(roll(a: args(archive: livePage)), text: "can't be the page");
      await refused(roll(a: args(archive: 'nope')));
      await refused(roll(a: args(archive: Ids.binderGuarded)));
      await refused(roll(a: args(archive: Ids.public)));
    });

    test('off, a missing or long reason, level Write', () async {
      putLive(['a'], settingsMap: settings(mode: 'off'));
      await refused(roll(), text: rolloverOffText);
      putLive(['a']);
      await refused(roll(a: args(reason: null)), text: 'reason');
      await refused(roll(a: args(reason: 'x' * 201)));
      putLive(['a'], settingsMap: settings(steward: {'access': {_id: 'write'}}));
      await refused(roll(), text: 'Organize');
    });

    test('a box the steward does not own and has no level in', () async {
      putLive(['a'], settingsMap: settings(owner: false));
      await refused(roll(), text: 'Organize');
    });

    test('flow, drawing and unknown box types', () async {
      for (final t in ['noted.flow', 'noted.drawing', 'x.unknown']) {
        putLive(['a'], type: t, id: _log);
        await refused(roll());
      }
    });

    test('a sealed box and a box without entries', () async {
      putLive(['']);
      await refused(roll(), text: 'empty');
      putLive(['a']);
      final b = liveBox();
      File(pagePath(livePage)).writeAsStringSync(writePage(read(livePage).replaceNode(b.withSeal(BoxSeal(rev: b.rev, at: 1, by: 'steward')))));
      await refused(roll(), text: sealedBoxText);
    });

    test('an archive page with a conflict, or one that disallows the type', () async {
      final p = read(archivePage);
      final box = BoxRecord.create(id: 'cbox', typeId: 'noted.note', dataVersion: 1, bounds: const Bounds(0, 0, 10, 10), data: RawJson.encode({'document': {'type': 'page', 'children': <Object?>[]}}), snapshotText: '', rev: 'a');
      final other = box.withContent(data: box.data!, dataVersion: 1, snapshotText: 'b', newRev: 'b');
      File(pagePath(archivePage)).writeAsStringSync(writePage(p.insertNode(box.withConflicts([BoxConflict.other(node: other.toRaw(), at: 1)]))));
      await refused(roll(), text: 'The archive page has a conflict to settle first.');
    });

    test('a live box with an unreadable recorded version (area 2 R-6)', () async {
      recordNewerVersion(pagePath(livePage), _log);
      await refused(roll(), text: "This box holds another version that can't be read here");
    });

    // Verification 2026-12-30, R-8: the steward's rights come from the box's
    // settings too.
    for (final key in ['encrypted', 'cipher']) {
      test('a live box with a recorded version marked "$key": no rollover, edit, label or move', () async {
        final box = liveBox();
        final fields = box.fields.set('noted', box.noted.set(key, RawJson.encode(true)).toRaw());
        final other = BoxRecord.tryRead(fields, fields.toRaw())!;
        File(pagePath(livePage)).writeAsStringSync(
          writePage(read(livePage).replaceNode(box.withConflicts([BoxConflict.other(node: other.toRaw(), at: 1)]))),
        );
        await refused(roll(), text: 'conflict');
        final on = {'page_id': livePage, 'box_id': _log};
        for (final (op, more) in <(String, Map<String, Object?>)>[
          ('edit_box', {'mode': 'append', 'content': 'x'}),
          ('set_box_label', {'label': 'snapshot'}),
          ('move_box', {'x': 5, 'y': 5}),
        ]) {
          await refused(
            NotedToolbox(data, session: 's', app: 'Test App', greetingTimeout: const Duration(milliseconds: 500), responseTimeout: const Duration(seconds: 5))
                .steward(op, code: token(_id), args: {...on, ...more}),
            text: linkErrorOutput(AiLinkError(AiLinkCode.conflict)).text,
          );
        }
      });
    }

    for (final late in [false, true]) {
      test('an archive page with an unreadable recorded version${late ? ', there after the first look' : ''} (area 2 R-6)', () async {
        replaceArchive((p) => p.insertNode(BoxRecord.create(id: 'cbox', typeId: 'noted.note', dataVersion: 1, bounds: const Bounds(0, 0, 10, 10), data: RawJson.encode({'document': {'type': 'page', 'children': <Object?>[]}}), snapshotText: '', rev: 'a')));
        void record() => recordNewerVersion(pagePath(archivePage), 'cbox');
        if (!late) record();
        var recorded = !late;
        final out = await NotedToolbox(
          data,
          session: 's',
          app: 'Test App',
          greetingTimeout: const Duration(milliseconds: 500),
          responseTimeout: const Duration(seconds: 5),
          beforeClosedRead: (_) async {
            if (!recorded) record();
            recorded = true;
          },
        ).steward('rollover_box', code: token(_id), args: args());
        expect(out.isError, isTrue);
        expect(out.text, contains("The archive page holds another version that can't be read here, so the box can't be rolled over."));
        expect(texts(liveBox()), ['one', 'two', 'three']);
        expect(copies(), isEmpty);
      });
    }

    test('the write is logged', () async {
      expect((await roll()).isError, isFalse);
      final log = File('${data.path}/ai-mcp-log.jsonl').readAsStringSync();
      expect(log, contains('steward_rollover_box'));
    });
  });

  // The steward's permission, in a file that is not the one being replaced,
  // goes after the last check read it and before the write (R-8).
  group('the steward\'s permission changes after the last check (R-8):', () {
    File binderFile() => File('$trips/$binderFileName');
    StewardBoxData boxData() => StewardBoxData(((read(livePage).node('stw')! as BoxRecord).data!.decode()! as Map).cast<String, Object?>());

    // The steward in the binder settings, as the app migrates its box.
    void writeSteward(StewardBoxData d, {String? to, bool retired = false}) {
      final b = Binder.parse(binderFile().readAsStringSync());
      var s = StewardSettings.tryRead(stewardMigration(existing: null, boxId: 'stw', versions: [d]))!;
      if (retired) s = s.withMigratedFrom(s.migratedFrom!.withRetired(true));
      File(to ?? binderFile().path).writeAsStringSync(b.withSteward(s.json).write());
    }

    void withdraw() => writeSteward(boxData().withClosedWrites(false));
    void withdrawOnPage() {
      final b = read(livePage).node('stw')! as BoxRecord;
      final d = boxData().withClosedWrites(false);
      File(pagePath(livePage)).writeAsStringSync(
        writePage(read(livePage).replaceNode(b.withContent(data: RawJson.encode(d.json), dataVersion: 1, snapshotText: '', newRev: 'r-stw2'))),
      );
    }

    final changes = <String, void Function()>{
      'closed writes are withdrawn': withdraw,
      'the steward is removed': () => binderFile().writeAsStringSync(
        jsonEncode((jsonDecode(binderFile().readAsStringSync()) as Map)..remove('steward')),
      ),
      'the steward\'s level in the box is lowered': () => editLive((k) => k, onSettings: (s) => {...s, 'steward': {'access': {_id: 'write'}}}),
      'the binder file is unreadable': () => binderFile().writeAsStringSync('{'),
      'the binder file is missing': () => binderFile().deleteSync(),
      'the binder file is another binder\'s': () => binderFile().writeAsStringSync(
        jsonEncode((jsonDecode(binderFile().readAsStringSync()) as Map)..['binderId'] = 'ffffffffffffffff'),
      ),
      'a copy of the binder file withdraws closed writes': () =>
          writeSteward(boxData().withClosedWrites(false), to: '$trips/noted-binder (1).json'),
      'the migrated box on its page withdraws closed writes': withdrawOnPage,
    };

    for (final MapEntry(key: name, value: change) in changes.entries) {
      for (final step in ['archive-writer', 'live-writer']) {
        test('$name, at $step: nothing is written there', () async {
          final removed = name == 'the steward is removed';
          writeSteward(boxData(), retired: removed);
          // Its box, still on a page, would be the steward again.
          if (removed) File(pagePath(livePage)).writeAsStringSync(writePage(read(livePage).removeNode('stw')));
          final archive = File(pagePath(archivePage)).readAsBytesSync();
          List<int>? live;
          final out = await roll(
            seam: (s, _) async {
              if (s != step || live != null) return;
              change();
              live = File(pagePath(livePage)).readAsBytesSync();
            },
          );
          expect(live, isNotNull, reason: 'the step was not reached: ${out.text}');
          expect(out.isError, isTrue, reason: out.text);
          expect(File(pagePath(livePage)).readAsBytesSync(), live);
          expect(strays(livePage), isEmpty);
          if (step == 'archive-writer') {
            expect(File(pagePath(archivePage)).readAsBytesSync(), archive, reason: 'no archive entry');
          } else {
            expect(texts(copies().single), ['one', 'two', 'three']);
          }
        });
      }
    }

    test('a volume with no file stamps: a copy of the binder file already there withdraws closed writes: no archive entry', () async {
      debugFileIdError = 1;
      addTearDown(() => debugFileIdError = null);
      final copy = '$trips/noted-binder (1).json';
      writeSteward(boxData());
      writeSteward(boxData(), to: copy);
      final archive = File(pagePath(archivePage)).readAsBytesSync();
      final out = await roll(
        seam: (s, _) async {
          if (s == 'archive-writer') writeSteward(boxData().withClosedWrites(false), to: copy);
        },
      );
      expect(out.text, stewardClosedOffText);
      expect(File(pagePath(archivePage)).readAsBytesSync(), archive);
    });

    // An old iCloud stub beside a file that is there: it gives no stamp (V-7).
    String stubbedCopy() {
      final copy = '$trips/noted-binder (1).json';
      writeSteward(boxData());
      writeSteward(boxData(), to: copy);
      File('$trips/.noted-binder (1).json.icloud').createSync();
      return copy;
    }

    for (final step in ['archive-writer', 'live-writer']) {
      test('an old iCloud stub beside a copy of the binder file, which withdraws closed writes at $step: nothing is written there', () async {
        final copy = stubbedCopy();
        final archive = File(pagePath(archivePage)).readAsBytesSync();
        List<int>? live;
        final out = await roll(
          seam: (s, _) async {
            if (s != step || live != null) return;
            writeSteward(boxData().withClosedWrites(false), to: copy);
            live = File(pagePath(livePage)).readAsBytesSync();
          },
        );
        expect(live, isNotNull, reason: 'the step was not reached: ${out.text}');
        expect(out.isError, isTrue, reason: out.text);
        expect(File(pagePath(livePage)).readAsBytesSync(), live);
        if (step == 'archive-writer') expect(File(pagePath(archivePage)).readAsBytesSync(), archive, reason: 'no archive entry');
      });
    }

    for (final (where, folder) in [('another binder', () => '${root.path}/Taxes'), ('a standalone folder', () => '${data.path}/pages')]) {
      test('a page with a steward box in $where, nothing changes: done in one round', () async {
        const other = 'd000000000000036';
        final page = NotedPage.create(PageMeta.create(id: other, title: 'Else', order: 1));
        File('${folder()}/$other.canvas').writeAsStringSync(
          writePage(page.insertNode(box('stw2', stewardBoxTypeId, StewardBoxData.empty().json, const Bounds(0, 0, 300, 100)))),
        );
        final steps = <String>[];
        final out = await roll(seam: (s, _) async => steps.add(s));
        expect(out.isError, isFalse, reason: out.text);
        expect([for (final s in steps) if (s.endsWith('-writer')) s], ['archive-writer', 'live-writer']);
        expect(texts(copies().single), ['one', 'two', 'three']);
      });
    }

    test('the folders listed with separators at the end, nothing changes: done in one round', () async {
      final file = File('${data.path}/binders.json');
      final json = jsonDecode(file.readAsStringSync()) as Map;
      file.writeAsStringSync(jsonEncode({...json, 'binders': [for (final p in json['binders'] as List) '$p//']}));
      final steps = <String>[];
      final out = await roll(seam: (s, _) async => steps.add(s));
      expect(out.isError, isFalse, reason: out.text);
      expect([for (final s in steps) if (s.endsWith('-writer')) s], ['archive-writer', 'live-writer']);
      expect(texts(copies().single), ['one', 'two', 'three']);
    });

    test('an old iCloud stub beside a copy of the binder file, nothing changes: done as usual', () async {
      stubbedCopy();
      final out = await roll();
      expect(out.isError, isFalse, reason: out.text);
      expect(texts(copies().single), ['one', 'two', 'three']);
      expect(texts(liveBox()), ['']);
    });

    test('a steward in its box on a page, closed writes withdrawn there, at archive-writer: no archive entry', () async {
      final archive = File(pagePath(archivePage)).readAsBytesSync();
      var done = false;
      final out = await roll(
        seam: (s, _) async {
          if (s != 'archive-writer' || done) return;
          done = true;
          withdrawOnPage();
        },
      );
      expect(out.text, stewardClosedOffText);
      expect(File(pagePath(archivePage)).readAsBytesSync(), archive);
      expect(texts(liveBox()), ['one', 'two', 'three']);
    });

    for (final step in ['archive-writer', 'live-writer']) {
      test('the binder is renamed once at $step: one rollover, done', () async {
        writeSteward(boxData());
        var times = 0;
        final out = await roll(
          seam: (s, _) async {
            if (s != step || times++ > 0) return;
            final b = (jsonDecode(binderFile().readAsStringSync()) as Map)..['title'] = 'Renamed';
            binderFile().writeAsStringSync(jsonEncode(b));
          },
        );
        expect(out.isError, isFalse, reason: out.text);
        expect(times, 2, reason: 'checked again once');
        expect(texts(copies().single), ['one', 'two', 'three']);
        expect(texts(liveBox()), ['']);
      });

      test('the binder file changes at every $step: it ends, and says it is not done', () async {
        writeSteward(boxData());
        var times = 0;
        final out = await roll(
          seam: (s, _) async {
            if (s != step) return;
            final b = (jsonDecode(binderFile().readAsStringSync()) as Map)..['title'] = 'Renamed ${times++}';
            binderFile().writeAsStringSync(jsonEncode(b));
          },
        );
        expect(out.isError, isTrue);
        expect(times, step == 'live-writer' ? 3 : 2);
        expect(texts(liveBox()), ['one', 'two', 'three']);
        expect(copies(), hasLength(step == 'live-writer' ? 1 : 0));
      });
    }

    // Once the page is moved aside, right before the new one is published (R-2).
    group('once the page is moved aside:', () {
      // A rollover with [change] the first time the page of [step] is moved aside,
      // or every time. The answer and how often it was.
      Future<(ToolOutput, int)> rollMoved(String step, void Function(int n) change, {bool always = false}) async {
        var moved = 0;
        final out = await roll(
          seam: (s, w) async {
            if (s != step) return;
            w.beforePublish = () async {
              if (moved++ == 0 || always) change(moved);
            };
          },
        );
        expect(moved, isPositive, reason: 'moved aside: ${out.text}');
        return (out, moved);
      }

      void renameBinder(int n) =>
          binderFile().writeAsStringSync(jsonEncode((jsonDecode(binderFile().readAsStringSync()) as Map)..['title'] = 'Renamed $n'));

      for (final step in ['archive-writer', 'live-writer']) {
        final isLive = step == 'live-writer';
        final id = isLive ? livePage : archivePage;

        test('closed writes are withdrawn at $step: that page is put back as it was', () async {
          writeSteward(boxData());
          final live = File(pagePath(livePage)).readAsBytesSync(), archive = File(pagePath(archivePage)).readAsBytesSync();
          final off = boxData().withClosedWrites(false); // its page may be the one moved aside
          final (out, moved) = await rollMoved(step, (_) => writeSteward(off));
          expect(moved, 1);
          expect(out.text, isLive ? startsWith(stewardClosedOffText) : stewardClosedOffText);
          expect(File(pagePath(livePage)).readAsBytesSync(), live);
          if (isLive) {
            expect(texts(copies().single), ['one', 'two', 'three']);
          } else {
            expect(File(pagePath(archivePage)).readAsBytesSync(), archive, reason: 'no archive entry');
          }
          expect([...strays(livePage), ...strays(archivePage)], isEmpty);
        });

        test('the binder is renamed once at $step: one rollover, done', () async {
          writeSteward(boxData());
          final (out, moved) = await rollMoved(step, renameBinder);
          expect(out.isError, isFalse, reason: out.text);
          expect(moved, 2, reason: 'checked again once');
          expect(texts(copies().single), ['one', 'two', 'three']);
          expect(texts(liveBox()), ['']);
          expect([...strays(livePage), ...strays(archivePage)], isEmpty);
        });

        test('the binder file changes every time at $step: it ends, and that page is as it was', () async {
          writeSteward(boxData());
          final before = File(pagePath(id)).readAsBytesSync();
          final (out, moved) = await rollMoved(step, renameBinder, always: true);
          expect(out.isError, isTrue);
          expect(moved, isLive ? 3 : 2);
          expect(File(pagePath(id)).readAsBytesSync(), before);
          expect([...strays(livePage), ...strays(archivePage)], isEmpty);
        });

        test('another file comes to its path at $step: that file and the page beside it stay, and the answer is unsure', () async {
          final before = File(pagePath(id)).readAsBytesSync();
          final (out, moved) = await rollMoved(step, (_) => File(pagePath(id)).writeAsStringSync('theirs'));
          expect(moved, 1);
          expect(out.text, startsWith(aiPublicationUnsureText));
          expect(File(pagePath(id)).readAsStringSync(), 'theirs');
          expect(File(strays(id).single).readAsBytesSync(), before);
        });
      }

      test('the archive page no longer holds the copy: the live page is put back as it was', () async {
        final live = File(pagePath(livePage)).readAsBytesSync();
        final (out, _) = await rollMoved('live-writer', (_) => replaceArchive((p) => p.removeNode(copies().single.id)));
        expect(out.text, startsWith(aiRolloverUnverifiedText));
        expect(File(pagePath(livePage)).readAsBytesSync(), live);
        expect(strays(livePage), isEmpty);
      });

      test('the archive page is under the live page, which is at its aside: done, and nothing is left beside it', () async {
        replaceArchive((p) => p.withMeta(p.meta.withParent(livePage)));
        final (out, moved) = await rollMoved('live-writer', (_) {});
        expect(out.isError, isFalse, reason: out.text);
        expect(moved, 1);
        expect(texts(copies().single), ['one', 'two', 'three']);
        expect(texts(liveBox()), ['']);
        expect(strays(livePage), isEmpty);
      });
    });

    // No timer runs while the files are compared (0144).
    test('the comparison before the archive is written takes longer than the time left: no archive entry', () async {
      const limit = Duration(seconds: 2);
      final archive = File(pagePath(archivePage)).readAsBytesSync();
      final out = await roll(limit: limit, seam: (s, _) async => s == 'archive-writer' ? slowNextCompare(limit) : null);
      expect(out.text, linkErrorOutput(AiLinkError(AiLinkCode.busy)).text);
      expect(File(pagePath(archivePage)).readAsBytesSync(), archive);
      expect(texts(liveBox()), ['one', 'two', 'three']);
    });

    test('the comparison after the archive is written takes longer than the time left: still done', () async {
      const limit = Duration(seconds: 2);
      final out = await roll(limit: limit, seam: (s, _) async => s == 'live-writer' ? slowNextCompare(limit) : null);
      expect(out.isError, isFalse, reason: out.text);
      expect(texts(copies().single), ['one', 'two', 'three']);
      expect(texts(liveBox()), ['']);
    });
  });
}

// The archive copy [c] with other data, re-sealed as published (a replacement
// that keeps the copy's seal but changes a block).
BoxRecord _resealed(BoxRecord c, Map<String, Object?> data) {
  final raw = c.toRaw().text;
  final data0 = c.data!.text;
  return readNode(RawJson.trusted(raw.replaceFirst(data0, jsonEncode(data))), fallbackId: c.id) as BoxRecord;
}
