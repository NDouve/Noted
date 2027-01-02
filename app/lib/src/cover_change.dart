// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core.dart';

/// Why a binder folder is held: seen to hold something other than this
/// binder's file. While held nothing in the folder is written or deleted, and
/// the open page's unsaved edits are kept in recovery (held edits).
enum BinderHold {
  /// Another binder's file, with another id than the one recorded.
  otherBinder,

  /// A binder file that can't be read.
  damaged,

  /// No binder file (and no aside of one being replaced).
  missing,
}

/// A change to a binder's settings that is queued to be written (AI access, a
/// box type or attachment storage). Until it lands the screen shows it; the
/// AI-facing view never loosens because of it.
final class BinderSetting {
  BinderSetting(this.delta, this.what);

  /// Replaced only to rebase [BinderField.base] when an earlier change was
  /// refused.
  BinderDelta delta;

  /// What it changes, for a notice.
  final String what;
}

/// The three text fields of a binder cover.
typedef CoverText = ({String title, String description, String owner});

/// What an open cover has typed and not sent, with the values its fields were
/// last brought in line with (`applied`) and the id of the binder it showed.
typedef CoverTyping = ({CoverText text, CoverText applied, String? shownId});

/// A cover change that is not in the binder file yet (D1, D3). It lives in the
/// notebook, outside the binder section, so it survives damage, unavailability,
/// another binder's file and reopening.
final class CoverChange {
  CoverChange(this.delta, this.fields, this.shownId);

  final BinderDelta delta;

  /// The text of each field it sets: `title`, `description`, `owner`, `color`.
  final Map<String, String> fields;

  /// The id of the binder the cover showed when this was typed.
  final String? shownId;

  /// A try at writing it was refused or couldn't be made: the cover says "Not
  /// saved yet" and offers Discard.
  bool stuck = false;

  /// How many removals of the binder have its loss confirmed and may still be
  /// declined at the open page: it is not written, nor any change after it.
  int discarding = 0;

  /// It was published and couldn't be confirmed: it is not pending any more, and
  /// is never written again.
  bool unsure = false;

  /// The binder it is for: the recorded id, else the one the cover showed.
  String? get forId => delta.binderId ?? shownId;

  /// Names the fields, for a question.
  String get what => fields.keys.join(', ');
}

/// A file beside a binder's file that holds a copy of it or part of it (P).
final class BinderCopyRow {
  const BinderCopyRow({
    required this.path,
    required this.name,
    required this.label,
    required this.canPutBack,
    required this.canReadAsBinder,
    this.canDelete = true,
    this.forOtherBinder = false,
    this.bytes,
  });

  final String path;
  final String name;

  /// What it is: same as saved, an interrupted change, an older copy, or a file
  /// this version can't read.
  final String label;

  /// The binder file is missing and this is a complete copy of it.
  final bool canPutBack;

  /// It is a copy of another binder's file.
  final bool forOtherBinder;

  /// Delete is offered (not in a pull-only folder).
  final bool canDelete;

  /// It reads as a binder file.
  final bool canReadAsBinder;

  /// What it held when it was listed.
  final List<int>? bytes;
}
