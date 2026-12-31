// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A page under one that is missing, unreadable or only previewed is Guarded,
// and stays so until a readable file is there (0109).

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

import 'support/parent_world.dart';

void main() {
  late ParentWorld w;

  setUp(() async {
    w = ParentWorld();
    await w.start();
  });
  tearDown(() => w.stopAll());

  void expectHeld(String reason) {
    expect(w.nb.aiAccessFor(w.child).value, AiAccess.guarded, reason: reason);
    expect(w.nb.aiAccessFor(w.grandchild).value, AiAccess.guarded, reason: reason);
    final readable = w.nb.aiReadablePages(AiCodeTarget.binder(w.binderId));
    expect(readable, isNot(contains(w.child)), reason: reason);
    expect(readable, isNot(contains(w.grandchild)), reason: reason);
  }

  group('the hold ends only with the new header in use:', () {
    test('a file that can\'t be merged into the open page', () async {
      for (final back in [AiAccess.guarded, AiAccess.open]) {
        await w.put(AiAccess.open);
        await w.check();
        await w.nb.open(w.parent);
        await w.run('bad', () async {
          await w.spoil(Bad.notAPage);
          await w.check();
        });
        w.nb.mergeOpenFailsForTest = () => true;
        await w.run('back ${back.name}, not merged', () async {
          await w.put(back);
          await w.check();
        });
        expectHeld('not merged');
        await w.run('looked at', w.nb.checkFolders);
        // The Open one is the text on screen: there is nothing to merge.
        if (back == AiAccess.guarded) expectHeld('looked at');
        w.nb.mergeOpenFailsForTest = null;
        await w.run('merged', w.nb.checkFolders);
        expect(w.childOpen, back == AiAccess.open, reason: 'merged');
        await w.nb.open(w.grandchild);
      }
      expect(w.loose, isEmpty);
    });

    test('a changed file that can\'t be merged, with nothing held before', () async {
      await w.nb.open(w.parent);
      w.nb.mergeOpenFailsForTest = () => true;
      await w.run('Guarded, not merged', () async {
        await w.put(AiAccess.guarded);
        await w.check();
      });
      expectHeld('not merged');
      w.nb.mergeOpenFailsForTest = null;
      await w.run('merged', w.nb.checkFolders);
      expectHeld('merged');
      expect(w.loose, isEmpty);
    });

    // PM check 3: the second check reads the text the first has noted and not
    // applied.
    test('two checks of one file at once', () async {
      await w.run('bad', () async {
        await w.spoil(Bad.notText);
        await w.check();
      });
      await w.put(AiAccess.guarded);
      var nested = false;
      w.onPoint = (point, path) async {
        if (point != 'apply-closed' || nested) return;
        nested = true;
        await w.nb.checkFileInChainForTest(w.file.path);
        w.look('after the second check');
      };
      await w.run('checked', w.check);
      expect(nested, isTrue);
      expectHeld('checked');
      expect(w.loose, isEmpty);
    });

    // PM check 2.
    test('the binder folder is away', () async {
      final away = '${w.binder}-away';
      await w.run('bad', () async {
        await w.spoil(Bad.notText);
        await w.check();
      });
      Directory(w.binder).renameSync(away);
      await w.nb.checkFile('${w.binder}${Platform.pathSeparator}${w.parent}.canvas');
      w.look('the folder away');
      expect(w.nb.aiAccessFor(w.child).value, AiAccess.guarded);
      Directory(away).renameSync(w.binder);
      await w.run('back', w.nb.checkFolders);
      expectHeld('back');
      await w.run('Open', () async {
        await w.put(AiAccess.open);
        await w.check();
      });
      expect(w.childOpen, isTrue);
      expect(w.loose, isEmpty);
    });

    test('a binder folder that comes back with a Guarded file, the parent open', () async {
      final away = '${w.binder}-away';
      for (final stand in [Stand.edited, Stand.preview]) {
        await w.put(AiAccess.open);
        await w.check();
        await w.stand(stand);
        Directory(w.binder).renameSync(away);
        await w.nb.checkFolders();
        Directory(away).renameSync(w.binder);
        await w.put(AiAccess.guarded);
        await w.run('back', w.nb.checkFolders);
        expectHeld('${stand.name}: back');
        await w.run('left', () => w.nb.open(w.grandchild));
        expectHeld('${stand.name}: left');
      }
      expect(w.loose, isEmpty);
    });

    // The move reads the file, which the failed check did not.
    test('moved to another binder with a Guarded file no check could read', () async {
      await w.put(AiAccess.guarded);
      w.held = true;
      await w.run('bad', w.check);
      expectHeld('bad');
      await w.run('moved', () => w.nb.moveToLocation(w.parent, binderPath: w.other));
      expect(w.nb.aiAccessFor(w.child).value, AiAccess.guarded);
      w.held = false;
      await w.run('reads', w.nb.checkFolders);
      expect(w.nb.aiAccessFor(w.child).value, AiAccess.guarded);
      await w.nb.setAiAccess(w.parent, AiAccess.open);
      expect(w.nb.aiAccessFor(w.child).value, AiAccess.open);
      expect(w.loose, isEmpty);
    });
  });

  // Codex R-15: without it nothing tells a later loss of the file, and the pages
  // under it would stay Guarded for good.
  group('a page whose file went while it was open is registered again', () {
    setUp(() async {
      await w.nb.open(w.parent);
      await w.spoil(Bad.gone);
      await w.check();
      expect(w.nb.registeredPathForTest(w.parent), isNull);
    });

    for (final back in [AiAccess.open, AiAccess.guarded]) {
      test('when a check reads the file that is back (${back.name})', () async {
        await w.put(back);
        await w.check();
        expect(w.nb.registeredPathForTest(w.parent), isNotNull);
      });

      test('when it is opened again before a check (${back.name})', () async {
        await w.nb.open(w.grandchild);
        await w.put(back);
        await w.nb.open(w.parent);
        expect(w.nb.registeredPathForTest(w.parent), isNotNull);
      });
    }
  });
}
