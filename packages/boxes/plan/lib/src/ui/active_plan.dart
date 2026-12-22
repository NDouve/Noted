// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart' show BoxCodec, BoxRecord, RawJson;

import '../../plan_model.dart';
import '../model/plan_geometry.dart' show normalizeAngle;
import '../model/plan_limits.dart' show refusalMessage;
import '../model/plan_snapshot.dart' show oneLine;
import 'live_record.dart';
import 'plan_frame.dart';
import 'plan_hits.dart';
import 'plan_look.dart';
import 'plan_machine.dart';
import 'plan_navigation.dart';
import 'plan_scene.dart';
import 'plan_summary.dart';
import 'plan_viewport.dart';

/// A line for the user over the plan, until the next press or edit.
@immutable
final class PlanNotice {
  const PlanNotice(this.text, {this.isProblem = false, this.actionLabel, this.action});

  final String text;

  /// Something wasn't done.
  final bool isProblem;

  /// What a button beside it says, and does.
  final String? actionLabel;
  final VoidCallback? action;
}

/// What a field on the plan is for.
sealed class PlanTextTarget {
  const PlanTextTarget();
}

/// A name for the closed room around [inside].
final class NewRoomName extends PlanTextTarget {
  const NewRoomName(this.inside);

  final PlanPoint inside;
}

final class RoomName extends PlanTextTarget {
  const RoomName(this.id);

  final String id;
}

final class SymbolLabel extends PlanTextTarget {
  const SymbolLabel(this.id);

  final String id;
}

/// A number, so it isn't written for the user as a name is.
final class WallLength extends PlanTextTarget {
  const WallLength(this.id);

  final String id;
}

/// The field that is open on the plan, and what is typed in it.
final class PlanTextEntry {
  PlanTextEntry._(this.target, this.start)
    : controller = TextEditingController.fromValue(
        TextEditingValue(
          text: start,
          selection: TextSelection(baseOffset: 0, extentOffset: start.length),
        ),
      );

  final PlanTextTarget target;

  /// The text it began with.
  final String start;

  final TextEditingController controller;

  bool get isNumber => target is WallLength;

  String get label => switch (target) {
    NewRoomName() || RoomName() => 'Room name',
    SymbolLabel() => 'Label',
    WallLength() => 'Wall length',
  };
}

/// A plan while it is edited in Focus view: its data, the tool, the selection,
/// and one method for each thing the user can do. A key, a button and a panel
/// call the same method.
///
/// It tells its listeners about all of that; what follows the pointer is told
/// by [input].
final class ActivePlan extends ChangeNotifier {
  ActivePlan({
    required this.boxId,
    required BoxCodec<PlanData> codec,
    required PlanData data,
    required this.view,
    required PlanNavigation navigation,
    required this._canvas,
    this._pencilOnly,
    this._onAnnounce,
  }) : _live = LiveRecord(codec),
       _scene = PlanScene(data) {
    _live.own = _record;
    input = PlanMachine(this, navigation);
    _offerRemoval();
  }

  /// One step of the Zoom tool.
  static const double zoomStep = 1.25;

  final String boxId;
  final PlanViewController view;

  /// The pointers and the previews.
  late final PlanMachine input;

  final LiveRecord _live;
  final CanvasController _canvas;
  final ValueListenable<bool>? _pencilOnly;
  final void Function(String words)? _onAnnounce;
  final PlanTexts _texts = PlanTexts();

  PlanScene _scene;
  PlanLook? _look;
  PlanFrame? _frame;
  PlanHits? _hits;
  bool _writing = false;
  bool _isDisposed = false;

  /// The page the plan is on.
  CanvasController get canvas => _canvas;

  PlanData get data => _scene.data;
  PlanScene get scene => _scene;

  /// A finger pans instead of drawing.
  bool get pencilOnly => _pencilOnly?.value ?? false;

  /// The colors and text styles it is drawn in.
  set look(PlanLook value) => _look = value;

  /// The handles have the size for fingers.
  bool isTouch = false;

  /// What the view shows now.
  PlanFrame get frame {
    final last = _frame, look = _look!;
    if (last != null &&
        identical(last.scene, _scene) &&
        last.viewport == view.viewport &&
        last.look == look &&
        last.marks == _selection &&
        listEquals(last.keptClear, input.turnArea)) {
      return last;
    }
    _hits = null;
    return _frame = PlanFrame(
      scene: _scene,
      viewport: view.viewport,
      marks: _selection,
      look: look,
      texts: _texts,
      keptClear: input.turnArea,
    );
  }

  PlanHits get hits {
    final frame = this.frame;
    return _hits ??= PlanHits(frame);
  }

  RawJson? get _record => switch (_canvas.page.node(boxId)) {
    BoxRecord(:final data) => data,
    _ => null,
  };

  /// Tells the listeners, after the frame while one is built.
  void _tell() {
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance
        ..addPostFrameCallback((_) {
          if (!_isDisposed) notifyListeners();
        })
        ..scheduleFrame();
    } else if (!_isDisposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _isDisposed = true;
    _endText();
    input.dispose();
    _texts.dispose();
    super.dispose();
  }

  /// Says [words] to assistive technology.
  void announce(String words) => _onAnnounce?.call(words);

  // Notices ---------------------------------------------------------------------

  PlanNotice? _notice;
  PlanNotice? _offer;

  // What a notice offers to delete.
  PlanMarks? _doomed;

  /// What the user is told; what can't be saved is offered for removal while
  /// there is nothing else.
  PlanNotice? get notice => _notice ?? _offer;

  void dismissNotice() {
    if (_notice == null) return;
    _notice = null;
    _tell();
  }

  /// Closes what shows: the offer to remove too, until the next edit that is
  /// refused for it.
  void closeNotice() {
    if (_notice == null) _offer = null;
    _notice = null;
    _tell();
  }

  void _say(PlanNotice notice) {
    _doomed = null;
    _notice = notice;
    announce(notice.text);
    _tell();
  }

  /// Says why something wasn't done.
  void refuse(String why) => _say(PlanNotice(why, isProblem: true));

  // Another selection, or another plan: the question isn't about it.
  void _dropQuestion() {
    if (_doomed == null) return;
    _doomed = null;
    _notice = null;
  }

  void _offerRemoval() {
    final count = data.unwritableCount;
    _offer = count == 0 || data.hasUnwritableField
        ? null
        : PlanNotice(
            '${countOf(count, 'item')} can\'t be saved, so this plan can\'t be changed. '
            'Removing ${count == 1 ? 'it' : 'them'} can\'t be undone.',
            isProblem: true,
            actionLabel: 'Remove',
            action: removeUnwritable,
          );
  }

  // Data ------------------------------------------------------------------------

  /// Takes the page's [data] for the box, when it isn't what was written here.
  void load(PlanData data) {
    final raw = _record;
    if (raw != null && identical(raw, _live.own)) return;
    _live.own = raw;
    if (data != this.data) _loaded(data);
  }

  // The plan changed under the user.
  void _loaded(PlanData data) {
    final wasBusy = input.isBusy;
    _take(data);
    input.reset();
    var dropped = wasBusy ? 'The plan changed, so what you were drawing was dropped.' : null;
    if (_text case final entry? when entry.isNumber || !_isThere(entry.target)) {
      _endText();
      dropped = 'The plan changed, so what you were typing was dropped.';
    }
    if (dropped != null) _say(PlanNotice(dropped));
    _tell();
  }

  void _take(PlanData data) {
    final old = this.data;
    _dropQuestion();
    _scene = PlanScene(data);
    _prune(old);
    _offerRemoval();
  }

  /// Runs [change] on the page's data and writes what comes of it as one undo
  /// step. Null when it wasn't run: the page has other data, which is shown
  /// now, or takes no edit.
  ///
  /// [done] says to assistive technology what an edit without a note did.
  PlanOutcome? edit(PlanOutcome Function(PlanCommands commands) change, {String? done}) => _edit(change, done: done);

  PlanOutcome? _edit(PlanOutcome Function(PlanCommands commands) change, {String? done, bool isText = false}) {
    if (_writing || _isDisposed) return null;
    _writing = true;
    try {
      _notice = null;
      switch (_live.check(_canvas, boxId, data)) {
        case LiveState.blocked:
          input.reset();
          refuse('This plan can\'t be changed now.');
          return null;
        case LiveState.changed:
          _loaded(_live.outside!);
          // A name is for the one item, if that is still there.
          if (!isText || _text == null) {
            if (_notice == null) _say(const PlanNotice('The plan changed. Try again.'));
            return null;
          }
        case LiveState.same:
          break;
      }
      final outcome = change(PlanCommands(data));
      switch (outcome) {
        case PlanRefused():
          _refused(outcome);
        case PlanUnchanged():
          break;
        case PlanChanged(:final data, :final undo, :final note):
          final record = _canvas.editBox(boxId, data, undo: undo);
          if (record == null) {
            refuse('This plan can\'t be changed now.');
            return null;
          }
          _live.own = record.data;
          _take(data);
          if (note != null) {
            _say(PlanNotice(note));
          } else if (done != null) {
            announce(done);
          }
      }
      return outcome;
    } finally {
      _writing = false;
      _tell();
    }
  }

  void _refused(PlanRefused outcome) {
    if (outcome.reason == PlanRefusalReason.unwritable) _offerRemoval();
    // The offer to remove says why too.
    if (outcome.reason == PlanRefusalReason.unwritable && _offer != null) {
      announce(_offer!.text);
      _tell();
    } else {
      refuse(outcome.message);
    }
  }

  bool _changes(PlanOutcome Function(PlanCommands commands) change, {String? done}) =>
      edit(change, done: done) is PlanChanged;

  // An edit from a key or a button: what was under way is over.
  bool _act(PlanOutcome Function(PlanCommands commands) change, {String? done}) {
    if (!_ready()) return false;
    return _changes(change, done: done);
  }

  // Ends what is open before something else is done.
  bool _ready() {
    input.settle();
    return commitText();
  }

  /// Whether the plan takes edits of [layer]; else says why, with a way to
  /// change that.
  bool canDrawOn(PlanLayer layer) {
    if (!_takesEdits(const [])) return false;
    final state = data.layer(layer), name = layer.name;
    if (state.visible && !state.locked) return true;
    _say(
      state.visible
          ? PlanNotice(
              'The $name layer is locked.',
              isProblem: true,
              actionLabel: 'Unlock',
              action: () => setLayer(layer, locked: false),
            )
          : PlanNotice(
              'The $name layer is hidden.',
              isProblem: true,
              actionLabel: 'Show',
              action: () => setLayer(layer, visible: true),
            ),
    );
    return false;
  }

  /// Whether the selection can move; else says why.
  bool canMove() {
    if (_selection.selected.isEmpty) {
      if (_selection.places.isNotEmpty) refuse(refusalMessage(PlanRefusalReason.unusableItem));
      return false;
    }
    return _takesEdits(_selection.selected);
  }

  // A move by nothing is refused for what any other would be.
  bool _takesEdits(Iterable<String> ids) {
    if (PlanCommands(data).move(ids, 0, 0) case final PlanRefused outcome) {
      _refused(outcome);
      return false;
    }
    return true;
  }

  // Tools -----------------------------------------------------------------------

  PlanTool _tool = PlanTool.select;
  SymbolKind _symbolKind = SymbolKind.table;
  double _symbolAngle = 0;
  bool _symbolMirrored = false;
  bool _snapping = true;
  bool _adds = false;
  String? _assigning;

  PlanTool get tool => _tool;

  /// Picks [tool]. What was under way is dropped, and a name that was typed is
  /// kept.
  void setTool(PlanTool tool) {
    if (!_ready()) return;
    _notice = null;
    _assigning = null;
    input.reset();
    _doomed = null;
    if (tool != PlanTool.select) _selection = const PlanMarks();
    if (tool != _tool) announce('${toolName(tool)} tool');
    _tool = tool;
    _tell();
  }

  /// The symbol the Symbol tool places.
  SymbolKind get symbolKind => _symbolKind;
  double get symbolAngle => _symbolAngle;
  bool get symbolMirrored => _symbolMirrored;

  /// Picks the Symbol tool, for [kind].
  void setSymbol(SymbolKind kind) {
    _symbolKind = kind;
    _symbolAngle = 0;
    _symbolMirrored = false;
    setTool(PlanTool.symbol);
  }

  /// Whether points snap. Alt turns it off for as long as it is held.
  bool get snapping => _snapping;
  set snapping(bool value) {
    _snapping = value;
    input.refresh();
    _tell();
  }

  /// Whether a press adds to the selection, as it does with Shift.
  bool get adds => _adds;
  set adds(bool value) {
    _adds = value;
    _tell();
  }

  // Selection -------------------------------------------------------------------

  PlanMarks _selection = const PlanMarks();
  (PlanScene, PlanMarks, Rect?)? _bounds;

  PlanMarks get selection => _selection;

  /// The one selected item, when it is a wall.
  PlanWall? get selectedWall {
    final item = _selection.length == 1 && _selection.selected.isNotEmpty ? data[_selection.selected.first] : null;
    return item is PlanWall ? item : null;
  }

  /// Around the selected items that have a place of their own, in meters; its
  /// top is the lowest y.
  Rect? get selectionBounds {
    final known = _bounds;
    if (known != null && identical(known.$1, _scene) && identical(known.$2, _selection)) return known.$3;
    final bounds = switch (PlanCommands(data).boundsOf(_selection.selected)) {
      null => null,
      (final low, final high) => Rect.fromLTRB(low.x, low.y, high.x, high.y),
    };
    _bounds = (_scene, _selection, bounds);
    return bounds;
  }

  /// What a rotation turns about.
  PlanPoint? get selectionCenter => switch (selectionBounds) {
    null => null,
    final bounds => PlanPoint(bounds.center.dx, bounds.center.dy),
  };

  /// Selects the items with [ids] and the unusable entries at [places], of the
  /// ones that show and aren't locked.
  void select(Iterable<String> ids, {Iterable<PlanPlace> places = const []}) {
    final wanted = ids.toSet(), wantedPlaces = places.toSet();
    selectShapes([
      for (final shape in _scene.shapes)
        if (shape is UnusableShape ? wantedPlaces.contains(shape.place) : wanted.contains(shape.id)) shape,
    ]);
  }

  /// Selects [shapes]; with [adds] beside what is selected, and with [toggles]
  /// the ones that are selected no more.
  void selectShapes(Iterable<PlanShape> shapes, {bool adds = false, bool toggles = false}) {
    final keeps = adds || toggles;
    final ids = {if (keeps) ..._selection.selected}, places = {if (keeps) ..._selection.places};
    for (final shape in shapes) {
      if (shape.layer case final layer? when data.layer(layer).locked) continue;
      if (shape is UnusableShape) {
        if (!places.add(shape.place) && toggles) places.remove(shape.place);
      } else {
        if (!ids.add(shape.id) && toggles) ids.remove(shape.id);
      }
    }
    _setSelection(PlanMarks(selected: ids, places: places));
  }

  void _setSelection(PlanMarks next) {
    if (next == _selection) return;
    _dropQuestion();
    _selection = next;
    if (next.length == 1) {
      final shape = _scene.shapes.where(next.isSelected).firstOrNull;
      if (shape != null) announce('${shapeLabel(shape, data)}, selected');
    } else if (next.length > 1) {
      announce('${countOf(next.length, 'item')} selected');
    }
    _tell();
  }

  void clearSelection() => _setSelection(const PlanMarks());

  /// Every item that shows and isn't locked.
  void selectAll() {
    if (_tool != PlanTool.select) setTool(PlanTool.select);
    if (!_ready()) return;
    selectShapes(_scene.shapes.where((shape) => shape is! UnusableShape));
  }

  /// Selects the next item alone, or the one before. False past the last one:
  /// nothing is selected then.
  bool selectNext({bool isBack = false}) {
    if (!_ready()) return false;
    final open = [
      for (final shape in _scene.shapes)
        if (shape.layer == null || !data.layer(shape.layer!).locked) shape,
    ];
    final last = isBack ? open.indexWhere(_selection.isSelected) : open.lastIndexWhere(_selection.isSelected);
    final next = isBack ? (last < 0 ? open.length : last) - 1 : last + 1;
    if (next < 0 || next >= open.length) {
      clearSelection();
      return false;
    }
    selectShapes([open[next]]);
    return true;
  }

  // Drops what is gone, or can't be selected any more, since [old].
  void _prune(PlanData old) {
    if (_selection.isEmpty) return;
    bool isOpen(PlanLayer layer) => data.layer(layer).visible && !data.layer(layer).locked;
    _selection = PlanMarks(
      selected: {
        for (final id in _selection.selected)
          if (data[id] case final item? when isOpen(item.layer)) id,
      },
      places: {
        for (final place in _selection.places)
          // A place says which entry it is only while the list is as it was.
          if (identical(data.itemsOf(place.list), old.itemsOf(place.list)) ||
              listEquals(data.itemsOf(place.list), old.itemsOf(place.list)))
            place,
      },
    );
  }

  // Edits -----------------------------------------------------------------------

  /// Adds a wall; its ends are in meters.
  bool addWall(PlanPoint a, PlanPoint b) =>
      _changes((commands) => commands.addWall(a, b), done: 'Wall added, ${data.labels.length(a.distanceTo(b))}');

  bool addOpening(OpeningKind kind, String wall, double offset) {
    if (!canDrawOn(PlanLayer.structure)) return false;
    return _created(
      edit(
        (commands) => commands.addOpening(kind, wall, offset: offset),
        done: '${kind == OpeningKind.door ? 'Door' : 'Window'} added',
      ),
    );
  }

  /// Places a symbol of [symbolKind].
  bool addSymbol(PlanPoint at) {
    if (!canDrawOn(_symbolKind.layer)) return false;
    return _created(
      edit(
        (commands) => commands.addSymbol(_symbolKind, at, angle: _symbolAngle, mirrored: _symbolMirrored),
        done: '${symbolName(_symbolKind)} added',
      ),
    );
  }

  // The new item is selected, so what is done next is done to it.
  bool _created(PlanOutcome? outcome) {
    if (outcome is! PlanChanged) return false;
    _selection = PlanMarks(selected: outcome.created.toSet());
    _tell();
    return true;
  }

  bool moveWallEnd(String id, WallEnd end, PlanPoint to) =>
      _act((commands) => commands.moveWallEnd(id, end, to), done: 'Wall changed');

  /// Moves the selection, in meters.
  bool moveBy(double dx, double dy) => _act((commands) => commands.move(_selection.selected, dx, dy), done: 'Moved');

  /// How far an arrow key moves the selection.
  double get nudge => data.units == PlanUnits.metric ? 0.01 : 0.5 * metersPerInch;

  bool deleteSelection() {
    if (!_ready() || _selection.isEmpty) return false;
    return _delete(_selection);
  }

  bool _delete(PlanMarks marks) => _changes(
    (commands) => commands.delete(marks.selected, places: marks.places),
    done: '${countOf(marks.length, 'item')} deleted',
  );

  /// Asks whether to delete the selection. The question goes when that, or the
  /// plan, changes.
  void offerDelete() {
    final marks = _selection, shape = _scene.shapes.where(marks.isSelected).firstOrNull;
    if (shape == null) return;
    _say(
      PlanNotice(
        marks.length == 1 ? 'Delete this ${shapeKind(shape)}?' : 'Delete ${marks.length} items?',
        actionLabel: 'Delete',
        action: () {
          // A name that is open is written first, which changes the plan.
          if (_ready() && identical(_doomed, marks)) _delete(marks);
        },
      ),
    );
    _doomed = marks;
  }

  bool duplicate() {
    if (!_ready() || !canMove()) return false;
    return _created(edit((commands) => commands.duplicate(_selection.selected), done: 'Duplicated'));
  }

  /// Turns the selection counter-clockwise, or the symbol that is about to be
  /// placed.
  bool rotate(double degrees) {
    if (_selection.isEmpty && _tool == PlanTool.symbol) {
      if (!degrees.isFinite) return false;
      _symbolAngle = normalizeAngle(_symbolAngle + degrees);
      input.refresh();
      _tell();
      return true;
    }
    return _act((commands) => commands.rotate(_selection.selected, degrees), done: 'Turned');
  }

  /// Mirrors the selection, or the symbol that is about to be placed.
  bool mirror(PlanFlip flip) {
    if (_selection.isEmpty && _tool == PlanTool.symbol) {
      _symbolAngle = normalizeAngle((flip == PlanFlip.topToBottom ? 180 : 0) - _symbolAngle);
      _symbolMirrored = !_symbolMirrored;
      input.refresh();
      _tell();
      return true;
    }
    return _act((commands) => commands.mirror(_selection.selected, flip), done: 'Mirrored');
  }

  PlanOpening? get _selectedDoor {
    final item = _selection.length == 1 && _selection.selected.isNotEmpty ? data[_selection.selected.first] : null;
    return item is PlanOpening && item.kind == OpeningKind.door ? item : null;
  }

  /// Hangs the selected door on its other side.
  bool flipHinge() {
    final door = _selectedDoor;
    if (door == null) return false;
    return _act(
      (commands) => commands.changeOpening(door.id, hinge: door.hinge == WallEnd.a ? WallEnd.b : WallEnd.a),
      done: 'Hinge moved',
    );
  }

  /// Opens the selected door to the other side of its wall.
  bool flipSwing() {
    final door = _selectedDoor;
    if (door == null) return false;
    return _act((commands) => commands.changeOpening(door.id, swing: door.swing!.other), done: 'Swing changed');
  }

  /// Sets a wall's length from a typed one: its `a` stays.
  bool setWallLength(String id, String length) {
    if (!commitText()) return false;
    return _setWallLength(id, length) is PlanChanged;
  }

  PlanOutcome? _setWallLength(String id, String typed) => _edit((commands) {
    final length = parseLength(typed, data.units);
    return length == null ? const PlanRefused(PlanRefusalReason.invalidLength) : commands.setWallLength(id, length);
  }, done: 'Wall changed');

  bool setLayer(PlanLayer layer, {bool? visible, bool? locked}) {
    if (!_ready()) return false;
    input.reset();
    return _changes(
      (commands) => commands.setLayer(layer, visible: visible, locked: locked),
      done: 'Layer changed',
    );
  }

  bool setUnits(PlanUnits units) => _act((commands) => commands.setUnits(units), done: 'Units changed');

  bool setDisplay({int? decimals, bool? feetInches}) => _act(
    (commands) => commands.setDisplay(decimals: decimals, feetInches: feetInches),
    done: 'Labels changed',
  );

  /// Takes the plan's meters as real ones.
  bool acceptScale() => _act((commands) => commands.acceptScale(), done: 'Scale set');

  /// The line whose real length sets the scale: the measured one, or else the
  /// selected wall.
  (PlanPoint, PlanPoint)? get scaleLine => switch (selectedWall) {
    _ when input.measured != null => input.measured,
    PlanWall(:final a, :final b) => (a, b),
    null => null,
  };

  /// Scales the whole plan, so that [scaleLine] has the typed [length].
  bool setScale(String length) {
    final line = scaleLine;
    if (line == null) {
      refuse('Measure a line, or select a wall, whose length you know.');
      return false;
    }
    final isScaled = _act((commands) {
      final meters = parseLength(length, data.units);
      return meters == null
          ? const PlanRefused(PlanRefusalReason.invalidLength)
          : commands.setScale(line.$1, line.$2, meters);
    }, done: 'Scale set');
    // Everything has another size.
    if (isScaled) {
      input.reset();
      fit();
    }
    return isScaled;
  }

  bool removeUnwritable() => _changes((commands) => commands.removeUnwritable());

  void undo() {
    input.reset();
    // It commits what is typed for a name first.
    if (_text?.isNumber ?? false) _endText();
    _notice = null;
    _canvas.undo();
    _sync();
  }

  void redo() {
    // An open name would be one more step.
    if (!_ready()) return;
    input.reset();
    _notice = null;
    _canvas.redo();
    _sync();
  }

  // The next key comes before the next frame, maybe.
  void _sync() {
    if (_live.check(_canvas, boxId, data) == LiveState.changed) _loaded(_live.outside!);
    _tell();
  }

  // View ------------------------------------------------------------------------

  void zoomIn() => view.zoomBy(zoomStep);
  void zoomOut() => view.zoomBy(1 / zoomStep);
  void zoomBy(double factor, Offset at) => view.zoomBy(factor, at);

  /// Shows the whole plan.
  void fit() {
    view
      ..layout(view.viewport.size, _scene.content)
      ..fit();
  }

  // Names, labels and lengths -------------------------------------------------------

  PlanTextEntry? _text;

  /// The field that is open.
  PlanTextEntry? get text => _text;

  /// Opens a field for the one selected item: a room's name, a symbol's label
  /// or a wall's length. False for anything else.
  bool editSelection() {
    if (_selection.length != 1 || _selection.selected.isEmpty) return false;
    final id = _selection.selected.first;
    final target = switch (data[id]) {
      PlanRoom() => RoomName(id),
      PlanSymbol() => SymbolLabel(id),
      PlanWall() => WallLength(id),
      _ => null,
    };
    if (target == null || !_ready() || !_takesEdits([id])) return false;
    _openText(target);
    return true;
  }

  /// Opens the field for the name of the closed room around [inside]. A name
  /// that [assignRoom] has waiting goes on it instead.
  void nameRoomAt(PlanPoint inside) {
    if (!canDrawOn(PlanLayer.structure)) return;
    final face = _scene.faceAt(inside), waiting = _assigning;
    if (face == null) return refuse(refusalMessage(PlanRefusalReason.notClosed));
    if (face.ambiguous) return refuse(refusalMessage(PlanRefusalReason.ambiguousFace));
    if (waiting != null) {
      if (_changes((commands) => commands.assignRoom(waiting, inside), done: 'Name put on the room')) {
        _assigning = null;
      }
      return;
    }
    final named = data.analysis.faceOfRoom.entries.where((entry) => identical(entry.value, face)).firstOrNull;
    _openText(named == null ? NewRoomName(inside) : RoomName(named.key));
  }

  /// The next closed room that is picked gets the name of the room with [id].
  void assignRoom(String id) {
    if (data[id] is! PlanRoom) return;
    setTool(PlanTool.room);
    if (_tool != PlanTool.room) return;
    _assigning = id;
    _say(const PlanNotice('Pick the closed room for this name.'));
  }

  void _openText(PlanTextTarget target) {
    if (_text != null && !commitText()) return;
    final start = switch (target) {
      NewRoomName() => '',
      // Another program may have written any text.
      RoomName(:final id) => oneLine((data[id]! as PlanRoom).name),
      SymbolLabel(:final id) => oneLine((data[id]! as PlanSymbol).label),
      WallLength(:final id) => data.labels.length((data[id]! as PlanWall).length),
    };
    final entry = _text = PlanTextEntry._(target, start);
    // A name must not be lost with the view; a number isn't written unasked.
    if (!entry.isNumber) _canvas.addEditorCommit(_hostCommit, boxId: boxId);
    _tell();
  }

  bool _isThere(PlanTextTarget target) => switch (target) {
    NewRoomName(:final inside) => switch (_scene.faceAt(inside)) {
      null => false,
      final face => !face.ambiguous && !data.analysis.faceOfRoom.values.any((named) => identical(named, face)),
    },
    RoomName(:final id) => data[id] is PlanRoom,
    SymbolLabel(:final id) => data[id] is PlanSymbol,
    WallLength(:final id) => data[id] is PlanWall,
  };

  /// Writes what is typed in the open field. False when it stays open, because
  /// it was refused; with [isForced] it never does.
  bool commitText({bool isForced = false}) {
    final entry = _text;
    if (entry == null) return true;
    if (_writing) return false;
    final typed = entry.controller.text;
    if (typed == entry.start || (typed.trim().isEmpty && entry.target is! SymbolLabel)) {
      dropText();
      return true;
    }
    final outcome = switch (entry.target) {
      NewRoomName(:final inside) => _edit((c) => c.nameRoom(inside, typed), done: 'Room named', isText: true),
      RoomName(:final id) => _edit((c) => c.renameRoom(id, typed), done: 'Room renamed', isText: true),
      SymbolLabel(:final id) => _edit((c) => c.changeSymbol(id, label: typed), done: 'Label changed', isText: true),
      WallLength(:final id) => _setWallLength(id, typed),
    };
    // A change elsewhere may have dropped it.
    if (identical(_text, entry) && (isForced || (outcome != null && outcome is! PlanRefused))) dropText();
    return _text == null;
  }

  /// Leaves the open field without writing.
  void dropText() {
    if (_text == null) return;
    _endText();
    _tell();
  }

  void _endText() {
    final entry = _text;
    if (entry == null) return;
    _text = null;
    _canvas.removeEditorCommit(_hostCommit);
    // The field that shows it goes with the next frame.
    SchedulerBinding.instance.addPostFrameCallback((_) => entry.controller.dispose());
  }

  // The host asks before a page switch, an exit, a delete, or the end of
  // editing.
  void _hostCommit() => commitText(isForced: true);

  /// Focus view is left, or the plan can't be edited any more. What is under
  /// way is dropped and a name is written.
  void leave() {
    input.reset();
    if (_text?.isNumber ?? false) _endText();
    commitText(isForced: true);
  }

  // Keys ------------------------------------------------------------------------

  /// Ends the innermost thing that is under way, then the tool, then the
  /// selection. False when there is nothing left: Focus view ends then.
  bool escape() {
    if (_text != null) {
      dropText();
    } else if (input.escape()) {
      dismissNotice();
    } else if (_notice != null) {
      dismissNotice();
    } else if (_tool != PlanTool.select) {
      setTool(PlanTool.select);
    } else if (!_selection.isEmpty) {
      clearSelection();
    } else {
      return false;
    }
    return true;
  }

  /// The area and the perimeter of a closed room.
  String metricsOf(PlanFace face) => switch ((face.area, face.perimeter)) {
    (final area?, final perimeter?) =>
      '${data.labels.area(area)}, ${data.labels.length(math.max(0, perimeter))} around',
    _ => 'no area, a loop of walls is inside it',
  };
}

/// The plan that is edited, if any. It tells its listeners when that, or what
/// the plan's tools show, may have changed.
final class PlanInFocus extends ChangeNotifier {
  ActivePlan? _plan;

  ActivePlan? get plan => _plan;

  void enter(ActivePlan plan) {
    if (identical(plan, _plan)) return;
    _plan?.removeListener(notifyListeners);
    _plan = plan..addListener(notifyListeners);
    notifyListeners();
  }

  /// [plan] isn't edited any more; nothing if another one is.
  void leave(ActivePlan plan) {
    if (!identical(plan, _plan)) return;
    plan.removeListener(notifyListeners);
    _plan = null;
    notifyListeners();
  }
}
