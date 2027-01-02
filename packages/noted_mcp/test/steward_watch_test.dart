// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_core/src/storage/dataless.dart' show debugDatalessPaths, debugMarkDataless, debugUnmarkDataless;
import 'package:noted_core/src/storage/exclusive_publish.dart' show debugFileIdError, publicationStamp;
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
    if (!Platform.isWindows) Process.runSync('chmod', ['-R', 'u+rwX', root.path]);
    root.deleteSync(recursive: true);
  });

  Future<ToolOutput> call(
    String op,
    Map<String, Object?> args, {
    Future<void> Function(String step, ClosedWriter writer)? seam,
    Future<void> Function(int attempt)? beforeRead,
    Future<void> Function(int attempt)? beforeReplace,
    Duration? limit,
  }) => NotedToolbox(
    data,
    session: 's',
    app: 'Test App',
    greetingTimeout: const Duration(milliseconds: 500),
    responseTimeout: const Duration(seconds: 5),
    beforeClosedRead: beforeRead,
    beforeClosedReplace: beforeReplace,
    closedHoldLimit: limit,
    closedRolloverSeam: seam,
  ).steward(op, code: token(_id), args: args);

  void lists(void Function(Map<String, Object?> json) change) {
    final file = File('${data.path}/binders.json');
    final json = (jsonDecode(file.readAsStringSync()) as Map).cast<String, Object?>();
    change(json);
    file.writeAsStringSync(jsonEncode(json));
  }

  void listed(List<String> Function(List<String> now) change) => lists((j) => j['binders'] = change((j['binders']! as List).cast<String>()));

  group('the page written to, its folder listed in another spelling than its path', () {
    setUp(() => listed((now) => [for (final p in now) '$p//']));

    for (final comes in [false, true]) {
      test(comes ? 'another file of it comes in another binder: not as the check found it' : 'nothing changes: as the check found it', () async {
        final library = await NotedLibrary.load(data);
        final w = StewardWatch(data, library, binderId, folder: trips, op: 'edit_box', args: const {}, target: pagePath(_kid));
        if (comes) File(pagePath(_kid)).copySync('${root.path}/Taxes/$_kid.canvas');
        expect(w.stands(library), !comes);
      });
    }

    test('moved aside, it is read there', () async {
      final library = await NotedLibrary.load(data);
      final moved = library.withPageAt(pagePath(_kid), '$trips/aside.canvas');
      expect([for (final p in moved.pages) if (p.id == _kid) p.path], ['$trips/aside.canvas']);
      expect([for (final p in moved.pages) if (p.id == _top) p.path], [for (final p in library.pages) if (p.id == _top) p.path]);
    });
  });

  // Every page of the binder as it lies on disk, and anything left beside them.
  Map<String, String> pages() => {
    for (final f in Directory(trips).listSync().whereType<File>())
      if (!f.path.endsWith('.json') && !f.path.endsWith('.icloud'))
        if (bytesNow(f.path) case final bytes?) f.path: base64Encode(bytes),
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
          return !armed || filePathKey(p) != filePathKey(pagePath(_kid))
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

    for (final (spelled, end) in [('', ''), (', its folder listed with separators at the end', '//')]) {
      test('nothing changes$spelled: written', () async {
        listed((now) => [for (final p in now) '$p$end']);
        final (out, moves) = await editHeld(() {});
        expect(out.isError, isFalse, reason: out.text);
        expect(moves, 2);
        expect(File(pagePath(_kid)).readAsStringSync(), contains('must not land'));
      });

      test('closed writes are withdrawn meanwhile$spelled: nothing is written', () async {
        listed((now) => [for (final p in now) '$p$end']);
        final before = pages();
        final (out, moves) = await editHeld(() => writeSteward(boxData().withClosedWrites(false)));
        expect(out.text, stewardClosedOffText);
        expect(moves, 1, reason: 'not moved again');
        expect(pages(), before);
      });
    }
  });

  test('edit_box: the level is no longer confirmed between the plan and the last check: nothing is written', () async {
    final before = pages();
    final out = await call(edit.$1, edit.$2, beforeRead: (_) async => approve(level: false));
    expect(out.isError, isTrue, reason: out.text);
    expect(pages(), before);
  });

  // What the plan under the hold built is never what is published: the files
  // it was built from may have changed before the last check (R-1).
  group('what is published is what the last check built:', () {
    for (final MapEntry(key: name, value: change) in <String, void Function()>{
      'its level is no longer confirmed': () => approve(level: false),
      'the page above turns its type off': () => write(read(_top).withMeta(read(_top).meta.withBoxType('noted.note', false))),
    }.entries) {
      test('set_page_layout, $name before the last check: the box stays where it is, and the answer says so', () async {
        write(read(_kid).replaceNode(levelBox(StewardLevel.organize).withBounds(const Bounds(613, 7, 200, 80))));
        final before = read(_kid).node('lvl')!.toRaw().text;
        const args = {'page_id': _kid, 'layout': 'managed'};
        final out = await call('set_page_layout', args, beforeRead: (_) async => change());
        expect(out.isError, isFalse, reason: out.text);
        expect(read(_kid).meta.isManaged, isTrue);
        expect(read(_kid).node('lvl')!.toRaw().text, before);
        // The same page without a change on the way: the same answer.
        write(read(_kid).withMeta(read(_kid).meta.withManaged(false)));
        expect(out.text, (await call('set_page_layout', args)).text);
      });
    }

    NotedPage sibling(String parent) => NotedPage.create(PageMeta.create(id: 'd000000000000035', parentId: parent, title: 'Sibling', order: 50));

    test('create_page, a page comes beside it before the last check: the new page goes after that one', () async {
      final out = await call(create.$1, create.$2, beforeReplace: (_) async => write(sibling(_kid)));
      expect(out.isError, isFalse, reason: out.text);
      expect(read((jsonDecode(out.text) as Map)['page'] as String).meta.order, greaterThan(50));
    });

    test('move_page, a page comes to its new place before the last check: the page goes after that one', () async {
      final out = await call('move_page', {'page_id': _kid, 'parent_id': _dest}, beforeRead: (_) async => write(sibling(_dest)));
      expect(out.isError, isFalse, reason: out.text);
      expect(read(_kid).meta.parentId, _dest);
      expect(read(_kid).meta.order, greaterThan(50));
    });
  });

  // A page with a second file in any listed folder is Guarded (0150, R-3).
  group('another listed folder, after the last check:', () {
    String taxes() => '${root.path}/Taxes';
    void copyTo(String folder, String id, [String? name]) {
      Directory(folder).createSync(recursive: true);
      File(pagePath(id)).copySync('$folder/${name ?? '$id.canvas'}');
    }

    void unrelated(String folder) => File('$folder/d000000000000036.canvas')
        .writeAsStringSync(writePage(NotedPage.create(PageMeta.create(id: 'd000000000000036', title: 'Else', order: 1))));

    void setDefaultFolder(String folder) {
      final file = File('${data.path}/settings.json');
      final now = file.existsSync() ? jsonDecode(file.readAsStringSync()) as Map : <String, Object?>{};
      file.writeAsStringSync(jsonEncode({...now, 'defaultPageFolder': folder}));
    }

    for (final (op, args) in [create, edit]) {
      for (final MapEntry(key: name, value: change) in <String, void Function()>{
        'a copy of the page comes to another binder': () => copyTo(taxes(), _kid),
        'a copy of the page comes to another binder under another name': () => copyTo(taxes(), _kid, 'copied.canvas'),
        'a copy of the page above comes to another binder': () => copyTo(taxes(), _top),
        'a copy of the page comes to a standalone folder': () => copyTo('${data.path}/pages', _kid),
        'a page of another binder becomes a copy of the page': () => copyTo(taxes(), _kid, '${Ids.privBinderPage}.canvas'),
        'a damaged file with the page\'s id in its name comes to another binder': () => File('${taxes()}/$_kid-PC.canvas').writeAsStringSync('{'),
        'the cloud stub of a copy comes to another binder': () => File('${taxes()}/.$_kid.canvas.icloud').createSync(),
        'a folder with a copy of the page is listed': () {
          copyTo('${root.path}/Loose', _kid);
          setDefaultFolder('${root.path}/Loose');
        },
      }.entries) {
        test('$op, $name: nothing is written', () async {
          expect(File('${taxes()}/${Ids.privBinderPage}.canvas').existsSync(), isTrue);
          final (out, _, after) = await late(op, args, change);
          expect(out.isError, isTrue, reason: out.text);
          expect(pages(), after);
        });
      }

      for (final MapEntry(key: name, value: change) in <String, void Function()>{
        'a file that may be any page comes to another binder': () {
          File('${taxes()}/unknown.canvas').writeAsStringSync('{}');
          Process.runSync('chmod', ['000', '${taxes()}/unknown.canvas']);
        },
        'another binder can\'t be listed any more': () => Process.runSync('chmod', ['u-r', taxes()]),
      }.entries) {
        test('$op, $name: nothing is written', () async {
          final (out, _, after) = await late(op, args, change);
          expect(out.isError, isTrue, reason: out.text);
          expect(pages(), after);
        }, skip: Platform.isWindows);
      }

      test('$op, other pages come, change and go in other folders: written in one round', () async {
        Directory('${data.path}/pages').createSync(recursive: true);
        unrelated(taxes());
        final (out, times, after) = await late(op, args, () {
          File('${taxes()}/d000000000000036.canvas').deleteSync();
          unrelated('${data.path}/pages');
          final other = File('${taxes()}/${Ids.privBinderPage}.canvas');
          final p = readPage(other.readAsStringSync());
          other.writeAsStringSync(writePage(p.withMeta(p.meta.withTitle('Synced'))));
        });
        expect(out.isError, isFalse, reason: out.text);
        expect(times, 1);
        expect(pages(), isNot(after));
      });
    }

    test('edit_box, the page moved aside: the other folders are not listed again', () async {
      var moved = 0;
      final out = await call(
        edit.$1,
        edit.$2,
        seam: (step, writer) async => writer.beforePublish = () async {
          moved++;
          Process.runSync('chmod', ['u-r', taxes()]);
        },
      );
      expect(out.isError, isFalse, reason: out.text);
      expect(moved, 1);
    }, skip: Platform.isWindows);

    test('edit_box, the page above moved under another one before the last check, a copy of that one after it: nothing is written', () async {
      var late = false;
      var after = <String, String>{};
      final out = await call(
        edit.$1,
        edit.$2,
        beforeRead: (n) async => n > 0 ? null : write(read(_top).withMeta(read(_top).meta.withParent(_dest))),
        seam: (step, _) async {
          if (late) return;
          late = true;
          copyTo(taxes(), _dest);
          after = pages();
        },
      );
      expect(late, isTrue);
      expect(out.isError, isTrue, reason: out.text);
      expect(pages(), after);
    });
  });

  // A file's stamp doesn't tell whether it can be read, which decides the ids it
  // counts for and whether the steward is in doubt (R-6).
  group('a file can be read again, or no longer, its stamp as it was:', () {
    const other = 'd000000000000036';
    String taxes(String name) => '${root.path}/Taxes/$name';
    String pageText(String id) => writePage(NotedPage.create(PageMeta.create(id: id, title: 'Else', order: 1)));
    void mode(String how, String path) => expect(Process.runSync('chmod', [how, path]).exitCode, 0);

    // [late] with the file [path], of mode [before] up to the last check, of mode
    // [then] after it.
    Future<(ToolOutput, int, Map<String, String>)> lateMode(String op, Map<String, Object?> args, String path, {required String before, required String then}) {
      mode(before, path);
      return late(op, args, () {
        final stamp = publicationStamp(path);
        mode(then, path);
        expect(stamp, isNotNull);
        expect(publicationStamp(path), stamp);
      });
    }

    for (final (op, args) in [create, edit]) {
      for (final (id, what) in [(_kid, 'the page'), (_top, 'the page above')]) {
        test('$op, a copy of $what in another binder, under another page\'s name, can be read again: nothing is written', () async {
          final copy = File(pagePath(id)).copySync(taxes('$other.canvas')).path;
          final (out, _, after) = await lateMode(op, args, copy, before: 'u-r', then: 'u+r');
          expect(out.isError, isTrue, reason: out.text);
          expect(pages(), after);
        });
      }

      test('$op, a page of another binder that can be read again and is nothing to it: written in one round', () async {
        File(taxes('$other.canvas')).writeAsStringSync(pageText(other));
        final (out, times, _) = await lateMode(op, args, taxes('$other.canvas'), before: 'u-r', then: 'u+r');
        expect(out.isError, isFalse, reason: out.text);
        expect(times, 1);
      });

      test('$op, a file of another binder named after the page, which is another page, can no longer be read: nothing is written', () async {
        File(taxes('$_kid.canvas')).writeAsStringSync(pageText(other));
        final (out, _, after) = await lateMode(op, args, taxes('$_kid.canvas'), before: 'u+r', then: 'u-r');
        expect(out.isError, isTrue, reason: out.text);
        expect(pages(), after);
      });

      test('$op, a file of another binder with no page\'s name can no longer be read: nothing is written', () async {
        File(taxes('copied.canvas')).writeAsStringSync(pageText(other));
        final (out, _, after) = await lateMode(op, args, taxes('copied.canvas'), before: 'u+r', then: 'u-r');
        expect(out.isError, isTrue, reason: out.text);
        expect(pages(), after);
      });

      test('$op, another binder\'s file can no longer be read: nothing is written', () async {
        final (out, _, after) = await lateMode(op, args, taxes(binderFileName), before: 'u+r', then: 'u-r');
        expect(out.isError, isTrue, reason: out.text);
        expect(pages(), after);
      });

      test('$op, a copy of the binder file can no longer be read: nothing is written', () async {
        final copy = binderFile().copySync('$trips/noted-binder (1).json').path;
        final (out, _, after) = await lateMode(op, args, copy, before: 'u+r', then: 'u-r');
        expect(out.isError, isTrue, reason: out.text);
        expect(pages(), after);
      });

      for (final name in [aiAccessFileName, 'binders.json', 'settings.json']) {
        test('$op, $name can no longer be read: nothing is written', () async {
          final (out, _, after) = await lateMode(op, args, '${data.path}/$name', before: 'u+r', then: 'u-r');
          expect(out.isError, isTrue, reason: out.text);
          expect(pages(), after);
        });
      }
    }

    test('edit_box, a copy of the page in the steward\'s binder, under another page\'s name, can be read again: nothing is written', () async {
      final copy = File(pagePath(_kid)).copySync(pagePath(other)).path;
      final before = File(pagePath(_kid)).readAsStringSync();
      final (out, _, _) = await lateMode(edit.$1, edit.$2, copy, before: 'u-r', then: 'u+r');
      expect(out.isError, isTrue, reason: out.text);
      expect(File(pagePath(_kid)).readAsStringSync(), before);
    });

    // The comparison with a library loaded while [during] held: before it and
    // after it the files are the same.
    Future<bool> standsAfter(void Function() during, void Function() back) async {
      final w = StewardWatch(data, await NotedLibrary.load(data), binderId, folder: trips, op: edit.$1, args: edit.$2, target: pagePath(_kid));
      during();
      final library = await NotedLibrary.load(data);
      expect(library.allAmbiguous || library.isAmbiguous(_kid), isFalse, reason: 'the last check lets it through');
      back();
      return w.stands(library);
    }

    test('a copy in another binder, not read by the last check only: does not stand', () async {
      final copy = File(pagePath(_kid)).copySync(taxes('$other.canvas')).path;
      expect(await standsAfter(() => mode('u-r', copy), () => mode('u+r', copy)), isFalse);
    });

    test('the page above, not read by the last check only: does not stand', () async {
      expect(await standsAfter(() => mode('u-r', pagePath(_top)), () => mode('u+r', pagePath(_top))), isFalse);
    });

    test('a copy in another binder, not downloaded for the last check only: does not stand', () async {
      addTearDown(() => debugDatalessPaths = null);
      final copy = File(pagePath(_kid)).copySync(taxes('$other.canvas')).path;
      expect(await standsAfter(() => debugMarkDataless(copy), () => debugUnmarkDataless(copy)), isFalse);
    });

    test('a copy in the steward\'s binder, not downloaded for the last check only: does not stand', () async {
      addTearDown(() => debugDatalessPaths = null);
      final copy = File(pagePath(_kid)).copySync(pagePath(other)).path;
      expect(await standsAfter(() => debugMarkDataless(copy), () => debugUnmarkDataless(copy)), isFalse);
    });

    test('another binder with a copy, not there for the last check only: does not stand', () async {
      File(pagePath(_kid)).copySync(taxes('$other.canvas'));
      final folder = Directory('${root.path}/Taxes');
      expect(await standsAfter(() => folder.renameSync('${root.path}/Away'), () => Directory('${root.path}/Away').renameSync(folder.path)), isFalse);
    });

    test('a page of the steward\'s binder that the op does not rest on can no longer be read: does not stand', () async {
      expect(await standsAfter(() {}, () => mode('u-r', pagePath(_dest))), isFalse);
    });

    test('a copy of the page in another binder, downloaded after the last check: nothing is written', () async {
      addTearDown(() => debugDatalessPaths = null);
      final copy = File(pagePath(_kid)).copySync(taxes('$other.canvas')).path;
      debugMarkDataless(copy);
      final (out, _, after) = await late(edit.$1, edit.$2, () => debugUnmarkDataless(copy));
      expect(out.isError, isTrue, reason: out.text);
      expect(pages(), after);
    });
  }, skip: Platform.isWindows);

  // What the load counted and let through must not stop the write for ever.
  group('nothing changes:', () {
    const other = 'd000000000000036';
    String taxes(String name) => '${root.path}/Taxes/$name';
    String loose(String name) => '${data.path}/pages/$name';
    String pageText(String id, {bool steward = false}) {
      final p = NotedPage.create(PageMeta.create(id: id, title: 'Else', order: 1));
      return writePage(steward ? p.insertNode(box('stw2', stewardBoxTypeId, StewardBoxData.empty().json, const Bounds(0, 0, 300, 100))) : p);
    }

    void put(String path, [String? text]) => File(path).writeAsStringSync(text ?? pageText(other));
    void mode(String how, String path) => expect(Process.runSync('chmod', [how, path]).exitCode, 0);
    void linked(String path) {
      put('${root.path}/linked.txt');
      Link(path).createSync('${root.path}/linked.txt');
    }

    void undownloaded(String path) {
      put(path);
      debugMarkDataless(path);
      addTearDown(() => debugDatalessPaths = null);
    }

    void stubbed(String path) {
      put(path);
      File('${File(path).parent.path}/.${path.split('/').last}.icloud').createSync();
    }

    final anywhere = <String, void Function()>{
      'a page with a steward box in another binder': () => put(taxes('$other.canvas'), pageText(other, steward: true)),
      'a page with a steward box in a standalone folder': () => put(loose('$other.canvas'), pageText(other, steward: true)),
      'a page under the name of another one with a steward box, in another binder': () {
        put(taxes('$other.canvas'), pageText(other, steward: true));
        put(taxes('$other (1).canvas'), pageText('d000000000000037'));
      },
      'another binder listed as a standalone folder too': () => lists((j) => j['standaloneFolders'] = ['${root.path}/Taxes']),
      'the folders listed twice': () => listed((now) => [...now, ...now]),
      'the folders listed twice, first with a separator at the end': () => listed((now) => [for (final p in now) '$p/', ...now]),
      'the folders listed with two separators at the end': () => listed((now) => [for (final p in now) '$p//']),
    };
    // One folder in other spellings that only Windows takes for it.
    final windows = <String, void Function()>{
      'the folders listed with `/` only': () => listed((now) => [for (final p in now) p.replaceAll(r'\', '/')]),
      'the folders listed with `\\` only': () => listed((now) => [for (final p in now) p.replaceAll('/', r'\')]),
      'the folders listed twice, first with `\\` at the end': () => listed((now) => [for (final p in now) '$p\\', ...now]),
      'the folders listed twice, first in upper case': () => listed((now) => [for (final p in now) p.toUpperCase(), ...now]),
      'the folders listed twice, first with the drive letter in lower case': () =>
          listed((now) => [for (final p in now) '${p[0].toLowerCase()}${p.substring(1)}', ...now]),
    };
    final posix = <String, void Function()>{
      'the folders listed first through a link': () {
        Link('${root.path}/ViaTrips').createSync(trips);
        Link('${root.path}/ViaTaxes').createSync('${root.path}/Taxes');
        listed((now) => ['${root.path}/ViaTrips', '${root.path}/ViaTaxes', ...now]);
      },
      for (final (where, at) in [('the binder', pagePath), ('another binder', (String id) => taxes('$id.canvas'))]) ...{
        'a damaged page in $where': () => put(at(other), '{'),
        'an empty page file in $where': () => put(at(other), ''),
        'a linked page in $where': () => linked(at(other)),
        'a link to no file in $where': () => Link(at(other)).createSync('${root.path}/gone.txt'),
        'a folder named like a page in $where': () => Directory(at(other)).createSync(),
        'a page not downloaded in $where': () => undownloaded(at(other)),
        'the cloud stub of a page in $where': () => File('${File(at(other)).parent.path}/.$other.canvas.icloud').createSync(),
        'an old cloud stub beside a page in $where': () => stubbed(at(other)),
        'a page that can\'t be read in $where': () {
          put(at(other));
          mode('u-r', at(other));
        },
        'a hard link to the running lock in $where': () =>
            expect(Process.runSync('ln', [LockGate.lockPath(data), at(other)]).exitCode, 0),
      },
    };
    for (final (op, args) in [create, edit]) {
      for (final MapEntry(key: name, value: make) in {...anywhere, ...posix, ...windows}.entries) {
        test('$op, $name: written in one round', () async {
          make();
          final before = Directory(trips).listSync().length;
          final (out, times, _) = await late(op, args, () {});
          expect(out.isError, isFalse, reason: out.text);
          expect(times, 1);
          if (op == 'edit_box') {
            expect(File(pagePath(_kid)).readAsStringSync(), contains('must not land'));
          } else {
            expect(Directory(trips).listSync(), hasLength(before + 1));
          }
        }, skip: (Platform.isWindows ? posix : windows).containsKey(name));
      }

      for (final MapEntry(key: name, value: make) in {...anywhere, ...windows}.entries.where((e) => e.key.contains('listed'))) {
        test('$op, $name, the page above is turned off after the last check: nothing is written', () async {
          make();
          final (out, _, after) = await late(op, args, () => guard(_top));
          expect(out.isError, isTrue, reason: out.text);
          expect(pages(), after);
        }, skip: !Platform.isWindows && windows.containsKey(name));
      }

      // Refused before the last check, each with its own reason.
      for (final (name, make, text) in [
        ('a second page with a steward box in the binder', () => put(pagePath(other), pageText(other, steward: true)), 'two steward (or inbox) boxes'),
        ('the binder listed as a standalone folder too', () => lists((j) => j['standaloneFolders'] = [trips]), 'this steward does not reach it'),
      ]) {
        test('$op, $name: refused, not busy', () async {
          make();
          final out = await call(op, args);
          expect(out.isError, isTrue);
          expect(out.text, contains(text));
        });
      }

      test('$op, a page with a steward box in another binder can no longer be read after the last check: checked again', () async {
        put(taxes('$other.canvas'), pageText(other, steward: true));
        final (out, times, _) = await late(op, args, () => mode('u-r', taxes('$other.canvas')));
        expect(out.isError, isFalse, reason: out.text);
        expect(times, 2);
      }, skip: Platform.isWindows);
    }
  });

  // The files are compared for some time: another program may replace the
  // writer's own temporary file meanwhile (R-4).
  group('its temporary file replaced during the comparison:', () {
    var swapped = 0;
    setUp(() => swapped = 0);
    void swap() {
      for (final f in Directory(trips).listSync().whereType<File>()) {
        if (!f.path.endsWith('.tmp')) continue;
        f.deleteSync();
        File(f.path).writeAsStringSync('theirs');
        swapped++;
      }
    }

    Map<String, String> canvases() => {
      for (final MapEntry(:key, :value) in pages().entries)
        if (key.endsWith('.canvas')) key: value,
    };
    final busy = linkErrorOutput(AiLinkError(AiLinkCode.busy)).text;

    for (final (op, args) in [create, edit]) {
      test('$op: nothing is written, and the answer is busy', () async {
        final before = canvases();
        final (out, _, _) = await late(op, args, () => onNextCompare(swap));
        expect(swapped, isPositive);
        expect(out.text, busy);
        expect(canvases(), before);
      });
    }

    test('edit_box, once the page is moved aside: it is put back as it was, and the answer is busy', () async {
      final before = canvases();
      final out = await call(edit.$1, edit.$2, seam: (step, writer) async => writer.beforePublish = () async => onNextCompare(swap));
      expect(swapped, isPositive);
      expect(out.text, busy);
      expect(canvases(), before);
    });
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
