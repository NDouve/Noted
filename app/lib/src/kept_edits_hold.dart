// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

/// A binder discovery found and didn't list (see `keptEditsHolds` of the notebook).
class KeptEditsHold {
  const KeptEditsHold(this.path, this.title, this.pages, this.why);

  final String path;
  final String title;

  /// How many pages of the folder have edits kept; 0 when that can't be told.
  final int pages;

  /// Why recovery couldn't be asked, or null.
  final String? why;

  /// The folder and the binder in it, for a question.
  String get place => 'the folder "${path.split(RegExp(r'[\\/]')).last}"${title.isEmpty ? '' : ' (binder "$title")'}';

  /// What the question before it is opened says is kept.
  String get says => pages > 0 ? 'Noted keeps unsaved edits for ${pagesText(pages)} of $place.' : 'Noted may keep unsaved edits for $place.';

  /// Why the binder wasn't added, for its row, which has the whole [path] in its tooltip.
  String get reason {
    final at = path.split(RegExp(r'[\\/]')).where((s) => s.isNotEmpty).toList();
    final short = at.skip(at.length > 2 ? at.length - 2 : 0).join(Platform.pathSeparator);
    if (why != null) return "The binder in $short wasn't added by itself. $why";
    final what = pages == 0 ? 'edits for this folder' : 'edits for ${pagesText(pages)} of this folder';
    return "Noted keeps unsaved $what, so the binder in $short wasn't added by itself. Noted can't tell whether they were made in this binder.";
  }
}

/// What the question says waits for the binder [title], whose folder isn't there, before
/// another folder is listed for it. [pages]: how many of its pages have changes kept.
String waitingFor(String title, int pages) =>
    'Noted keeps unsaved changes to ${pages > 0 ? '${pagesText(pages)} of ' : ''}"$title", whose folder isn\'t where it was.';

/// [waitingFor] couldn't be put into the folder the user opened.
String notOpenedFor(String title) =>
    'The changes kept for "$title" can\'t be put into this folder now. Try again. '
    'To open it without them, remove it from the sidebar first, then open this folder.';

String pagesText(int n) => n == 1 ? '1 page' : '$n pages';
