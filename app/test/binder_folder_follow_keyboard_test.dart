// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A binder's folder renamed outside the app is followed with the open page as
// it was: the note being typed in keeps the keyboard and its caret.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/settle_saves.dart';
import 'support/shell_world.dart';
import 'support/typing.dart';

final Uint8List _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
);

// What recovery still keeps.
List<FileSystemEntity> _kept(ShellWorld w) {
  final dir = Directory('${w.dir.path}/app/recovery');
  return dir.existsSync() ? [for (final f in dir.listSync()) if (f.path.endsWith('.entry')) f] : const [];
}

String? _keyboardBox() => FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<BoxHost>()?.node.id;

void main() {
  testWidgets('the note being typed in keeps the keyboard when its binder folder is renamed outside', (t) async {
    final w = await ShellWorld.open(t, picker: ({required imagesOnly}) async => const []);
    final binder = await w.addBinderWithPage(t, 'Old', open: true);
    await w.settle(t);
    await w.addNote(t, 'n', 'NOTE');
    await w.editNote(t, 'n');
    await pumpFrames(t);
    await typeText(t, 'ab');
    await w.run(t, w.nb.flush);
    final page = w.nb.currentId!;
    final controller = w.nb.current;
    final caret = noteSelection(t);

    await t.runAsync(() => Directory(binder.path).rename('${w.dir.path}/New'));
    // What a file pasted at that moment is stored in.
    final stores = <Object?>{};
    void watch() {
      if (!w.nb.current!.readOnly && w.nb.binders.single.path.endsWith('New')) stores.add(w.nb.attachments);
    }

    w.nb.addListener(watch);
    await w.run(t, w.nb.checkFolders);
    w.nb.removeListener(watch);
    await pumpFrames(t);
    expect(stores, {same(w.nb.attachments)}, reason: 'editable before its files go to the new folder');

    expect(w.nb.currentId, page);
    expect(w.nb.current, same(controller), reason: 'the page was opened again: its undo is gone');
    expect(w.nb.binders.single.path.endsWith('New'), isTrue);
    expect(w.nb.current!.readOnly, isFalse);
    expect(w.nb.current!.editingId, 'n');
    expect(_keyboardBox(), 'n');
    expect(noteSelection(t), caret);
    await typeText(t, 'cd');
    await w.run(t, w.nb.flush);
    final saved = await t.runAsync(() => File('${w.dir.path}/New/$page.canvas').readAsString());
    expect((readPage(saved!).node('n') as BoxRecord).snapshotText, contains('abcd'));
    expect(hasConflicts(readPage(saved)), isFalse);
    await letWorkEnd(t, w.nb); // recovery lets a saved entry go in its own time
    expect(_kept(w), isEmpty);
    // A file added now goes beside the page in its new folder.
    await t.runAsync(() => w.canvas(t).insertFiles([IncomingFile('a.png', _png)]));
    await pumpFrames(t);
    expect(Directory('${w.dir.path}/New/$page.assets').listSync(), isNotEmpty);
    expect(Directory('${w.dir.path}/Old').existsSync(), isFalse);
    await w.close(t);
  });

  testWidgets('typed on after the folder was renamed, before it is followed', (t) async {
    final w = await ShellWorld.open(t, picker: ({required imagesOnly}) async => const []);
    final binder = await w.addBinderWithPage(t, 'Old', open: true);
    await w.settle(t);
    await w.addNote(t, 'n', 'NOTE');
    await w.editNote(t, 'n');
    await pumpFrames(t);
    await typeText(t, 'ab');
    await w.run(t, w.nb.flush);
    final page = w.nb.currentId!;
    final controller = w.nb.current;

    await t.runAsync(() => Directory(binder.path).rename('${w.dir.path}/New'));
    await typeText(t, 'xy');
    // Saving into the folder that isn't there any more: kept in recovery.
    for (var j = 0; j < 500 && _kept(w).isEmpty; j++) {
      await pumpFrames(t, 1);
    }
    expect(_kept(w), isNotEmpty);
    final caret = noteSelection(t);
    // As the folder check of every few seconds does, until it can be followed: not
    // while the save is still being tried.
    bool followed() => w.nb.binders.single.path.endsWith('New');
    for (var check = 0; check < 20 && !followed(); check++) {
      var done = false;
      unawaited(w.nb.checkFolders().whenComplete(() => done = true));
      for (var j = 0; j < 500 && !done; j++) {
        await pumpFrames(t, 1);
      }
    }
    await pumpFrames(t);

    expect(w.nb.currentId, page);
    expect(w.nb.current, same(controller), reason: 'the page was opened again: its undo is gone');
    expect(w.nb.binders.single.path.endsWith('New'), isTrue);
    expect(w.nb.current!.readOnly, isFalse);
    expect(w.nb.current!.editingId, 'n');
    expect(_keyboardBox(), 'n');
    expect(noteSelection(t), caret);
    await typeText(t, 'cd');
    await w.run(t, w.nb.flush);
    final saved = await t.runAsync(() => File('${w.dir.path}/New/$page.canvas').readAsString());
    expect((readPage(saved!).node('n') as BoxRecord).snapshotText, contains('abxycd'));
    expect(hasConflicts(readPage(saved)), isFalse);
    await letWorkEnd(t, w.nb); // recovery lets a saved entry go in its own time
    expect(_kept(w), isEmpty);
    expect(Directory('${w.dir.path}/Old').existsSync(), isFalse);
    await w.close(t);
  });
}
