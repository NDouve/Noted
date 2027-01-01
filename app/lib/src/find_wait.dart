// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'recovery_store.dart' show FolderReservations;

/// After a look for a renamed folder found nothing: when a folder tick looks again.
class FindWait {
  FindWait._(this.next, this.delay, this.parentTime, this.unsure, this.kept);

  /// Each look that nothing but time asked for doubles the wait.
  factory FindWait.after(
    FindWait? before,
    DateTime now,
    Duration interval,
    int parentTime, {
    String? unsure,
    FolderReservations? kept,
  }) {
    final first = (interval > Duration.zero ? interval : const Duration(seconds: 3)) * 2;
    final next = before != null && !now.isBefore(before.next) && before.parentTime == parentTime ? before.delay * 2 : first;
    final delay = next > longest ? longest : next;
    return FindWait._(now.add(delay), delay, parentTime, unsure, kept);
  }

  static const longest = Duration(minutes: 1);

  final DateTime next;
  final Duration delay;

  /// The parent folder's modified time before the look.
  final int parentTime;

  /// The first binder file there that couldn't be read.
  final String? unsure;

  /// What recovery kept, when that stood in the way.
  final FolderReservations? kept;
}
