// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The Try step of a guide page, as data: where it starts, the one action and
// what it does. The page's Try line is [TryStep.line], and
// getting_started_try_test.dart does every step on the shipped `.zip`.

/// Where a step's action starts.
sealed class TryStart {
  const TryStart();
}

/// Nothing is selected and nothing is typed in.
final class FromNothing extends TryStart {
  const FromNothing();
}

/// The caret is in the note [boxId], in the line that starts with [line].
final class FromTyping extends TryStart {
  const FromTyping(this.boxId, this.line);

  final String boxId;
  final String line;
}

/// A window opened with the page, closed first with its button [key], which the
/// page's sentences name.
final class FromClosedWindow extends TryStart {
  const FromClosedWindow(this.key);

  final String key;
}

/// A part of the action: a command of the registry, or one of the few
/// gestures that no command does.
sealed class TryAction {
  const TryAction();
}

/// The command [id], from its toolbar button, or from the menu bar's [menu]
/// (a submenu of it: [submenu]).
final class RunCommand extends TryAction {
  const RunCommand(this.id, {this.menu, this.submenu});

  final String id;
  final String? menu;
  final String? submenu;
}

/// A press on the button with [key], drawn on a box or in the dialog the step
/// opened.
final class Press extends TryAction {
  const Press(this.key);

  final String key;
}

/// A press on the link that reads [text], with Ctrl held.
final class FollowLink extends TryAction {
  const FollowLink(this.text);

  final String text;
}

/// A drag of [boxId] by its grip.
final class DragGrip extends TryAction {
  const DragGrip(this.boxId, this.dx, this.dy);

  final String boxId;
  final double dx;
  final double dy;
}

/// A circle drawn on the page, around ([x], [y]).
final class DrawCircle extends TryAction {
  const DrawCircle(this.x, this.y, this.radius);

  final double x;
  final double y;
  final double radius;
}

/// [text] typed, then Enter if [enter].
final class TypeText extends TryAction {
  const TypeText(this.text, {this.at = const AtCaret(), this.enter = false});

  final String text;
  final TypeAt at;
  final bool enter;
}

/// Where [TypeText] types.
sealed class TypeAt {
  const TypeAt();
}

/// Where the keyboard already is.
final class AtCaret extends TypeAt {
  const AtCaret();
}

/// An empty spot of the page, clicked first.
final class AtSpot extends TypeAt {
  const AtSpot(this.x, this.y);

  final double x;
  final double y;
}

/// A cell of a Sheet box, clicked first: [column] and [row] count from 0.
final class AtCell extends TypeAt {
  const AtCell(this.boxId, this.column, this.row);

  final String boxId;
  final int column;
  final int row;
}

/// The field with [key].
final class InField extends TypeAt {
  const InField(this.key);

  final String key;
}

/// What a step leaves, on the saved page or on the screen.
sealed class Expected {
  const Expected();
}

/// The page [pageId] is open.
final class PageOpened extends Expected {
  const PageOpened(this.pageId);

  final String pageId;
}

/// One box of [typeId] more than before, its data holding [holding].
final class BoxAdded extends Expected {
  const BoxAdded(this.typeId, {this.holding = ''});

  final String typeId;
  final String holding;
}

/// The box [boxId] is further right.
final class BoxMovedRight extends Expected {
  const BoxMovedRight(this.boxId);

  final String boxId;
}

/// One block of [type] more in the note [boxId].
final class BlockAdded extends Expected {
  const BlockAdded(this.boxId, this.type);

  final String boxId;
  final String type;
}

/// One stroke more on the page.
final class StrokeAdded extends Expected {
  const StrokeAdded();
}

/// The Sheet box [boxId] holds the number [value] in the cell at [column] and
/// [row], and the formula in the cell at [totalRow] of that column gives
/// [total].
final class CellTyped extends Expected {
  const CellTyped(this.boxId, this.column, this.row, this.value, {required this.totalRow, required this.total});

  final String boxId;
  final int column;
  final int row;
  final num value;
  final int totalRow;
  final num total;
}

/// The flow box [boxId] is saved showing [view], and lists [titles].
final class FlowShows extends Expected {
  const FlowShows(this.boxId, this.view, this.titles);

  final String boxId;
  final String view;
  final List<String> titles;
}

/// The box [boxId] fills the page (Focus view).
final class InFocusView extends Expected {
  const InFocusView(this.boxId);

  final String boxId;
}

/// The search lists the page [pageId].
final class SearchLists extends Expected {
  const SearchLists(this.pageId);

  final String pageId;
}

/// The text file an export wrote holds [holding].
final class BoxExported extends Expected {
  const BoxExported(this.holding);

  final String holding;
}

/// A page under [parentId] that wasn't there.
final class SubpageAdded extends Expected {
  const SubpageAdded(this.parentId);

  final String parentId;
}

/// A new page that holds a box of [typeId].
final class NewPageWith extends Expected {
  const NewPageWith(this.typeId);

  final String typeId;
}

/// A `.zip` of the binder, with the open page in it.
final class ZipSaved extends Expected {
  const ZipSaved();
}

/// The box [boxId] has no recorded other version, and still reads [text].
final class ConflictSettled extends Expected {
  const ConflictSettled(this.boxId, this.text);

  final String boxId;
  final String text;
}

/// One Try step: the [line] the page shows after "Try: ", and what it does.
final class TryStep {
  const TryStep(this.line, {this.start = const FromNothing(), required this.actions, required this.expect});

  final String line;
  final TryStart start;

  /// The one action, in the parts a test does it in.
  final List<TryAction> actions;
  final Expected expect;
}
