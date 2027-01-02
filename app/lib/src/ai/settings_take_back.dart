// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// [current], a box's settings now, without the change from [before] to
/// [after]: what that change set goes back, and the rest stays as it is. What
/// another device did meanwhile stays too, the same change included; it shows
/// in the settings the page file held at the change ([fileBefore]) and holds
/// now ([fileNow]). Null: no settings.
Object? settingsTakenBack({
  required Object? current,
  required Object? before,
  required Object? after,
  required Object? fileBefore,
  required Object? fileNow,
}) {
  final out = _back(current, before, after, fileBefore, fileNow);
  // Only the version is left of an object the change made.
  if (before == null && out is Map && out.keys.every((k) => k == 'v')) return null;
  return out;
}

// One value of the settings, where null is a missing one.
Object? _back(Object? now, Object? before, Object? after, Object? fileBefore, Object? fileNow) {
  if (_equal(before, after)) return now;
  if ((before == null || before is Map) && after is Map && now is Map) {
    final out = <String, Object?>{for (final e in now.entries) '${e.key}': e.value};
    Object? of(Object? map, Object? key) => map is Map ? map[key] : null;
    for (final k in {if (before is Map) ...before.keys, ...after.keys}) {
      // The version of an object that stays is no change of its own.
      if (k == 'v') continue;
      final v = _back(now[k], of(before, k), after[k], of(fileBefore, k), of(fileNow, k));
      if (v == null) {
        out.remove('$k');
      } else {
        out['$k'] = v;
      }
    }
    return before == null && out.isEmpty ? null : out;
  }
  if ((before == null || before is List) && after is List && now is List) {
    final had = before is List ? before : const <Object?>[];
    bool within(Object? list, Object? x) => list is List && list.any((y) => _equal(x, y));
    final out = [
      for (final x in now)
        if (within(had, x) || !within(after, x) || (within(fileNow, x) && !within(fileBefore, x))) x,
      for (final x in had)
        if (!within(after, x) && !within(now, x)) x,
    ];
    return before == null && out.isEmpty ? null : out;
  }
  if (!_equal(now, after)) return now;
  final elsewhere = !_equal(fileNow, fileBefore) && _equal(fileNow, after);
  return elsewhere ? now : before;
}

/// Whether [a] and [b] are the same settings, whatever the order of an object's keys.
bool settingsEqual(Object? a, Object? b) => _equal(a, b);

// Equal JSON values.
bool _equal(Object? a, Object? b) {
  if (a is Map && b is Map) {
    return a.length == b.length && a.keys.every((k) => b.containsKey(k) && _equal(a[k], b[k]));
  }
  if (a is List && b is List) {
    return a.length == b.length && Iterable<int>.generate(a.length).every((i) => _equal(a[i], b[i]));
  }
  return a == b;
}
