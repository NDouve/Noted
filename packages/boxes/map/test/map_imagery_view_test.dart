// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The imagery switch, the question, the credit and what is fetched when.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_box_map/noted_box_map.dart';
import 'package:noted_box_map/src/ui/imagery_store.dart';
import 'package:noted_core/noted_core.dart';

import 'imagery_support.dart' show FakeClient, FakePermission, blockNetwork, deliver;
import 'map_ui_support.dart';

void main() {
  blockNetwork();

  late FakeClient client;
  late ImageryStore store;
  setUp(() {
    client = FakeClient();
    store = ImageryStore(open: () => client);
  });

  const on = {
    'imagery': {'on': true, 'source': 'usgs-imagery'},
  };

  Future<MapWorld> open(
    WidgetTester t, {
    ImageryPermission? permission,
    Map<String, Object?> more = const {},
    ImageryUnavailable? unavailable,
    bool focus = true,
    String? boxId,
  }) async {
    final folder = MapFolder();
    final w = MapWorld(
      t,
      seaMap(folder, more: more),
      folder: folder,
      permission: permission,
      tiles: store,
      unavailable: unavailable,
      panel: true,
    );
    await w.pump();
    if (focus) await w.enter();
    return w;
  }

  Finder theSwitch() => find.widgetWithText(SwitchListTile, 'Imagery');

  /// The button of the question the card's Show asks.
  final confirm = find.widgetWithText(FilledButton, 'Show');

  Future<void> toSettings(MapWorld w) => w.tap(find.text('Map'));

  testWidgets('it is off by default: nothing is fetched and nothing credited', (t) async {
    final permission = FakePermission(const []);
    final w = await open(t, permission: permission);
    await toSettings(w);
    expect(t.widget<SwitchListTile>(theSwitch()).value, isFalse);
    expect(client.requests, isEmpty);
    expect(find.byKey(mapCreditKey), findsNothing);
    expect(find.byKey(mapAskKey), findsNothing);
  });

  testWidgets('turning it on asks once, allows it here and credits it', (t) async {
    final permission = FakePermission(const []);
    final w = await open(t, permission: permission);
    await toSettings(w);
    await w.tap(theSwitch());
    expect(find.text(imageryConsentText), findsNWidgets(2), reason: 'under the switch, and in the question');
    expect(find.text('Turn on imagery?'), findsOneWidget);
    await w.tap(find.text('Cancel'));
    expect(w.saved.isImageryOn, isFalse);
    expect(permission.isAllowed(w.id), isFalse);
    expect(client.requests, isEmpty);

    await w.tap(theSwitch());
    await w.tap(find.text('Turn on'));
    expect(w.saved.isImageryOn, isTrue);
    expect(permission.isAllowed(w.id), isTrue);
    expect(client.requests, isNotEmpty);
    await deliver(t, client);
    expect(find.text(imageryCredit), findsOneWidget);

    w.c.undo();
    await w.settle();
    expect(w.saved.isImageryOn, isFalse);
    expect(client.open, isEmpty, reason: 'its requests are stopped');
    expect(find.byKey(mapCreditKey), findsNothing);
    w.c.redo();
    await w.settle();
    expect(find.byType(AlertDialog), findsNothing);
    await deliver(t, client);
    expect(find.text(imageryCredit), findsOneWidget);

    // Off and on again, without a question.
    await w.tap(theSwitch());
    expect(w.saved.isImageryOn, isFalse);
    await w.tap(theSwitch());
    expect(find.byType(AlertDialog), findsNothing);
    expect(w.saved.isImageryOn, isTrue);
  });

  testWidgets('on a device that hasn\'t allowed it, nothing is sent until Show', (t) async {
    final permission = FakePermission(const []);
    final w = await open(t, permission: permission, more: on, focus: false);
    expect(find.text(imageryAskText), findsOneWidget);
    expect(client.requests, isEmpty);
    expect(find.byKey(mapCreditKey), findsNothing);
    final data = w.record!.data;
    await w.tap(find.text('Show'));
    expect(find.text('Show imagery?'), findsOneWidget);
    expect(find.text(imageryConsentText), findsOneWidget);
    expect(find.text('Turn on'), findsNothing);
    await w.tap(confirm);
    expect(client.requests, isNotEmpty);
    await deliver(t, client);
    expect(find.text(imageryCredit), findsOneWidget);
    expect(find.byKey(mapAskKey), findsNothing);
    expect(identical(w.record!.data, data), isTrue, reason: 'allowing is this device\'s, not the map\'s');
  });

  for (final (size, textScale) in [
    (newMapBoxSize, 1.0),
    (const Size(300, 160), 1.0),
    (const Size(240, 140), 1.0),
    (const Size(240, 140), 2.0),
    (newMapBoxSize, 2.0),
  ]) {
    for (final focus in [false, true]) {
      testWidgets('nothing is allowed before the whole question is answered: ${size.width.round()}x'
          '${size.height.round()}, text $textScale, ${focus ? 'Focus view' : 'on the page'}', (t) async {
        final permission = FakePermission(const []);
        final folder = MapFolder();
        final w = MapWorld(
          t,
          seaMap(folder, more: on),
          size: size,
          folder: folder,
          permission: permission,
          tiles: store,
        );
        await w.pump(textScale: textScale);
        if (focus) await w.enter();
        bool sent() => permission.isAllowed(w.id) || client.requests.isNotEmpty;
        final data = w.record!.data;
        await t.tapAt(t.getCenter(find.byKey(mapAskKey)) - const Offset(100, 0));
        await w.settle();
        expect(sent(), isFalse);
        await w.tap(find.text('Show'));
        expect(find.text(imageryConsentText), findsOneWidget);
        expect(sent(), isFalse);
        await w.tap(find.text('Cancel'));
        // The question's own Show goes with it.
        await t.pumpAndSettle();
        expect(sent(), isFalse);
        expect(find.byKey(mapAskKey), findsOneWidget);
        expect(identical(w.record!.data, data), isTrue);
        await w.tap(find.text('Show'));
        await w.tap(confirm);
        expect(permission.isAllowed(w.id), isTrue);
        expect(identical(w.record!.data, data), isTrue);
      });
    }
  }

  testWidgets('in a low window with large text the question\'s text scrolls and its buttons stay', (t) async {
    final permission = FakePermission(const []);
    final folder = MapFolder();
    final w = MapWorld(t, seaMap(folder, more: on), folder: folder, permission: permission, tiles: store);
    await w.pump(window: const Size(640, 340), textScale: 2, touch: true);
    await w.enter();
    await w.tap(find.text('Show'));
    final text = find.text(imageryConsentText);
    expect(find.ancestor(of: text, matching: find.byType(Scrollable)), findsOneWidget);
    expect(find.text('Cancel').hitTestable(), findsOneWidget);
    expect(confirm.hitTestable(), findsOneWidget);
    expect(t.takeException(), isNull);
    await w.tap(find.text('Cancel'));
    expect(permission.isAllowed(w.id), isFalse);
  });

  testWidgets('a map that turned imagery off while the question was open allows nothing', (t) async {
    final permission = FakePermission(const []);
    final w = await open(t, permission: permission, more: on, focus: false);
    await w.tap(find.text('Show'));
    await w.outside((MapCommands(w.saved).setImagery(on: false) as MapChanged).data);
    await w.tap(confirm);
    expect(permission.isAllowed(w.id), isFalse);
  });

  testWidgets('without the app\'s permission object there is no imagery', (t) async {
    final w = await open(t, more: on);
    await toSettings(w);
    expect(theSwitch(), findsNothing);
    expect(find.byKey(mapAskKey), findsNothing);
    expect(client.requests, isEmpty);
    expect(w.module.imagery, isNull);
  });

  testWidgets('where it isn\'t available, the reason is said', (t) async {
    final permission = FakePermission(const []);
    final w = await open(t, permission: permission, unavailable: ImageryUnavailable.browser);
    await toSettings(w);
    expect(find.text(ImageryUnavailable.browser.message), findsOneWidget);
    expect(t.widget<SwitchListTile>(theSwitch()).onChanged, isNull);
    await w.map.toggleImagery();
    await w.settle();
    expect(w.saved.isImageryOn, isFalse);
    expect(client.requests, isEmpty);
  });

  testWidgets('imagery this version doesn\'t know is never fetched', (t) async {
    final permission = FakePermission(const []);
    await open(
      t,
      permission: permission,
      more: const {
        'imagery': {'on': true, 'source': 'other'},
      },
    );
    expect(find.text('This map uses imagery this version of Noted doesn\'t know.'), findsOneWidget);
    expect(find.text('Show'), findsNothing);
    expect(client.requests, isEmpty);
  });

  testWidgets('allowed and taken back elsewhere, the box follows', (t) async {
    final permission = FakePermission(const []);
    final w = await open(t, permission: permission, more: on, focus: false);
    permission.allow(w.id);
    await w.settle();
    expect(find.byKey(mapAskKey), findsNothing);
    await deliver(t, client);
    expect(find.text(imageryCredit), findsOneWidget);
    permission.revoke(w.id);
    await w.settle();
    expect(find.byKey(mapAskKey), findsOneWidget);
    expect(find.byKey(mapCreditKey), findsNothing);
    expect(client.open, isEmpty);
  });

  testWidgets('a box that leaves the screen stops asking', (t) async {
    final permission = FakePermission(const []);
    final w = await open(t, permission: permission, more: on, focus: false);
    permission.allow(w.id);
    await w.settle();
    expect(client.open, isNotEmpty);
    w.c.applyExternal(w.c.page.replaceNode(w.record!.withBounds(Bounds(40, 90000, 480, 360))), save: false);
    await w.settle();
    await w.settle();
    expect(client.open, isEmpty);
    expect(find.byKey(mapCreditKey), findsNothing);
  });
}
