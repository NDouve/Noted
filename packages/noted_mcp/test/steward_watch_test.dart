// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_core/src/storage/dataless.dart' show debugDatalessPaths, debugMarkDataless;
import 'package:noted_core/src/storage/exclusive_publish.dart' show debugFileIdError;
import 'package:noted_mcp/noted_mcp.dart';
import 'package:noted_mcp/src/steward_watch.dart';

import 'closed_test.dart' show DeniedFile, token;
import 'fixture.dart';
import 'slow_compare.dart';

// A closed steward write whose permission goes away after its last check
// (0144, 0241, V-5): a new page (`create-writer`) and a page replaced
// (`replace-writer`). A rollover's are in rollover_closed_test.

const _id = '3200000000000001';
const _top = 'd000000000000031'; // Open
const _kid = 'd000000000000032'; // under _top: the page written to
const _sub = 'd000000000000033'; // under _kid
const _dest = 'd000000000000034'; // Open

void main() {
  late Directory root;
  late Directory data;
  late String trips;
  late String binderId;

  String pagePath(String id) => '$trips/$id.canvas';
  NotedPage read(String id) => readPage(File(pagePath(id)).readAsStringSync());
  void write(NotedPage p) => File(pagePath(p.meta.id)).writeAsStringSync(writePage(p));
  File binderFile() => File('$trips/$binderFileName');
  String copyPath() => '$trips/noted-binder (1).json';
  File store() => File('${data.path}/ai-access.json');

  StewardBoxData boxData() =>
      StewardBoxData(((read(Ids.binderPage).node('stw')! as BoxRecord).data!.decode()! as Map).cast<String, Object?>());

  // The steward in the binder settings, as the app migrates its box.
  void writeSteward(StewardBoxData d, {String? to}) {
    final b = Binder.parse(binderFile().readAsStringSync());
    final s = StewardSettings.tryRead(stewardMigration(existing: null, boxId: 'stw', versions: [d]))!;
    File(to ?? binderFile().path).writeAsStringSync(b.withSteward(s.json).write());
  }

  void onPage(StewardBoxData d) {
    final p = read(Ids.binderPage);
    final b = p.node('stw')! as BoxRecord;
    write(p.replaceNode(b.withContent(data: RawJson.encode(d.json), dataVersion: 1, snapshotText: '', newRev: 'r-stw2')));
  }

  void guard(String id) {
    final p = read(id);
    write(p.withMeta(p.meta.withAiAccess(AiAccess.guarded)));
  }

  void rename(String id, String title) {
    final p = read(id);
    write(p.withMeta(p.meta.withTitle(title)));
  }

  void approve({bool level = true}) => store().writeAsStringSync(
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
            if (level) {'page': _kid, 'box': 'lvl', 'level': 'organize'},
          ],
        },
      ],
    }),
  );

  BoxRecord levelBox(StewardLevel level) => box(
    'lvl',
    'noted.note',
    dataWithSettings(simpleNote('levelled'), boxSettingsWithStewardLevel(settingsOfData(simpleNote('')), _id, level)),
    const Bounds(600, 0, 200, 80),
    snapshot: 'levelled',
  );

  setUp(() {
    root = Directory.systemTemp.createTempSync('noted_mcp_steward_watch');
    data = writeFixture(root);
    trips = '${root.path}/Trips';
    binderId = Binder.parse(binderFile().readAsStringSync()).id;
    final d = StewardBoxData.empty().withClosedWrites(true).withCode(
      StewardCode.entry(
        id: _id,
        label: 'Steward',
        hash: aiKeyHash('abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ'),
        created: DateTime.utc(2026, 1, 1),
        binder: binderId,
        box: 'stw',
      ),
    );
    write(
      read(Ids.binderPage)
          .insertNode(box('stw', stewardBoxTypeId, d.json, const Bounds(0, 200, 300, 100)))
          .insertNode(box('inb', stewardInboxTypeId, StewardInboxData.empty().json, const Bounds(320, 200, 300, 100))),
    );
    for (final (id, parent, title) in [(_top, null, 'Top'), (_kid, _top, 'Kid'), (_sub, _kid, 'Sub'), (_dest, null, 'Dest')]) {
      final meta = PageMeta.create(id: id, parentId: parent, title: title, order: 9);
      write(NotedPage.create(parent == null ? meta.withAiAccess(AiAccess.open) : meta));
    }
    write(read(_kid).insertNode(levelBox(StewardLevel.organize)));
    approve();
  });
  tearDown(() {
    Process.runSync('chmod', ['-R', 'u+rwX', root.path]);
    root.deleteSync(recursive: true);
  });

  Future<ToolOutput> call(
    String op,
    Map<String, Object?> args, {
    Future<void> Function(String step, ClosedWriter writer)? seam,
    Future<void> Function(int attempt)? beforeRead,
    Duration? limit,
  }) => NotedToolbox(
    data,
    session: 's',
    app: 'Test App',
    greetingTimeout: const Duration(milliseconds: 500),
    responseTimeout: const Duration(seconds: 5),
    beforeClosedRead: beforeRead,
    closedHoldLimit: limit,
    closedRolloverSeam: seam,
  ).steward(op, code: token(_id), args: args);

  // Every page of the binder as it lies on disk, and anything left beside them.
  Map<String, String> pages() => {
    for (final f in Directory(trips).listSync().whereType<File>())
      if (!f.path.endsWith('.json') && !f.path.endsWith('.icloud')) f.path: base64Encode(f.readAsBytesSync()),
  };

  // Runs [op]; [change] comes after the last check of the first round, or of
  // every round. The answer, the rounds, and the pages right after the change.
  Future<(ToolOutput, int, Map<String, String>)> late(
    String op,
    Map<String, Object?> args,
    void Function() change, {
    bool always = false,
    Duration? limit,
  }) async {
    var times = 0;
    var after = <String, String>{};
    final out = await call(
      op,
      args,
      limit: limit,
      seam: (step, _) async {
        if (step != (op == 'create_page' ? 'create-writer' : 'replace-writer')) return;
        if (times++ > 0 && !always) return;
        change();
        after = pages();
      },
    );
    expect(times, isPositive, reason: 'the step was reached: ${out.text}');
    return (out, times, after);
  }

  const create = ('create_page', <String, Object?>{'title': 'Fresh', 'parent_id': _kid});
  const edit = ('edit_box', <String, Object?>{'page_id': _kid, 'box_id': 'lvl', 'content': 'must not land', 'mode': 'append'});

  for (final (op, args) in [create, edit]) {
    group('$op, after its last check:', () {
      final changes = <String, void Function()>{
        'closed writes are withdrawn': () => writeSteward(boxData().withClosedWrites(false)),
        'closed writes are withdrawn in the box on its page': () => onPage(boxData().withClosedWrites(false)),
        'the code is revoked': () => onPage(boxData().withRevoked([_id])),
        'the approval is gone': () => store().writeAsStringSync('{"format":1,"codes":[],"stewardApprovals":[]}'),
        'the page is turned off': () => guard(_kid),
        'the page above is turned off': () => guard(_top),
        if (op == 'edit_box') ...{
          'the level is no longer confirmed': () => approve(level: false),
          'the level is lowered in the box': () => write(read(_kid).replaceNode(levelBox(StewardLevel.read))),
        },
      };
      for (final MapEntry(key: name, value: change) in changes.entries) {
        test('$name: nothing is written', () async {
          final (out, _, after) = await late(op, args, change);
          expect(out.isError, isTrue, reason: out.text);
          expect(pages(), after);
        });
      }

      test('a copy of the binder file, an old iCloud stub beside it, withdraws closed writes: nothing is written (V-7)', () async {
        writeSteward(boxData());
        writeSteward(boxData(), to: copyPath());
        File('$trips/.noted-binder (1).json.icloud').createSync();
        final (out, _, after) = await late(op, args, () => writeSteward(boxData().withClosedWrites(false), to: copyPath()));
        expect(out.text, stewardClosedOffText);
        expect(pages(), after);
      });

      test('a volume with no file stamps: a copy of the binder file already there withdraws closed writes: nothing is written', () async {
        debugFileIdError = 1;
        addTearDown(() => debugFileIdError = null);
        writeSteward(boxData());
        writeSteward(boxData(), to: copyPath());
        final time = File(copyPath()).lastModifiedSync();
        final (out, _, after) = await late(op, args, () {
          writeSteward(boxData().withClosedWrites(false), to: copyPath());
          File(copyPath()).setLastModifiedSync(time);
        });
        expect(out.text, stewardClosedOffText);
        expect(pages(), after);
      });

      test('the page above is turned off with the size and time of its file kept: nothing is written', () async {
        final file = File(pagePath(_top));
        final time = DateTime.utc(2026, 1, 1);
        final off = read(_top).withMeta(read(_top).meta.withAiAccess(AiAccess.guarded));
        final size = utf8.encode(writePage(off)).length;
        while (file.lengthSync() < size) {
          rename(_top, '${read(_top).meta.title}x');
        }
        expect(file.lengthSync(), size);
        file.setLastModifiedSync(time);
        final (out, _, after) = await late(op, args, () {
          write(off);
          file.setLastModifiedSync(time);
        });
        expect(out.isError, isTrue, reason: out.text);
        expect(pages(), after);
      });

      test('a change that is nothing to it, once: written on the second round', () async {
        final (out, times, after) = await late(op, args, () => rename(_dest, 'Renamed'));
        expect(out.isError, isFalse, reason: out.text);
        expect(times, 2);
        expect(pages(), isNot(after));
      });

      test('a change that is nothing to it, again and again: busy, nothing is written', () async {
        var n = 0;
        final (out, times, after) = await late(op, args, () => rename(_dest, 'Renamed ${n++}'), always: true);
        expect(out.text, linkErrorOutput(AiLinkError(AiLinkCode.busy)).text);
        expect(times, 2);
        expect(pages(), after);
      });

      test('an unreadable page of another binder that stays so: written in one round', () async {
        Process.runSync('chmod', ['000', '${root.path}/Taxes/${Ids.privBinderPage}.canvas']);
        final (out, times, after) = await late(op, args, () {});
        expect(out.isError, isFalse, reason: out.text);
        expect(times, 1);
        expect(pages(), isNot(after));
      }, skip: Platform.isWindows);

      test('a comparison that takes longer than the time left: nothing is written', () async {
        const limit = Duration(seconds: 2);
        final (out, _, after) = await late(op, args, () => slowNextCompare(limit), limit: limit);
        expect(out.text, linkErrorOutput(AiLinkError(AiLinkCode.busy)).text);
        expect(pages(), after);
      });
    });
  }

  group('a page replaced, after it was moved aside:', () {
    for (final (name, always) in [('closed writes are withdrawn', false), ('a change that is nothing to it, every time', true)]) {
      test('$name: the page is put back as it was', () async {
        var moved = 0;
        final before = File(pagePath(_kid)).readAsBytesSync();
        final out = await call(
          edit.$1,
          edit.$2,
          seam: (step, writer) async {
            if (step != 'replace-writer') return;
            writer.beforePublish = () async {
              expect(File(pagePath(_kid)).existsSync(), isFalse, reason: 'moved aside');
              moved++;
              always ? rename(_dest, 'Renamed $moved') : writeSteward(boxData().withClosedWrites(false));
            };
          },
        );
        expect(moved, always ? 2 : 1);
        expect(out.text, always ? linkErrorOutput(AiLinkError(AiLinkCode.busy)).text : stewardClosedOffText);
        expect(File(pagePath(_kid)).readAsBytesSync(), before);
        expect(pages().keys.where((p) => !p.endsWith('.canvas')), isEmpty, reason: 'nothing is left beside it');
      });
    }

    // [edit], with [moved] once the page is moved aside.
    Future<ToolOutput> editWhenMoved(void Function() moved) => call(
      edit.$1,
      edit.$2,
      seam: (step, writer) async {
        if (step != 'replace-writer') return;
        writer.beforePublish = () async => moved();
      },
    );

    // The files the move aside left beside the page.
    List<String> asides() => [for (final p in pages().keys) if (p.contains('$_kid-NOTED-MCP-')) p];

    test('another file comes to its path: that file stays, and the page as it was beside it', () async {
      final before = File(pagePath(_kid)).readAsBytesSync();
      var moved = 0;
      final out = await editWhenMoved(() {
        moved++;
        File(pagePath(_kid)).writeAsStringSync('theirs, written by a sync client');
      });
      expect(moved, 1);
      expect(out.text, aiPublicationUnsureText);
      expect(File(pagePath(_kid)).readAsStringSync(), 'theirs, written by a sync client');
      expect(File(asides().single).readAsBytesSync(), before);
    });

    test('closed writes are withdrawn and the page can\'t be put back: it stays beside its path, and the answer is unsure', () async {
      final before = File(pagePath(_kid)).readAsBytesSync();
      var moved = 0;
      final out = await editWhenMoved(() {
        moved++;
        writeSteward(boxData().withClosedWrites(false));
        Process.runSync('chmod', ['a-w', trips]);
      });
      Process.runSync('chmod', ['u+w', trips]);
      expect(moved, 1, reason: 'no second round: the page is not as it was');
      expect(out.text, aiPublicationUnsureText);
      expect(File(pagePath(_kid)).existsSync(), isFalse);
      expect(File(asides().single).readAsBytesSync(), before);
    }, skip: Platform.isWindows);

  });

  group('a page another program holds as it is moved aside (a sharing violation), tried again:', () {
    // [edit], whose first move of the page is refused, with [held] then.
    Future<(ToolOutput, int)> editHeld(void Function() held) async {
      var moves = 0, armed = false;
      final out = await IOOverrides.runZoned(
        () => call(
          edit.$1,
          edit.$2,
          seam: (step, writer) async {
            armed = moves == 0;
            writer
              ..sharingAsWindows = true
              ..sharingRetryDelays = List.filled(4, Duration.zero);
          },
        ),
        createFile: (p) {
          final real = Zone.root.run(() => File(p));
          return !armed || p != pagePath(_kid)
              ? real
              : _HeldFile(real, () {
                  if (++moves > 1) return;
                  armed = false;
                  held();
                  throw FileSystemException('held', p, const OSError('', 32));
                });
        },
      );
      return (out, moves);
    }

    test('nothing changes: written', () async {
      final (out, moves) = await editHeld(() {});
      expect(out.isError, isFalse, reason: out.text);
      expect(moves, 2);
      expect(File(pagePath(_kid)).readAsStringSync(), contains('must not land'));
    });

    test('closed writes are withdrawn meanwhile: nothing is written', () async {
      final before = pages();
      final (out, moves) = await editHeld(() => writeSteward(boxData().withClosedWrites(false)));
      expect(out.text, stewardClosedOffText);
      expect(moves, 1, reason: 'not moved again');
      expect(pages(), before);
    });
  });

  test('edit_box: the level is no longer confirmed between the plan and the last check: nothing is written', () async {
    final before = pages();
    final out = await call(edit.$1, edit.$2, beforeRead: (_) async => approve(level: false));
    expect(out.isError, isTrue, reason: out.text);
    expect(pages(), before);
  });

  group('the comparison:', () {
    Future<(StewardWatch, NotedLibrary)> watch() async {
      final library = await NotedLibrary.load(data);
      return (StewardWatch(data, library, binderId, folder: trips, op: edit.$1, args: edit.$2, target: pagePath(_kid)), library);
    }

    test('a page of the binder that the op does not rest on, unreadable before and after: stands', () async {
      Process.runSync('chmod', ['000', pagePath(_dest)]);
      final (w, library) = await watch();
      expect(w.stands(library), isTrue);
    });

    test('the page above, unreadable before and after: does not stand', () async {
      final library = await NotedLibrary.load(data);
      Process.runSync('chmod', ['000', pagePath(_top)]);
      final w = StewardWatch(data, library, binderId, folder: trips, op: edit.$1, args: edit.$2, target: pagePath(_kid));
      expect(w.stands(library), isFalse);
    });

    test('the folder can\'t be listed, before and after: does not stand', () async {
      final library = await NotedLibrary.load(data);
      Process.runSync('chmod', ['u-r', trips]);
      final w = StewardWatch(data, library, binderId, folder: trips, op: edit.$1, args: edit.$2, target: pagePath(_kid));
      expect(w.stands(library), isFalse);
    });

    test('the page above is not downloaded, before and after: does not stand', () async {
      final library = await NotedLibrary.load(data);
      addTearDown(() => debugDatalessPaths = null);
      debugMarkDataless(pagePath(_top));
      final w = StewardWatch(data, library, binderId, folder: trips, op: edit.$1, args: edit.$2, target: pagePath(_kid));
      expect(w.stands(library), isFalse);
    });

    test('a file is at the path of the page moved aside: does not stand', () async {
      final (w, library) = await watch();
      final aside = File(pagePath(_kid)).renameSync('$trips/$_kid-NOTED-MCP-x.canvas').path;
      expect(w.stands(library, aside: aside), isTrue);
      File(aside).copySync(pagePath(_kid));
      expect(w.stands(library, aside: aside), isFalse);
    });

    test('a volume with no file stamps: a page the op does not rest on changes, its size and time kept: does not stand', () async {
      debugFileIdError = 1;
      addTearDown(() => debugFileIdError = null);
      final file = File(pagePath(_dest));
      final time = file.lastModifiedSync();
      final (w, library) = await watch();
      expect(w.stands(library), isTrue);
      rename(_dest, 'Tsed');
      file.setLastModifiedSync(time);
      expect(w.stands(library), isFalse);
    });

    test('the page above is a link to the running lock: not read, so the lock is kept', () async {
      final library = await NotedLibrary.load(data);
      final lock = File(LockGate.lockPath(data))..writeAsStringSync('');
      File(pagePath(_top)).deleteSync();
      Process.runSync('ln', [lock.path, pagePath(_top)]);
      final inode = '${Process.runSync('stat', ['-c', '%i', lock.path]).stdout}'.trim();
      final held = lock.openSync()..lockSync(FileLock.shared);
      addTearDown(held.closeSync);
      bool locked() => File('/proc/locks').readAsLinesSync().any((l) => l.contains(':$inode '));
      expect(locked(), isTrue);
      final w = StewardWatch(data, library, binderId, folder: trips, op: edit.$1, args: edit.$2, target: pagePath(_kid));
      expect(w.stands(library), isFalse);
      expect(locked(), isTrue);
    }, skip: !Platform.isLinux);
  }, skip: Platform.isWindows);

  group('every op', () {
    // Each op with its arguments and the page whose turning off ends its right.
    final ops = <(String, Map<String, Object?> Function(Map<String, String> made), String)>[
      ('create_page', (_) => {'title': 'Fresh', 'parent_id': _kid}, _top),
      ('rename_page', (_) => {'page_id': _kid, 'title': 'New name'}, _top),
      ('move_page', (_) => {'page_id': _kid, 'parent_id': _dest}, _top),
      ('move_page', (_) => {'page_id': _kid, 'parent_id': _dest}, _dest),
      ('set_page_layout', (_) => {'page_id': _kid, 'layout': 'managed'}, _top),
      ('create_box', (_) => {'page_id': _kid, 'content': 'x'}, _top),
      ('create_flow_box', (_) => {'page_id': _kid, 'ops': [_item('p1')]}, _top),
      ('create_ai_box', (_) => {'page_id': _kid}, _top),
      ('edit_box', (m) => {'page_id': _kid, 'box_id': m['note'], 'content': 'x', 'mode': 'append'}, _top),
      ('edit_flow_box', (m) => {'page_id': _kid, 'box_id': m['flow'], 'ops': [_item('p2')]}, _top),
      ('move_box', (m) => {'page_id': _kid, 'box_id': m['note'], 'x': 10, 'y': 10}, _top),
      ('set_box_label', (m) => {'page_id': _kid, 'box_id': m['note'], 'label': 'digest'}, _top),
      ('update_inbox_entry', (m) => {'entry_id': m['entry'], 'status': 'filed', 'page_id': _kid}, _top),
      ('request_delete', (_) => {'page_id': _kid, 'reason': 'tidy'}, _top),
    ];

    Future<Map<String, String>> made() async {
      Future<String> one(String op, Map<String, Object?> args, String key) async {
        final out = await call(op, args);
        expect(out.isError, isFalse, reason: out.text);
        return (jsonDecode(out.text) as Map)[key]! as String;
      }

      return {
        'note': await one('create_box', {'page_id': _kid, 'content': 'mine'}, 'box'),
        'flow': await one('create_flow_box', {'page_id': _kid, 'ops': [_item('p1')]}, 'box'),
        'entry': await one('add_inbox_entry', {'text': 'found', 'type': 'finding'}, 'entry'),
      };
    }

    for (final (op, args, off) in ops) {
      test('$op: done; ${off == _dest ? 'the destination' : 'the page above'} turned off after the last check: nothing is written', () async {
        final a = args(await made());
        final (out, _, after) = await late(op, a, () => guard(off));
        expect(out.isError, isTrue, reason: out.text);
        expect(pages(), after);
        final p = read(off);
        write(p.withMeta(p.meta.withAiAccess(AiAccess.open)));
        final control = await call(op, a);
        expect(control.isError, isFalse, reason: control.text);
      });
    }

    test('add_inbox_entry: closed writes are withdrawn after the last check: nothing is written', () async {
      final (out, _, after) = await late('add_inbox_entry', {'text': 'found', 'type': 'finding'}, () => writeSteward(boxData().withClosedWrites(false)));
      expect(out.text, stewardClosedOffText);
      expect(pages(), after);
    });

    test('create_page at the top of the binder: the binder turned off after the last check: nothing is written', () async {
      final (out, _, after) = await late('create_page', {'title': 'At the top'}, () {
        final b = Binder.parse(binderFile().readAsStringSync());
        binderFile().writeAsStringSync(b.withAiAccess(AiAccess.guarded).write());
      });
      expect(out.isError, isTrue, reason: out.text);
      expect(pages(), after);
    });

    test('move_page: a page below the one moved changes after the last check: checked again', () async {
      final (out, times, _) = await late('move_page', {'page_id': _kid, 'parent_id': _dest}, () => rename(_sub, 'Other'));
      expect(out.isError, isFalse, reason: out.text);
      expect(times, 2);
    });
  });
}

Map<String, Object?> _item(String id) => {'op': 'addItem', 'id': id, 'title': 'Item $id'};

// A file whose move calls [onMove] first, which may throw.
final class _HeldFile extends DeniedFile {
  _HeldFile(this._file, this._onMove) : super(_file, 32);

  final File _file;
  final void Function() _onMove;

  @override
  Future<File> rename(String newPath) async {
    _onMove();
    return _file.rename(newPath);
  }
}
