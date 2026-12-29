// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/gestures.dart' show TapGestureRecognizer;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData, HardwareKeyboard, LogicalKeyboardKey;
import 'package:noted_canvas/noted_canvas.dart';
import 'package:url_launcher/url_launcher.dart';

import 'note_commands.dart' show NoteCommandFocus;
import 'note_link_picker.dart';

/// The link at [position], with the range of text it covers in its block,
/// or null if there is none.
({String href, int start, int end})? linkAt(EditorState editor, Position position) {
  final delta = editor.getNodeAtPath(position.path)?.delta;
  if (delta == null) return null;
  var offset = 0;
  final ops = delta.whereType<TextInsert>().toList();
  for (var i = 0; i < ops.length; i++) {
    final op = ops[i];
    final end = offset + op.length;
    final href = op.attributes?[AppFlowyRichTextKeys.href];
    // The caret just after a link's last character still counts as in it.
    if (href is String && position.offset >= offset && position.offset <= end && (position.offset < end || i == ops.length - 1 || ops[i + 1].attributes?[AppFlowyRichTextKeys.href] != href)) {
      var start = offset;
      var stop = end;
      // Neighbouring runs with the same link (split by other styles).
      var o = offset;
      for (var j = i - 1; j >= 0 && ops[j].attributes?[AppFlowyRichTextKeys.href] == href; j--) {
        o -= ops[j].length;
        start = o;
      }
      o = end;
      for (var j = i + 1; j < ops.length && ops[j].attributes?[AppFlowyRichTextKeys.href] == href; j++) {
        o += ops[j].length;
        stop = o;
      }
      return (href: href, start: start, end: stop);
    }
    offset = end;
  }
  return null;
}

/// The link every character of [selection] has, or null.
String? linkOfSelection(EditorState editor, Selection selection) {
  if (selection.isCollapsed) return linkAt(editor, selection.start)?.href;
  final nodes = editor.getNodesInSelection(selection);
  String? found;
  final all = nodes.allSatisfyInSelection(selection, (delta) {
    return delta.everyAttributes((a) {
      final h = a[AppFlowyRichTextKeys.href];
      if (h is! String) return false;
      found ??= h;
      return h == found;
    });
  });
  return all ? found : null;
}

/// [text] as a link target: as typed if it has a scheme (`https:`,
/// `mailto:`, `file:`) or if it is a path (a share, `/home/...`, a drive),
/// otherwise as an https address. Null if empty.
String? normalizeLink(String text) {
  final t = text.trim();
  if (t.isEmpty) return null;
  if (RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*:').hasMatch(t) || _isAbsolutePath(t)) return t;
  return 'https://$t';
}

/// What the link dialog decided.
sealed class LinkChoice {
  const LinkChoice();
}

final class SetLink extends LinkChoice {
  const SetLink(this.url, {this.text});
  final String url;

  /// What a bare caret inserts as the link's text (a picked page's title);
  /// the address when null.
  final String? text;
}

final class RemoveLink extends LinkChoice {
  const RemoveLink();
}

/// The "Open link" button of the menu a click on a link opens.
final class OpenLink extends LinkChoice {
  const OpenLink();
}

/// How long a click on a link waits for a second click (which opens the
/// link) before it opens the link menu.
const Duration linkMenuDelay = Duration(milliseconds: 200);

/// What the clicks on one editor's links share. The text spans are rebuilt
/// after every click (the selection changes), so the first click's timer and
/// the open menu must live with the editor, not in a span.
///
/// The timer and the frame callback after it reach only this object, and it
/// reaches the editor only through [_step], which [cancel] drops: a box that
/// locks during the wait is let go at once (invariant 3).
class _LinkClicks {
  Timer? _timer;

  /// What the click still waits to do; holds the editor, its node and text.
  VoidCallback? _step;
  int _turn = 0;

  /// The link the timer belongs to, its place and its address: a click on
  /// another link, or on one whose address changed, is a first click.
  (String place, String href)? link;
  bool menuOpen = false;

  bool get waiting => _timer?.isActive ?? false;

  void afterDelay(VoidCallback step) {
    cancel();
    _step = step;
    _timer = Timer(linkMenuDelay, _run);
  }

  void afterFrame(VoidCallback step) {
    _step = step;
    final turn = ++_turn;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Another click or [cancel] since: that step is not this frame's.
      if (turn == _turn) _run();
    });
    // A selection that was the link already draws no frame by itself.
    WidgetsBinding.instance.scheduleFrame();
  }

  void _run() {
    final step = _step;
    _step = null;
    step?.call();
  }

  void cancel() {
    _turn++;
    _timer?.cancel();
    _timer = null;
    _step = null;
  }
}

final Expando<_LinkClicks> _linkClicks = Expando<_LinkClicks>('link clicks');

/// Ends the wait for a second click on a link of [editor], and drops the click
/// that still waits to open the link menu: its box locked, or the editor goes.
/// The timer holds the editor, and the click the address (invariant 3).
void cancelLinkClick(EditorState editor) => _linkClicks[editor]
  ?..cancel()
  ..link = null;

/// Noted's handling of clicks on linked text, in place of appflowy's
/// `defaultTextSpanDecoratorForAttribute`, whose link menu lives in the root
/// overlay where no lock can reach it (invariant 3). A second click within
/// [linkMenuDelay] or a click with Ctrl or Cmd held opens the link; a single
/// click selects it and, after the delay, calls [onMenu] (Noted's own link
/// dialog; one is open at a time), also in a note that can't be edited (0267).
/// A click with Shift held does neither. Nothing runs on a disposed editor.
TextSpanDecoratorForAttribute linkTextSpanDecorator(
  EditorState editor, {
  required Future<void> Function(BuildContext context, Node node, int index, int length) onMenu,
}) => (context, node, index, text, before, after) {
  final href = text.attributes?[AppFlowyRichTextKeys.href];
  if (href is! String) return before;
  final clicks = _linkClicks[editor] ??= _LinkClicks();
  final recognizer = TapGestureRecognizer()
    ..onTap = () {
      if (editor.isDisposed || clicks.menuOpen) return;
      final link = ('${node.path}:$index', href);
      final second = clicks.waiting && clicks.link == link;
      clicks.link = link;
      clicks.cancel();
      if (HardwareKeyboard.instance.isShiftPressed) return;
      if (second ||
          HardwareKeyboard.instance.isControlPressed ||
          HardwareKeyboard.instance.isMetaPressed) {
        // Not awaited: a wait here would hold the editor until the system has
        // opened the link.
        unawaited(editorLaunchUrl(href));
        return;
      }
      clicks.afterDelay(() {
        if (editor.isDisposed) return;
        editor.updateSelectionWithReason(
          Selection.single(path: node.path, startOffset: index, endOffset: index + text.text.length),
          reason: SelectionUpdateReason.uiEvent,
        );
        clicks.afterFrame(() async {
          if (editor.isDisposed || !context.mounted || clicks.menuOpen) return;
          clicks.menuOpen = true;
          try {
            await onMenu(context, node, index, text.text.length);
          } finally {
            clicks.menuOpen = false;
          }
        });
      });
    };
  return TextSpan(
    style: before.style,
    text: text.text,
    recognizer: recognizer,
    mouseCursor: SystemMouseCursors.click,
  );
};

/// [linkTextSpanDecorator]'s click on the run [text] at [index] of [node], for
/// a click that landed on the light view and has just made [editor]: the
/// second click then lands on the editor and finds this one waiting.
void clickLink(
  BuildContext context,
  EditorState editor,
  Node node,
  int index,
  TextInsert text, {
  required Future<void> Function(BuildContext context, Node node, int index, int length) onMenu,
}) {
  const plain = TextSpan(text: '');
  final span = linkTextSpanDecorator(editor, onMenu: onMenu)(context, node, index, text, plain, plain) as TextSpan;
  (span.recognizer! as TapGestureRecognizer).onTap!();
}

/// A click on the link [href] at [place] (its block and where it starts there)
/// in the light view of a note that can't be edited, with the rules of
/// [linkTextSpanDecorator]: [onMenu] is called for a single click. [note] is
/// what holds the wait ([cancelReadLinkClick]).
void readLinkClick(Object note, String place, String href, {required VoidCallback onMenu}) {
  final clicks = _linkClicks[note] ??= _LinkClicks();
  final link = (place, href);
  final second = clicks.waiting && clicks.link == link;
  clicks.link = link;
  clicks.cancel();
  if (HardwareKeyboard.instance.isShiftPressed) return;
  if (second || HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isMetaPressed) {
    unawaited(editorLaunchUrl(href));
    return;
  }
  clicks.afterDelay(onMenu);
}

/// Drops the click of [note] that still waits (see [readLinkClick]), and with
/// it the address.
void cancelReadLinkClick(Object note) {
  _linkClicks[note]?.cancel();
  _linkClicks[note] = null;
}

/// The link dialog of a note that can't be edited: the address, with Open link,
/// Copy link and Close. [lockSignal] closes it, and a lock drops its answer.
Future<void> viewLink(
  BuildContext context,
  String href, {
  FutureOr<bool> Function(String text)? copyHandler,
  Listenable? lockSignal,
  bool privateInput = false,
}) async {
  var locked = false;
  void onLock() => locked = true;
  lockSignal?.addListener(onLock);
  final LinkChoice? choice;
  try {
    choice = await showLinkDialog(
      context,
      initial: href,
      canRemove: false,
      copyHandler: copyHandler,
      lockSignal: lockSignal,
      privateInput: privateInput,
      linkActions: true,
      readOnly: true,
    );
  } finally {
    lockSignal?.removeListener(onLock);
  }
  if (!locked && choice is OpenLink) await openLink(href, context: context.mounted ? context : null);
}

/// Where the link path's diagnostics go. Fixed lines only: never link text or
/// note content. The app replaces it with one that also writes a log file, so a
/// release build (which prints nowhere) can be traced.
void Function(String line) linkLog = (line) => debugPrint('Noted: $line');

/// What the user sees when the link could not be put in the note.
const String linkNotAddedNotice = "The note changed while the link dialog was open, so the link wasn't added.";

// What a saved selection stood on before the dialog: the blocks' types and the
// text it covers (for a range), or the text around it (for a caret). A change
// from outside that moved or rewrote the text makes it no longer match, and
// the link is not put on other text.
class _Anchor {
  _Anchor(this.blocks, this.selected, this.before, this.after);

  /// The path and type of every block in the range.
  final List<String> blocks;
  final String selected;

  /// The text before the start (in the start block) and after the end (in the
  /// end block).
  final String before;
  final String after;

  static const int _around = 24;

  static _Anchor? of(EditorState editor, Selection s) {
    final startNode = editor.getNodeAtPath(s.start.path);
    final endNode = editor.getNodeAtPath(s.end.path);
    final startText = startNode?.delta?.toPlainText();
    final endText = endNode?.delta?.toPlainText();
    if (startNode == null || endNode == null || startText == null || endText == null) return null;
    if (s.start.offset < 0 || s.start.offset > startText.length || s.end.offset < 0 || s.end.offset > endText.length) {
      return null;
    }
    final blocks = <String>[];
    final String selected;
    if (s.isCollapsed) {
      selected = '';
      blocks.add('${startNode.path}:${startNode.type}');
    } else if (startNode == endNode) {
      selected = startText.substring(s.start.offset, s.end.offset);
      blocks.add('${startNode.path}:${startNode.type}');
    } else {
      final parts = <String>[];
      for (final n in editor.getNodesInSelection(s)) {
        blocks.add('${n.path}:${n.type}');
        final t = n.delta?.toPlainText();
        if (t == null) continue;
        if (identical(n, startNode)) {
          parts.add(t.substring(s.start.offset));
        } else if (identical(n, endNode)) {
          parts.add(t.substring(0, s.end.offset));
        } else {
          parts.add(t);
        }
      }
      selected = parts.join('\n');
    }
    final from = s.start.offset;
    final to = s.end.offset;
    return _Anchor(
      blocks,
      selected,
      startText.substring(from < _around ? 0 : from - _around, from),
      endText.substring(to, to + _around > endText.length ? endText.length : to + _around),
    );
  }

  bool holdsIn(EditorState editor, Selection s) {
    final now = _Anchor.of(editor, s);
    return now != null &&
        now.blocks.length == blocks.length &&
        [for (var i = 0; i < blocks.length; i++) now.blocks[i] == blocks[i]].every((same) => same) &&
        now.selected == selected &&
        now.before == before &&
        now.after == after;
  }
}

/// Inserts or edits the link on [editor]'s selection (Ctrl+K): asks for the
/// address, with a Remove link button when there is one already.
///
/// With a bare caret inside a link, the whole link is edited; with a bare
/// caret elsewhere, the address is inserted as linked text.
///
/// [editorNow] gives the note's editor as it is once the dialog closes: the
/// note replaces its editor when its data changes from outside (a reload, a
/// sync) or when its box is rebuilt, and the link then goes into the new one,
/// at the selection saved before the dialog if that is still in the text. If
/// it can't be applied the user is told ([linkNotAddedNotice]); it is never
/// dropped silently.
///
/// Each early return says so in the log (no link text, no note content), so a
/// link that did not appear can be traced to the step that skipped it.
Future<void> editLinkIn(
  BuildContext context,
  EditorState editor, {
  EditorState? Function()? editorNow,
  FutureOr<bool> Function(String text)? copyHandler,
  Listenable? lockSignal,
  bool privateInput = false,
  bool linkActions = false,
}) async {
  linkLog('insert link: started');
  final selectedBefore = editor.selection;
  var selection = editor.selection?.normalized;
  if (selection == null) {
    linkLog('insert link skipped: no selection');
    return;
  }
  if (selection.isCollapsed) {
    final at = linkAt(editor, selection.start);
    if (at != null) {
      selection = Selection(
        start: Position(path: selection.start.path, offset: at.start),
        end: Position(path: selection.start.path, offset: at.end),
      );
    }
  }
  final current = linkOfSelection(editor, selection);
  final anchor = _Anchor.of(editor, selection);
  // The messenger outlives the note if its widgets are replaced meanwhile.
  final messenger = ScaffoldMessenger.maybeOf(context);
  linkLog('insert link: dialog opened (collapsed: ${selection.isCollapsed}, has link: ${current != null})');
  var locked = false;
  void onLock() => locked = true;
  lockSignal?.addListener(onLock);
  final LinkChoice? choice;
  try {
    choice = await showLinkDialog(
      context,
      initial: current ?? '',
      canRemove: current != null,
      copyHandler: copyHandler,
      lockSignal: lockSignal,
      privateInput: privateInput,
      linkActions: linkActions,
    );
  } finally {
    lockSignal?.removeListener(onLock);
  }
  linkLog('insert link: dialog closed (${switch (choice) { null => 'cancelled', SetLink() => 'address', RemoveLink() => 'remove', OpenLink() => 'open' }})');
  if (editor.isDisposed) linkLog('insert link: editor disposed while the dialog was open');
  if (choice == null) {
    linkLog('insert link skipped: dialog gave no address');
    // Escape or Cancel: the editor gets back its selection (and with it the
    // keyboard), unless the box was locked or the editor has gone. A click on
    // the link had selected all of it: the caret goes to its end instead, so
    // typing doesn't replace the link.
    final back = editorNow == null ? editor : editorNow();
    if (!locked && selectedBefore != null && back != null && !back.isDisposed && anchor != null && anchor.holdsIn(back, selection)) {
      back.updateSelectionWithReason(linkActions ? Selection.collapsed(selection.end) : selectedBefore, reason: SelectionUpdateReason.uiEvent);
    }
    return;
  }
  // An answer given after the lock (its dialog draws one more frame) is dropped.
  if (locked) return;
  if (choice is OpenLink) {
    if (current != null) await openLink(current, context: context.mounted ? context : null);
    return;
  }
  void notAdded(String why) {
    linkLog('insert link skipped: $why');
    if (messenger != null && messenger.mounted) {
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(const SnackBar(content: Text(linkNotAddedNotice)));
    }
  }

  // With [editorNow], the note's editor as it is now, never the old one: a
  // note that can no longer be edited has none, and a link drawn into the old
  // editor would never be saved.
  final EditorState? target = editorNow == null ? editor : editorNow();
  if (target == null) return notAdded('note gone or not editable');
  if (!identical(target, editor)) linkLog('insert link: using the note\'s current editor');
  if (target.isDisposed) return notAdded('editor disposed');
  if (anchor == null || !anchor.holdsIn(target, selection)) return notAdded('selection no longer on the same text');
  // The dialog had the focus: give the editor back its selection.
  target.updateSelectionWithReason(selection, reason: SelectionUpdateReason.uiEvent);
  switch (choice) {
    case OpenLink():
      return;
    case RemoveLink():
      await target.formatDelta(selection, {AppFlowyRichTextKeys.href: null});
    case SetLink(:final url, :final text):
      if (selection.isCollapsed) {
        final node = target.getNodeAtPath(selection.start.path);
        if (node == null || node.delta == null) return notAdded('block not found');
        final shown = _linkText(text) ?? url;
        final transaction = target.transaction
          ..insertText(node, selection.startIndex, shown, attributes: {AppFlowyRichTextKeys.href: url})
          ..afterSelection = Selection.collapsed(
            Position(path: selection.start.path, offset: selection.startIndex + shown.length),
          );
        await target.apply(transaction);
        linkLog('insert link: inserted at caret');
      } else {
        await target.formatDelta(selection, {AppFlowyRichTextKeys.href: url});
        linkLog('insert link: applied to selection');
      }
  }
}

// A picked link's text on one line, without control characters, or null if
// nothing is left.
String? _linkText(String? text) {
  final t = text?.replaceAll(RegExp(r'[\x00-\x1f\x7f-\x9f\u2028\u2029]+'), ' ').trim();
  return t == null || t.isEmpty ? null : t;
}

/// Opens [url] in the system's browser or default app ([linkOpener]).
Future<void> openLink(String url, {BuildContext? context}) {
  _askContext = context;
  return linkOpener(url);
}

// The context for a question before opening; [_launch] takes it at once.
BuildContext? _askContext;

/// What opens a link; tests replace it.
Future<void> Function(String url) linkOpener = _launch;

final RegExp _controlChars = RegExp(r'[\x00-\x1f\x7f-\x9f]');

Future<void> _launch(String url) async {
  final context = _askContext ?? _navigatorContext();
  _askContext = null;
  final watch = _LockWatch();
  final messenger = context == null ? null : ScaffoldMessenger.maybeOf(context);
  final text = url.trim();
  final uri = Uri.tryParse(text);
  final scheme = uri?.scheme.toLowerCase() ?? '';
  try {
    // A page or box link opens in Noted itself, without a question (the
    // address is strictly an id: [parseNotedLink]); other noted: links go on
    // to the question below.
    if (await openNotedLink(text, messenger: messenger)) return;
    // Web and mail links go to the system; any other scheme (a program's) asks
    // first. Everything else is a local or network path (a file: link, a
    // drive letter, a share, a bare path): one the system would run is opened
    // only after the user says so.
    final isPath = scheme.isEmpty || scheme == 'file' || scheme.length == 1;
    // A drive letter without a root (c:foo) is relative to a drive's current
    // folder: not a path to open, not a scheme to hand over.
    if (scheme.length == 1 && !_isAbsolutePath(text)) {
      _notice(messenger);
      return;
    }
    if (uri != null && !isPath) {
      if (linkSchemeNeedsConfirmation(scheme)) {
        if (context == null || !context.mounted) return;
        if (!await confirmOpenLinkScheme(context, scheme, lockSignal: watch.signal)) return;
        if (watch.locked) return;
      }
      await launchUrl(uri, mode: LaunchMode.externalApplication);
      return;
    }
    // A bare word or address (cmd, example.com) is a web address, as the editor
    // treats it; never handed to the system as it is.
    if (scheme.isEmpty && !_isAbsolutePath(text)) {
      final web = Uri.tryParse('http://$text');
      // A backslash is no part of a web address: a relative path is not opened.
      if (text.isEmpty || web == null || text.contains(r'\') || _controlChars.hasMatch(text)) {
        _notice(messenger);
        return;
      }
      await launchUrl(web, mode: LaunchMode.externalApplication);
      return;
    }
    final String path;
    final Uri target;
    if (uri != null && scheme == 'file') {
      path = uri.toFilePath();
      target = uri;
    } else {
      path = text;
      target = Uri.file(text);
    }
    // A name with a control character (NUL, a line break) is not opened: the
    // system may read it differently from what was checked.
    if (_controlChars.hasMatch(path) || _controlChars.hasMatch(_fullyDecoded(text))) {
      _notice(messenger);
      return;
    }
    // The final target is what runs: `..` segments are resolved before the check.
    final resolved = target.normalizePath().toFilePath();
    // The system decodes escapes again (once or twice) before it runs a file, so
    // the name is also checked fully decoded, and a target with a `%` in it
    // always asks, whatever its extension.
    final decodedPath = _fullyDecoded(path);
    final decodedResolved = _fullyDecoded(resolved);
    final escaped = text.contains('%') || path.contains('%') || resolved.contains('%');
    final name = resolvedTargetName(path);
    // An 8.3 short name (PAYLOA~1.DIA) can stand for a long runnable name.
    final shortName = RegExp(r'~\d').hasMatch(name);
    if (escaped ||
        shortName ||
        needsOpenConfirmation(displayName: path) ||
        needsOpenConfirmation(displayName: resolved) ||
        needsOpenConfirmation(displayName: decodedPath) ||
        needsOpenConfirmation(displayName: decodedResolved) ||
        needsOpenConfirmation(displayName: name) ||
        // A byte that is not valid text may be dropped by the system.
        (name.contains('�') && needsOpenConfirmation(displayName: name.replaceAll('�', '')))) {
      if (context == null || !context.mounted) return;
      if (!await confirmOpenRunnable(context, name, lockSignal: watch.signal)) return;
      // An encrypted box locked while the question was open: nothing is launched.
      if (watch.locked) return;
    }
    await launchUrl(target, mode: LaunchMode.externalApplication);
  } on Object catch (e) {
    debugPrint('Noted: opening a link failed: ${e.runtimeType}');
    _notice(messenger);
  } finally {
    watch.dispose();
  }
}

// The lock signals of the encrypted boxes that are open (a note editor with a
// [NoteEditorOptions.lockSignal] registers while it is mounted). A link to a
// program asks before it opens; if one of these boxes locks meanwhile, the
// question closes and the launch is dropped (invariant 3: the name shown may
// come from the box's content).
final List<Listenable> _lockSignals = [];

/// Registers [signal] (an encrypted box's) for the questions before opening
/// a link; the returned function takes it out again.
void Function() registerLinkLockSignal(Listenable signal) {
  _lockSignals.add(signal);
  return () => _lockSignals.remove(signal);
}

/// Listens to the registered lock signals for the length of one opening.
class _LockWatch {
  _LockWatch() : _watched = List.of(_lockSignals) {
    for (final s in _watched) {
      s.addListener(_fired);
    }
  }

  final List<Listenable> _watched;
  final _Pulse _pulse = _Pulse();

  /// A signal fired since this watch began.
  bool locked = false;

  /// Fires when a watched signal does; null when none is registered.
  Listenable? get signal => _watched.isEmpty ? null : _pulse;

  void _fired() {
    locked = true;
    _pulse.fire();
  }

  void dispose() {
    for (final s in _watched) {
      s.removeListener(_fired);
    }
  }
}

/// A lock signal that remembers it fired: a listener added later hears it too
/// (in a microtask). A dialog listens from its first build, a frame or more
/// after it was asked for, and a lock in between must still close it.
class _Pulse extends ChangeNotifier {
  bool _hasFired = false;

  void fire() {
    _hasFired = true;
    notifyListeners();
  }

  @override
  void addListener(VoidCallback listener) {
    super.addListener(listener);
    if (_hasFired) scheduleMicrotask(listener);
  }
}

/// The name of the file [path] stands for as the system will see it: fully
/// decoded first, then `.` and `..` segments (either separator) resolved, so an
/// escaped `..` (`%2e%2e`, `%252e%252e`) is resolved too. Falls back to the
/// decoded text if nothing is left.
String resolvedTargetName(String path) {
  final decoded = _fullyDecoded(path);
  final parts = <String>[];
  for (final segment in decoded.split(RegExp(r'[\\/]'))) {
    if (segment.isEmpty || segment == '.') continue;
    if (segment == '..') {
      if (parts.isNotEmpty) parts.removeLast();
      continue;
    }
    parts.add(segment);
  }
  return parts.isEmpty ? decoded : parts.last;
}

// The text with percent escapes decoded; as it is if it does not decode (a
// literal % in a path).
String _fullyDecoded(String s) {
  var current = s;
  for (var i = 0; i < 10; i++) {
    final next = _decoded(current);
    if (next == current) break;
    current = next;
  }
  return current;
}

// Decodes each run of valid %XX escapes and leaves a bad `%` (a lone one,
// `%zz`) as it is, so one bad escape does not stop the rest decoding. Bytes
// that are not valid UTF-8 become U+FFFD.
String _decoded(String s) => s.replaceAllMapped(RegExp(r'(?:%[0-9a-fA-F]{2})+'), (m) {
  final run = m[0]!;
  final bytes = [for (var i = 0; i < run.length; i += 3) int.parse(run.substring(i + 1, i + 3), radix: 16)];
  return utf8.decode(bytes, allowMalformed: true);
});

// An absolute path: a drive (X:\ or X:/), a share (\\ or //) or a root (/ or \).
bool _isAbsolutePath(String s) => RegExp(r'^([a-zA-Z]:[\\/]|[\\/])').hasMatch(s);

void _notice(ScaffoldMessengerState? messenger) {
  messenger?.showSnackBar(const SnackBar(content: Text("This link can't be opened.")));
}

/// Asks for a link address. Returns null if cancelled.
///
/// With [copyHandler], copy and cut in the address field go to it instead of
/// the clipboard (an encrypted box's secure copy; where it refuses, nothing
/// is copied and the address stays). [lockSignal] closes the dialog, with the
/// address cleared, when it fires. With [linkActions] (a click on an existing
/// link) it also offers Open link and Copy link; Copy link goes to
/// [copyHandler] when there is one. With [readOnly] the address is only shown,
/// with nothing that changes the note.
Future<LinkChoice?> showLinkDialog(
  BuildContext context, {
  required String initial,
  required bool canRemove,
  FutureOr<bool> Function(String text)? copyHandler,
  Listenable? lockSignal,
  bool privateInput = false,
  bool linkActions = false,
  bool readOnly = false,
}) {
  final hold = DialogHold(initial: initial, copyHandler: copyHandler, lockSignal: lockSignal);
  return showDialog<LinkChoice>(
    context: context,
    useRootNavigator: true,
    builder: (_) => _LinkDialog(
      hold: hold,
      canRemove: canRemove,
      privateInput: privateInput,
      linkActions: linkActions,
      readOnly: readOnly,
    ),
  ).whenComplete(hold.answered);
}

class _SecureCopyIntent extends Intent {
  const _SecureCopyIntent({required this.cut});

  final bool cut;
}

const Map<ShortcutActivator, Intent> _secureCopyShortcuts = {
  SingleActivator(LogicalKeyboardKey.keyC, control: true): _SecureCopyIntent(cut: false),
  SingleActivator(LogicalKeyboardKey.keyC, meta: true): _SecureCopyIntent(cut: false),
  SingleActivator(LogicalKeyboardKey.insert, control: true): _SecureCopyIntent(cut: false),
  SingleActivator(LogicalKeyboardKey.keyX, control: true): _SecureCopyIntent(cut: true),
  SingleActivator(LogicalKeyboardKey.keyX, meta: true): _SecureCopyIntent(cut: true),
  SingleActivator(LogicalKeyboardKey.delete, shift: true): _SecureCopyIntent(cut: true),
};

/// A one-way stand-in for [text] that tells whether the text changed, without
/// keeping it: a pending Cut that held the plaintext would outlive a lock
/// (invariant 3).
(int, int) textFingerprint(String text) => (text.length, Object.hash(text, text.length));

// Hands [text] to [handler] in the caller's synchronous frame, so the frame that
// waits for the answer never holds it. A throw is a refusal.
FutureOr<bool> _sendText(FutureOr<bool> Function(String text) handler, String text) {
  try {
    return handler(text);
  } on Object {
    return false;
  }
}

/// What a dialog takes from its host: the text it shows, the secure copy and the
/// lock signal. The dialog empties it when it closes. Flutter keeps the state of
/// the last text field it had, and with it the dialog's widgets, until another
/// field attaches; without this they would keep an encrypted box (invariant 3).
class DialogHold {
  /// Made when the dialog is asked for, not when it is built: a lock in between
  /// is heard ([lockSignal] tells a later listener too).
  DialogHold({required this.initial, this.copyHandler, Listenable? lockSignal}) : _host = lockSignal {
    if (lockSignal == null) return;
    this.lockSignal = _pulse;
    lockSignal.addListener(_locked);
  }

  Listenable? _host;
  final _Pulse _pulse = _Pulse();

  String initial;
  FutureOr<bool> Function(String text)? copyHandler;

  /// Fires when the host's does; null when it has none.
  Listenable? lockSignal;

  void _locked() {
    initial = '';
    _pulse.fire();
  }

  /// The dialog has its answer, and may still be drawn closing: the text goes
  /// and the host is let go, [copyHandler] stays so the field stays private.
  void answered() {
    initial = '';
    _host?.removeListener(_locked);
    _host = null;
  }

  void release() {
    answered();
    copyHandler = null;
    lockSignal = null;
  }
}

class _LinkDialog extends StatefulWidget {
  const _LinkDialog({
    required this.hold,
    required this.canRemove,
    this.privateInput = false,
    this.linkActions = false,
    this.readOnly = false,
  });

  final DialogHold hold;
  final bool canRemove;
  final bool privateInput;
  final bool linkActions;
  final bool readOnly;

  @override
  State<_LinkDialog> createState() => _LinkDialogState();
}

class _LinkDialogState extends State<_LinkDialog> {
  // Read-only, the caret is at the start, so a long address shows from there.
  late final TextEditingController _controller = TextEditingController(text: widget.hold.initial)
    ..selection = TextSelection(
      baseOffset: widget.readOnly ? widget.hold.initial.length : 0,
      extentOffset: widget.readOnly ? 0 : widget.hold.initial.length,
    );

  @override
  void initState() {
    super.initState();
    widget.hold.lockSignal?.addListener(_locked);
  }

  @override
  void dispose() {
    widget.hold.lockSignal?.removeListener(_locked);
    _controller.clear();
    _controller.dispose();
    widget.hold.release();
    super.dispose();
  }

  // The host locked: drop the address and go, without an answer.
  void _locked() {
    // Not now: the host may be locking from its build or unmounting.
    scheduleMicrotask(() {
      if (!mounted) return;
      _controller.clear();
      // Not `release()`: the last frame's field stays private.
      widget.hold.initial = '';
      _leave(context);
    });
  }

  // The waiting part keeps a fingerprint of the field, not its text: a lock
  // during the wait must be able to release it (invariant 3).
  Future<void> _handOver(bool cut) {
    final handler = widget.hold.copyHandler;
    final value = _controller.value;
    final selection = value.selection;
    if (handler == null || !selection.isValid || selection.isCollapsed) return Future<void>.value();
    return _afterCopy(cut && !widget.readOnly, selection, textFingerprint(value.text), _sendText(handler, selection.textInside(value.text)));
  }

  Future<void> _afterCopy(bool cut, TextSelection selection, (int, int) fingerprint, FutureOr<bool> pending) async {
    var copied = false;
    try {
      copied = await pending;
    } on Object {
      copied = false;
    }
    if (!cut || !copied || !mounted || textFingerprint(_controller.text) != fingerprint) return;
    final text = _controller.text;
    _controller.value = TextEditingValue(
      text: selection.textBefore(text) + selection.textAfter(text),
      selection: TextSelection.collapsed(offset: selection.start),
    );
  }

  // The pickers read other pages' titles and boxes: never from a dialog that
  // has any sign of being an encrypted box's.
  bool get _pickersOffered =>
      notedLinkHost != null && widget.hold.lockSignal == null && widget.hold.copyHandler == null && !widget.privateInput;

  // The page and box pickers: a link by id, so it survives a move or rename.
  Future<void> _pickPage() async {
    final host = notedLinkHost;
    if (host == null) return;
    final page = await pickPage(context, host);
    if (page == null || !mounted) return;
    final link = pageLinkFor(page);
    Navigator.of(context).pop(SetLink(link.href, text: link.text));
  }

  Future<void> _pickBox() async {
    final host = notedLinkHost;
    if (host == null) return;
    final box = await pickBox(context, host);
    if (box == null || !mounted) return;
    final link = boxLinkFor(box);
    Navigator.of(context).pop(SetLink(link.href, text: link.text));
  }

  // Copy link: the secure copy in an encrypted box (the dialog stays when it
  // refuses), the clipboard otherwise.
  bool _copying = false;

  Future<void> _copyLink() async {
    // Locked: nothing left to copy. One copy at a time.
    if (widget.hold.initial.isEmpty || _copying) return;
    _copying = true;
    final handler = widget.hold.copyHandler;
    var copied = false;
    try {
      if (handler != null) {
        copied = await handler(widget.hold.initial);
      } else {
        await Clipboard.setData(ClipboardData(text: widget.hold.initial));
        copied = true;
      }
    } on Object {
      copied = false;
    }
    _copying = false;
    // Only this dialog: it may have been closed while the copy was made, and it
    // stays mounted while it is drawn closing.
    if (copied && mounted && (ModalRoute.of(context)?.isCurrent ?? false)) Navigator.of(context).pop();
  }

  void _save() {
    final url = normalizeLink(_controller.text);
    Navigator.of(context).pop(url == null ? (widget.canRemove ? const RemoveLink() : null) : SetLink(url));
  }

  @override
  Widget build(BuildContext context) {
    final secure = widget.hold.copyHandler != null;
    final field = TextField(
      key: const ValueKey('link-address'),
      autofillHints: null,
      controller: _controller,
      autofocus: true,
      readOnly: widget.readOnly,
      // Read-only, all of it shows: where Open link goes.
      maxLines: widget.readOnly ? null : 1,
      keyboardType: TextInputType.url,
      // In an encrypted box the keyboard learns and suggests nothing from it.
      enableIMEPersonalizedLearning: !secure,
      enableSuggestions: !secure,
      autocorrect: !secure,
      decoration: const InputDecoration(labelText: 'Address', hintText: 'https://example.com'),
      onSubmitted: widget.readOnly ? null : (_) => _save(),
      contextMenuBuilder: secure
          ? (context, state) => AdaptiveTextSelectionToolbar.buttonItems(
              anchors: state.contextMenuAnchors,
              // Only what keeps the text in the field: the clipboard menu items
              // (and share, look up) would send it elsewhere; the keys go to the handler.
              buttonItems: [
                for (final item in state.contextMenuButtonItems)
                  if (_fieldMenuItems.contains(item.type)) item,
              ],
            )
          : (context, state) => AdaptiveTextSelectionToolbar.editableText(editableTextState: state),
    );
    return emptiedOnPop([_controller], _dialog(field, secure));
  }

  Widget _dialog(Widget field, bool secure) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      scrollable: widget.readOnly, // a very long address scrolls, the buttons stay
      title: Text(widget.readOnly ? 'Link' : widget.canRemove ? 'Edit link' : 'Insert link'),
      content: SizedBox(
        width: 360,
        child: secure
            ? Shortcuts(
                shortcuts: _secureCopyShortcuts,
                child: Actions(
                  actions: {
                    _SecureCopyIntent: CallbackAction<_SecureCopyIntent>(
                      onInvoke: (intent) {
                        unawaited(_handOver(intent.cut));
                        return null;
                      },
                    ),
                  },
                  child: field,
                ),
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  field,
                  // Never in an encrypted box: it has a lock signal, a secure copy and private input.
                  if (_pickersOffered && !widget.readOnly) ...[
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      children: [
                        OutlinedButton.icon(
                          key: const ValueKey('link-to-page'),
                          onPressed: _pickPage,
                          icon: const Icon(Icons.description_outlined),
                          label: const Text('Link to page'),
                        ),
                        OutlinedButton.icon(
                          key: const ValueKey('link-to-box'),
                          onPressed: _pickBox,
                          icon: const Icon(Icons.crop_square),
                          label: const Text('Link to box'),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
      ),
      actions: [
        if (widget.linkActions && (widget.canRemove || widget.readOnly)) ...[
          TextButton(
            key: const ValueKey('link-open'),
            onPressed: () => Navigator.of(context).pop(const OpenLink()),
            child: const Text('Open link'),
          ),
          TextButton(key: const ValueKey('link-copy'), onPressed: _copyLink, child: const Text('Copy link')),
        ],
        if (widget.canRemove)
          TextButton(
            key: const ValueKey('link-remove'),
            style: TextButton.styleFrom(foregroundColor: scheme.error),
            onPressed: () => Navigator.of(context).pop(const RemoveLink()),
            child: const Text('Remove link'),
          ),
        TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(widget.readOnly ? 'Close' : 'Cancel')),
        if (!widget.readOnly) FilledButton(key: const ValueKey('link-save'), onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}

/// Wraps a dialog's text field [controller] for a host that locks (an
/// encrypted box): when [hold]'s lock signal fires the text is cleared and the
/// dialog's route closes without an answer, and with its copy handler copy and
/// cut in the field go to it (the field's own menu is cut down to
/// [menuBuilder]). Without both it only passes [child] through. The dialog that
/// owns [hold] empties it when it closes.
class SecureFieldScope extends StatefulWidget {
  const SecureFieldScope({
    super.key,
    required this.controller,
    required this.hold,
    required this.child,
  });

  final TextEditingController controller;
  final DialogHold hold;
  final Widget child;

  /// The context menu for the field inside: the plain one, or with
  /// [copyHandler] one without the items that would send the text elsewhere.
  static EditableTextContextMenuBuilder menuBuilder(bool secure) => secure
      ? (context, state) => AdaptiveTextSelectionToolbar.buttonItems(
          anchors: state.contextMenuAnchors,
          buttonItems: [
            for (final item in state.contextMenuButtonItems)
              if (_fieldMenuItems.contains(item.type)) item,
          ],
        )
      : (context, state) => AdaptiveTextSelectionToolbar.editableText(editableTextState: state);

  @override
  State<SecureFieldScope> createState() => _SecureFieldScopeState();
}

class _SecureFieldScopeState extends State<SecureFieldScope> {
  @override
  void initState() {
    super.initState();
    widget.hold.lockSignal?.addListener(_locked);
  }

  @override
  void dispose() {
    widget.hold.lockSignal?.removeListener(_locked);
    super.dispose();
  }

  void _locked() {
    // Not now: the host may be locking from its build or unmounting.
    scheduleMicrotask(() {
      if (!mounted) return;
      widget.controller.clear();
      widget.hold.initial = '';
      _leave(context);
    });
  }

  // As in the link dialog: the wait keeps a fingerprint, not the text.
  Future<void> _handOver(bool cut) {
    final handler = widget.hold.copyHandler;
    final value = widget.controller.value;
    final selection = value.selection;
    if (handler == null || !selection.isValid || selection.isCollapsed) return Future<void>.value();
    return _afterCopy(cut, selection, textFingerprint(value.text), _sendText(handler, selection.textInside(value.text)));
  }

  Future<void> _afterCopy(bool cut, TextSelection selection, (int, int) fingerprint, FutureOr<bool> pending) async {
    var copied = false;
    try {
      copied = await pending;
    } on Object {
      copied = false;
    }
    if (!cut || !copied || !mounted) return;
    final controller = widget.controller;
    final text = controller.text;
    if (textFingerprint(text) != fingerprint) return;
    controller.value = TextEditingValue(
      text: selection.textBefore(text) + selection.textAfter(text),
      selection: TextSelection.collapsed(offset: selection.start),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.hold.copyHandler == null) return widget.child;
    return Shortcuts(
      shortcuts: _secureCopyShortcuts,
      child: Actions(
        actions: {
          _SecureCopyIntent: CallbackAction<_SecureCopyIntent>(
            onInvoke: (intent) {
              unawaited(_handOver(intent.cut));
              return null;
            },
          ),
        },
        child: widget.child,
      ),
    );
  }
}

/// Takes the dialog's route off a frame after a lock cleared its fields, so
/// the frames that draw it closing show them empty. A hidden window draws no
/// frames by itself, so both the frame that takes it off and the one that
/// draws the page without it are asked for.
void _leave(BuildContext context) {
  final route = ModalRoute.of(context);
  if (route == null || !route.isActive) return;
  final nav = Navigator.of(context);
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (route.isActive) nav.removeRoute(route);
    _askFrame();
  });
  _askFrame();
}

void _askFrame() {
  final binding = WidgetsBinding.instance;
  binding.framesEnabled ? binding.scheduleFrame() : binding.scheduleForcedFrame();
}

/// Empties [controllers] as a route closes by any way (a button, Escape, a tap
/// outside, the system's back), so the frames that draw it closing, and the
/// text field Flutter keeps after it, hold nothing. The answer is read from
/// the controllers before the route pops.
Widget emptiedOnPop(List<TextEditingController> controllers, Widget child) => PopScope(
  onPopInvokedWithResult: (didPop, _) {
    if (!didPop) return;
    for (final c in controllers) {
      c.clear();
    }
  },
  child: child,
);

/// The image formats pasted beside a note rather than into it.
const Set<String> pastedImageExtensions = {'png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp'};

/// The images on the clipboard, or none.
Future<List<IncomingFile>> clipboardImages() async {
  try {
    final files = await FileClipboard.read();
    return [
      for (final f in files)
        if (pastedImageExtensions.contains(f.extension)) f,
    ];
  } on Object {
    return const [];
  }
}

/// Routes the editor's own link opening (a click on a link in the editor or in
/// the light view) through [openLink], so a link to a program asks first too.
/// Also sends every way into appflowy's link menu (its toolbar item, its
/// default link span, its shortcut) to Noted's own link dialog on the note
/// that has the caret: appflowy's menu is never shown (invariant 3).
void installLinkGuard() {
  showLinkMenuOverride = (context, editor, selection, isHref) {
    final target = NoteCommandFocus.active.value;
    if (target != null && target.canInsert && identical(target.commandEditor, editor)) {
      unawaited(target.editLink());
    }
  };
  editorLaunchUrl = (href) async {
    if (href == null) return false;
    final trimmed = href.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri == null) return false;
    // The target goes as it is: [openLink] tells a bare word (a web address)
    // from a path (a file, asked about if it runs) itself.
    await openLink(trimmed);
    return true;
  };
}

// A context under a Navigator, for a question when the caller has none.
BuildContext? _navigatorContext() {
  BuildContext? found;
  void visit(Element e) {
    if (found != null) return;
    if (e is StatefulElement && e.state is NavigatorState) {
      found = e;
      return;
    }
    e.visitChildren(visit);
  }

  WidgetsBinding.instance.rootElement?.visitChildren(visit);
  return found;
}

// What an address field's menu keeps when copy and cut are the handler's.
const Set<ContextMenuButtonType> _fieldMenuItems = {
  ContextMenuButtonType.paste,
  ContextMenuButtonType.selectAll,
  ContextMenuButtonType.delete,
};
