// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The binder list and the settings can't be written (a full disk): what the user
// did is not reported as done, and is saved later.

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/save_trouble.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/real_io.dart';
import 'support/same_path.dart';

void main() {
  late Directory root, extra, block;
  late AppSettings settings;
  late Notebook nb;
  // How many writes failed.
  var failed = 0;
  final said = <String>[], asked = <(UserQuestion, String)>[];
  var answer = true;

  Future<void> start({Duration backoff = const Duration(hours: 1)}) async {
    settings = AppSettings(File('${root.path}/app/settings.json'));
    nb = Notebook(
      PageStore(Directory('${root.path}/pages')..createSync()),
      buildModules(),
      saveDelay: Duration.zero,
      settings: settings,
      bindersFile: File('${root.path}/app/binders.json'),
      folderCheckInterval: Duration.zero,
      backoffFirst: backoff,
      backoffMax: backoff,
    );
    nb.attachmentNotices.listen(said.add);
    nb.questioner = (q, title) async {
      asked.add((q, title));
      return answer;
    };
    await nb.load();
    await nb.flush();
  }

  void stop() {
    nb.dispose();
    settings.dispose();
  }

  // Every write of [name] fails, as on a full disk.
  void full(String name) => block = Directory('${root.path}/app/$name.tmp')..createSync(recursive: true);
  bool listed(Directory d) => nb.standaloneFolders.any((f) => samePath(f.path, d.path));

  setUp(() async {
    root = Directory((await Directory.systemTemp.createTemp('noted_list')).resolveSymbolicLinksSync());
    extra = Directory('${root.path}/Elsewhere')..createSync();
    failed = 0;
    final print = debugPrint;
    debugPrint = (message, {wrapWidth}) {
      if (message != null && RegExp('^Saving .* failed|could not save settings').hasMatch(message)) failed++;
    };
    addTearDown(() => debugPrint = print);
    said.clear();
    asked.clear();
    answer = true;
  });
  tearDown(() async {
    AppSettings.retryAfter = const Duration(seconds: 30);
    await deleteTestFolder(root);
  });

  test('a page folder added: said once with its name, saved by a later try', () async {
    await start(backoff: const Duration(milliseconds: 20));
    full('binders.json');
    await nb.addStandaloneFolder(extra.path);
    await realIoUntil(() => failed > 3, 'several tries');
    expect(said, hasLength(1));
    expect(said.single, allOf(contains('"Elsewhere" will be missing from the sidebar'), contains('Noted keeps trying')));
    block.deleteSync();
    final file = File('${root.path}/app/binders.json');
    await realIoUntil(() => file.existsSync() && file.readAsStringSync().contains('Elsewhere'), 'the list to be saved');
    await nb.flush();
    expect(said, hasLength(1));
    expect(await nb.prepareToExit(), isTrue);
    expect(asked, isEmpty);
    stop();
    await start();
    expect(listed(extra), isTrue);
    stop();
  });

  test('a binder removed: it is said that it comes back; a later change is said too', () async {
    await start();
    final work = Directory('${root.path}/Work')..createSync();
    await nb.addBinder(work.path);
    full('binders.json');
    await nb.removeBinder(nb.binders.single.path);
    await Future<void>.delayed(Duration.zero);
    expect(said.single, contains('"Work" will be in the sidebar again'));
    await nb.addStandaloneFolder(extra.path);
    await Future<void>.delayed(Duration.zero);
    expect(said, hasLength(2));
    expect(said.last, allOf(contains('Elsewhere'), isNot(contains('Work'))));
    stop();
    block.deleteSync();
  });

  test('a quit tries again, and asks when that fails too', () async {
    await start();
    full('binders.json');
    await nb.addStandaloneFolder(extra.path);
    answer = false;
    expect(await nb.prepareToExit(), isFalse);
    expect(asked.single.$1, UserQuestion.leaveListUnsaved);
    expect(asked.single.$2, contains('"Elsewhere" will be missing'));
    block.deleteSync();
    expect(await nb.prepareToExit(), isTrue);
    expect(asked, hasLength(1));
    stop();
    await start();
    expect(listed(extra), isTrue);
    stop();
  });

  test('a setting: said once, saved by a later try', () async {
    AppSettings.retryAfter = const Duration(milliseconds: 20);
    await start();
    full('settings.json');
    settings.theme = ThemeSetting.dark;
    await realIoUntil(() => failed > 3, 'several tries');
    expect(said, [contains("Noted can't save its settings")]);
    block.deleteSync();
    final file = File('${root.path}/app/settings.json');
    await realIoUntil(() => file.existsSync() && file.readAsStringSync().contains('"dark"'), 'the settings to be saved');
    expect(said, hasLength(1));
    stop();
  });
}
