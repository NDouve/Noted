// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:collection';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart' show addTearDown;
import 'package:noted_core/src/storage/dataless.dart' show debugDatalessPaths;

/// Makes the next look at `binders.json` take [time] with nothing else running,
/// as a comparison of many files does.
void slowNextCompare(Duration time) {
  addTearDown(() => debugDatalessPaths = null);
  debugDatalessPaths = _Slow(time);
}

class _Slow extends SetBase<String> {
  _Slow(this._time);

  final Duration _time;
  bool _done = false;

  @override
  bool contains(Object? element) {
    if (!_done && '$element'.endsWith('binders.json')) {
      _done = true;
      sleep(_time);
    }
    return false;
  }

  @override
  bool add(String value) => false;
  @override
  bool remove(Object? value) => false;
  @override
  String? lookup(Object? element) => null;
  @override
  Iterator<String> get iterator => const <String>[].iterator;
  @override
  int get length => 0;
  @override
  Set<String> toSet() => {};
}
