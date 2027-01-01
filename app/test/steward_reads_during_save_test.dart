// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/ai/ai_link_authority.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/gate_store.dart';
import 'support/notebook_folder.dart';
import 'support/trouble_world.dart' show until;

// A steward's reading of page files never holds a page open while a save of
// this notebook replaces it (errno 32 on Windows made the save fail), and a
// save waits for a reading under way: the gate is two-way.

extension on Future<Object?> {
  // A regression fails by assertion, not by hanging.
  Future<Object?> guard(String what) => timeout(const Duration(seconds: 20), onTimeout: () => throw TestFailure('Timed out: $what'));
}

void main() {
  late Directory root;
  late Directory data;
  late Notebook nb;
  late AiAccessService service;
  late String binderPath;
  late String page;
  late String code;
  final gates = <GateStore>[];

  // The setup's saved changes ask for the steward to be read again after a
  // short timer, which settling does not see: that reading would be counted
  // as one of the test's. The timers are noted here, so the setup can end them.
  Future<void> readAgainEnded(List<Timer> timers) async {
    do {
      await until(() => !timers.any((t) => t.isActive), what: 'the setup\'s steward refresh timers');
      await settleNotebooks(notebooks: [nb]);
    } while (timers.any((t) => t.isActive));
  }

  setUp(() async {
    final timers = <Timer>[];
    final noted = ZoneSpecification(
      createTimer: (self, parent, zone, duration, f) {
        final timer = parent.createTimer(zone, duration, f);
        timers.add(timer);
        return timer;
      },
    );
    root = await Directory.systemTemp.createTemp('noted_steward_reads');
    data = await Directory('${root.path}/data').create();
    service = AiAccessService(dataFolder: data);
    gates.clear();
    nb = Notebook(
      PageStore(Directory('${data.path}/pages')..createSync(recursive: true)),
      buildModules(aiAccess: service),
      saveDelay: Duration.zero,
      storeFactory: (d) {
        final g = GateStore(d);
        gates.add(g);
        return g;
      },
      bindersFile: File('${data.path}/binders.json'),
      aiAccess: service,
    );
    nb.aiApprover = (r) async => true;
    await runZoned(() async {
      await nb.load();
      final folder = await Directory('${root.path}/Work').create();
      binderPath = (await nb.addBinder(folder.path)).path;
      await nb.setBinderAiAccess(binderPath, AiAccess.open);
      page = await nb.createPage(binderPath: binderPath);
      await nb.open(page);
      code = await nb.connectBinderSteward(binderPath, 'A');
    }, zoneSpecification: noted);
    await readAgainEnded(timers);
  });
  tearDown(() async {
    NotebookSteward.stewardPageReadHookForTest = null;
    await nb.flush();
    nb.dispose();
    service.dispose();
    await deleteTestFolder(root);
  });

  test('a reading that starts during a page save waits for it, and the save lands', () async {
    final phases = <String>[];
    final arrived = Completer<void>();
    NotebookSteward.stewardPageReadHookForTest = (phase) {
      phases.add(phase);
      if (!arrived.isCompleted) arrived.complete();
      return null;
    };
    Future<StewardView?>? reading;
    var readersAtRename = -1;
    // In the save job, right before its replace: a reading starts.
    for (final g in gates) {
      g.beforeReplaceOnce = () async {
        // As a timer or a link would start it: outside the save chain's job.
        reading = Zone.root.run(() => nb.stewardView(binderPath, settle: false));
        await arrived.future.guard('the reading did not start or wait');
        readersAtRename = nb.stewardPageReadersForTest;
      };
    }
    final before = nb.current!.page.nodes.whereType<BoxRecord>().length;
    nb.current!.insertBox(createBox(nb.modules.codecs.codecFor('noted.note')!, const Bounds(40, 40, 200, 40)));
    await nb.flush();
    expect(reading, isNotNull, reason: 'the save ran its replace');
    expect(phases.first, 'waiting', reason: 'the reading waited for the save, not the other way round');
    expect(readersAtRename, 0, reason: 'no page file was open for the steward while the save replaced it');
    await reading!.guard('the reading did not finish');
    expect(phases, contains('reading'), reason: 'and then it read');
    final saved = readPage(File('$binderPath/$page.canvas').readAsStringSync());
    expect(saved.nodes.whereType<BoxRecord>().length, before + 1, reason: 'the save landed');
  });

  test('an AI-link read of a closed page during a page save waits for it (0257), and the save lands', () async {
    final other = await nb.createPage(binderPath: binderPath);
    await nb.open(page);
    await settleNotebooks(notebooks: [nb]);
    final phases = <String>[];
    final arrived = Completer<void>();
    NotebookSteward.stewardPageReadHookForTest = (phase) {
      phases.add(phase);
      if (!arrived.isCompleted) arrived.complete();
      return null;
    };
    Future<String?>? reading;
    var readersAtRename = -1;
    for (final g in gates) {
      g.beforeReplaceOnce = () async {
        // Looking for a box on the closed page reads its file (_pageBox).
        reading = Zone.root.run(() => nb.aiPageOfBox('no-such-box', hint: other));
        await arrived.future.guard('the AI-link read did not start or wait');
        readersAtRename = nb.stewardPageReadersForTest;
      };
    }
    nb.current!.insertBox(createBox(nb.modules.codecs.codecFor('noted.note')!, const Bounds(40, 40, 200, 40)));
    await nb.flush();
    expect(reading, isNotNull, reason: 'the save ran its replace');
    expect(phases.first, 'waiting', reason: 'the read waited for the save, not the other way round');
    expect(readersAtRename, 0, reason: 'no page file was open for the read while the save replaced it');
    await reading!.guard('the AI-link read did not finish');
    expect(phases, contains('reading'));
  });

  for (final early in [false, true]) {
    test('a reading that comes while others wait for the save shares their 10 s budget instead of restarting it${early ? ' (one was waiting before)' : ''}', () async {
      final other = await nb.createPage(binderPath: binderPath);
      await nb.open(page);
      await settleNotebooks(notebooks: [nb]);
      final waiting = <String>[];
      NotebookSteward.stewardPageReadHookForTest = (phase) {
        if (phase == 'waiting') waiting.add(phase);
        return null;
      };
      DateTime? first;
      DateTime? second;
      final reads = <Future<String?>>[];
      for (final g in gates) {
        g.beforeReplaceOnce = () async {
          if (early) {
            reads.add(Zone.root.run(() => nb.aiPageOfBox('no-such-box', hint: other)));
            await until(() => waiting.isNotEmpty, what: 'the early read to wait');
          }
          // Finished readings of the setup are not this walk: its budget starts
          // with the first read. One that is waiting already shares its budget.
          if (nb.readsWaitingForTest == 0) nb.ageReadBudgetForTest(const Duration(seconds: 20));
          final w0 = waiting.length;
          reads.add(Zone.root.run(() => nb.aiPageOfBox('no-such-box', hint: other)));
          await until(() => waiting.length > w0, what: 'the first read to wait');
          first = nb.readBudgetEndForTest;
          // A moment later, by the clock, a second read comes.
          await until(() => DateTime.now().isAfter(first!.subtract(const Duration(seconds: 10))), what: 'the clock to move on');
          reads.add(Zone.root.run(() => nb.aiPageOfBox('no-such-box', hint: other)));
          await until(() => waiting.length > w0 + 1, what: 'the second read to wait');
          second = nb.readBudgetEndForTest;
        };
      }
      nb.current!.insertBox(createBox(nb.modules.codecs.codecFor('noted.note')!, const Bounds(40, 40, 200, 40)));
      await nb.flush();
      expect(first, isNotNull);
      expect(second, first, reason: 'the second read waits within the first read\'s budget');
      for (final r in reads) {
        await r.guard('a read did not finish');
      }
    });
  }

  test('a reading after a finished one waits with a budget of its own, not with what that one left', () async {
    final other = await nb.createPage(binderPath: binderPath);
    await nb.open(page);
    await settleNotebooks(notebooks: [nb]);
    await nb.aiPageOfBox('no-such-box', hint: other); // ends at once
    Duration? left;
    Future<String?>? reading;
    final waits = Completer<void>();
    NotebookSteward.stewardPageReadHookForTest = (phase) {
      if (phase == 'waiting' && !waits.isCompleted) waits.complete();
      return null;
    };
    for (final g in gates) {
      g.beforeReplaceOnce = () async {
        // Aged here, where no reading runs: one of the setup that ended after the
        // ageing would count as the walk this reading belongs to.
        if (nb.readsWaitingForTest == 0) nb.ageReadBudgetForTest(const Duration(seconds: 9));
        reading = Zone.root.run(() => nb.aiPageOfBox('no-such-box', hint: other));
        await waits.future.guard('the read did not wait');
        left = nb.readBudgetEndForTest!.difference(DateTime.now());
      };
    }
    nb.current!.insertBox(createBox(nb.modules.codecs.codecFor('noted.note')!, const Bounds(40, 40, 200, 40)));
    await nb.flush();
    expect(left, greaterThan(const Duration(seconds: 5)));
    await reading!.guard('the read did not finish');
  });

  test('a save queued while a reading is under way waits for it', () async {
    final held = Completer<void>();
    final release = Completer<void>();
    final saveWaits = Completer<void>();
    NotebookSteward.stewardPageReadHookForTest = (phase) {
      if (phase == 'reading' && !held.isCompleted) {
        held.complete();
        return release.future;
      }
      if (phase == 'save waiting' && !saveWaits.isCompleted) saveWaits.complete();
      return null;
    };
    final reading = Zone.root.run(() => nb.stewardView(binderPath, settle: false));
    await held.future.guard('the reading did not start');
    expect(nb.stewardPageReadersForTest, 1);
    var replaced = false;
    for (final g in gates) {
      g.beforeReplaceOnce = () async => replaced = true;
    }
    nb.current!.insertBox(createBox(nb.modules.codecs.codecFor('noted.note')!, const Bounds(40, 40, 200, 40)));
    final flushing = nb.flush();
    await saveWaits.future.guard('the save did not wait for the reading');
    expect(replaced, isFalse, reason: 'the save waits for the reading under way');
    release.complete();
    await reading.guard('the reading did not finish');
    await flushing.guard('the save did not land');
    expect(replaced, isTrue, reason: 'and then lands');
  });

  test('a reading mid-read shows in inFlightForTest, so a settle waits for it', () async {
    final held = Completer<void>();
    final release = Completer<void>();
    NotebookSteward.stewardPageReadHookForTest = (phase) {
      if (phase == 'reading' && !held.isCompleted) {
        held.complete();
        return release.future;
      }
      return null;
    };
    final reading = Zone.root.run(() => nb.stewardView(binderPath, settle: false));
    await held.future.guard('the reading did not start');
    expect(nb.inFlightForTest, contains('steward page reading'));
    release.complete();
    await reading.guard('the reading did not finish');
    expect(nb.inFlightForTest ?? '', isNot(contains('steward page reading')));
  });

  // The AI link's own walks of the binder's pages (the writer-code check, the
  // unconfirmed-level scan) read closed pages too: not while one is renamed.
  for (final which in ['aiUnconfirmedAutoCommits', 'aiCheckWriterCodes']) {
    test('$which waits for a closed page being written, and holds no page open for it', () async {
      final other = await nb.createPage(binderPath: binderPath);
      await nb.open(page);
      await settleNotebooks(notebooks: [nb]);
      final hit = (await nb.aiFindStewardCode(parseAiToken(code)!.id))!;
      // Finding the code can start a background steward reading; let it end.
      await settleNotebooks(notebooks: [nb]);
      final phases = <String>[];
      final arrived = Completer<void>();
      NotebookSteward.stewardPageReadHookForTest = (phase) {
        // Only the walk under test (a background reading may run too).
        if (Zone.current[#walk] != true) return null;
        phases.add(phase);
        if (!arrived.isCompleted) arrived.complete();
        return null;
      };
      Future<Object?>? walking;
      var readersAtReplace = -1;
      for (final g in gates) {
        g.beforeReplaceOnce = () async {
          walking = Zone.root.fork(zoneValues: {#walk: true}).run(
            () => which == 'aiUnconfirmedAutoCommits'
                ? nb.aiUnconfirmedAutoCommits(hit)
                : nb.aiCheckWriterCodes(hit, [
                    AiWriterCodeAsk(page: other, box: 'nobox', label: 'x', permission: AiWriterPermission.append, closedWrites: false, alias: 'a'),
                  ]),
          );
          await arrived.future.guard('the walk did not start or wait');
          readersAtReplace = nb.stewardPageReadersForTest;
        };
      }
      await nb.rename(other, 'Renamed').guard('the rename did not finish');
      await nb.flush();
      expect(walking, isNotNull, reason: 'the rename replaced a page file');
      expect(phases.first, 'waiting', reason: 'the walk waited for the write');
      expect(readersAtReplace, 0, reason: 'no page file was open for the walk during the replace');
      await walking!.guard('the walk did not finish');
    });
  }
  // The phases of each walk (a zone value names it), and a hold on its first
  // read: a reader that stays under way until the test lets it go.
  final byWalk = <Object, List<String>>{};
  Completer<void>? holdFirst;
  Completer<void>? held;
  var writeWaiting = Completer<void>();
  var noHold = false;

  void watch() {
    byWalk.clear();
    noHold = false;
    writeWaiting = Completer<void>();
    held = Completer<void>();
    holdFirst = Completer<void>();
    NotebookSteward.stewardPageReadHookForTest = (phase) {
      if (phase == 'write waiting' && !writeWaiting.isCompleted) writeWaiting.complete();
      final w = Zone.current[#walk] as Object?;
      if (w == null) return null;
      byWalk.putIfAbsent(w, () => []).add(phase);
      if (w == 1 && phase == 'reading' && !held!.isCompleted && !noHold) {
        held!.complete();
        return holdFirst!.future;
      }
      return null;
    };
  }

  Future<Object?> walk(Object id, StewardHit hit) =>
      Zone.root.fork(zoneValues: {#walk: id}).run(() => nb.aiUnconfirmedAutoCommits(hit));

  String titleOnDisk(String id) => readPage(File('$binderPath/$id.canvas').readAsStringSync()).meta.title;

  test('a closed-page rename waits for a reading under way and lands; a new reading waits for it', () async {
    final other = await nb.createPage(binderPath: binderPath);
    await nb.open(page);
    await settleNotebooks(notebooks: [nb]);
    final hit = (await nb.aiFindStewardCode(parseAiToken(code)!.id))!;
    // Finding the code can start a background steward reading; let it end.
    await settleNotebooks(notebooks: [nb]);
    watch();
    final first = walk(1, hit);
    await held!.future.guard('the first reading did not start');
    expect(nb.stewardPageReadersForTest, 1);
    final before = titleOnDisk(other);
    final renaming = nb.rename(other, 'Renamed');
    await writeWaiting.future.guard('the rename did not wait for the reading');
    expect(titleOnDisk(other), before, reason: 'the rename waits for the reading under way');
    // The writer goes first: a reading that starts now waits too.
    final second = walk(2, hit);
    await Future<void>.delayed(Duration.zero);
    for (var i = 0; i < 50 && byWalk[2] == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(byWalk[2]?.first, 'waiting', reason: 'a new reading waits for the waiting write');
    expect(byWalk[2], isNot(contains('reading')));
    holdFirst!.complete();
    await first.guard('the first reading did not finish');
    await renaming.guard('the rename did not finish');
    expect(titleOnDisk(other), 'Renamed', reason: 'the rename landed');
    await second.guard('the second reading did not finish');
    expect(byWalk[2], contains('reading'), reason: 'and then it read');
  });

  test('a page delete waits for a reading under way and then lands', () async {
    final other = await nb.createPage(binderPath: binderPath);
    await nb.open(page);
    await settleNotebooks(notebooks: [nb]);
    final hit = (await nb.aiFindStewardCode(parseAiToken(code)!.id))!;
    // Finding the code can start a background steward reading; let it end.
    await settleNotebooks(notebooks: [nb]);
    watch();
    final first = walk(1, hit);
    await held!.future.guard('the reading did not start');
    final deleting = nb.delete(other);
    await writeWaiting.future.guard('the delete did not wait for the reading');
    expect(File('$binderPath/$other.canvas').existsSync(), isTrue, reason: 'not deleted while it is read');
    holdFirst!.complete();
    await first.guard('the reading did not finish');
    await deleting.guard('the delete did not finish');
    expect(File('$binderPath/$other.canvas').existsSync(), isFalse, reason: 'the delete landed');
  });

  test('the unconfirmed-level check of each box reads its page through the gate', () async {
    final other = await nb.createPage(binderPath: binderPath);
    await nb.open(other);
    nb.current!.insertBox(createBox(nb.modules.codecs.codecFor('noted.note')!, const Bounds(40, 40, 200, 40)));
    await nb.flush();
    await nb.open(page);
    await settleNotebooks(notebooks: [nb]);
    final hit = (await nb.aiFindStewardCode(parseAiToken(code)!.id))!;
    // Each closed page is read once, and once more for each of its boxes.
    var expected = 0;
    for (final dir in [Directory(binderPath), Directory('${data.path}/pages')]) {
      for (final f in dir.listSync().whereType<File>().where((f) => f.path.endsWith('.canvas'))) {
        final p = readPage(f.readAsStringSync());
        if (p.id == page) continue;
        expected += 1 + p.nodes.whereType<BoxRecord>().length;
      }
    }
    expect(expected, greaterThan(2), reason: 'the closed page has a box');
    watch();
    noHold = true;
    await walk(1, hit).guard('the walk did not finish');
    expect(byWalk[1]!.where((p) => p == 'reading').length, expected, reason: 'every read of a page for a box goes through the gate');
  });
  test('a closed-page write and a reading behind it are in flight for a notebook that settles', () async {
    final other = await nb.createPage(binderPath: binderPath);
    await nb.open(page);
    await settleNotebooks(notebooks: [nb]);
    final hit = (await nb.aiFindStewardCode(parseAiToken(code)!.id))!;
    // Finding the code can start a background steward reading; let it end.
    await settleNotebooks(notebooks: [nb]);
    expect(nb.inFlightForTest, isNull, reason: 'nothing runs before the test starts it');
    watch();
    final first = walk(1, hit);
    await held!.future.guard('the first reading did not start');
    // No save on the chain: a closed page's write, waiting for the reading.
    final renaming = nb.rename(other, 'Renamed');
    await writeWaiting.future.guard('the rename did not wait for the reading');
    final second = walk(2, hit);
    for (var i = 0; i < 200 && byWalk[2] == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(byWalk[2]?.first, 'waiting', reason: 'the second reading waits behind the write');
    // Held back with nothing else running: settling must still see the write
    // (it publishes into the folder later) and the reading behind it.
    expect(nb.inFlightForTest, isNotNull);
    expect(nb.inFlightForTest, contains('page write ticket'));
    expect(nb.inFlightForTest, contains('steward page read wait'));
    holdFirst!.complete();
    await first.guard('the first reading did not finish');
    await renaming.guard('the rename did not finish');
    await second.guard('the second reading did not finish');
    await settleNotebooks(notebooks: [nb]);
    expect(nb.inFlightForTest, isNull);
  });
}
