// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:re_editor/re_editor.dart' show CodeHighlightTheme;

/// Where syntax highlighting plugs in: a language id to the editor's
/// highlight theme, or none. `re_editor` highlights only with `re_highlight`
/// rules, which this package doesn't depend on (the lane's dependency limit),
/// so [NoCodeHighlighting] is the only implementation for now.
abstract interface class CodeHighlighting {
  CodeHighlightTheme? themeFor(String languageId);
}

/// No highlighting.
final class NoCodeHighlighting implements CodeHighlighting {
  const NoCodeHighlighting();

  @override
  CodeHighlightTheme? themeFor(String languageId) => null;
}
