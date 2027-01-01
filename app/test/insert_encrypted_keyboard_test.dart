// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// What is typed in an unlocked encrypted box shows nowhere outside it, so an
// insert that waited never takes the keyboard from it; one that didn't does.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/encrypted_access_service.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/secure_clipboard.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/typing.dart';

final Uint8List _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
);

String? _keyboardBox() => FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<BoxHost>()?.node.id;

// The window on an empty page, then a new encrypted box being typed in.
Future<void> _withEncrypted(
  WidgetTester t,
  Future<void> Function(Notebook nb, PageCanvasState canvas, String id) body, {
  Future<void> Function()? whileItIsMade,
}) async {
  t.view.physicalSize = const Size(1280, 800);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  late Directory dir;
  late Notebook nb;
  late EncryptedAccessService access;
  late AppSettings settings;
  await t.runAsync(() async {
    dir = await Directory.systemTemp.createTemp('noted_insert_encrypted');
    access = EncryptedAccessService(
      currentPageId: () => nb.currentId,
      binderIdOfPage: (_) => null,
      binderTitle: (_) => null,
      searchScope: () => nb.searchScope(),
      disallowedBoxTypes: (id) => nb.disallowedBoxTypesFor(id),
      setCaptureExcluded: (_) async {},
      clipboard: SecureClipboard(platform: ClipboardPlatform.linux),
      platform: TargetPlatform.linux,
      web: false,
    );
    nb = Notebook(
      PageStore(Directory('${dir.path}/pages')..createSync()),
      buildModules(encryptedAccess: access),
      saveDelay: Duration.zero,
    );
    await nb.load();
    await nb.rename(nb.currentId!, 'Alpha');
    settings = AppSettings(File('${dir.path}/settings.json'))..toolbar = ToolbarStyle.tabs;
  });
  // The window gives the encrypted box's dialogs their place.
  appEncryptedAccess = access;
  addTearDown(() => appEncryptedAccess = null);
  await t.pumpWidget(NotedApp(notebook: nb, settings: settings));
  await pumpFrames(t);
  final canvas = t.state<PageCanvasState>(find.byType(PageCanvas));
  unawaited(canvas.commands.invoke('noted.encrypted.insert'));
  final first = find.byKey(const ValueKey('enc-passphrase'));
  for (var i = 0; i < 40 && first.evaluate().isEmpty; i++) {
    await pumpFrames(t, 2);
  }
  await t.enterText(first, 'correct horse battery');
  await t.enterText(find.byKey(const ValueKey('enc-passphrase-confirm')), 'correct horse battery');
  await t.tap(find.byKey(const ValueKey('enc-ok')));
  await t.pump();
  await whileItIsMade?.call();
  // Deriving its key takes seconds on a busy machine.
  for (var i = 0; i < 600 && nb.current!.page.nodes.isEmpty; i++) {
    await pumpFrames(t, 2);
  }
  await pumpFrames(t);
  await body(nb, canvas, nb.current!.page.nodes.single.id);
  await t.pumpWidget(const SizedBox());
  // Its auto-lock timer ends with it, after the editor's last word.
  access.dispose();
  await settleNotebooks(tester: t, under: dir);
  await t.runAsync(() async {
    nb.dispose();
    await deleteTestFolder(dir);
  });
}

void main() {
  testWidgets('typing in it while a paste waits keeps the keyboard', (t) async {
    await _withEncrypted(t, (nb, canvas, id) async {
      expect(_keyboardBox(), id);
      await typeText(t, 'ab');
      final target = canvas.captureImportTarget(null)!;
      await typeText(t, 'cd');
      await t.runAsync(
        () => canvas.insertImportInto(target, [IncomingFile('a.png', _png)], module: 'noted.image'),
      );
      await pumpFrames(t);
      expect(nb.current!.page.nodes, hasLength(2));
      expect(_keyboardBox(), id, reason: 'taken from the encrypted box mid typing');
    });
  });

  testWidgets('an insert that does not wait still takes the keyboard from it', (t) async {
    await _withEncrypted(t, (nb, canvas, id) async {
      await typeText(t, 'ab');
      unawaited(canvas.commands.invoke('noted.code.insert'));
      await pumpFrames(t);
      final made = nb.current!.page.nodes.map((n) => n.id).singleWhere((n) => n != id);
      expect(_keyboardBox(), made);
    });
  });

  testWidgets('the title typed in while the box is made keeps the keyboard', (t) async {
    final title = find.byKey(const ValueKey('page-title-field'));
    var made = true;
    await _withEncrypted(
      t,
      (nb, canvas, id) async {
        expect(made, isFalse, reason: 'the title was typed in before the box was there');
        await typeText(t, 'w');
        expect(nb.current!.page.meta.title, 'Alpha', reason: 'a half typed title was committed');
        expect(_keyboardBox(), isNull);
      },
      whileItIsMade: () async {
        await t.tap(title);
        await t.pump();
        await typeText(t, 'Gro');
        made = t.widget<PageCanvas>(find.byType(PageCanvas)).controller.page.nodes.isNotEmpty;
      },
    );
  });
}
