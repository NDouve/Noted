// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async' show scheduleMicrotask;
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart'
    show
        Bounds,
        BoxCodec,
        BoxRecord,
        NotedLinkKind,
        RawJson,
        commitBox,
        mergeLosesRecord,
        mergePage,
        newId,
        notedPageLink,
        parseNotedLink;

import '../../plan_model.dart';
import '../model/plan_geometry.dart' show directionOf, normalizeAngle;
import '../model/plan_limits.dart' show refusalMessage;
import '../model/plan_snapshot.dart' show controlCharacters, oneLine;
import 'live_record.dart';
import 'plan_details_state.dart';
import 'plan_frame.dart';
import 'plan_hits.dart';
import 'plan_image_loader.dart';
import 'plan_keys.dart';
import 'plan_look.dart';
import 'plan_machine.dart';
import 'plan_navigation.dart';
import 'plan_numbers.dart';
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

/// A name for the closed room with the boundary [face], which is around
/// [inside].
final class NewRoomName extends PlanTextTarget {
  const NewRoomName(this.inside, this.face);

  final PlanPoint inside;

  /// The room's [PlanFace.key]. Another room can come to be around [inside].
  final List<String> face;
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

/// A number of one item, in the details panel.
final class ItemNumber extends PlanTextTarget {
  const ItemNumber(this.id, this.number);

  final String id;
  final PlanNumber number;
}

/// How far to move or turn everything that is selected.
final class SelectionNumber extends PlanTextTarget {
  const SelectionNumber(this.change);

  final PlanChange change;
}

/// A number of the tracing image, in the details panel.
final class ImageNumber extends PlanTextTarget {
  const ImageNumber(this.number);

  final PlanImageNumber number;
}

/// The real length of [ActivePlan.scaleLine], for the whole plan or for its
/// tracing image alone.
final class ScaleLength extends PlanTextTarget {
  const ScaleLength({this.ofImage = false});

  final bool ofImage;
}

/// The one field that has something typed in it that isn't written: over the
/// drawing, or in the details panel.
final class PlanTextEntry {
  PlanTextEntry._(this._target, this.start)
    : isInPanel = false,
      _recall = null,
      controller = TextEditingController.fromValue(
        TextEditingValue(
          text: start,
          selection: TextSelection(baseOffset: 0, extentOffset: start.length),
        ),
      );

  // The panel's field has its controller for longer than this entry.
  PlanTextEntry._inPanel(this._target, this.start, this.controller, this._recall) : isInPanel = true;

  final bool isInPanel;
  final VoidCallback? _recall;

  /// Why the panel's field wasn't written, until the next character. The one
  /// over the drawing has a notice instead.
  String? get problem => _problem;
  String? _problem;

  // What a notice has of it.
  String? _offered;

  PlanTextTarget get target => _target;
  PlanTextTarget _target;

  /// The text it began with.
  final String start;

  final TextEditingController controller;

  bool get isNumber => switch (target) {
    NewRoomName() || RoomName() || SymbolLabel() => false,
    WallLength() || ItemNumber() || SelectionNumber() || ImageNumber() || ScaleLength() => true,
  };

  String get label => switch (target) {
    NewRoomName() || RoomName() => 'Room name',
    SymbolLabel() => 'Label',
    WallLength() => 'Wall length',
    ItemNumber() || SelectionNumber() || ImageNumber() || ScaleLength() => '',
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
    PlanDetails? details,
    this._pencilOnly,
    this._onAnnounce,
    this._onTextLost,
    this._choosePage,
    this._files,
    this.picture,
  }) : _live = LiveRecord(codec),
       _details = details ?? PlanDetails(),
       _scene = PlanScene(data) {
    _live.own = _record;
    _check();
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

  // Told of a name that can't be written, and why, when its field has the only copy
  // and may go.
  final void Function(String why, String typed)? _onTextLost;
  final Future<LinkablePage?> Function()? _choosePage;

  // Null where the page keeps no files.
  final AttachmentStore? Function()? _files;

  /// The picture of the tracing image on the screen.
  final PlanImageLoader? picture;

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
    _imageRequest = null;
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
  PlanNotice? get notice =>
      _notice ?? (input.awaitsScale ? _instruction : null) ?? (_assigning != null ? _pickRoom : null) ?? _offer;

  // What to do for the scale that is asked for, until the user closes it.
  PlanNotice? _instruction;

  // Shows for as long as a name waits for its room.
  static const PlanNotice _pickRoom = PlanNotice('Pick the closed room for this name.');

  void dismissNotice() {
    if (_notice == null) return;
    _notice = null;
    _tell();
  }

  /// Closes what shows: the offer to remove too, until the next edit that is
  /// refused for it.
  void closeNotice() {
    if (_notice == null) {
      if (input.awaitsScale && _instruction != null) {
        _instruction = null;
      } else if (_assigning != null) {
        _assigning = null;
      } else {
        _offer = null;
      }
    }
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
    final (what, them) = unwritableText(data);
    _offer = data.isWritable || data.hasUnwritableField
        ? null
        : PlanNotice(
            '$what can\'t be saved, so this plan can\'t be changed. Removing $them can\'t be undone.',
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
    if (data == this.data) {
      _live.own = raw;
      return;
    }
    if (_text case final entry? when !entry.isNumber && _isTyped(entry) && !_isAsItWas(entry.target, data)) {
      // It is written over what it was typed in, which changes the page: not
      // while the tree is built.
      if (!_isHeld) {
        scheduleMicrotask(() {
          if (!_isDisposed) _sync();
        });
      }
      return;
    }
    _loaded(data);
  }

  // The page's data that a name was refused over: the plan stays as it was
  // while that is open, and the user isn't told again.
  RawJson? _heldOver;
  bool get _isHeld => _heldOver != null && identical(_heldOver, _record);

  /// The page has other data for the box. What is typed for something that is
  /// as it was stays open, and goes in the new data. For something else, a name
  /// is written over the data it was typed in first, and merged (0020); a number,
  /// which only the user submits, isn't used.
  void _loaded(PlanData data) {
    final entry = _text;
    var starts = false;
    String? unused;
    if (entry != null && !_isAsItWas(entry.target, data)) {
      if (_isTyped(entry) && entry.isNumber) {
        unused = entry.controller.text;
        _endText();
      } else if (_isTyped(entry)) {
        if (_isHeld) return;
        final raw = _record;
        if (!commitText()) {
          _heldOver = raw;
          return;
        }
        // It changed nothing, unless this finds the page as it was left.
        if (_check() == LiveState.changed) _loaded(_live.outside!);
        return;
      } else {
        // The one over the drawing starts again with what is there now.
        starts = !entry.isInPanel && _hasPlace(entry.target, data);
        if (!starts) _endText();
      }
    }
    final wasDrawing = input.isDrawing;
    _live.own = _record;
    _take(data);
    input.reset(keepsPage: true, keepsLine: _text?.target is ScaleLength);
    if (starts) {
      _text = PlanTextEntry._(entry!.target, textOf(entry.target));
      _disposeAfterFrame(entry.controller);
    }
    // The room can be in another place now.
    if (_text case PlanTextEntry(target: NewRoomName(:final face)) && final open) {
      if (data.analysis.walls.faceOf(face) case final room?) open._target = NewRoomName(room.labelPoint, face);
    }
    if (unused != null) {
      _say(PlanNotice('The plan changed, so what you typed wasn\'t used: $unused'));
    } else if (wasDrawing) {
      _say(const PlanNotice('The plan changed, so what you were drawing was dropped.'));
    }
    _tell();
  }

  // As [LiveRecord.check], but the page's data is only taken for the plan's own
  // once it is loaded.
  LiveState _check() {
    if (_canvas.page.node(boxId) case BoxRecord(:final bounds)) _place = bounds;
    final own = _live.own, state = _live.check(_canvas, boxId, data);
    if (state == LiveState.changed) _live.own = own;
    return state;
  }

  void _take(PlanData data) {
    final old = this.data;
    _dropQuestion();
    _scene = PlanScene(data);
    _prune(old);
    if (_assigning case final id? when data[id] is! PlanRoom) _assigning = null;
    // An image that is gone or hidden can't be scaled.
    if (_scalesImage && data.image?.isVisible != true) {
      _scalesImage = false;
      input.dropScale();
    }
    // What was measured is for the image as it was. The field for its length
    // goes with it.
    if (!_isSamePlace(old.image, data.image)) input.dropMeasured();
    if (!offers(_tool)) _tool = PlanTool.select;
    _offerRemoval();
  }

  /// Runs [change] on the page's data and writes what comes of it as one undo
  /// step. Null when it wasn't run: the page has other data, which is shown
  /// now, or takes no edit.
  ///
  /// [done] says to assistive technology what an edit without a note did.
  PlanOutcome? edit(PlanOutcome Function(PlanCommands commands) change, {String? done}) => _edit(change, done: done);

  // With [over] the change is of that data, when the page has other data.
  PlanOutcome? _edit(PlanOutcome Function(PlanCommands commands) change, {String? done, PlanData? over}) {
    if (_writing || _isDisposed) return null;
    _writing = true;
    try {
      _notice = null;
      switch (_check()) {
        case LiveState.blocked:
          input.reset();
          refuse('This plan can\'t be changed now.');
          return null;
        case LiveState.changed:
          final now = _live.outside!, entry = _committing;
          if (over == null && entry != null && !entry.isNumber && !_isAsItWas(entry.target, now)) over = data;
          if (over == null) {
            // What is open is written first.
            _writing = entry != null;
            _loaded(now);
            // A number that [now] has no use for ended.
            if (entry == null || !identical(_text, entry)) {
              if (_notice == null) _say(const PlanNotice('The plan changed. Try again.'));
              return null;
            }
          }
        case LiveState.same:
          break;
      }
      if (over != null) return _merge(over, change, done);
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

  // Runs [change] on [over], data the page had for the box, and merges what
  // comes of it with what the page has now (0020). It isn't an undo step.
  PlanOutcome? _merge(PlanData over, PlanOutcome Function(PlanCommands commands) change, String? done) {
    final outcome = change(PlanCommands(over));
    if (outcome is PlanRefused) _refused(outcome);
    if (outcome is! PlanChanged) return outcome;
    final page = _canvas.page, record = page.node(boxId)! as BoxRecord, codec = _live.codec;
    // Stamped as the controller stamps an edit here.
    final now = DateTime.now().millisecondsSinceEpoch, device = _canvas.deviceName;
    final base = commitBox(record, codec, over);
    final mine = commitBox(base, codec, outcome.data, device: device, at: device == null ? null : now);
    final basePage = page.replaceNode(base), minePage = page.replaceNode(mine);
    final merged = mergePage(
      basePage,
      minePage,
      page,
      _canvas.modules.codecs,
      theirsTime: record.editedAt ?? now,
      markLanded: false,
    );
    // A recorded version this build can't read stays (invariant 2).
    if (mergeLosesRecord(base: basePage, mine: minePage, theirs: page, merged: merged.page) != null) {
      refuse('This plan can\'t be changed now.');
      return null;
    }
    _canvas.applyExternal(merged.page);
    if (_check() == LiveState.changed) _take(_live.outside!);
    _live.own = _record;
    input.reset();
    if (merged.conflictedIds.contains(boxId)) {
      _say(const PlanNotice('The plan changed elsewhere too. Both versions are kept.'));
    } else if (done != null) {
      announce(done);
    }
    return outcome;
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
    return commitOrRecall();
  }

  /// Writes what is typed before something else is done. What is refused holds
  /// that up, so the user is brought back to it.
  bool commitOrRecall() {
    if (commitText()) return true;
    _text?._recall?.call();
    return false;
  }

  /// Whether the plan takes edits of [layer]; else says why, with a way to
  /// change that.
  bool canDrawOn(PlanLayer layer) {
    if (!_takesEdits(const [])) return false;
    if (_isOpen(layer)) return true;
    _sayClosed(layer);
    return false;
  }

  bool _isOpen(PlanLayer layer) => data.layer(layer).visible && !data.layer(layer).locked;

  // Why nothing on [layer] can be selected or changed, with a way to change it.
  void _sayClosed(PlanLayer layer) {
    final state = data.layer(layer), name = layer.name;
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

  // The name that waits for a room, until the user is done with that.
  String? _assigning;

  PlanTool get tool => _tool;

  /// Picks [tool]. What was under way is dropped, and a name that was typed is
  /// kept.
  void setTool(PlanTool tool) {
    if (!offers(tool) || !_ready()) return;
    _notice = null;
    _assigning = null;
    input.reset();
    _doomed = null;
    if (tool != PlanTool.select) _selection = const PlanMarks();
    if (tool != _tool) announce(tool == PlanTool.symbol ? toolName(tool, _symbolKind) : '${toolName(tool, _symbolKind)} tool');
    _tool = tool;
    _tell();
  }

  /// What the status line calls the tool; null for Select.
  String? get toolInUse => _tool == PlanTool.select ? null : toolName(_tool, _symbolKind);

  /// The symbol the Symbol tool places.
  SymbolKind get symbolKind => _symbolKind;
  double get symbolAngle => _symbolAngle;
  bool get symbolMirrored => _symbolMirrored;

  /// Picks the Symbol tool, for [kind].
  void setSymbol(SymbolKind kind) {
    if (_tool == PlanTool.symbol && kind != _symbolKind) announce(symbolToPlace(kind));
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

  /// The one selected item; null for none and for more.
  PlanItem? get selectedItem {
    if (_selection.length != 1) return null;
    if (_selection.places.firstOrNull case final place?) return data.itemsOf(place.list).elementAtOrNull(place.index);
    return data[_selection.selected.first];
  }

  /// The one selected item, when it is a wall.
  PlanWall? get selectedWall => switch (selectedItem) {
    final PlanWall wall => wall,
    _ => null,
  };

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

  /// Selects an item from the list, in any tool: the one with [id], or the entry
  /// at [place]. The drawing may not show it: an opening without a wall, or an
  /// entry without a point. With [toggles] what is selected stays, and the item
  /// goes if it is. False when it can't be selected, which the user is told.
  bool pick({String? id, PlanPlace? place, bool toggles = false}) {
    if (!_ready()) return false;
    final item = place == null ? data[id!] : data.itemsOf(place.list).elementAtOrNull(place.index);
    if (item == null) return false;
    final layer = layerOf(item, place?.list ?? PlanList.symbols);
    if (layer != null && !_isOpen(layer)) {
      _sayClosed(layer);
      return false;
    }
    if (_tool != PlanTool.select) setTool(PlanTool.select);
    dismissNotice();
    final ids = {if (toggles) ..._selection.selected}, places = {if (toggles) ..._selection.places};
    if (place != null) {
      if (!places.add(place)) places.remove(place);
    } else {
      if (!ids.add(id!)) ids.remove(id);
    }
    _setSelection(PlanMarks(selected: ids, places: places));
    showSelection();
    return true;
  }

  void _setSelection(PlanMarks next) {
    if (next == _selection) return;
    _dropQuestion();
    _assigning = null;
    _selection = next;
    if (next.length == 1) {
      final shape = _scene.shapes.where(next.isSelected).firstOrNull;
      final item = selectedItem;
      if (shape != null) {
        announce('${shapeLabel(shape, data)}, selected');
      } else if (item != null) {
        announce('${itemTitle(item, data)}, selected');
      }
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
    _selection = PlanMarks(
      selected: {
        for (final id in _selection.selected)
          if (data[id] case final item? when _isOpen(item.layer)) id,
      },
      places: {
        for (final place in _selection.places)
          // A place says which entry it is only while the list is as it was.
          if (_canStay(place) &&
              (identical(data.itemsOf(place.list), old.itemsOf(place.list)) ||
                  listEquals(data.itemsOf(place.list), old.itemsOf(place.list))))
            place,
      },
    );
  }

  bool _canStay(PlanPlace place) {
    final item = data.itemsOf(place.list).elementAtOrNull(place.index);
    if (item == null) return false;
    final layer = layerOf(item, place.list);
    return layer == null || _isOpen(layer);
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

  /// Whether there is a list of pages to pick from.
  bool get canChoosePage => _choosePage != null && notedLinkHost != null;

  /// Whether the plan has [tool]: a pin needs a page, and an image is moved when
  /// there is one.
  bool offers(PlanTool tool) => switch (tool) {
    PlanTool.pin => canChoosePage,
    PlanTool.moveImage => data.image != null,
    _ => true,
  };

  /// The page the user picks; null for none.
  Future<LinkablePage?> choosePage() async {
    try {
      return await _choosePage?.call();
    } on Object catch (e) {
      debugPrint('Noted: picking a page for a pin failed: ${e.runtimeType}');
      return null;
    }
  }

  /// Whether the plan is still in Focus view on its page, for what took time.
  bool get isInFocus => !_isDisposed && _canvas.focusViewId == boxId && _canvas.canFocusView(boxId);

  /// Whether a pin can go at [at]; else says why, before the user picks a page.
  bool canPin(PlanPoint at) {
    if (!canDrawOn(PlanLayer.structure)) return false;
    // Any page does.
    if (PlanCommands(data).addPin(at, notedPageLink('0' * 16)) case final PlanRefused outcome) {
      _refused(outcome);
      return false;
    }
    return true;
  }

  /// Adds a pin that links to [page]. The plan keeps the page's id, and never
  /// its title.
  bool addPin(PlanPoint at, LinkablePage page) {
    // The page was chosen for a while.
    _sync();
    return _created(edit((commands) => commands.addPin(at, notedPageLink(page.id)), done: 'Pin added'));
  }

  // The plan when a page was asked for the pin.
  PlanData? _askedPin;

  /// Links the pin with [id] to [page].
  bool setPinPage(String id, LinkablePage page) {
    final asked = _askedPin ?? data;
    PlanOutcome change(PlanCommands commands) => commands.changePin(id, href: notedPageLink(page.id));
    String? linkIn(PlanData data) => switch (data[id]) {
      PlanPin(:final href) => href,
      _ => null,
    };
    _sync();
    final isAsItWas = linkIn(data) == linkIn(asked);
    return _edit(change, done: 'Page changed', over: isAsItWas ? null : asked) is PlanChanged;
  }

  /// The one selected item, when it is a pin.
  PlanPin? get selectedPin => switch (selectedItem) {
    final PlanPin pin => pin,
    _ => null,
  };

  /// Asks for another page for the selected pin.
  Future<void> changePage() async {
    if (!canChoosePage || input.isAskingPage || !_ready()) return;
    final pin = selectedPin;
    if (pin == null || !_takesEdits([pin.id])) return;
    _askedPin = data;
    await input.changePage(pin.id);
  }

  bool _isOpeningLink = false;

  /// What is said of a pin whose page didn't open, whatever the reason: it may
  /// be one the user must not learn (0253).
  static const String linkNotice = 'This page isn\'t available.';

  /// Opens the page of the selected pin.
  Future<void> openLink() async {
    // It leaves Focus view, so a name is written first.
    if (_isOpeningLink || !_ready()) return;
    final pin = selectedPin;
    if (pin == null) return;
    _isOpeningLink = true;
    NotedLinkResult? result;
    try {
      final link = parseNotedLink(pin.href);
      final host = notedLinkHost;
      if (link != null && link.kind == NotedLinkKind.page && host != null) {
        // Not by openNotedLink: its notices tell the reasons apart.
        try {
          result = await host.open(link);
        } on Object catch (e) {
          debugPrint('Noted: opening a pin failed: ${e.runtimeType}');
        }
        // The page is under this view.
        if (isInFocus && link.id == _canvas.page.id) _canvas.leaveFocusView(boxId);
      }
      // Another page takes this one away with the next frame. The wait is the
      // same for every reason.
      await SchedulerBinding.instance.endOfFrame;
    } finally {
      _isOpeningLink = false;
    }
    if (isInFocus && result != NotedLinkResult.cancelled) refuse(linkNotice);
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

  /// The one selected item, when it is a door.
  PlanOpening? get selectedDoor => switch (selectedItem) {
    final PlanOpening opening when opening.kind == OpeningKind.door => opening,
    _ => null,
  };

  /// The one selected item, when it is a name on no closed room.
  PlanRoom? get lostRoom => switch (selectedItem) {
    final PlanRoom room when data.analysis.isChecked && !data.analysis.faceOfRoom.containsKey(room.id) => room,
    _ => null,
  };

  /// Makes a door of the selected window, or a window of the door.
  bool setOpeningKind(OpeningKind kind) => switch (selectedItem) {
    PlanOpening(:final id) => _act((commands) => commands.changeOpening(id, kind: kind), done: 'Changed'),
    _ => false,
  };

  /// Changes what is given of the selected symbol.
  bool changeSymbol({SymbolKind? kind, PlanLayer? layer, bool? mirrored}) => switch (selectedItem) {
    PlanSymbol(:final id) => _act(
      (commands) => commands.changeSymbol(id, kind: kind, layer: layer, mirrored: mirrored),
      done: 'Symbol changed',
    ),
    _ => false,
  };

  /// Hangs the selected door on its other side.
  bool flipHinge() {
    final door = selectedDoor;
    if (door == null) return false;
    return _act(
      (commands) => commands.changeOpening(door.id, hinge: door.hinge == WallEnd.a ? WallEnd.b : WallEnd.a),
      done: 'Hinge moved',
    );
  }

  /// Opens the selected door to the other side of its wall.
  bool flipSwing() {
    final door = selectedDoor;
    if (door == null) return false;
    return _act((commands) => commands.changeOpening(door.id, swing: door.swing!.other), done: 'Swing changed');
  }

  /// Sets a wall's length from a typed one: its `a` stays.
  bool setWallLength(String id, String length) {
    if (!commitOrRecall()) return false;
    return _setWallLength(id, length) is PlanChanged;
  }

  PlanOutcome? _setWallLength(String id, String typed) => _edit((commands) {
    final length = parseLength(typed, data.units);
    return length == null ? const PlanRefused(PlanRefusalReason.invalidLength) : commands.setWallLength(id, length);
  }, done: 'Wall changed');

  // The page may have other data, so each reads its item where it is changed.
  PlanOutcome? _setNumber(String id, PlanNumber number, String typed) {
    if (number == PlanNumber.angle) {
      return _edit((commands) {
        final degrees = parseAngle(typed);
        if (degrees == null) return const PlanRefused(PlanRefusalReason.invalidAngle);
        return switch (data[id]) {
          // Its `a` stays, as when its length is set.
          PlanWall(:final a, :final length) => commands.moveWallEnd(id, WallEnd.b, a + directionOf(degrees) * length),
          PlanSymbol() => commands.changeSymbol(id, angle: degrees),
          _ => const PlanRefused(PlanRefusalReason.notFound),
        };
      }, done: 'Turned');
    }
    if (number.isPlace) {
      final to = parsePlace(typed, data.units)!;
      return _edit((commands) {
        final by = to - (numberOf(data[id], number) ?? 0);
        return switch (number) {
          PlanNumber.x => commands.move([id], by, 0),
          PlanNumber.y => commands.move([id], 0, by),
          _ => commands.changeOpening(id, offset: to),
        };
      }, done: 'Moved');
    }
    return _edit((commands) {
      final length = parseLength(typed, data.units);
      if (length == null) return const PlanRefused(PlanRefusalReason.invalidLength);
      return switch (data[id]) {
        PlanOpening() => commands.changeOpening(id, width: length),
        PlanSymbol() when number == PlanNumber.width => commands.changeSymbol(id, width: length),
        PlanSymbol() => commands.changeSymbol(id, height: length),
        _ => const PlanRefused(PlanRefusalReason.notFound),
      };
    }, done: 'Size changed');
  }

  PlanOutcome? _changeSelection(PlanChange change, String typed) {
    final ids = _selection.selected;
    if (change == PlanChange.turn) {
      return _edit((commands) {
        final degrees = parseAngle(typed);
        return degrees == null
            ? const PlanRefused(PlanRefusalReason.invalidAngle)
            : commands.rotate(ids, degrees);
      }, done: 'Turned');
    }
    final by = parsePlace(typed, data.units)!;
    return _edit(
      (commands) => change == PlanChange.right ? commands.move(ids, by, 0) : commands.move(ids, 0, by),
      done: 'Moved',
    );
  }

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

  bool _scalesImage = false;

  /// Whether the typed length scales the tracing image alone.
  bool get scalesImage => _scalesImage && data.image != null;
  set scalesImage(bool value) {
    if (value == scalesImage || (value && !_isImageOpen())) return;
    // What is typed is for the other one.
    if (_text?.target is ScaleLength) _endText();
    _scalesImage = value;
    _tell();
  }

  /// Scales the whole plan, so that [scaleLine] has the typed [length].
  bool setScale(String length) {
    if (!_ready()) return false;
    if (scaleLine == null) {
      refuse(scaleHint);
      return false;
    }
    return _setScale(length) is PlanChanged;
  }

  /// What a scale needs first.
  static const String scaleHint = 'Measure a line, or select a wall, whose length you know.';

  // Whether two images are one file in one place.
  static bool _isSamePlace(PlanImage? a, PlanImage? b) =>
      identical(a, b) ||
      (a != null &&
          b != null &&
          a.at == b.at &&
          a.angle == b.angle &&
          a.metersPerPixel == b.metersPerPixel &&
          a.width == b.width &&
          a.height == b.height &&
          a.file['hash'] == b.file['hash']);

  PlanOutcome? _setScale(String typed, {bool ofImage = false}) {
    final line = scaleLine;
    if (line == null) return null;
    final outcome = _edit((commands) {
      final meters = parseLength(typed, data.units);
      return meters == null
          ? const PlanRefused(PlanRefusalReason.invalidLength)
          : ofImage
          ? commands.scaleImage(line.$1, line.$2, meters)
          : commands.setScale(line.$1, line.$2, meters);
    }, done: ofImage ? 'Image scaled and locked' : 'Scale set');
    // Everything has another size.
    if (outcome is PlanChanged) {
      input.reset();
      if (!ofImage) fit();
    }
    return outcome;
  }

  // The tracing image ------------------------------------------------------------

  Object? _imageRequest;

  /// Whether the page keeps files, so an image can be added or replaced.
  bool get canAddImage => _files?.call() != null;

  /// Whether an image is picked, read or stored now.
  bool get isAddingImage => _imageRequest != null;

  /// Asks for an image, and puts it under the plan in the middle of the view.
  Future<void> addImage() => _pickImage(replaces: false);

  /// Asks for another image for the place of this one.
  Future<void> replaceImage() async {
    if (_isImageOpen(mustShow: false)) await _pickImage(replaces: true);
  }

  Future<void> _pickImage({required bool replaces}) async {
    final store = _files?.call();
    if (store == null || isAddingImage || !_ready()) return;
    PlanOutcome place(PlanCommands commands, Map<String, Object?> file, int width, int height) {
      if (replaces) return commands.replaceImage(file, width: width, height: height);
      final shown = view.viewport;
      final pixel = math.min(shown.size.width / width, shown.size.height / height) * _imageShare / shown.scale;
      return commands.placeImage(
        file,
        width: width,
        height: height,
        at: shown.center + PlanPoint(-width * pixel / 2, height * pixel / 2),
        metersPerPixel: pixel,
      );
    }

    // What an image as large as this one would be refused for, before one is
    // picked.
    final old = data.image;
    if (_isImageRefused(place(PlanCommands(data), const _NoFile().json, old?.width ?? 1, old?.height ?? 1))) return;
    final request = _imageRequest = Object(), started = data;
    bool isStill() {
      if (!identical(request, _imageRequest) || !isInFocus) return false;
      switch (_check()) {
        case LiveState.blocked:
          refuse('This plan can\'t be changed now.');
          return false;
        case LiveState.changed:
          _loaded(_live.outside!);
        case LiveState.same:
          break;
      }
      if (data == started) return true;
      _say(PlanNotice('The plan changed, so the image wasn\'t ${replaces ? 'replaced' : 'added'}.'));
      return false;
    }

    _tell();
    try {
      final files = await store.pick(imagesOnly: true);
      if (files.isEmpty || !isStill()) return;
      final file = files.first, header = await imageHeaderSize(file.bytes);
      if (!isStill()) return;
      if (header != null && header.$1 * header.$2 > PlanLimits.imagePixels) {
        return refuse('This image has more than 100 megapixels. Use a smaller one.');
      }
      final size = header == null ? null : await imageSize(file.bytes);
      if (!isStill()) return;
      if (size == null) return refuse('This file isn\'t an image that can be shown.');
      final (width, height) = size;
      if (_isImageRefused(place(PlanCommands(data), _NoFile(file.name).json, width, height))) return;
      final ref = await storeIncomingOrNotify(file, store);
      if (ref == null || !isStill()) return;
      final done = _changes(
        (commands) => place(commands, ref.toJson(), width, height),
        done: replaces ? 'Image replaced' : 'Image added',
      );
      if (done && files.length > 1) {
        _say(PlanNotice('A plan has one tracing image: the first of the ${files.length} files.'));
      }
    } on Object catch (e) {
      debugPrint('Noted: adding a tracing image failed: ${e.runtimeType}');
      if (identical(request, _imageRequest) && isInFocus) refuse('The image couldn\'t be added.');
    } finally {
      if (identical(request, _imageRequest)) {
        _imageRequest = null;
        _tell();
      }
    }
  }

  /// How much of the view a new image takes.
  static const double _imageShare = 0.8;

  bool _isImageRefused(PlanOutcome outcome) {
    if (outcome is PlanRefused) _refused(outcome);
    return outcome is PlanRefused;
  }

  /// Takes the image away, also one that is locked or can't be read.
  bool removeImage() => _act((commands) => commands.removeImage(), done: 'Image removed');

  /// Says that there is no image to change, with a way to add one.
  void sayNoImage() => _say(
    data.hasImage
        ? PlanNotice(problemText(PlanProblemKind.unreadableImage), isProblem: true)
        : PlanNotice('Add an image first.', isProblem: true, actionLabel: 'Add image', action: addImage),
  );

  /// Shows a hidden image, or hides it.
  void toggleImageShown() => data.image == null ? sayNoImage() : setImage(visible: !data.image!.isVisible);

  /// Locks the image, or unlocks it.
  void toggleImageLocked() => data.image == null ? sayNoImage() : setImage(locked: !data.image!.isLocked);

  /// Shows, hides, locks or unlocks the image.
  bool setImage({bool? visible, bool? locked}) => _act(
    (commands) => commands.showImage(visible: visible, locked: locked),
    done: switch ((visible, locked)) {
      (true, _) => 'Image shown',
      (false, _) => 'Image hidden',
      (_, true) => 'Image locked',
      _ => 'Image unlocked',
    },
  );

  /// Picks the Move image tool, or says why the image can't be moved.
  void pickMoveImage() {
    if (_isImageOpen()) setTool(PlanTool.moveImage);
  }

  /// Whether the image can be moved; else says why, with a way to change that.
  bool canMoveImage() =>
      _isImageOpen() && !_isImageRefused(PlanCommands(data).changeImage(at: data.image!.at));

  // A hidden image can be replaced, and shows then.
  bool _isImageOpen({bool mustShow = true}) {
    final image = data.image;
    if (image == null) {
      sayNoImage();
      return false;
    }
    if (image.isLocked) {
      _say(
        PlanNotice(
          refusalMessage(PlanRefusalReason.imageLocked),
          isProblem: true,
          actionLabel: 'Unlock',
          action: () => setImage(locked: false),
        ),
      );
    } else if (mustShow && !image.isVisible) {
      _say(
        PlanNotice(
          'The tracing image is hidden.',
          isProblem: true,
          actionLabel: 'Show',
          action: () => setImage(visible: true),
        ),
      );
    } else {
      return true;
    }
    return false;
  }

  /// Moves the image by [shift], in meters.
  bool moveImage(PlanPoint shift) => _act(
    (commands) => switch (data.image) {
      null => const PlanRefused(PlanRefusalReason.noImage),
      final image => commands.changeImage(at: image.at + shift),
    },
    done: 'Image moved',
  );

  PlanOutcome? _setImageNumber(PlanImageNumber number, String typed) => _edit((commands) {
    final at = data.image?.at;
    if (at == null) return const PlanRefused(PlanRefusalReason.noImage);
    switch (number) {
      case PlanImageNumber.x:
        return commands.changeImage(at: PlanPoint(parsePlace(typed, data.units)!, at.y));
      case PlanImageNumber.y:
        return commands.changeImage(at: PlanPoint(at.x, parsePlace(typed, data.units)!));
      case PlanImageNumber.angle:
        final degrees = parseAngle(typed);
        return degrees == null
            ? const PlanRefused(PlanRefusalReason.invalidAngle)
            : commands.changeImage(angle: degrees);
      case PlanImageNumber.opacity:
        // One that can't be read is as wrong as 0.
        return commands.showImage(opacity: parseOpacity(typed) ?? 0);
    }
  }, done: 'Image changed');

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
    if (_check() == LiveState.changed) _loaded(_live.outside!);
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

  // Around the selected items that are drawn, in meters.
  Rect? get _selectedArea {
    Rect? area;
    for (final shape in _scene.shapes) {
      if (_selection.isSelected(shape)) area = area?.expandToInclude(shape.bounds) ?? shape.bounds;
    }
    return area;
  }

  /// Whether something that is selected is in the view.
  bool get isSelectionInView => switch (_selectedArea) {
    null => false,
    // A straight wall has no width.
    final area => view.viewport.screenRect(area).inflate(1).overlaps(Offset.zero & view.viewport.size),
  };

  /// Moves the view, if it must, so that what is selected shows.
  void showSelection() {
    if (_selectedArea case final area? when view.isLaidOut) view.reveal(area);
  }

  // Details ---------------------------------------------------------------------

  final PlanDetails _details;
  bool _isWide = false;

  // It was in use when its room beside the drawing went.
  bool _staysOpen = false;
  Object? _panelFocus;

  /// Whether the details panel has room beside the drawing.
  set isWide(bool value) {
    if (value == _isWide) return;
    _isWide = value;
    _staysOpen = !value && (_panelFocus != null || (_text?.isInPanel ?? false));
    _tell();
  }

  /// Tells whether [field], one of the panel's, has the keyboard.
  void panelFocusChanged(Object field, {required bool hasFocus}) {
    if (hasFocus) {
      _panelFocus = field;
    } else if (identical(field, _panelFocus)) {
      // The next field may have said so before this one.
      _panelFocus = null;
    }
  }

  /// Whether the details panel shows. Until the user says, it does where it has
  /// room beside the drawing, and stays if a window gets narrow while a field of
  /// it is in use.
  bool get showsDetails => _details.isOpen ?? (_isWide || _staysOpen);
  set showsDetails(bool value) {
    if (value == showsDetails) return;
    if (!value) endPanelText();
    _details.isOpen = value;
    _tell();
  }

  PlanDetailsTab get detailsTab => _details.tab;

  /// Goes to [tab], unless what is typed in this one is refused: the keyboard
  /// goes back to that.
  void showDetailsTab(PlanDetailsTab tab) {
    if (tab == _details.tab || ((_text?.isInPanel ?? false) && !commitOrRecall())) return;
    _details.tab = tab;
    _tell();
  }

  bool _asksScale = false;

  /// Asks for the real length of [scaleLine], for the whole plan or with [ofImage]
  /// for its tracing image alone. Without a line the user measures one first.
  void askScale({bool ofImage = false}) {
    if (!_ready() || (ofImage && !_isImageOpen())) return;
    _notice = null;
    _scalesImage = ofImage;
    if (scaleLine != null) return showScale();
    setTool(PlanTool.measure);
    _instruction = PlanNotice('${isTouch ? 'Tap' : 'Click'} both ends of a length you know.');
    announce(_instruction!.text);
    input.awaitScale();
    _tell();
  }

  /// Opens the panel where the scale is set, with the keyboard in its field.
  void showScale() {
    // It can be locked since.
    if (scalesImage && !_isImageOpen()) return;
    _details.tab = PlanDetailsTab.plan;
    showsDetails = true;
    _asksScale = true;
    _tell();
  }

  // Pressed since the scale was asked for: its field may not be there yet.
  final List<PlanFieldKey> _scaleKeys = [];

  /// Whether the field for the scale is asked for and didn't answer yet.
  bool get asksScale => _asksScale;

  /// Keeps [key] for the field for the scale.
  void keepScaleKey(PlanFieldKey key) => _scaleKeys.add(key);

  /// The keys that were kept for the field for the scale if it was asked for
  /// since the last call; else null.
  List<PlanFieldKey>? takeScaleRequest() {
    final keys = _asksScale ? _scaleKeys.toList() : null;
    _asksScale = false;
    _scaleKeys.clear();
    return keys;
  }

  bool _asksPin = false;

  // Opens the panel at the selected pin, with the keyboard on its first button.
  void _showPin() {
    _details.tab = PlanDetailsTab.selection;
    showsDetails = true;
    _asksPin = true;
    _tell();
  }

  /// Whether the buttons of the pin were asked for since the last call.
  bool takePinRequest() {
    final asks = _asksPin;
    _asksPin = false;
    return asks;
  }

  // Names, labels and numbers -------------------------------------------------------

  PlanTextEntry? _text;

  /// The field that is open.
  PlanTextEntry? get text => _text;

  /// Opens a field for the one selected item: a room's name, a symbol's label
  /// or a wall's length. A pin has its details for that, where its page can be
  /// opened. False for anything else.
  bool editSelection() {
    if (_selection.length != 1 || _selection.selected.isEmpty) return false;
    final id = _selection.selected.first;
    if (data[id] is PlanPin) {
      if (!_ready()) return false;
      _showPin();
      return true;
    }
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

  /// Opens the field for the name of the closed room around [inside], or of the
  /// one that was [picked] and has that point. A name that [assignRoom] has
  /// waiting goes on it instead.
  void nameRoomAt(PlanPoint inside, {PlanFace? picked}) {
    if (!canDrawOn(PlanLayer.structure)) return;
    final face = picked ?? _scene.faceAt(inside), waiting = _assigning;
    if (face == null) return refuse(refusalMessage(PlanRefusalReason.notClosed));
    if (face.ambiguous) return refuse(refusalMessage(PlanRefusalReason.ambiguousFace));
    if (waiting != null) {
      if (_changes((commands) => commands.assignRoom(waiting, inside), done: 'Name put on the room')) {
        _assigning = null;
        _tell();
      }
      return;
    }
    final named = data.analysis.faceOfRoom.entries.where((entry) => identical(entry.value, face)).firstOrNull;
    _openText(named == null ? NewRoomName(inside, face.key) : RoomName(named.key));
  }

  /// The next closed room that is picked gets the name of the room with [id].
  void assignRoom(String id) {
    if (data[id] is! PlanRoom) return;
    setTool(PlanTool.room);
    if (_tool != PlanTool.room) return;
    _assigning = id;
    announce(_pickRoom.text);
    _tell();
  }

  void _openText(PlanTextTarget target) {
    if (_text != null && !commitText()) return;
    // The keyboard goes to this field, and not to the one for the scale.
    takeScaleRequest();
    _opened(PlanTextEntry._(target, textOf(target)));
  }

  void _opened(PlanTextEntry entry) {
    _text = entry;
    // A name must not be lost with the view, or with the box; a number isn't
    // written unasked.
    if (!entry.isNumber) {
      _canvas
        ..addEditorCommit(_hostCommit, boxId: boxId)
        ..addEditorCommit(_hostAskedAll, boxId: '');
    }
    _tell();
  }

  /// What a field for [target] shows until something is typed in it.
  String textOf(PlanTextTarget target) => switch (target) {
    NewRoomName() || SelectionNumber() || ScaleLength() => '',
    // Another program may have written any text.
    RoomName(:final id) => switch (data[id]) {
      PlanRoom(:final name) => oneLine(name),
      _ => '',
    },
    SymbolLabel(:final id) => switch (data[id]) {
      PlanSymbol(:final label) => oneLine(label),
      _ => '',
    },
    WallLength(:final id) => switch (data[id]) {
      PlanWall(:final length) => data.labels.editableLength(length),
      _ => '',
    },
    ItemNumber(:final id, :final number) => switch (numberOf(data[id], number)) {
      final value? => number == PlanNumber.angle ? angleLabel(value) : editablePlace(value, data.labels),
      null => '',
    },
    ImageNumber(:final number) => switch ((data.image, number)) {
      (null, _) => '',
      (final image?, PlanImageNumber.x) => editablePlace(image.at.x, data.labels),
      (final image?, PlanImageNumber.y) => editablePlace(image.at.y, data.labels),
      (final image?, PlanImageNumber.angle) => angleLabel(image.angle),
      (final image?, PlanImageNumber.opacity) => opacityLabel(image.opacity),
    },
  };

  /// The user typed in the panel's field for [target]. It is the open field from
  /// then on, until it is written or left; null when it can't be, because of
  /// another one that was refused. [onRecall] brings the user back to it.
  PlanTextEntry? typeInPanel(PlanTextTarget target, TextEditingController controller, {VoidCallback? onRecall}) {
    if (_isDisposed) return null;
    final open = _text;
    if (open != null && identical(open.controller, controller)) {
      open._problem = null;
      _tell();
      return open;
    }
    if (open != null && !commitText() && _text != null) {
      if (!open.isInPanel) return null;
      // The user went on to this one.
      dropText();
    }
    _opened(PlanTextEntry._inPanel(target, textOf(target), controller, onRecall));
    return _text;
  }

  /// The panel's fields go: a name is written and a number is dropped.
  void endPanelText([PlanTextEntry? only]) {
    final entry = _text;
    if (entry == null || !entry.isInPanel || (only != null && !identical(entry, only))) return;
    _letGo();
  }

  // The open field goes, by the user or with what it is in. A number isn't
  // written unasked.
  void _letGo() {
    final entry = _text;
    if (entry == null) return;
    if (entry.isNumber) {
      // The user learns of one that another device's change took away.
      if (_isTyped(entry) && _isUnwritable) _kept = entry.controller.text;
      return dropText();
    }
    final state = _check();
    if (commitText() || !identical(_text, entry)) return;
    final why = entry.problem, isTakenAway = _isTakenAway;
    _endText();
    if (state != LiveState.blocked && isInFocus) {
      // It was said, but at the field. The panel closed, and the plan stays.
      if (why != null) refuse(why);
      _offerTyped(entry, why);
    } else {
      _keepTyped(entry, why, isTakenAway: isTakenAway);
    }
    _sync();
  }

  // What was typed that neither the plan nor its user can have now.
  String? _kept;

  /// What was typed and couldn't be written before the plan was left, once.
  String? takeKept() {
    final kept = _kept;
    _kept = null;
    return kept;
  }

  // Another device deleted the box or made it one that can't be written, by this
  // version or at all, so [typed] goes in a new one below it, as the labels of
  // symbols; or it is kept until the plan is edited again, when the page takes no
  // box now or the user deleted this one.
  //
  // None beside a sealed box: its text stays with it, so a name it can take is
  // its other version. A notice has what goes in no box, unless one can be made
  // of it again.
  void _keepTyped(PlanTextEntry entry, String? why, {required bool isTakenAway}) {
    const codec = PlanCodec();
    final typed = entry.controller.text;
    void keep() {
      _kept = typed;
      _offerTyped(entry, why);
    }

    final node = _canvas.page.node(boxId);
    final isSealed = node is BoxRecord && node.isSealed;
    final isLost = node == null ? isTakenAway : !isSealed && _isUnwritable;
    final data = isLost && _mayUse(codec.typeId) ? _planOf(typed) : null;
    if (data == null) return keep();
    final place = _place;
    final box = BoxRecord.create(
      id: newId(),
      typeId: codec.typeId,
      dataVersion: codec.dataVersion,
      bounds: Bounds(
        place.x,
        node == null ? place.y : place.bottom + 16,
        math.max(place.width, 240),
        math.max(place.height, 180),
      ),
      data: RawJson.encode(codec.encode(data)),
      snapshotText: codec.snapshotText(data),
      rev: newId(),
      device: _canvas.deviceName,
    );
    _canvas.insertBox(box);
    // The page may be closed.
    if (_canvas.page.node(box.id) == null) return keep();
    announce('This plan can\'t be changed now. What you typed is in a new box.');
  }

  // Has a notice offer what is typed in [entry], once for the same text.
  void _offerTyped(PlanTextEntry entry, String? why) {
    final typed = entry.controller.text;
    if (entry.isNumber || !_isTyped(entry) || typed.trim().isEmpty || entry._offered == typed) return;
    entry._offered = typed;
    _onTextLost?.call('What you typed isn\'t saved. ${why ?? 'This plan can\'t be changed now.'}', typed);
  }

  // Where the box was last.
  Bounds _place = const Bounds(0, 0, 480, 360);

  // Whether the box is there, but sealed or in a form this version can't write.
  // A box that may not be decoded here isn't, so it isn't known of that one
  // (0166).
  bool get _isUnwritable => switch (_canvas.page.node(boxId)) {
    null => false,
    final BoxRecord box =>
      box.isSealed ||
          box.typeId != _live.codec.typeId ||
          box.dataVersion > _live.codec.dataVersion ||
          _mayUse(box.typeId) && _check() == LiveState.blocked,
    _ => true,
  };

  // Whether the page can be written and boxes of [typeId] are on and allowed.
  bool _mayUse(String typeId) =>
      !_canvas.readOnly &&
      _canvas.modules.codecs.isEnabled(typeId) &&
      !_canvas.disallowedTypes.contains(typeId);

  // A plan with [typed] in it, on as many symbols as that takes; null when it is
  // too long for one.
  static PlanData? _planOf(String typed) {
    var data = PlanData.empty();
    final runes = typed.replaceAll(controlCharacters, ' ').runes.toList();
    for (var at = 0, row = 0; at < runes.length; row++) {
      final label = StringBuffer();
      while (at < runes.length) {
        final next = String.fromCharCode(runes[at]);
        if (label.length + next.length > PlanLimits.textLength) break;
        label.write(next);
        at++;
      }
      final outcome = PlanCommands(
        data,
      ).addSymbol(SymbolKind.table, PlanPoint(0, -2.0 * row), label: label.toString());
      if (outcome is! PlanChanged) return null;
      data = outcome.data;
    }
    return data;
  }

  // Whether something is typed that would be written.
  static bool _isTyped(PlanTextEntry entry) {
    final typed = entry.controller.text;
    return typed != entry.start && (typed.trim().isNotEmpty || entry.target is SymbolLabel);
  }

  // Whether [now] has what [target] is for, on a layer that is open.
  bool _hasPlace(PlanTextTarget target, PlanData now) {
    bool isOpen(PlanLayer layer) => now.layer(layer).visible && !now.layer(layer).locked;
    bool has(String id) => switch (now[id]) {
      final item? => isOpen(item.layer),
      null => false,
    };
    return switch (target) {
      NewRoomName(face: final key) =>
        isOpen(PlanLayer.structure) &&
            switch (now.analysis.walls.faceOf(key)) {
              null => false,
              final face => !face.ambiguous && !now.analysis.faceOfRoom.values.any((named) => identical(named, face)),
            },
      RoomName(:final id) => now[id] is PlanRoom && has(id),
      SymbolLabel(:final id) => now[id] is PlanSymbol && has(id),
      WallLength(:final id) => now[id] is PlanWall && has(id),
      ItemNumber(:final id) => has(id),
      SelectionNumber() => _selection.selected.every(has),
      // As [PlanCommands.showImage] and [PlanCommands.changeImage] take them.
      ImageNumber(number: PlanImageNumber.opacity) => now.image != null,
      ImageNumber() => now.image?.isLocked == false,
      ScaleLength(ofImage: true) => now.image?.isVisible == true && !now.image!.isLocked,
      ScaleLength() => true,
    };
  }

  // Whether the value that [target] edits is in [now] as it is in the plan, so
  // what is typed for it says the same there, and writes over nothing.
  bool _isAsItWas(PlanTextTarget target, PlanData now) {
    if (!_hasPlace(target, now)) return false;
    final units = now.units == data.units, image = data.image, newImage = now.image;
    final isSameImage =
        image != null &&
        newImage != null &&
        image.width == newImage.width &&
        image.height == newImage.height &&
        image.file['hash'] == newImage.file['hash'];
    return switch (target) {
      NewRoomName() => true,
      RoomName(:final id) => (now[id]! as PlanRoom).name == (data[id] as PlanRoom?)?.name,
      SymbolLabel(:final id) => (now[id]! as PlanSymbol).label == (data[id] as PlanSymbol?)?.label,
      WallLength(:final id) =>
        units && _isNear((now[id]! as PlanWall).length, (data[id] as PlanWall?)?.length),
      ItemNumber(:final id, :final number) => units && _isNear(numberOf(now[id], number), numberOf(data[id], number)),
      SelectionNumber() => units && _selection.selected.every((id) => _placeOf(now[id]) == _placeOf(data[id])),
      ImageNumber(:final number) =>
        units &&
            isSameImage &&
            switch (number) {
              PlanImageNumber.x => image.at.x == newImage.at.x,
              PlanImageNumber.y => image.at.y == newImage.at.y,
              PlanImageNumber.angle => image.angle == newImage.angle,
              PlanImageNumber.opacity => image.opacity == newImage.opacity,
            },
      ScaleLength() => units && _isSamePlace(image, newImage) && _isScaleLineIn(now),
    };
  }

  // Whether the line that a typed length is for has the length in [now] that it
  // has in the plan. A measured one is no item: it has when nothing it was
  // measured beside has another place or size.
  bool _isScaleLineIn(PlanData now) {
    bool isIn(UsableItem item) =>
        _placeOf(now[item.id]) == _placeOf(item) && _sizeOf(now[item.id]) == _sizeOf(item);
    return input.measured != null
        ? PlanList.values.every((list) => data.itemsOf(list).whereType<UsableItem>().every(isIn))
        : switch (selectedWall) {
            final wall? => isIn(wall),
            null => false,
          };
  }

  static Object? _placeOf(PlanItem? item) => switch (item) {
    PlanWall(:final a, :final b) => (a, b),
    PlanOpening(:final wall, :final offset) => (wall, offset),
    PlanSymbol(:final at, :final angle) => (at, angle),
    PlanRoom(:final at) || PlanPin(:final at) => at,
    _ => null,
  };

  static Object? _sizeOf(PlanItem? item) => switch (item) {
    PlanOpening(:final width) => width,
    PlanSymbol(:final width, :final height) => (width, height),
    _ => null,
  };

  // Saved places are rounded, so a wall that only moved has another length or
  // angle in its last digits.
  static bool _isNear(double? a, double? b) => a != null && b != null && (a - b).abs() < 1e-6;

  // What [commitText] writes.
  PlanTextEntry? _committing;

  /// Writes what is typed in the open field. False when it stays open, because
  /// it was refused, or when it is a number for what another device changed,
  /// which isn't used.
  bool commitText() {
    final entry = _text;
    if (entry == null) return true;
    if (_writing) return false;
    final typed = entry.controller.text;
    if (!_isTyped(entry)) {
      dropText();
      return true;
    }
    final why = !entry.isNumber
        ? null
        : typed.contains(',')
        ? commaMessage
        : _isPlace(entry.target) && parsePlace(typed, data.units) == null
        ? placeMessage
        : null;
    if (why != null) {
      _notice = null;
      if (!entry.isInPanel) {
        refuse(why);
      } else {
        entry._problem = why;
        announce(why);
        _tell();
      }
      return false;
    }
    final PlanOutcome? outcome;
    _committing = entry;
    try {
      outcome = switch (entry.target) {
        NewRoomName(:final face) => _edit(
          (c) => switch (c.data.analysis.walls.faceOf(face)) {
            final room? => c.nameRoom(room.labelPoint, typed),
            null => const PlanRefused(PlanRefusalReason.notClosed),
          },
          done: 'Room named',
        ),
        RoomName(:final id) => _edit((c) => c.renameRoom(id, typed), done: 'Room renamed'),
        SymbolLabel(:final id) => _edit((c) => c.changeSymbol(id, label: typed), done: 'Label changed'),
        WallLength(:final id) => _setWallLength(id, typed),
        ItemNumber(:final id, :final number) => _setNumber(id, number, typed),
        SelectionNumber(:final change) => _changeSelection(change, typed),
        ImageNumber(:final number) => _setImageNumber(number, typed),
        ScaleLength(:final ofImage) => _setScale(typed, ofImage: ofImage),
      };
    } finally {
      _committing = null;
    }
    if (!identical(_text, entry)) return outcome != null && _text == null;
    if (outcome != null && outcome is! PlanRefused) {
      dropText();
    } else if (entry.isInPanel && outcome is PlanRefused) {
      // Said at the field, not over the drawing.
      entry._problem = outcome.message;
      _notice = null;
      _tell();
    }
    return _text == null;
  }

  static bool _isPlace(PlanTextTarget target) => switch (target) {
    ItemNumber(:final number) => number.isPlace,
    SelectionNumber(:final change) => change != PlanChange.turn,
    ImageNumber(:final number) => number == PlanImageNumber.x || number == PlanImageNumber.y,
    _ => false,
  };

  /// Leaves the open field without writing.
  void dropText() {
    if (_text == null) return;
    final wasHeld = _isHeld;
    _endText();
    // What it held back shows now.
    if (wasHeld && !_writing) return _sync();
    _tell();
  }

  void _endText() {
    final entry = _text;
    if (entry == null) return;
    _text = null;
    _heldOver = null;
    _isTakenAway = false;
    _canvas
      ..removeEditorCommit(_hostCommit)
      ..removeEditorCommit(_hostAskedAll);
    // The field that shows it goes with the next frame.
    if (!entry.isInPanel) _disposeAfterFrame(entry.controller);
  }

  static void _disposeAfterFrame(TextEditingController controller) =>
      SchedulerBinding.instance.addPostFrameCallback((_) => controller.dispose());

  // The host asks before a page switch, an exit, another device's delete, or the
  // end of editing. What is refused stays open.
  void _hostCommit() {
    _isTakenAway = true;
    commitText();
  }

  // Another device's change is about to take the box away: the host asked for
  // what is open in that box alone. The user's own delete doesn't ask. It is
  // said of the open field, and ends with it: the box can have outlived that.
  bool _isTakenAway = false;

  // Registered after [_hostCommit] for no box (no id is empty), so it runs only
  // when the host asks for all that is open, as an undo by the user does.
  // What was refused may go with the page or the app: a notice has it too.
  void _hostAskedAll() {
    _isTakenAway = false;
    if (_text case final entry?) _offerTyped(entry, entry.problem ?? _notice?.text);
  }

  /// Focus view is left, or the plan can't be edited any more. What is under
  /// way is dropped and a name is written.
  void leave() {
    _imageRequest = null;
    if (_assigning != null) {
      _assigning = null;
      _tell();
    }
    // The line of a scale goes with the rest, after it.
    _letGo();
    input.reset();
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
    } else if (_assigning != null) {
      closeNotice();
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

/// The JSON of a file that isn't stored yet, to ask whether an image can be
/// placed: a reference is as long as this one.
final class _NoFile {
  const _NoFile([this.name = '']);

  final String name;

  Map<String, Object?> get json => {'name': name, 'size': 0, 'hash': '0' * 64, 'file': '0' * 70};
}

/// The plan that is edited, if any. It tells its listeners when that, or what
/// the plan's tools show, may have changed.
final class PlanInFocus extends ChangeNotifier {
  ActivePlan? _plan;

  ActivePlan? get plan => _plan;

  // What was typed in a box and couldn't be written, until its plan is edited
  // again.
  final Map<String, String> _kept = {};

  void enter(ActivePlan plan) {
    if (identical(plan, _plan)) return;
    _plan?.removeListener(notifyListeners);
    _plan = plan..addListener(notifyListeners);
    if (_kept.remove(plan.boxId) case final typed?) plan.refuse('This wasn\'t saved: $typed');
    notifyListeners();
  }

  /// [plan] isn't edited any more; nothing if another one is.
  void leave(ActivePlan plan) {
    if (plan.takeKept() case final typed?) _kept[plan.boxId] = typed;
    if (!identical(plan, _plan)) return;
    plan.removeListener(notifyListeners);
    _plan = null;
    notifyListeners();
  }
}
