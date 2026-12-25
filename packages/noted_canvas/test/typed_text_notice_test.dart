// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A notice that may hold the only copy of a typed text stays until the user is
// done with it, and copies all of the text.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';

void main() {
  final notice = find.byKey(const ValueKey('typed-text-notice'));

  Future<ScaffoldMessengerState> show(WidgetTester t, String text, {double scale = 1}) async {
    t.view.physicalSize = const Size(390, 844);
    t.view.devicePixelRatio = 1;
    t.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(t.view.reset);
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await t.pumpWidget(MaterialApp(theme: notedThemeData(Brightness.light), builder: (_, child) => NotedMessenger(child: child!), home: const Scaffold()));
    final messenger = t.state<ScaffoldMessengerState>(find.byType(NotedMessenger));
    showTypedTextNotice(messenger, message: 'Not saved.', text: text);
    await t.pumpAndSettle();
    return messenger;
  }

  List<String> clipboard(WidgetTester t, {bool fails = false}) {
    final copied = <String>[];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method != 'Clipboard.setData') return null;
      if (fails) throw PlatformException(code: 'busy');
      copied.add((call.arguments as Map)['text'] as String);
      return null;
    });
    return copied;
  }

  testWidgets('it stays, and its close button closes it', (t) async {
    await show(t, 'typed');
    await t.pump(const Duration(hours: 1));
    await t.pumpAndSettle();
    expect(notice, findsOneWidget);
    await t.tap(find.byIcon(Icons.close));
    await t.pumpAndSettle();
    expect(notice, findsNothing);
  });

  testWidgets('another notice that takes its place: it comes back after that one', (t) async {
    final messenger = await show(t, 'typed');
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(const SnackBar(content: Text('Other')));
    await t.pumpAndSettle();
    expect((find.text('Other').evaluate().length, notice.evaluate().length), (1, 0));
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    expect((find.text('Other').evaluate().length, notice.evaluate().length), (0, 1));
    messenger.clearSnackBars();
    await t.pumpAndSettle();
    expect(notice, findsOneWidget);
  });

  testWidgets('two notices make way at once for a bar that hides nothing, and come back after it', (t) async {
    final messenger = await show(t, 'one');
    showTypedTextNotice(messenger, message: 'Not saved.', text: 'two');
    messenger.showSnackBar(const SnackBar(content: Text('Error')));
    messenger.showSnackBar(const SnackBar(content: Text('Next')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect((find.text('Error').evaluate().length, notice.evaluate().length), (1, 0));
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    expect((find.text('Next').evaluate().length, notice.evaluate().length), (1, 0));
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    for (final text in ['one', 'two']) {
      expect(find.text(text), findsOneWidget);
      await t.tap(find.byIcon(Icons.close));
      await t.pumpAndSettle();
    }
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('a clear drops the bars that wait, never a notice', (t) async {
    final messenger = await show(t, 'one');
    showTypedTextNotice(messenger, message: 'Not saved.', text: 'two');
    messenger.showSnackBar(const SnackBar(content: Text('Ordinary')));
    messenger.showSnackBar(const SnackBar(content: Text('Waiting')));
    await t.pumpAndSettle();
    messenger.clearSnackBars();
    messenger.showSnackBar(const SnackBar(content: Text('Deleted')));
    await t.pumpAndSettle();
    expect(find.text('Deleted'), findsOneWidget);
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    for (final text in ['one', 'two']) {
      expect(find.text(text), findsOneWidget);
      await t.tap(find.byIcon(Icons.close));
      await t.pumpAndSettle();
    }
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('closed just before another bar shows: it does not come back', (t) async {
    final messenger = await show(t, 'typed');
    await t.tap(find.byIcon(Icons.close));
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(const SnackBar(content: Text('Other')));
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('a long text is shortened on screen, also at a large size, and copied whole', (t) async {
    final copied = clipboard(t);
    final long = 'A typed line. 👩‍👩‍👧\n' * 100;
    await show(t, long, scale: 2);
    expect(t.widget<Text>(find.byKey(const ValueKey('typed-text-shown'))).data!.length, lessThan(1700));
    expect(t.getRect(notice).height, lessThan(500));
    expect(t.takeException(), isNull);
    await t.tap(find.text('Copy'));
    await t.pumpAndSettle();
    expect(copied, [long]);
    expect(notice, findsNothing);
  });

  testWidgets('a copy that fails leaves it there', (t) async {
    clipboard(t, fails: true);
    await show(t, 'typed');
    await t.tap(find.text('Copy'));
    await t.pumpAndSettle();
    expect(notice, findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('no text: no Copy', (t) async {
    await show(t, '');
    expect((notice.evaluate().length, find.text('Copy').evaluate().length), (1, 0));
  });
}
