// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/encrypted_access_service.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/secure_clipboard.dart';
import 'package:noted_box_encrypted/noted_box_encrypted.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/settle_saves.dart';

// "Lock all encrypted boxes" and "Forget saved passphrases"
// are reachable from the shipped toolbar, in both layouts, built from the real
// modules (review R-6, decision 0009).
void main() {
  const ids = [EncryptedCommands.lockAll, EncryptedCommands.forget];

  Future<void> withApp(
    WidgetTester t,
    ToolbarStyle style,
    Future<void> Function(Notebook nb, EncryptedAccessService access) body, {
    bool moduleOn = true,
  }) async {
    t.view.physicalSize = const Size(2400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    late Directory dir;
    late Notebook nb;
    late EncryptedAccessService access;
    await t.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('noted_encrypted_toolbar');
      access = EncryptedAccessService(
        currentPageId: () => nb.currentId,
        binderIdOfPage: (_) => null,
        binderTitle: (_) => null,
        searchScope: () => nb.searchScope(),
        disallowedBoxTypes: (id) => nb.disallowedBoxTypesFor(id),
        setCaptureExcluded: (_) async {},
        clipboard: SecureClipboard(platform: ClipboardPlatform.linux),
        platform: TargetPlatform.windows,
        web: false,
      );
      nb = Notebook(
        PageStore(Directory('${dir.path}/pages')..createSync()),
        buildModules(encryptedAccess: access),
        saveDelay: Duration.zero,
      );
      await nb.load();
    });
    if (!moduleOn) nb.modules.setEnabled(const EncryptedCodec().typeId, false);
    final settings = AppSettings(File('${dir.path}/settings.json'))..toolbar = style;
    await t.pumpWidget(NotedApp(notebook: nb, settings: settings));
    await t.pump();
    await body(nb, access);
    await t.pumpWidget(const SizedBox());
    await settleSaves(t, nb);
    await t.runAsync(() async {
      nb.dispose();
      await deleteTestFolder(dir);
    });
  }

  for (final id in ids) {
    testWidgets('Tabs: the Insert tab shows $id', (t) async {
      await withApp(t, ToolbarStyle.tabs, (nb, access) async {
        await t.tap(find.byKey(CommandToolbar.tabKey('insert')));
        await t.pump();
        expect(find.byKey(ValueKey(id)), findsOneWidget);
      });
    });

    testWidgets('Contextual: the insert section shows $id', (t) async {
      await withApp(t, ToolbarStyle.contextual, (nb, access) async {
        expect(find.byKey(ValueKey(id)), findsOneWidget);
      });
    });

    testWidgets('with the module off, $id is gone (Tabs and Contextual)', (t) async {
      await withApp(t, ToolbarStyle.tabs, moduleOn: false, (nb, access) async {
        await t.tap(find.byKey(CommandToolbar.tabKey('insert')));
        await t.pump();
        expect(find.byKey(ValueKey(id)), findsNothing);
      });
      await withApp(t, ToolbarStyle.contextual, moduleOn: false, (nb, access) async {
        expect(find.byKey(ValueKey(id)), findsNothing);
      });
    });
  }

  // The input mode is app-wide and outlives a test, so each sets its own. On
  // touch the bar wraps and the button is on it; with a mouse it is in More.
  void inputMode({required bool touch}) {
    InputModeNotifier.instance.value = touch;
    addTearDown(() => InputModeNotifier.instance.value = false);
  }

  testWidgets('Lock all encrypted boxes tapped in the toolbar locks all', (t) async {
    inputMode(touch: true);
    await withApp(t, ToolbarStyle.contextual, (nb, access) async {
      var locks = 0;
      access.lockAll.addListener(() => locks++);
      await t.tap(find.byKey(const ValueKey(EncryptedCommands.lockAll)));
      await t.pump();
      expect(locks, 1);
    });
  });

  testWidgets('Lock all encrypted boxes chosen in the More menu locks all', (t) async {
    inputMode(touch: false);
    await withApp(t, ToolbarStyle.contextual, (nb, access) async {
      var locks = 0;
      access.lockAll.addListener(() => locks++);
      await t.tap(find.byKey(const ValueKey('toolbar-more')), kind: PointerDeviceKind.mouse);
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('menu-${EncryptedCommands.lockAll}')), kind: PointerDeviceKind.mouse);
      // Settled inside the test, so the menu is gone before the app is.
      await t.pumpAndSettle();
      expect(locks, 1);
    });
  });
}
