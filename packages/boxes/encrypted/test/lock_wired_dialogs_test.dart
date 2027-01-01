// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Invariant 3 (decision 0247): a dialog, sheet, menu, overlay entry (also in the
// root overlay) or pushed route an encrypted box can reach closes when the box
// locks. This lists every one in the note module, the encrypted module and the
// canvas's open confirmation, and fails when one is not wired to a lock
// signal. It also lists every one in the vendored editor, with how each is
// kept from outliving a lock (closed with its editor, or never reached from
// Noted), and fails when a new one appears (a new vendored version).

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const String _names =
    'showDialog|showGeneralDialog|showModalBottomSheet|showBottomSheet|showMenu|'
    'showCupertinoDialog|showAdaptiveDialog|showSearch|DialogRoute|PopupRoute|'
    'MaterialPageRoute|PageRouteBuilder|ModalBottomSheetRoute|PopupMenuButton|'
    'OverlayEntry|OverlayPortal|FullScreenOverlayEntry';

final RegExp _starts = RegExp(
  '\\b($_names)\\b|'
  r'\bNavigator\s*(?:\.\s*of\s*\([^)]*\))?\s*\.\s*(push\w*)\b|'
  r'\b(Overlay)\s*\.\s*(?:of|maybeOf)\b|'
  r'rootNavigator:\s*true',
);

/// Calls that need no lock signal of their own, keyed `file:enclosing:call`,
/// with how many there are and the reason. The count is pinned: a new call of
/// the same kind in the same place fails until it is wired or listed here.
const Map<String, ({int count, String reason})> exempt = {
  'encrypted_passphrase.dart:showPassphraseDialog:showDialog': (
    count: 1,
    reason: 'the passphrase prompt: it shows no decrypted content and holds no plaintext',
  ),
  'math_input.dart:mathMenuItem:rootNavigator': (
    count: 1,
    reason: 'only takes the root navigator context; the dialog is showMathDialog, checked in math_blocks.dart',
  ),
  'math_input.dart:_openBlockMath:rootNavigator': (
    count: 1,
    reason: 'only takes the root navigator context; the dialog is showMathDialog, checked in math_blocks.dart',
  ),
  'note_link_picker.dart:pickPage:showDialog': (
    count: 1,
    reason: 'the page picker lists page titles and paths only; the link dialog offers it only without a lock signal, secure copy or private input, so never in an encrypted box (tested in encrypted_module_test.dart)',
  ),
  'note_link_picker.dart:pickBox:showDialog': (
    count: 1,
    reason: 'the box picker is reached only from the same buttons as the page picker, so never in an encrypted box; an encrypted box in the list is labelled by its type',
  ),
  'table_menu.dart:_Handle:PopupMenuButton': (
    count: 1,
    reason: 'its itemBuilder starts with _MenuLockWatch, which closes the menu route on lock; tested in table_menu_lock_test.dart',
  ),
};

final RegExp _wired = RegExp(r'\blockSignal\s*:\s*(?!null\b)[A-Za-z_(]');

final RegExp _commentsAndStrings = RegExp(
  r'//[^\n]*|/\*[\s\S]*?\*/|' "'(?:\\\\.|[^'\\\\\\n])*'|" r'"(?:\\.|[^"\\\n])*"',
);

// The end of a member header: a name, optional type arguments, a parameter list
// with no nested parentheses, and optionally `async`; not a control statement.
final RegExp _header = RegExp(
  r'\b(?!(?:if|for|while|switch|catch|else|on)\b)\w+\s*(?:<[^()]*>)?\s*\([^()]*\)\s*(?:async\s*\*?\s*|sync\s*\*\s*)?$',
);

/// Whether the dialog in [call] is given a `DialogHold` made just before it, in
/// the same function, with a non-null lock signal.
bool _heldWired(String text, int start, String call) {
  final hold = RegExp(r'\bhold\s*:\s*(\w+)\b(?!\s*\()').firstMatch(call)?.group(1);
  if (hold == null) return false;
  final made = text.lastIndexOf(RegExp('\\b$hold\\s*=\\s*DialogHold\\('), start);
  if (made < 0) return false;
  // The hold is a statement, not an expression body (`=> h = DialogHold(`).
  final before = text.substring(0, made);
  final statementStart = before.lastIndexOf(RegExp(r'[;{}]'));
  if (before.substring(statementStart + 1).contains('=>')) return false;
  // The hold must be in a scope still open at the dialog: no `}` between them
  // closes the block (a method, or a function) the hold was made in, and no
  // member header (`name(...) {` or `name(...) =>`) lies between them. Braces
  // and arrows in comments and strings don't count.
  final slice = text.substring(made, start).replaceAll(_commentsAndStrings, ' ');
  var depth = 0;
  for (var i = 0; i < slice.length; i++) {
    final c = slice[i];
    if (c == '{' || (c == '=' && i + 1 < slice.length && slice[i + 1] == '>')) {
      if (depth == 0 && _header.hasMatch(slice.substring(0, i))) return false;
    }
    if (c == '{') depth++;
    if (c == '}' && --depth < 0) return false;
  }
  final end = _callEnd(text, text.indexOf('DialogHold', made));
  return end > 0 && _wired.hasMatch(text.substring(made, end));
}

/// The name of the top-level declaration that holds [offset].
String enclosing(String source, int offset) {
  final lines = source.substring(0, offset).split('\n');
  for (var i = lines.length - 1; i >= 0; i--) {
    final line = lines[i];
    if (line.isEmpty || RegExp(r'^[\s})\]/@]').hasMatch(line)) continue;
    final type = RegExp(r'^(?:final |abstract |base |sealed )*(?:class|enum|mixin|extension)\s+(\w+)').firstMatch(line);
    if (type != null) return type.group(1)!;
    final head = line.split(RegExp(r'\(|=')).first;
    final id = RegExp(r'(\w+)\s*$').firstMatch(head);
    if (id != null) return id.group(1)!;
  }
  return '';
}

// The end of the call that starts at [from]: past its generics, to the
// matching close parenthesis. -1 if there is no call.
int _callEnd(String source, int from) {
  var i = from;
  while (i < source.length && source[i] != '(' && source[i] != '<' && source[i] != ';') {
    i++;
  }
  if (i >= source.length || source[i] == ';') return -1;
  if (source[i] == '<') {
    var depth = 0;
    for (; i < source.length; i++) {
      if (source[i] == '<') depth++;
      if (source[i] == '>' && source[i - 1] != '=') depth--;
      if (depth == 0) break;
    }
    i++;
    while (i < source.length && source[i] == ' ') {
      i++;
    }
    if (i >= source.length || source[i] != '(') return -1;
  }
  var depth = 0;
  for (; i < source.length; i++) {
    if (source[i] == '(') depth++;
    if (source[i] == ')' && --depth == 0) return i + 1;
  }
  return -1;
}

/// The calls in [source] (of [file]) that neither pass a non-null lock signal
/// nor are exempt. [used] counts the exempt calls met, by key.
List<String> unwired(String file, String source, {Map<String, int>? used}) {
  final bad = <String>[];
  // The text is read as one run of LF lines.
  final text = source.replaceAll('\r\n', '\n');
  for (final m in _starts.allMatches(text)) {
    final name = m.group(1) ?? m.group(2) ?? (m.group(3) != null ? 'Overlay.of' : 'rootNavigator');
    // A `rootNavigator: true` argument belongs to the Navigator.of call before it.
    final isArg = m.group(1) == null && m.group(2) == null && m.group(3) == null;
    final start = isArg ? text.lastIndexOf('Navigator', m.start) : m.start;
    final line = '\n'.allMatches(text.substring(0, m.start)).length + 1;
    final key = '$file:${enclosing(text, m.start)}:$name';
    final end = isArg ? _callEnd(text, start) : _callEnd(text, m.end);
    final call = text.substring(start, end < 0 ? m.end : end);
    // A name that isn't a call (a type annotation, a doc comment) is skipped.
    if (end < 0 && !isArg) continue;
    if (_wired.hasMatch(call) || _heldWired(text, start, call)) continue;
    final allowed = exempt[key];
    if (allowed != null) {
      used?.update(key, (n) => n + 1, ifAbsent: () => 1);
      continue;
    }
    bad.add('$file:$line $key');
  }
  return bad;
}

String _read(String path) => File(path).readAsStringSync();

void main() {
  const folders = ['../note/lib/src', 'lib/src', '../../noted_canvas/lib/src/open_confirm.dart'];

  List<File> sources() => [
    for (final p in folders)
      if (File(p).existsSync())
        File(p)
      else
        ...Directory(p).listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart')),
  ];

  test('every dialog, menu and route reachable from an encrypted box is wired to the lock signal', () {
    final all = sources();
    expect(all.length, greaterThan(10), reason: 'the source folders were found');
    final bad = <String>[];
    final used = <String, int>{};
    for (final f in all) {
      final name = f.path.split(RegExp(r'[\\/]')).last;
      bad.addAll(unwired(name, f.readAsStringSync(), used: used));
    }
    expect(bad, isEmpty, reason: 'not wired to the lock signal (or listed in exempt with a reason)');
    expect(
      used,
      {for (final e in exempt.entries) e.key: e.value.count},
      reason: 'every exemption is still there, and no more of them than listed',
    );
  });

  test('the check fails on an unwired variant', () {
    for (final (file, path) in [
      ('open_confirm.dart', '../../noted_canvas/lib/src/open_confirm.dart'),
      ('note_link.dart', '../note/lib/src/note_link.dart'),
      ('math_blocks.dart', '../note/lib/src/math_blocks.dart'),
    ]) {
      final text = _read(path);
      expect(unwired(file, text), isEmpty, reason: file);
      expect(unwired(file, text.replaceAll('lockSignal', 'unused')), isNotEmpty, reason: '$file without the signal');
      expect(unwired(file, text.replaceAll(RegExp(r'lockSignal:\s*[\w.?]+'), 'lockSignal: null')), isNotEmpty,
          reason: '$file with a null signal');
    }
    // The table menu is exempt only because of its wrapper; a second menu
    // button in the same class is caught.
    final menu = _read('../note/lib/src/table_menu.dart');
    expect(unwired('table_menu.dart', menu), isEmpty);
    final used = <String, int>{};
    expect(
      unwired(
        'table_menu.dart',
        menu.replaceFirst(
          'class _Handle extends StatelessWidget {',
          'class _Handle extends StatelessWidget {\n  Widget other() => PopupMenuButton<int>(itemBuilder: (_) => []);',
        ),
        used: used,
      ),
      isEmpty,
    );
    // Listed, but more of them than the pinned count: the main test fails.
    expect(used['table_menu.dart:_Handle:PopupMenuButton'], 2);
    expect(used['table_menu.dart:_Handle:PopupMenuButton'], isNot(exempt['table_menu.dart:_Handle:PopupMenuButton']!.count));
  });

  test('a new unwired dialog, menu or route is caught', () {
    const unwiredCalls = [
      'void f(c) => showDialog<void>(context: c, builder: (_) => const Text("a"));',
      'void f(c) => showDialog<Map<String, Object?>>(context: c, builder: (_) => const Text("a"));',
      'void f(c) => showGeneralDialog(context: c, pageBuilder: (_, _, _) => const Text("a"));',
      'void f(c) => showModalBottomSheet<void>(context: c, builder: (_) => const Text("a"));',
      'void f(c) => Navigator.of(c).push(MaterialPageRoute<void>(builder: (_) => const Text("a")));',
      'void f(c) => Navigator.push(c, DialogRoute<void>(context: c, builder: (_) => const Text("a")));',
      'Widget f() => PopupMenuButton<int>(itemBuilder: (_) => []);',
      'final c = Navigator.of(context, rootNavigator: true).context;',
      'void f(c) => showDialog<void>(context: c, builder: (_) => D(lockSignal: null));',
      // A hold without a signal, with a null one, one of another function, or none.
      'void f(c) {\n  final h = DialogHold(initial: "a");\n  showDialog<void>(context: c, builder: (_) => D(hold: h));\n}',
      'void f(c) {\n  final h = DialogHold(initial: "a", lockSignal: null);\n  showDialog<void>(context: c, builder: (_) => D(hold: h));\n}',
      'void g() {\n  final h = DialogHold(initial: "a", lockSignal: s);\n}\nvoid f(c, h) {\n  showDialog<void>(context: c, builder: (_) => D(hold: h));\n}',
      'void f(c, h) => showDialog<void>(context: c, builder: (_) => D(hold: h));',
      // A hold of the same name made in another method of the same class.
      'class W {\n  void g() {\n    final h = DialogHold(initial: "a", lockSignal: s);\n  }\n\n  void f(c, h) {\n    showDialog<void>(context: c, builder: (_) => D(hold: h));\n  }\n}',
      // A brace in a string or a comment after the closed function's hold.
      'void g() {\n  final h = DialogHold(initial: "a", lockSignal: s);\n  final t = "{{";\n}\nvoid f(c, h) {\n  showDialog<void>(context: c, builder: (_) => D(hold: h));\n}',
      'void g() {\n  final h = DialogHold(initial: "a", lockSignal: s);\n  // {{\n}\nvoid f(c, h) {\n  showDialog<void>(context: c, builder: (_) => D(hold: h));\n}',
      // A hold made in an expression body, not a statement before the dialog.
      'void f(c) => h = DialogHold(initial: "a", lockSignal: s)..go(showDialog<void>(context: c, builder: (_) => D(hold: h)));',
      // A member (block or expression body) between the hold and the dialog.
      'class W {\n  final h = DialogHold(initial: "a", lockSignal: s);\n  void g() {}\n  void f(c) {\n    showDialog<void>(context: c, builder: (_) => D(hold: h));\n  }\n}',
      'class W {\n  final h = DialogHold(initial: "a", lockSignal: s);\n  int g() => 1;\n  void f(c) {\n    showDialog<void>(context: c, builder: (_) => D(hold: h));\n  }\n}',
      // The root overlay: not under any route, so no route closes it.
      'void f(c) => Overlay.of(c, rootOverlay: true).insert(OverlayEntry(builder: (_) => const Text("a")));',
      'final e = OverlayEntry(builder: (_) => const Text("a"));',
      'Widget f() => OverlayPortal(controller: c, overlayChildBuilder: (_) => const Text("a"), child: x);',
      'final e = FullScreenOverlayEntry(builder: (_) => const Text("a"));',
    ];
    for (final source in unwiredCalls) {
      expect(unwired('x.dart', source), isNotEmpty, reason: source);
    }
    expect(
      unwired('x.dart', 'void f(c) => showDialog<Map<String, Object?>>(context: c, builder: (_) => D(lockSignal: s));'),
      isEmpty,
    );
  });
  group('the vendored editor', () {
    const root = '../../third_party/appflowy_editor/lib/';

    // What opens an overlay entry, a dialog, a menu or a route, as a line count
    // per file (comment lines left out). The overlay.dart copy of Flutter's own
    // overlay is the machinery, not an entry point.
    final starts = RegExp(
      r'\bOverlay\s*\.\s*(?:of|maybeOf)\b|\bOverlayEntry\s*\(|\bOverlayPortal\b|\bFullScreenOverlayEntry\s*\(|'
      r'\bshowDialog\b|\bshowGeneralDialog\b|\bshowModalBottomSheet\b|\bshowBottomSheet\b|\bshowMenu\s*\(|'
      r'\bshowCupertinoDialog\b|\bshowAdaptiveDialog\b|\bMaterialPageRoute\b|\bPopupRoute\b|\bDialogRoute\b|'
      r'\bPopupMenuButton\b|\bNavigator\s*\.\s*(?:of|push\w*)\b',
    );

    Map<String, int> found() {
      final counts = <String, int>{};
      for (final f in Directory(root).listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
        final path = f.path.replaceAll('\\', '/').split('appflowy_editor/lib/').last;
        if (path == 'src/flutter/overlay.dart') continue;
        var n = 0;
        for (final line in f.readAsLinesSync()) {
          if (line.trimLeft().startsWith('//')) continue;
          n += starts.allMatches(line).length;
        }
        if (n > 0) counts[path] = n;
      }
      return counts;
    }

    // Each file with how many entry points it has, how it is kept from
    // outliving a lock, and, for "wired", a text its source still has (a patch
    // listed in PATCHES.md) and, for "unused", the names Noted's own sources
    // must never use to reach it.
    final accounted = <String, ({int count, String how, String why, String? marker, RegExp? reach})>{
      'src/editor/block_component/base_component/widget/full_screen_overlay_entry.dart': (
        count: 2,
        how: 'helper',
        why: 'the entry the menus below are built from; none of its own',
        marker: null,
        reach: null,
      ),
      'src/editor/selection_menu/selection_menu_service.dart': (
        count: 3,
        how: 'wired',
        why: 'the slash menu closes when its editor is disposed (PATCHES.md, 2); its Image item opens the image menu below',
        marker: 'onDispose.addListener(_onEditorDisposed)',
        reach: null,
      ),
      'src/editor/block_component/image_block_component/image_upload_widget.dart': (
        count: 1,
        how: 'wired',
        why: 'the image menu (slash menu, Image) closes when its editor is disposed and lets go of it (PATCHES.md, 6)',
        marker: 'editorState.onDispose.addListener(onEditorDisposed)',
        reach: null,
      ),
      'src/editor/toolbar/desktop/items/link/link_toolbar_item.dart': (
        count: 2,
        how: 'wired',
        why: 'appflowy\'s link menu: every way in goes to Noted\'s link dialog instead (PATCHES.md, 3; installLinkGuard)',
        marker: 'showLinkMenuOverride',
        reach: null,
      ),
      'src/editor/editor_component/service/editor.dart': (
        count: 1,
        how: 'inside',
        why: 'the editor\'s own overlay, inside its widget: it goes with the editor',
        marker: null,
        reach: null,
      ),
      'src/editor/editor_component/service/selection/desktop_selection_service.dart': (
        count: 7,
        how: 'unused',
        why: 'the right-click menu is built only from AppFlowyEditor.contextMenuBuilder (Noted passes none); the drop target is an overlay of the editor\'s own, with no content',
        marker: null,
        reach: RegExp(r'\bcontextMenuBuilder\b'),
      ),
      'src/editor/block_component/table_block_component/table_action_menu.dart': (
        count: 4,
        how: 'unused',
        why: 'appflowy\'s table menu; the editing table passes Noted\'s own (table_menu.dart, closed by the lock)',
        marker: null,
        reach: RegExp(r'\bshowActionMenu\b|\bdefaultMenuBuilder\b'),
      ),
      'src/editor/editor_component/style/mobile_text_span_decorator_for_attribute.dart': (
        count: 6,
        how: 'unused',
        why: 'appflowy\'s mobile link decorator; Noted\'s decorator takes every link',
        marker: null,
        reach: RegExp(r'\bmobileTextSpanDecorator\w*|\bdefaultTextSpanDecoratorForAttribute\b|\bMobileLinkMenu\b'),
      ),
      'src/editor/find_replace_menu/find_menu_service.dart': (
        count: 2,
        how: 'unused',
        why: 'appflowy\'s find and replace menu; Noted has its own find (note_find.dart) and uses none of appflowy\'s commands for it',
        marker: null,
        reach: RegExp(r'\bfindAndReplaceCommands\b|\bFindReplaceMenu\b|\bFindReplaceService\b'),
      ),
      'src/editor/toolbar/desktop/floating_toolbar.dart': (
        count: 2,
        how: 'unused',
        why: 'appflowy\'s toolbars; Noted has its own command toolbar',
        marker: null,
        reach: RegExp(r'\bFloatingToolbar\b|\bMobileToolbarV2\b|\bMobileFloatingToolbar\b|\bAppFlowyEditor\.standard\b'),
      ),
      'src/editor/toolbar/desktop/items/color/color_menu.dart': (
        count: 2,
        how: 'unused',
        why: 'a toolbar item of appflowy\'s own toolbar',
        marker: null,
        reach: RegExp(r'\bshowColorMenu\b|\bcolorItem\b|\bhighlightColorItem\b|\bToolbarItem\b'),
      ),
      'src/editor/toolbar/mobile/mobile_floating_toolbar/mobile_floating_toolbar.dart': (
        count: 2,
        how: 'unused',
        why: 'appflowy\'s mobile toolbar',
        marker: null,
        reach: null,
      ),
      'src/editor/toolbar/mobile/mobile_toolbar_v2.dart': (
        count: 2,
        how: 'unused',
        why: 'appflowy\'s mobile toolbar',
        marker: null,
        reach: null,
      ),
    };

    test('every overlay, menu and dialog the vendored editor can open is accounted for', () {
      final actual = found();
      expect(
        actual,
        {for (final e in accounted.entries) e.key: e.value.count},
        reason: 'a vendored file with a new entry point must be wired (PATCHES.md) or shown unreachable here',
      );
    });

    test('the patches that close the wired ones are still in the vendored source', () {
      for (final e in accounted.entries.where((e) => e.value.how == 'wired')) {
        final text = _read('$root${e.key}');
        expect(text, contains(e.value.marker!), reason: '${e.key}: ${e.value.why}');
      }
      // Noted sets the redirect, and appflowy's menu builds only without it.
      expect(_read('../note/lib/src/note_link.dart'), contains('showLinkMenuOverride = '));
    });

    test('Noted\'s own sources never reach the unused ones', () {
      final noted = [
        for (final dir in ['../note/lib/src', 'lib/src'])
          for (final f in Directory(dir).listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart')))
            (
              f.path.split(RegExp(r'[\\/]')).last,
              // Code only: a comment may name what it replaced.
              f.readAsLinesSync().where((l) => !l.trimLeft().startsWith('//')).join('\n'),
            ),
      ];
      // The editor's own context menu is set where the editor is built; the
      // dialogs' text fields have a context menu of their own.
      const onlyIn = {'src/editor/editor_component/service/selection/desktop_selection_service.dart': 'note_module.dart'};
      for (final e in accounted.entries.where((e) => e.value.reach != null)) {
        for (final (name, text) in noted) {
          if (onlyIn[e.key] != null && onlyIn[e.key] != name) continue;
          expect(e.value.reach!.hasMatch(text), isFalse, reason: '$name reaches ${e.key}: ${e.value.why}');
        }
      }
      // The table menu of the editing table is Noted's own.
      expect(_read('../note/lib/src/note_module.dart'), contains('tableMenuBuilder: tableMenuBuilder('));
    });

    test('the check for the unused ones can fail', () {
      final reach = accounted['src/editor/toolbar/desktop/floating_toolbar.dart']!.reach!;
      expect(reach.hasMatch('final t = FloatingToolbar(items: x);'), isTrue);
      final menu = accounted['src/editor/editor_component/service/selection/desktop_selection_service.dart']!.reach!;
      expect(menu.hasMatch('AppFlowyEditor(contextMenuBuilder: (c, o, s, d) => x)'), isTrue);
    });
  });
}
