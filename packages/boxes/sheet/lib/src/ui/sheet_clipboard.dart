// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart';

import '../../sheet_model.dart';
import 'sheet_selection.dart';

/// What the clipboard has for a paste: cells to copy, cells to move, or none,
/// because the cut or the copy it waited for was stopped by another edit.
enum ClipSource { copied, cut, lost }

/// A cut, a copy or a paste, from the key press until it is done.
final class ClipboardTurn {
  ClipboardTurn._(this.boxId, this._sheet, this.selection, this._source);

  final String boxId;

  /// What was selected when it was asked for.
  final SheetSelection selection;

  // The sheet as it was then, with what the operations before this one wrote.
  Worksheet _sheet;

  // As it was then, but for what the operations before this one did.
  ClipSource _source;

  /// Whether a paste of [clip], or of other text, in [data] does what it was
  /// asked for: another edit since can have made a move a copy.
  bool mayPaste(SheetClip? clip, SheetData data) =>
      _source != ClipSource.lost && (clip == null || clip.movesIn(data) == (_source == ClipSource.cut));

  /// Where its sheet is in [data], if only those operations changed it.
  int? placeIn(SheetData data) {
    final at = data.indexOf(_sheet.id);
    return at >= 0 && data.sheets[at] == _sheet ? at : null;
  }
}

/// The clipboard operations of all Sheet boxes, one after another: each finds
/// what the one before it left.
final class ClipboardTurns {
  final List<ClipboardTurn> _turns = [];
  Future<void>? _last;

  /// Does [step] for what is selected in box [boxId] when the operations before
  /// it are done, also when one failed. [isCut] is whether a paste would move
  /// cells now.
  Future<void> add(
    String boxId,
    Worksheet sheet,
    SheetSelection selection, {
    required bool isCut,
    required Future<void> Function(ClipboardTurn turn) step,
  }) async {
    // What another edit changed since is for the paste to find.
    final before = _turns.where((turn) => turn.boxId == boxId).lastOrNull?._source;
    final turn = ClipboardTurn._(boxId, sheet, selection, before ?? (isCut ? ClipSource.cut : ClipSource.copied));
    final last = _last, done = Completer<void>();
    _last = done.future;
    _turns.add(turn);
    if (last != null) await last;
    try {
      await step(turn);
    } finally {
      _turns.remove(turn);
      if (identical(_last, done.future)) _last = null;
      done.complete();
    }
  }

  /// The clipboard has cells of box [boxId], which only that box can move.
  void took(String boxId, {required bool isCut}) {
    for (final turn in _turns) {
      turn._source = isCut && turn.boxId == boxId ? ClipSource.cut : ClipSource.copied;
    }
  }

  /// Another edit stopped a cut or a copy: a paste after it has nothing.
  Null lost() {
    for (final turn in _turns) {
      turn._source = ClipSource.lost;
    }
  }

  /// An operation made [now] of what box [boxId] had: no other edit for those
  /// that wait. With [endsCut] the cells that were cut have their new place, so
  /// the next paste copies them.
  void wrote(String boxId, SheetData was, SheetData now, {required bool endsCut}) {
    for (final turn in _turns) {
      if (endsCut && turn.boxId == boxId && turn._source == ClipSource.cut) turn._source = ClipSource.copied;
      if (turn.boxId != boxId || turn.placeIn(was) == null) continue;
      final at = now.indexOf(turn._sheet.id);
      if (at >= 0) turn._sheet = now.sheets[at];
    }
  }
}

/// Whether the clipboard still holds the cells that were last put on it.
abstract final class SheetClipboard {
  /// Reads the number of the clipboard's last change; its null says that the
  /// clipboard isn't Noted's. Another program can copy the same text, so without
  /// the number of the last copy a paste is of the clipboard's text. The app
  /// sets it. It is null itself where the platform has no such number (a
  /// browser, Linux): there the same text without HTML is taken for the copy, as
  /// Noted never writes HTML.
  static Future<int?> Function()? changeCount;

  /// The clipboard's HTML, or null. The app sets it.
  static Future<String?> Function() readHtml = () async => null;

  // Whether the clipboard had the last copy after the write, and its number then.
  static bool _isKept = false;
  static int? _taken;

  static Future<bool> _isUnchanged() async =>
      _isKept && (changeCount == null ? !await _hasHtml() : await _count() == _taken);

  // Whether a paste can have the cells of [clip] themselves: the clipboard has
  // its text as Noted wrote it, without HTML, under one number, which can be that
  // of a copy another program made since the write. Only one of the same text
  // without HTML isn't told apart.
  static Future<bool> _took(SheetClip clip) async {
    _isKept = false;
    final count = _taken = await _count();
    return _isKept =
        (changeCount == null || count != null) && await _has(clip) && (changeCount == null || await _count() == count);
  }

  static Future<bool> _has(SheetClip clip) async {
    try {
      final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
      return text != null && clip.matches(text) && (await readHtml() ?? '').trim().isEmpty;
    } on Object {
      return false;
    }
  }

  static Future<bool> _hasHtml() async {
    try {
      return (await readHtml() ?? '').trim().isNotEmpty;
    } on Object {
      return false;
    }
  }

  static Future<int?> _count() async {
    try {
      return await changeCount?.call();
    } on Object {
      return null;
    }
  }
}

/// Puts [range] on the clipboard, for a cut or a copy; else null, and [onRefused] has why.
Future<SheetClip?> copyToClipboard(
  ShownValues shown,
  CellRange range, {
  required bool hasResults,
  required bool isCut,
  required void Function(String why) onRefused,
}) async {
  SheetClip? refuse(String why) {
    onRefused(why);
    return null;
  }

  final clip = copyCells(shown, range);
  if (clip == null) return refuse('Select fewer cells to copy.');
  // Without results the text would have "…" for each formula.
  if (!hasResults && clip.cells.values.any((cell) => cell.engineContent is FormulaContent)) {
    return refuse("These cells can't be copied: their formulas have no results.");
  }
  if (await _put(clip, isCut: isCut)) {
    // A paste of cells that aren't kept has the text alone: a cut that would
    // lose more is none.
    if (!await SheetClipboard._took(clip) && isCut && !clip.textHasAll) {
      return refuse("The clipboard can't be used now. Nothing was cut.");
    }
    return clip;
  }
  return refuse("The clipboard can't be used now. Nothing was copied.");
}

// Whether the clipboard took [clip]: not while another program holds it.
Future<bool> _put(SheetClip clip, {required bool isCut}) async {
  try {
    await Clipboard.setData(ClipboardData(text: clip.text));
    // Flutter's macOS side says that it wrote also when it couldn't.
    if (!isCut || defaultTargetPlatform != TargetPlatform.macOS) return true;
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    return text != null && clip.matches(text);
  } on Exception {
    return false;
  }
}

/// The text on the clipboard; empty when there is none, or another program
/// holds it. [isOurs] says that, as far as the platform tells, the clipboard
/// didn't change since a Sheet box last put cells on it.
Future<({String text, bool isOurs})> textOnClipboard() async {
  try {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';
    return (text: text, isOurs: await SheetClipboard._isUnchanged());
  } on Exception {
    return (text: '', isOurs: false);
  }
}
