// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// How the update's button and sentence look: with the bundled font, so that
// text takes the room it takes in the app.
import 'dart:async';
import 'dart:io';
import 'dart:ui' show Tristate;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/update/app_update.dart';

import 'update_ui_test.dart' show Fixture, button;

void main() {
  setUpAll(() async {
    final inter = FontLoader('Inter');
    for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      inter.addFont(File('assets/fonts/Inter/Inter-$w.ttf').readAsBytes().then(ByteData.sublistView));
    }
    await inter.load();
  });

  void onWindows(String name, Future<void> Function(WidgetTester) body) => testWidgets(name, (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await body(t);
    } finally {
      debugDefaultTargetPlatformOverride = null;
      t.platformDispatcher.clearTextScaleFactorTestValue();
    }
  });

  Finder inButton(Finder f) => find.descendant(of: find.byKey(button), matching: f);

  Finder drawn(String words) => inButton(find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText() == words));

  /// Whether [words] are on the button in full.
  bool whole(WidgetTester t, String words) {
    final p = t.renderObject<RenderParagraph>(drawn(words));
    return !p.didExceedMaxLines && p.size.width + 0.5 >= p.getMaxIntrinsicWidth(double.infinity);
  }

  onWindows('a narrow bar at 200% text never cuts the button: the percent alone, the full words as its label', (
    t,
  ) async {
    t.platformDispatcher.textScaleFactorTestValue = 2;
    final semantics = t.ensureSemantics();
    final f = await Fixture.open(t, size: const Size(640, 900));
    expect(whole(t, 'Update'), isTrue);
    f.feed.hold = Completer<void>();
    unawaited(f.update.update());
    await f.until(t, () => find.text('40%').evaluate().isNotEmpty);
    expect(whole(t, '40%'), isTrue);
    expect(inButton(find.byTooltip('Downloading 40%')), findsOneWidget);
    expect(find.bySemanticsLabel('Downloading 40%'), findsOneWidget);
    f.feed.hold!.complete();
    await f.until(t, () => f.update.state == UpdateState.restarting);
    await t.pump();
    expect(inButton(find.byIcon(Icons.restart_alt_rounded)), findsOneWidget);
    expect(inButton(find.byTooltip('Restarting')), findsOneWidget);
    expect(find.bySemanticsLabel('Restarting'), findsOneWidget);
    expect(t.takeException(), isNull);
    f.update.exitStarted();
    semantics.dispose();
    await f.close(t);
  });

  onWindows('with room, the words are whole, and read in the secondary colour while it works', (t) async {
    for (final scale in [1.0, 2.0]) {
      t.platformDispatcher.textScaleFactorTestValue = scale;
      final f = await Fixture.open(t);
      f.feed.hold = Completer<void>();
      unawaited(f.update.update());
      await f.until(t, () => find.text('Downloading 40%').evaluate().isNotEmpty);
      // The button's style fades to the disabled one.
      await t.pumpAndSettle();
      expect(whole(t, 'Downloading 40%'), isTrue);
      Color? colour(String words) => t.renderObject<RenderParagraph>(drawn(words)).text.style?.color;
      final muted = Theme.of(t.element(find.byKey(button))).colorScheme.onSurfaceVariant;
      expect(colour('Downloading 40%'), muted);
      expect(t.widget<TextButton>(find.byKey(button)).onPressed, isNull);
      f.feed.hold!.complete();
      await f.until(t, () => f.update.state == UpdateState.restarting);
      await t.pumpAndSettle();
      expect(colour('Restarting'), muted);
      f.update.exitStarted();
      await f.close(t);
    }
  });

  onWindows('a failure stays until it is closed, or the next click', (t) async {
    final f = await Fixture.open(t);
    const sentence = "Not updated: some of your changes aren't saved yet.";
    Future<void> fail() async {
      f.document.saved = false;
      await t.tap(find.byKey(button));
      await f.until(t, () => f.update.state == UpdateState.failed);
      await t.pumpAndSettle();
    }

    await fail();
    for (var i = 0; i < 60; i++) {
      await t.pump(const Duration(seconds: 1));
    }
    expect(find.text(sentence), findsOneWidget);
    await t.tap(find.descendant(of: find.byType(SnackBar), matching: find.byIcon(Icons.close)));
    await t.pumpAndSettle();
    expect(find.text(sentence), findsNothing);
    await fail();
    f.document.saved = true;
    f.feed.hold = Completer<void>();
    await t.tap(find.byKey(button));
    await t.pumpAndSettle();
    expect(find.text(sentence), findsNothing);
    f.feed.hold!.complete();
    await f.until(t, () => f.update.state == UpdateState.restarting);
    f.update.exitStarted();
    await f.close(t);
  });

  onWindows('Settings has its own section, a checked row and a caption in line with the other labels', (t) async {
    final f = await Fixture.open(t);
    const caption = 'Asks GitHub for the newest version. Sends no notes, names or ids.';
    Future<void> openMenu() async {
      await t.tap(find.byKey(const ValueKey('settings-menu')));
      await t.pumpAndSettle();
    }

    final semantics = t.ensureSemantics();
    final row = find.byKey(const ValueKey('settings-check-updates'));
    Finder check() => find.descendant(of: row, matching: find.byIcon(Icons.check_rounded));
    await openMenu();
    expect(find.text('Updates'), findsOneWidget);
    expect(find.byType(Switch), findsNothing);
    expect(check(), findsOneWidget);
    final label = t.getTopLeft(find.text('Check automatically')).dx;
    expect(label, t.getTopLeft(find.text('Radial context menu')).dx);
    expect(t.getTopLeft(find.text(caption)).dx, label);
    expect(t.getRect(find.text(caption)).top, greaterThanOrEqualTo(t.getRect(row).bottom));
    expect(t.getSemantics(row).flagsCollection.isToggled, Tristate.isTrue);
    await t.tap(row);
    await t.pumpAndSettle();
    expect(f.shell.settings.checkForUpdates, isFalse);
    await openMenu();
    expect(check(), findsNothing);
    semantics.dispose();
    await f.close(t);
  });

  for (final on in [true, false]) {
    onWindows('a switch that cannot be saved ${on ? 'off' : 'on'} says so, and the row shows what is kept', (t) async {
      final f = await Fixture.open(t, offered: false);
      if (!on) f.shell.settings.checkForUpdates = false;
      final row = find.byKey(const ValueKey('settings-check-updates'));
      final check = find.descendant(of: row, matching: find.byIcon(Icons.check_rounded));
      Future<void> openMenu() async {
        await t.tap(find.byKey(const ValueKey('settings-menu')));
        await t.pumpAndSettle();
      }

      final blocker = Directory('${f.shell.dir.path}/settings.json.tmp')..createSync();
      await openMenu();
      await t.tap(row);
      await t.pumpAndSettle();
      expect(
        find.text("Noted couldn't save this, so it ${on ? 'still checks' : "still doesn't check"} automatically. Try again."),
        findsOneWidget,
      );
      // The notice lies over the gear until it goes.
      ScaffoldMessenger.of(t.element(find.byType(SnackBar))).hideCurrentSnackBar();
      await t.pumpAndSettle();
      await openMenu();
      expect(check, on ? findsOneWidget : findsNothing);
      blocker.deleteSync();
      await t.tap(row);
      await t.pumpAndSettle();
      await openMenu();
      expect(check, on ? findsNothing : findsOneWidget);
      await f.close(t);
    });
  }

  onWindows('the report dialog spaces its buttons evenly when they stack', (t) async {
    t.platformDispatcher.textScaleFactorTestValue = 2;
    final f = await Fixture.open(t, offered: false, size: const Size(640, 900));
    Future<void> tap(String key) async {
      await t.tap(find.byKey(ValueKey(key)));
      await t.pumpAndSettle();
    }

    await tap('menu-top-Help');
    await t.tap(find.byKey(const ValueKey('menu-app.help.reportProblem')));
    await f.until(t, () => find.byKey(const ValueKey('problem-report-copy')).evaluate().isNotEmpty);
    await t.pumpAndSettle();
    final boxes = [
      for (final name in ['close', 'issue', 'save', 'copy']) t.getRect(find.byKey(ValueKey('problem-report-$name'))),
    ];
    final gaps = [for (var i = 1; i < boxes.length; i++) boxes[i].top - boxes[i - 1].bottom];
    expect(gaps.first, greaterThan(0));
    expect(gaps, everyElement(closeTo(gaps.first, 0.5)));
    await tap('problem-report-close');
    await f.close(t);
  });
}
