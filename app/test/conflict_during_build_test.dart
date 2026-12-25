// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A box can commit over a replacement while a frame builds. The notebook then
// learns of a new conflict during the build, and a widget above that listens
// to it can only be rebuilt after the frame.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/busy_retry.dart';
import 'support/notebook_folder.dart';

void main() {
  testWidgets('a conflict that arises during a build is shown by a listener above, after the frame', (t) async {
    late Directory dir;
    late Directory recDir;
    late Notebook nb;
    await t.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('noted_conflict_build');
      recDir = Directory('${dir.path}-rec');
      nb = Notebook(
        PageStore(dir),
        buildModules(),
        saveDelay: const Duration(hours: 1), // saves happen on flush()
        recoveryDirectory: recDir,
      );
      await nb.load();
    });
    final id = nb.currentId!;
    final c = nb.current!;
    final box = c.createBoxAt(const Bounds(10, 10, 0, 0));
    final conflicted = c.page.replaceNode(
      (c.page.node(box.id)! as BoxRecord).withConflict(BoxConflict.other(node: box.toRaw(), at: 1)),
    );

    VoidCallback? inBuild;
    late StateSetter rebuild;
    await t.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ListenableBuilder(
          listenable: nb,
          builder: (_, _) => Column(
            children: [
              Text('conflict: ${nb.hasConflict(id)}'),
              StatefulBuilder(
                builder: (_, setState) {
                  rebuild = setState;
                  final run = inBuild;
                  inBuild = null;
                  run?.call();
                  return const SizedBox();
                },
              ),
            ],
          ),
        ),
      ),
    );
    expect(find.text('conflict: false'), findsOneWidget);
    rebuild(() {
      inBuild = () {
        expect(SchedulerBinding.instance.schedulerPhase, SchedulerPhase.persistentCallbacks);
        c.commitMerged(conflicted);
        expect(nb.hasConflict(id), isTrue);
      };
    });
    await t.pump();
    expect(t.takeException(), isNull);
    await t.pump();
    expect(find.text('conflict: true'), findsOneWidget);
    expect(t.takeException(), isNull);

    await t.pumpWidget(const SizedBox());
    await t.runAsync(() async {
      await nb.flush();
      nb.dispose();
      await deleteTestFolder(dir);
      if (recDir.existsSync()) await busyRetry(() => recDir.delete(recursive: true));
    });
  });
}
