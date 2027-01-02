// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'kept_edits_hold.dart' show pagesText;

// What the kept-text view and the lines that open it are about (0317).

/// A page with changes kept in recovery for a folder that can't be used now.
class KeptPage {
  const KeptPage({required this.id, required this.title, required this.gens});

  final String id;

  /// The title in the newest entry.
  final String title;

  /// The generations waiting for the page: what the view shows is made of them.
  final Set<String> gens;
}

/// What another binder called [title] is called in a sentence; null: not known.
String otherBinderName(String? title) => title == null ? 'another binder' : '"$title"';

/// The pages kept in a folder for another binder, which had the folder before the
/// one that is listed there.
class KeptForOther {
  const KeptForOther({required this.binderId, required this.title, required this.pages});

  final String binderId;

  /// What that binder is called; null: not known, or as the one that is listed there.
  final String? title;

  final int pages;

  String get _changes => 'Changes to ${pagesText(pages)} of ${otherBinderName(title)}';

  /// The line beside the folder.
  String get line => '$_changes are kept';
}

/// What the question before a binder is removed says, when changes to [own] of its pages
/// and [others] are kept for its folder: a paragraph for each binder.
String removeKeptText(int own, [List<KeptForOther> others = const []]) => [
  if (own > 0)
    '${own == 1 ? '1 page has' : '$own pages have'} unsaved changes kept for this folder. '
        'They stay kept and are saved if you open this binder again.',
  for (final o in others) '${o._changes} stay kept.',
].join('\n\n');

/// Why kept changes wait, and so what the view may promise of them.
enum KeptWhy {
  /// The folder isn't there.
  away,

  /// The folder is there, but its binder can't be used now.
  held,

  /// Nothing is ever written there: it is only pulled.
  pullOnly,

  /// They are another binder's than the one in the folder now. Opening that one doesn't
  /// always save them: not from a copy of it, nor while the page's id has changes of both.
  otherBinder,
}
