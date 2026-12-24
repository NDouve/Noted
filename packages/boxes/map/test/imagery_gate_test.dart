// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/noted_box_map.dart';

import 'imagery_support.dart';

bool _may({
  bool on = true,
  String? source,
  String boxId = 'box',
  bool permission = true,
  bool onScreen = true,
  bool foreground = true,
  bool offscreen = false,
  bool encrypted = false,
  ImageryUnavailable? unavailable,
}) => imageryMayFetch(
  data: mapData(on: on, source: source),
  boxId: boxId,
  permission: permission ? FakePermission() : null,
  onScreen: onScreen,
  foreground: foreground,
  offscreen: offscreen,
  inEncryptedBox: encrypted,
  unavailable: unavailable,
);

void main() {
  test('all true, imagery may fetch', () {
    expect(_may(), isTrue);
    expect(_may(source: 'usgs-imagery'), isTrue);
  });

  for (final (name, may) in <(String, bool Function())>[
    ('it is off in the data', () => _may(on: false)),
    ('the data names other imagery', () => _may(source: 'other')),
    ('the app gives no permissions', () => _may(permission: false)),
    ('this device hasn\'t allowed the box', () => _may(boxId: 'another')),
    ('the box is not on the screen', () => _may(onScreen: false)),
    ('the app is in the background', () => _may(foreground: false)),
    ('the view is offscreen', () => _may(offscreen: true)),
    ('the box is encrypted', () => _may(encrypted: true)),
    ('the build has no imagery', () => _may(unavailable: ImageryUnavailable.browser)),
  ]) {
    test('nothing is fetched when $name', () => expect(may(), isFalse));
  }

  test('the texts name the host and what it learns', () {
    for (final text in [imageryConsentText, imageryAskText]) {
      expect(text, contains('basemap.nationalmap.gov'));
      expect(text, contains('reveal the area you view'));
    }
    expect(imageryCredit, 'USGS The National Map');
  });
}
