// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A page opened mid-replace that has changes kept in recovery (run
// 2026-12-08-01, task 5): the absent file is waited for, and a newer open
// takes the screen from a replay that is still running.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/save_trouble.dart';

import 'support/trouble_world.dart';
import 'support/user_move.dart';

void main() {
  late TroubleWorld w;

  setUp(() async {
    w = TroubleWorld();
    await w.init();
  });

  tearDown(() => w.dispose());

  // A page with a change kept in recovery, and another page on screen.
  Future<(Notebook, String, String)> kept() async {
    final nb = w.make();
    final id = await w.editedPage(nb);
    w.storeFor(w.pages).failWith = accessDenied();
    await nb.flush();
    final other = await nb.createPage();
    w.storeFor(w.pages).failWith = null;
    return (nb, id, other);
  }

  test('the file is back on a retry: the kept changes replay as always, and the page opens', () async {
    final (nb, id, _) = await kept();
    final file = w.pageFile(id);
    final moved = File('${file.path}.1-aa-bb.aside');
    await userMove(file, moved.path);
    final hooks = <String>[];
    nb.syncHook = (point, path) async {
      if (point != 'open-absent-retry') return;
      hooks.add(point);
      await userMove(moved, file.path);
    };
    await nb.open(id);
    expect(hooks, ['open-absent-retry']);
    expect(nb.currentId, id);
  });

  test('with changes kept and the file gone for good, the preview says it is not there (as before)', () async {
    final (nb, id, _) = await kept();
    await userDelete(w.pageFile(id));
    await nb.open(id);
    expect(nb.trouble.kind, TroubleKind.preview);
    expect(nb.trouble.reason, "the page file isn't there");
  });

  test('a newer open installs while the replay runs: the older open installs nothing', () async {
    final (nb, id, other) = await kept();
    final started = Completer<void>();
    final release = Completer<void>();
    nb.syncHook = (point, path) async {
      if (point == 'recover-reread' && !started.isCompleted) {
        started.complete();
        await release.future;
      }
    };
    final openA = nb.open(id);
    await started.future.timeout(const Duration(seconds: 5));
    await nb.open(other);
    expect(nb.currentId, other);
    release.complete();
    await openA; // superseded
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(
      nb.currentId,
      other,
      reason: 'B stays installed, its session intact',
    );
    expect(nb.current!.readOnly, isFalse);
  });

  test(
    'a preview refresh whose read ends absent falls back to another page',
    () async {
      final (nb, id, other) = await kept();
      await userDelete(w.pageFile(id));
      await nb.open(id);
      expect(nb.trouble.reason, "the page file isn't there");
      nb.questioner = (question, title) async => true;
      await nb.discardKept(); // the kept changes go; the refresh reopens the page, whose file is absent
      expect(nb.currentId, isNotNull);
      expect(
        nb.currentId,
        other,
        reason: 'another page is shown, as for an unreadable file',
      );
    },
  );

  test('the file is replaced after the replay: the second read waits for it too', () async {
    final (nb, id, _) = await kept();
    final file = w.pageFile(id);
    final moved = File('${file.path}.1-aa-bb.aside');
    var renamed = false;
    nb.syncHook = (point, path) async {
      if (point == 'open-replayed' && !renamed) {
        renamed = true;
        await userMove(file, moved.path);
      } else if (point == 'open-absent-retry' && moved.existsSync()) {
        await userMove(moved, file.path);
      }
    };
    await nb.open(id);
    expect(renamed, isTrue);
    expect(nb.currentId, id);
    expect(nb.trouble.kind, isNot(TroubleKind.preview), reason: 'the page opened from the file that came back');
  });
}
