// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'settings_take_back.dart';

/// A change to the settings of a box on the open page that is taken back if the
/// page can't be saved.
class SettingsGrant {
  SettingsGrant(this.c, this.boxId);

  final CanvasController c;
  final String boxId;

  /// Whether its save takes long.
  bool late = false;

  /// The withdrawals made since: they hold over it.
  final List<Object? Function(Object? current)> withdrawn = [];

  /// Whether what was withdrawn since leaves nothing of it, [change].
  bool withdrawnAgain(Object? Function(Object? current) change) {
    if (withdrawn.isEmpty) return false;
    Object? then(Object? s) => withdrawn.fold(s, (s, w) => w(s));
    return settingsEqual(then(before), then(change(before)));
  }

  /// The settings before it.
  Object? before;

  /// The settings before and after it and in the page's file then, while it is made.
  ({Object? before, Object? after, Object? fileBefore})? made;

  /// The snapshot in which the page was kept without it as the page was left.
  int? keptWithout;

  /// [now], the box's settings, without it and with what was withdrawn since.
  /// [fileNow]: those in the page's file.
  Object? takenBack(Object? now, Object? fileNow) {
    final m = made;
    if (m == null) return now;
    final back = settingsTakenBack(current: now, before: m.before, after: m.after, fileBefore: m.fileBefore, fileNow: fileNow);
    return withdrawn.fold(back, (s, w) => w(s));
  }

  // The box without it, by the content it was made from.
  final Map<String, BoxRecord> _without = {};

  /// The page is about to disallow the types [off]. The box isn't decoded from
  /// then on (0166), so what it is without this is made now, for the box on the
  /// page and for each version an undo would bring back. [fileNow]: the settings
  /// in the page's file.
  void beforeDisallow(Set<String> off, Object? fileNow) {
    if (made == null) return;
    c.changeBoxRecord(boxId, (box) {
      final data = box.data;
      if (data == null || box.isSealed || !off.contains(box.typeId)) return null;
      if (c.modules.codecs.resolve(box) case LiveBox(:final codec, data: final had)) {
        final back = codec.withBoxSettings(had, takenBack(codec.boxSettings(had), fileNow));
        if (back != null) _without[data.text] = commitBox(box, codec, back);
      }
      return null;
    });
  }

  /// [box], of a type the page disallows, with the content it had without this.
  /// Null when that isn't known: [box] is sealed, or its content came from
  /// elsewhere since.
  BoxRecord? withoutIn(BoxRecord box) {
    final back = box.isSealed ? null : _without[box.data?.text];
    return back?.data == null
        ? null
        : box.withContent(
            data: back!.data!,
            dataVersion: back.dataVersion,
            snapshotText: back.snapshotText,
            newRev: newId(),
            device: c.deviceName,
            at: DateTime.now().millisecondsSinceEpoch,
          );
  }

  /// Takes it back in the box, or in what an undo brings back of it, when the
  /// page disallows its type: without decoding it. False when some version is
  /// left as it is.
  bool takeBackUnread() {
    var all = true;
    final put = c.changeBoxRecord(boxId, (box) {
      final back = c.disallowedTypes.contains(box.typeId) ? withoutIn(box) : null;
      if (back == null) all = false;
      return back;
    });
    return put && all;
  }
}
