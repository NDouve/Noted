// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The self-test of cloud parity R5.9: its order, the first load waiting for
// it, the probe record and its leftovers, and `_untestedRoots` gating writes.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/icloud_folders.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/fake_cloud_folder_channel.dart';
import 'support/icloud_world.dart' show waitFor;
import 'support/notebook_folder.dart';
import 'support/user_move.dart';

void main() {
  late Directory root;
  late File access;
  late Directory drive;
  late FakeCloudFolderChannel channel;
  late List<IcloudFolders> folders;
  late List<Notebook> notebooks;
  late DateTime clock;

  IcloudFolders make({
    Duration timeout = const Duration(seconds: 5),
    Future<bool> Function(File, String)? publish,
  }) {
    final f = IcloudFolders(
      channel: channel,
      file: access,
      platform: CloudPlatform.macos,
      coordinationTimeout: timeout,
      now: () => clock,
      publishProbe: publish ?? (t, p) => publishExclusive(t, p),
    );
    folders.add(f);
    return f;
  }

  // An entry for [drive] on record, as an earlier pick leaves it.
  void recordEntry({Map<String, Object?>? probe}) {
    access.parent.createSync(recursive: true);
    final real = drive.resolveSymbolicLinksSync();
    access.writeAsStringSync(
      jsonEncode({
        'version': 1,
        'folders': [
          {'path': real, 'bookmark': channel.bookmarkFor(real), 'probe': ?probe},
        ],
      }),
    );
    channel.ubiquitous.add(real);
  }

  List<Object?> entriesOnDisk() => (jsonDecode(access.readAsStringSync()) as Map)['folders'] as List;

  Map<String, Object?> record() => (jsonDecode(access.readAsStringSync()) as Map)['folders'][0] as Map<String, Object?>;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_probe');
    access = File('${root.path}/state/folder-access.json');
    drive = Directory('${root.path}/Drive')..createSync();
    channel = FakeCloudFolderChannel();
    folders = [];
    notebooks = [];
    clock = DateTime(2026, 11, 23, 12);
  });
  tearDown(() async {
    for (final n in notebooks) {
      await n.flush();
      n.dispose();
    }
    for (final f in folders) {
      f.dispose();
    }
    await deleteTestFolder(root);
  });

  test('the order: reset, resolve, isUbiquitous, then the coordinated probe; the root is writable after a pass', () async {
    recordEntry();
    final writable = <bool>[];
    final f = make()..onRootWritable = (_, w) => writable.add(w);
    await f.start();
    final m = channel.methods;
    expect(m.take(3), ['reset', 'resolve', 'isUbiquitous']);
    expect(m.indexOf('coordinate'), greaterThan(2));
    expect(m.last, 'done');
    expect(writable, [false, false, true], reason: 'registered, checking, passed');
    expect(f.checkOf(drive.path), CloudRootCheck.passed);
    expect(drive.listSync(), isEmpty);
    expect(record().containsKey('probe'), isFalse);
  });

  test('the probe is recorded before it is published, and removed by its nonce', () async {
    recordEntry();
    Map<String, Object?>? seen;
    final f = make(
      publish: (t, p) async {
        seen = Map.of(record()['probe']! as Map<String, Object?>);
        return publishExclusive(t, p);
      },
    );
    await f.start();
    expect(seen, isNotNull);
    expect(RegExp(r'^\.noted-probe-[0-9a-f]{16}\.tmp$').hasMatch(seen!['name']! as String), isTrue);
    expect(base64Decode(seen!['nonce']! as String), hasLength(32));
    expect(channel.callsOf('coordinate').length, greaterThanOrEqualTo(2), reason: 'the publish and the delete');
  });

  test('a vanished probe still passes and its record goes', () async {
    recordEntry();
    final f = make(
      publish: (t, p) async {
        final ok = await publishExclusive(t, p);
        File(p).deleteSync(); // another device took it
        return ok;
      },
    );
    await f.start();
    expect(f.checkOf(drive.path), CloudRootCheck.passed);
    expect(record().containsKey('probe'), isFalse);
  });

  test('a leftover probe holding its nonce is deleted at the next launch; any other file is left', () async {
    final nonce = Uint8List.fromList(List.generate(32, (i) => i));
    final mine = File('${drive.path}/.noted-probe-aaaaaaaaaaaaaaaa.tmp')..writeAsBytesSync(nonce);
    recordEntry(probe: {'name': '.noted-probe-aaaaaaaaaaaaaaaa.tmp', 'nonce': base64Encode(nonce)});
    final once = make();
    await once.start();
    once.dispose();
    folders.remove(once);
    expect(mine.existsSync(), isFalse);

    final other = File('${drive.path}/.noted-probe-bbbbbbbbbbbbbbbb.tmp')..writeAsStringSync('someone else\'s');
    recordEntry(probe: {'name': '.noted-probe-bbbbbbbbbbbbbbbb.tmp', 'nonce': base64Encode(nonce)});
    final twice = make();
    await twice.start();
    twice.dispose();
    folders.remove(twice);
    expect(other.existsSync(), isTrue, reason: 'it doesn\'t hold the nonce');
    expect(drive.listSync().length, 1);
  });

  test('a failed publish puts the root among the read-only ones with the design\'s words; the registration stays', () async {
    recordEntry();
    final f = make(publish: (t, p) async => throw const FileSystemException('no hard links'));
    final writable = <bool>[];
    f.onRootWritable = (_, w) => writable.add(w);
    await f.start();
    expect(f.checkOf(drive.path), CloudRootCheck.unsafe);
    expect(f.statusOf(drive.path), "This iCloud folder can't be written safely on this device.");
    expect(writable.last, isFalse);
    expect(underCoordination([drive.path]), isTrue, reason: 'no write there is ever uncoordinated');
    expect(drive.listSync(), isEmpty, reason: 'the probe source is removed');
  });

  test('a timeout is not a failure: busy, with its words, retried at most once a minute', () async {
    recordEntry();
    channel.mode = CoordinateMode.silent;
    final f = make(timeout: const Duration(milliseconds: 100));
    await f.start();
    expect(f.checkOf(drive.path), CloudRootCheck.busy);
    expect(f.statusOf(drive.path), 'iCloud is busy; Noted will try again');
    final tried = channel.callsOf('coordinate').length;
    channel.mode = CoordinateMode.go;
    await f.retryBusy();
    expect(channel.callsOf('coordinate').length, tried, reason: 'not again within a minute');
    clock = clock.add(const Duration(minutes: 1, seconds: 1));
    await f.retryBusy();
    expect(f.checkOf(drive.path), CloudRootCheck.passed);
    expect(channel.held, isEmpty);
  });

  group('the notebook', () {
    late Directory pages;
    late File binders;

    Notebook open(IcloudFolders f) {
      final nb = buildAppNotebook(
        pagesDirectory: pages,
        bindersFile: binders,
        icloud: f,
      );
      notebooks.add(nb);
      return nb;
    }

    setUp(() {
      pages = Directory('${root.path}/pages')..createSync();
      binders = File('${root.path}/app/binders.json');
    });

    test('the first load waits for the self-test, showing "Checking the iCloud folder…"', () async {
      recordEntry();
      channel.mode = CoordinateMode.silent;
      final f = make();
      final nb = open(f);
      final load = nb.loadChecked();
      await waitFor(() => channel.callsOf('coordinate').isNotEmpty, what: 'the probe to ask to coordinate');
      expect(nb.firstLoadSucceeded, isFalse, reason: 'waiting for the probe');
      expect(nb.checkingICloud, isTrue);
      final id = channel.callsOf('coordinate').first.args['id']! as int;
      channel.mode = CoordinateMode.go;
      await channel.answer(id, 'go');
      await load;
      expect(nb.firstLoadSucceeded, isTrue);
      expect(nb.checkingICloud, isFalse);
    });

    test('while untested (busy) the root\'s binder is read-only and nothing is swept there', () async {
      final bdir = Directory('${drive.path}/Work')..createSync();
      File('${bdir.path}/.x.cas-old').writeAsStringSync('left over');
      binders.parent.createSync(recursive: true);
      recordEntry();
      // A binder listed in binders.json inside the root.
      final seed = Notebook(PageStore(pages), buildModules(), bindersFile: binders);
      await seed.load();
      final section = await seed.addBinder(bdir.path);
      await seed.flush();
      seed.dispose();
      expect(section.available, isTrue);

      channel.mode = CoordinateMode.silent;
      final f = make(timeout: const Duration(milliseconds: 100));
      final nb = open(f);
      await nb.loadChecked();
      expect(f.checkOf(drive.path), CloudRootCheck.busy);
      final b = nb.binders.single;
      expect(b.available, isTrue, reason: 'listed and readable');
      await expectLater(nb.createPage(binderPath: b.path), throwsA(isA<NotebookException>()));
      expect(File('${bdir.path}/.x.cas-old').existsSync(), isTrue, reason: 'no sweep ran');
      expect(nb.cloudStatusOf(bdir.path), 'iCloud is busy; Noted will try again');

      // The retry passes: writable again.
      channel.mode = CoordinateMode.go;
      clock = clock.add(const Duration(minutes: 2));
      await f.retryBusy();
      final id = await nb.createPage(binderPath: b.path);
      expect(bdir.listSync().any((e) => e.path.endsWith('$id.canvas')), isTrue);
    });

    // R5.9: a root that isn't tested (failed or timed out) is written by
    // nothing: not a swept leftover, not a created binder, not a saved copy.
    for (final busy in [false, true]) {
      final text = busy ? 'iCloud is busy; Noted will try again' : "This iCloud folder can't be written safely on this device.";
      test('an untested root (${busy ? 'busy' : 'unsafe'}) is refused with its text at every write path, and nothing is written', () async {
        final bdir = Directory('${drive.path}/Work')..createSync();
        final leftover = File('${bdir.path}/.x.cas-old')..writeAsStringSync('left over');
        binders.parent.createSync(recursive: true);
        recordEntry();
        final seed = Notebook(PageStore(pages), buildModules(), bindersFile: binders);
        await seed.load();
        await seed.addBinder(bdir.path);
        await seed.flush();
        seed.dispose();
        final plain = Directory('${drive.path}/Plain')..createSync();
        final before = {for (final e in drive.listSync(recursive: true)) e.path};

        // The platform answers `go` at once (pass-through) unless the root is busy.
        if (busy) channel.mode = CoordinateMode.silent;
        final f = make(
          timeout: const Duration(milliseconds: 100),
          publish: busy ? null : (t, p) async => throw const FileSystemException('no hard links'),
        );
        final settings = AppSettings(File('${root.path}/app/settings.json'))..defaultBinderFolder = drive.path;
        final nb = Notebook(
          PageStore(pages),
          buildModules(),
          bindersFile: binders,
          settings: settings,
          icloud: f,
          pickFolder: () async => drive.path,
        );
        notebooks.add(nb);
        await nb.loadChecked();
        expect(f.checkOf(drive.path), busy ? CloudRootCheck.busy : CloudRootCheck.unsafe);
        expect(leftover.existsSync(), isTrue, reason: 'the sweep did not run, although the platform would have said go');
        // The platform would answer now: only the gating stands in the way.
        channel.mode = CoordinateMode.go;

        await expectLater(nb.createBinder(), throwsA(isA<NotebookException>().having((e) => e.message, 'message', text)));
        await expectLater(nb.addBinder(plain.path), throwsA(isA<NotebookException>().having((e) => e.message, 'message', text)));
        await expectLater(nb.saveCopyElsewhere(), throwsA(isA<NotebookException>().having((e) => e.message, 'message', text)));
        await expectLater(nb.createPage(binderPath: bdir.path), throwsA(isA<NotebookException>()));
        // The probe's own source (recorded, removed by its nonce at the retry) is the one allowed file.
        final after = {for (final e in drive.listSync(recursive: true)) if (!e.path.contains('.noted-probe-')) e.path};
        expect(after, before, reason: 'nothing was written in the root');
      });
    }

    // Folder names Part A, R-6: a root that becomes untested after New binder
    // made its folder gets no binder file, and the folder isn't swept either.
    for (final fromTemplate in [false, true]) {
      test('R-6. a root untested after the folder was made: no binder file is published and the folder is left${fromTemplate ? ' (from a template)' : ''}', () async {
        binders.parent.createSync(recursive: true);
        recordEntry();
        final f = make();
        final settings = AppSettings(File('${root.path}/app/settings.json'))..defaultBinderFolder = drive.path;
        final nb = Notebook(PageStore(pages), buildModules(), bindersFile: binders, settings: settings, icloud: f);
        notebooks.add(nb);
        await nb.loadChecked();
        expect(f.checkOf(drive.path), CloudRootCheck.passed);
        NotedTemplate? template;
        if (fromTemplate) {
          final src = await nb.addBinder((await Directory('${root.path}/Src').create()).path);
          await nb.createPage(binderPath: src.path);
          template = await nb.saveBinderAsTemplate(src.path, name: 'Tpl');
          await nb.removeBinder(src.path);
        }
        String? made;
        var published = false; // the binder file was published (and maybe rolled back)
        nb.binderHook = (point, path) async {
          if (point == 'claimed') published = true;
          if (point != 'made') return;
          made = path;
          // A re-test of the root fails now (the platform's answer, as IcloudFolders reports it).
          f.onRootWritable!(drive.resolveSymbolicLinksSync(), false);
        };
        await expectLater(
          template == null ? nb.createBinder() : nb.createBinderFromTemplateInDefault(template),
          throwsA(isA<NotebookException>()),
        );
        final dir = Directory(made!);
        expect(published, isFalse, reason: 'nothing published in an untested root');
        expect(File('${dir.path}/$binderFileName').existsSync(), isFalse, reason: 'nothing published in an untested root');
        expect(dir.existsSync(), isTrue, reason: 'not swept while untested');
        expect(dir.listSync(), isEmpty, reason: 'no page written either');
        expect(nb.binders, isEmpty);
      });
    }

    // Codex discovery 3 (D-7): a root untested after the template's pages were
    // written: no template file is copied, and the rollback deletes nothing.
    test('D-7. a root untested after the pages were written: no attachment is made, the rollback keeps every file and says so', () async {
      binders.parent.createSync(recursive: true);
      recordEntry();
      final f = make();
      final settings = AppSettings(File('${root.path}/app/settings.json'))..defaultBinderFolder = drive.path;
      final nb = Notebook(PageStore(pages), buildModules(), bindersFile: binders, settings: settings, icloud: f);
      notebooks.add(nb);
      await nb.loadChecked();
      final src = await nb.addBinder((await Directory('${root.path}/Src').create()).path);
      await nb.createPage(binderPath: src.path);
      final template = await nb.saveBinderAsTemplate(src.path, name: 'Tpl');
      await nb.removeBinder(src.path);
      final assets = Directory('${nb.appTemplatesDirectory!.path}/${template.id}.assets/${template.pages.first.id}')..createSync(recursive: true);
      File('${assets.path}/a.bin').writeAsBytesSync([1, 2, 3]);
      String? made;
      nb.binderHook = (point, path) async {
        if (point != 'pages-written') return;
        made = path;
        f.onRootWritable!(drive.resolveSymbolicLinksSync(), false);
      };
      await expectLater(
        nb.createBinderFromTemplateInDefault(template),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('left in its folder'))),
      );
      final dir = Directory(made!);
      final names = [for (final e in dir.listSync(recursive: true)) e.path.substring(dir.path.length + 1).replaceAll('\\', '/')];
      expect(names.where((n) => n.contains('.assets')), isEmpty, reason: 'no attachment folder or file made');
      expect(names, contains(binderFileName), reason: 'the rollback deleted nothing in an untested root');
      expect(names.where((n) => n.endsWith('.canvas')), hasLength(1));
      expect(nb.binders, isEmpty);
    });

    // R-6 at the publishing OS call itself: the access is lost once the binder
    // file's temp is in the new folder, after every earlier check passed.
    for (final fromTemplate in [false, true]) {
      test('R-6. access lost at the publish itself: no binder file is published and the folder is left${fromTemplate ? ' (from a template)' : ''}', () async {
        binders.parent.createSync(recursive: true);
        recordEntry();
        final f = _LostAtPublish(
          channel: channel,
          file: access,
          platform: CloudPlatform.macos,
          coordinationTimeout: const Duration(seconds: 5),
          now: () => clock,
          publishProbe: (t, p) => publishExclusive(t, p),
        );
        folders.add(f);
        final settings = AppSettings(File('${root.path}/app/settings.json'))..defaultBinderFolder = drive.path;
        final nb = Notebook(PageStore(pages), buildModules(), bindersFile: binders, settings: settings, icloud: f);
        notebooks.add(nb);
        await nb.loadChecked();
        expect(f.checkOf(drive.path), CloudRootCheck.passed);
        NotedTemplate? template;
        if (fromTemplate) {
          final src = await nb.addBinder((await Directory('${root.path}/Src').create()).path);
          await nb.createPage(binderPath: src.path);
          template = await nb.saveBinderAsTemplate(src.path, name: 'Tpl');
          await nb.removeBinder(src.path);
        }
        String? made;
        var published = false;
        nb.binderHook = (point, path) async {
          if (point == 'claimed') published = true;
          if (point == 'made') f.watched = made = path;
        };
        await expectLater(
          template == null ? nb.createBinder() : nb.createBinderFromTemplateInDefault(template),
          throwsA(isA<NotebookException>()),
        );
        expect(f.lost, isTrue, reason: 'the loss came at the publish');
        final dir = Directory(made!);
        expect(published, isFalse, reason: 'nothing published once the access is lost');
        expect(File('${dir.path}/$binderFileName').existsSync(), isFalse);
        expect(dir.existsSync(), isTrue, reason: 'not removed while the access is lost');
        expect(dir.listSync(), isEmpty, reason: 'the temp is gone and no page was written');
        expect(nb.binders, isEmpty);
      });
    }

    test('the iOS configuration (no folder watching): a busy root is retried by its own timer and becomes writable', () async {
      final bdir = Directory('${drive.path}/Work')..createSync();
      binders.parent.createSync(recursive: true);
      recordEntry();
      final seed = Notebook(PageStore(pages), buildModules(), bindersFile: binders);
      await seed.load();
      await seed.addBinder(bdir.path);
      await seed.flush();
      seed.dispose();

      channel.mode = CoordinateMode.silent;
      final f = IcloudFolders(
        channel: channel,
        file: access,
        platform: CloudPlatform.ios,
        coordinationTimeout: const Duration(milliseconds: 100),
        retryBusyAfter: const Duration(milliseconds: 300),
      );
      folders.add(f);
      // No folder watching, as main.dart builds it on iOS, and no folder check: the
      // root's own timer is what retries it.
      final nb = Notebook(PageStore(pages), buildModules(), bindersFile: binders, icloud: f, watchFiles: false, folderCheckInterval: Duration.zero);
      notebooks.add(nb);
      await nb.loadChecked();
      expect(f.checkOf(drive.path), CloudRootCheck.busy);
      await expectLater(nb.createPage(binderPath: bdir.path), throwsA(isA<NotebookException>()));
      // The platform recovers; nothing else calls retryBusy.
      channel.mode = CoordinateMode.go;
      await waitFor(() => f.checkOf(drive.path) == CloudRootCheck.passed, what: 'the self-test to pass');
      expect(f.checkOf(drive.path), CloudRootCheck.passed);
      final id = await nb.createPage(binderPath: bdir.path);
      expect(bdir.listSync().any((e) => e.path.endsWith('$id.canvas')), isTrue);
    });

    test('a change event in a busy root retries its self-test (not before the minute is over)', () async {
      recordEntry();
      channel.mode = CoordinateMode.silent;
      final f = make(timeout: const Duration(milliseconds: 100));
      await f.start();
      expect(f.checkOf(drive.path), CloudRootCheck.busy);
      channel.mode = CoordinateMode.go;
      await channel.emit('changed', {'path': drive.resolveSymbolicLinksSync()});
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(f.checkOf(drive.path), CloudRootCheck.busy, reason: 'the minute is not over');
      clock = clock.add(const Duration(minutes: 1, seconds: 1));
      await channel.emit('changed', {'path': drive.resolveSymbolicLinksSync()});
      await waitFor(() => f.checkOf(drive.path) == CloudRootCheck.passed, what: 'the self-test to pass');
      expect(f.checkOf(drive.path), CloudRootCheck.passed);
    });

    test('a root whose access was refused is swept, restored and written by nothing, though its old path is readable', () async {
      final bdir = Directory('${drive.path}/Work')..createSync();
      binders.parent.createSync(recursive: true);
      final seed = Notebook(PageStore(pages), buildModules(), bindersFile: binders);
      await seed.load();
      await seed.addBinder(bdir.path);
      await seed.flush();
      seed.dispose();
      // A page leftover, and the binder's file left aside by a killed replace.
      final pageAside = File('${bdir.path}/p1.canvas.cas-old')..writeAsStringSync('left over');
      final binderFile = File('${bdir.path}/noted-binder.json');
      final binderAside = File('${bdir.path}/noted-binder.json.cas-old')..writeAsStringSync(binderFile.readAsStringSync());
      await userDelete(binderFile);
      recordEntry();
      channel.noAccess.add(record()['bookmark']! as String);
      final other = Directory('${drive.path}/Other')..createSync();
      final before = {for (final e in drive.listSync(recursive: true)) e.path};

      final f = make();
      final nb = Notebook(PageStore(pages), buildModules(), bindersFile: binders, icloud: f);
      notebooks.add(nb);
      await nb.loadChecked();
      expect(f.accessLost(drive.path), isTrue);
      expect(pageAside.existsSync(), isTrue, reason: 'not swept');
      expect(binderAside.existsSync(), isTrue, reason: 'not restored');
      expect(binderFile.existsSync(), isFalse);
      await expectLater(nb.createPage(binderPath: bdir.path), throwsA(isA<NotebookException>()));
      await expectLater(nb.addBinder(other.path), throwsA(isA<NotebookException>()));
      expect({for (final e in drive.listSync(recursive: true)) e.path}, before, reason: 'nothing written');
    });

    test('a failed probe leaves the root read-only for the session', () async {
      // The root is a retained location (a listed binder), as in use; an entry no
      // location needs is pruned after the load, which also lets its root go.
      final bdir = Directory('${drive.path}/Work')..createSync();
      binders.parent.createSync(recursive: true);
      recordEntry();
      final seed = Notebook(PageStore(pages), buildModules(), bindersFile: binders);
      await seed.load();
      await seed.addBinder(bdir.path);
      await seed.flush();
      seed.dispose();
      final f = make(publish: (t, p) async => throw const FileSystemException('no'));
      final nb = open(f);
      await nb.loadChecked();
      await nb.cloudAccessIdle;
      expect(f.checkOf(drive.path), CloudRootCheck.unsafe);
      expect(entriesOnDisk(), hasLength(1), reason: 'in use, so kept');
      await expectLater(nb.createPage(binderPath: bdir.path), throwsA(isA<NotebookException>()));
    });
  });
}

// An iCloud folder whose access is lost from the moment the [watched] folder
// holds anything (the binder file's publish temp), and stays lost.
class _LostAtPublish extends IcloudFolders {
  _LostAtPublish({
    required super.channel,
    required super.file,
    required super.platform,
    required super.coordinationTimeout,
    required super.now,
    required super.publishProbe,
  });

  String? watched;
  bool lost = false;

  @override
  bool accessLost(String path) {
    final w = watched;
    if (!lost && w != null) {
      try {
        lost = Directory(w).listSync().isNotEmpty;
      } on FileSystemException {
        // Not listable: not lost by this rule.
      }
    }
    return lost || super.accessLost(path);
  }
}
