// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The filter of features and of coordinate systems leaves accents aside.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_box_map/src/ui/map_search.dart';
import 'package:noted_box_map/src/ui/map_search_fold.dart';

import 'scene_support.dart';

void main() {
  testWidgets('a name is found with or without its accents', (t) async {
    const names = ['façade', 'Café Éloïse', 'facade', 'harbour', 'STRAẞE\tSud'];
    final prepared = MapPreparedLayer(
      featuresOf([for (var i = 0; i < names.length; i++) point(-40, 40)], values: Names((f) => names[f])),
    );
    final search = MapFeatureSearch();
    addTearDown(search.dispose);
    Future<List<String>> found(String query) async {
      search.show([MapSceneLayer('a', prepared)], query);
      while (search.isSearching) {
        await t.pump();
      }
      return [for (var i = 0; i < search.length; i++) names[search.at(i).$2]];
    }

    expect(await found('facade'), ['façade', 'facade']);
    expect(await found(' FAÇADE '), ['façade', 'facade']);
    expect(await found('cafe eloise'), ['Café Éloïse']);
    expect(await found('strasse sud'), ['STRAẞE\tSud']);
  });

  test('a value that needs folding is folded once, plain text never kept', () {
    final values = MapFoldedValues();
    for (var i = 0; i < 3; i++) {
      expect(values.of('Façade'), 'facade');
      expect(values.of('North Plot'), 'north plot');
    }
    expect(values.folded, 1);
  });

  test('what is kept is limited by its characters; past that a value is folded again', () {
    // "Façade" and "facade" are twelve characters.
    final values = MapFoldedValues(most: 20);
    for (var i = 0; i < 2; i++) {
      expect(values.of('Façade'), 'facade');
      expect(values.of('Éloïse'), 'eloise');
    }
    expect(values.characters, 12);
    expect(values.folded, 3);
    values.clear();
    expect(values.characters, 0);
  });

  testWidgets('what was folded for other layers is let go', (t) async {
    MapSceneLayer layer(String name) => MapSceneLayer(
      'a',
      MapPreparedLayer(featuresOf([point(-40, 40)], values: Names((_) => name))),
    );
    final search = MapFeatureSearch();
    addTearDown(search.dispose);
    final first = layer('Façade');
    search.show([first], 'fac');
    await t.pump();
    final kept = search.folded.characters;
    expect(kept, greaterThan(0));
    // Another text keeps it, other layers don't.
    search.show([first], 'faca');
    expect(search.folded.characters, kept);
    search.show([layer('Baie')], 'fac');
    expect(search.folded.characters, 0);
  });

  test('a coordinate system is found however the words are accented', () {
    final plain = searchMapCrs('wgs 84 zone 24n');
    expect(plain, isNotEmpty);
    expect(searchMapCrs('WGS 84 zöne 24n'), plain);
  });
}
