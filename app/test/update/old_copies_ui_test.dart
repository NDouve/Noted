// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The old copies' band, dialog and Help item, and the refresh's sentence, in
// the app window.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart' show buildModules;
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/app_version.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/update/app_update.dart';
import 'package:noted/src/update/old_copies.dart';
import 'package:noted/src/update/old_copies_ui.dart';
import 'package:noted/src/update/update_run.dart';
import 'package:noted_core/noted_core.dart' show PageStore;

import 'update_ui_test.dart' show Fixture;
import 'update_world.dart';

const band = ValueKey('old-copies-band');
const move = ValueKey('old-copies-move');

Finder key(String name) => find.byKey(ValueKey(name));

Future<void> tap(WidgetTester t, String name) async {
  await t.tap(key(name));
  await t.pump();
  await t.pump(const Duration(milliseconds: 500));
}

Future<(Fixture, FakeScript)> open(WidgetTester t, {FakeScript? script, bool installed = true}) async {
  final s = script ?? FakeScript();
  final f = await Fixture.open(t, installed: installed, offered: false, script: s);
  await t.pumpAndSettle();
  return (f, s);
}

Future<void> help(WidgetTester t) async {
  await tap(t, 'menu-top-Help');
  await tap(t, 'menu-app.help.oldCopies');
  await t.pumpAndSettle();
}

bool said(String text) => find.textContaining(text).evaluate().isNotEmpty;

void main() {
  testWidgets('the band asks, Show lists copies and what opens them, and closing answers it', (t) async {
    final (f, script) = await open(t);
    expect(find.byKey(band), findsOneWidget);
    expect(find.text('There is another copy of Noted on this PC.'), findsOneWidget);
    final focus = FocusManager.instance.primaryFocus;
    expect(find.byType(Dialog), findsNothing);
    expect(focus?.context?.findAncestorWidgetOfExactType<OldCopiesBand>(), isNull);
    await tap(t, 'old-copies-show');
    for (final text in [
      oldCopy,
      'Shortcut "Noted" on the desktop',
      'In File Explorer: .canvas pages',
      'Shortcuts and page files will open this Noted. The copies under "Other copies" are removed; your own files in them stay.',
      'Use only this one',
    ]) {
      expect(find.text(text), findsAtLeastNWidgets(1), reason: text);
    }
    await tap(t, 'old-copies-close');
    expect(find.byKey(band), findsNothing);
    expect(f.shell.settings.oldCopiesAsked, isTrue);
    expect(script.modes, ['-List']);
    await f.close(t);
  });

  testWidgets('Not now answers the band', (t) async {
    final (f, _) = await open(t);
    await tap(t, 'old-copies-not-now');
    expect(find.byKey(band), findsNothing);
    expect(f.shell.settings.oldCopiesAsked, isTrue);
    await f.close(t);
  });

  testWidgets('no band when nothing is found, the list fails or an update is under way', (t) async {
    for (final list in [oldList(empty: true), null]) {
      final (f, _) = await open(t, script: FakeScript()..list = list);
      expect(find.byKey(band), findsNothing);
      await f.close(t);
    }
    final (f, _) = await open(t);
    await f.update.checkNow();
    f.feed.hold = Completer<void>();
    unawaited(f.update.update());
    await f.until(t, () => f.update.working);
    await t.pump();
    expect(find.byKey(band), findsNothing);
    f.feed.hold!.complete();
    await f.until(t, () => f.update.state == UpdateState.restarting);
    f.update.exitStarted();
    await f.close(t);
  });

  testWidgets('no band with the first-start offer or a failed load', (t) async {
    final dir = Directory.systemTemp.createTempSync('noted_old_band');
    addTearDown(() => dir.deleteSync(recursive: true));
    final system = FakeSystem(dir.path);
    Directory(system.programDirectory!).createSync(recursive: true);
    File(joinPath(system.programDirectory!, '.setup-complete')).writeAsStringSync('');
    // A file where the page folder should be: the load fails.
    File(joinPath(dir.path, 'no-folder')).writeAsStringSync('');
    Future<void> shows({required bool newProfile, required bool loadFails, required Matcher band_}) async {
      final settings = AppSettings(
        File(joinPath(dir.path, 's$newProfile$loadFails.json')),
        profileMarker: newProfile ? File(joinPath(dir.path, 'binders.json')) : null,
      );
      final update = AppUpdate(
        document: FakeDocument(),
        settings: settings,
        system: system,
        feed: FakeFeed(),
        close: () async {},
        version: () async => const AppVersion('0.1.0', '1'),
        oldCopiesScript: FakeScript(),
      );
      late Notebook nb;
      await t.runAsync(() async {
        final pages = Directory(joinPath(dir.path, loadFails ? 'no-folder' : 'pages$newProfile'));
        nb = Notebook(PageStore(pages), buildModules());
        await nb.loadChecked();
        await update.oldCopies.look();
      });
      expect(nb.loadError != null, loadFails);
      expect(settings.gettingStartedOfferPending, newProfile);
      await t.pumpWidget(MaterialApp(home: Scaffold(body: OldCopiesBand(notebook: nb, update: update))));
      expect(find.byKey(band), band_);
      await t.pumpWidget(const SizedBox());
      update.dispose();
      await t.runAsync(() async => nb.dispose());
    }

    await shows(newProfile: false, loadFails: false, band_: findsOneWidget);
    await shows(newProfile: true, loadFails: false, band_: findsNothing);
    await shows(newProfile: false, loadFails: true, band_: findsNothing);
  });

  testWidgets('a move makes the button busy, goes on when the dialog is closed, and is shown next time', (t) async {
    final (f, script) = await open(t);
    final hold = script.holds['-Move'] = Completer<void>();
    await tap(t, 'old-copies-show');
    await tap(t, 'old-copies-move');
    expect(find.text('Working…'), findsOneWidget);
    expect(t.widget<FilledButton>(find.byKey(move)).onPressed, isNull);
    await tap(t, 'old-copies-close');
    expect(find.byType(Dialog), findsNothing);
    hold.complete();
    await t.pump();
    await help(t);
    expect(find.text('Removed'), findsOneWidget);
    expect(find.text('Now opens this Noted'), findsOneWidget);
    expect(script.modes, ['-List', '-Move']);
    await tap(t, 'old-copies-close');
    await f.close(t);
  });

  testWidgets('what was left is named, each reason in its own words', (t) async {
    final words = {
      'open': 'Left because it is open. Close it and try again.',
      'link': 'Left because it has a link in it.',
      'files': 'The old copy is removed. Your files in this folder stay.',
      'readonly': 'Read-only files in it stay.',
      'opened': 'Left because something still opens it.',
      'failed': "Noted couldn't change it.",
    };
    final script = FakeScript()
      ..move = oldMove(
        left: [
          for (final why in words.keys) {'path': '$oldCopy.$why', 'why': why},
        ],
      );
    final (f, _) = await open(t, script: script);
    await tap(t, 'old-copies-show');
    await tap(t, 'old-copies-move');
    for (final MapEntry(:key, :value) in words.entries) {
      expect(find.text('$oldCopy.$key'), findsOneWidget);
      expect(find.text(value), findsOneWidget);
    }
    expect(find.byKey(move), findsNothing);
    await tap(t, 'old-copies-close');
    await f.close(t);
  });

  testWidgets('a changed list is shown again and said, and busy and failed have one sentence each', (t) async {
    final (f, script) = await open(t);
    await tap(t, 'old-copies-show');
    for (final (result, sentence) in [
      ('changed', 'The list had changed, so nothing was done. This is the list as it is now.'),
      ('busy', 'A Noted setup or uninstall is running, so nothing was changed. Try again later.'),
      ('failed', "Noted couldn't do this. Nothing was changed."),
    ]) {
      script.move = oldMove(result: result);
      await tap(t, 'old-copies-move');
      expect(find.text(sentence), findsOneWidget);
      expect(find.text('Use only this one'), findsOneWidget);
    }
    script.move = null;
    await tap(t, 'old-copies-move');
    // The list may be out of date by now, and the script may still run.
    expect(
      find.text("Noted didn't hear whether this finished. Open this again from the Help menu in a few minutes."),
      findsOneWidget,
    );
    expect(find.byKey(move), findsNothing);
    expect(find.text(oldCopy), findsNothing);
    await tap(t, 'old-copies-close');
    await f.close(t);
  });

  testWidgets('a changed list that then cannot be read is not said to be shown', (t) async {
    final (f, script) = await open(t);
    await tap(t, 'old-copies-show');
    script
      ..move = oldMove(result: 'changed')
      ..list = null;
    await tap(t, 'old-copies-move');
    expect(said('This is the list as it is now'), isFalse);
    expect(find.text("The list had changed, so nothing was done, and Noted couldn't look again."), findsOneWidget);
    await tap(t, 'old-copies-close');
    await f.close(t);
  });

  testWidgets('with only a shortcut elsewhere, no copy is said to be there or removed', (t) async {
    final (f, _) = await open(t, script: FakeScript()..list = {...oldList(), 'copies': <Object?>[]});
    expect(find.text('Something on this PC opens another copy of Noted.'), findsOneWidget);
    await tap(t, 'old-copies-show');
    expect(find.text('Shortcuts and page files will open this Noted. No copy is removed.'), findsOneWidget);
    await tap(t, 'old-copies-close');
    await f.close(t);
  });

  testWidgets('an update waits for a move: the click says why', (t) async {
    final (f, script) = await open(t);
    await f.update.checkNow();
    final hold = script.holds['-Move'] = Completer<void>();
    unawaited(f.update.oldCopies.move());
    await t.pump();
    unawaited(f.update.update());
    await t.pump();
    expect(f.update.state, UpdateState.failed);
    expect(f.update.message, 'Not updated: old copies of Noted are still being removed.');
    hold.complete();
    await t.pumpAndSettle();
    await f.close(t);
  });

  testWidgets('Help lists again, and says when there is none or it could not look', (t) async {
    final script = FakeScript()..list = oldList(empty: true);
    final (f, _) = await open(t, script: script);
    f.shell.settings.oldCopiesAsked = true;
    await help(t);
    expect(find.text('No other copy was found.'), findsOneWidget);
    expect(find.byKey(move), findsNothing);
    await tap(t, 'old-copies-close');
    script.list = null;
    await help(t);
    expect(find.text("Noted couldn't look for other copies."), findsOneWidget);
    expect(script.modes, ['-List', '-List', '-List']);
    await tap(t, 'old-copies-close');
    await f.close(t);
  });

  testWidgets('a copy that is not installed has no Help item and asks nothing', (t) async {
    final (f, script) = await open(t, installed: false);
    await tap(t, 'menu-top-Help');
    expect(key('menu-app.help.oldCopies'), findsNothing);
    expect(find.byKey(band), findsNothing);
    expect(script.calls, isEmpty);
    await f.close(t);
  });

  testWidgets('a failed refresh says its sentence, which stays until closed', (t) async {
    final (f, script) = await open(t, script: FakeScript()..list = oldList(empty: true));
    script.server = {'result': 'failed'};
    await f.update.oldCopies.refresh();
    await t.pumpAndSettle();
    for (var i = 0; i < 20; i++) {
      await t.pump(const Duration(seconds: 1));
    }
    expect(find.text(serverNotUpdated), findsOneWidget);
    await t.tap(find.descendant(of: find.byType(SnackBar), matching: find.byIcon(Icons.close)));
    await t.pumpAndSettle();
    expect(said(serverNotUpdated), isFalse);
    await f.close(t);
  });
}
