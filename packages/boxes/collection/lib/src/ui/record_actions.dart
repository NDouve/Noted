// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import '../../collection_model.dart';

/// What every way to show records asks of its box: a table, cards, a
/// form.
abstract interface class RecordActions {
  /// Opens an editor on the active cell, or turns its checkbox over.
  void edit();

  /// Turns a checkbox over, by the ids of its record and field.
  void toggle(String record, String field);

  /// Opens a cell's address or page; [canOpenLink] says whether it can.
  void openLink(String record, String field);
  bool canOpenLink(String record, String field);

  void addRecord();

  /// The draft is done: it is written, and the next cell is active.
  void draftDone();
  void pickDate();
  void pickPage();
  void pickChoice(CollectionChoice choice);
  void createChoice();
}
