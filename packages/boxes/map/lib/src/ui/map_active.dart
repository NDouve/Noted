// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart'
    show BoxCodec, BoxRecord, NotedLinkKind, RawJson, commitBox, mergeLosesRecord, mergePage, notedPageLink, parseNotedLink;

import '../../map_model.dart';
import '../model/json_value.dart';
import 'imagery_gate.dart';
import 'imagery_text.dart';
import 'import/map_import_flow.dart' show MapPlacement;
import 'import/map_import_target.dart';
import 'import/map_importer.dart';
import 'map_dialogs.dart';
import 'map_files_store.dart';
import 'map_live.dart';
import 'map_loader.dart';
import 'map_measure.dart';
import 'map_module.dart' show PickMapPage;
import 'map_name.dart';
import 'map_pins.dart';
import 'map_size_queue.dart';
import 'map_viewport.dart';
import 'map_words.dart';

/// What a click does.
enum MapTool { select, pin, distance, area }

/// The parts of the panel.
enum MapPanelTab { layers, features, map }

/// How the user left the panel, for the session.
final class MapPanelState {
  bool isOpen = true;
}

/// A line for the user over the map, until the next press or edit.
@immutable
final class MapNotice {
  const MapNotice(this.text, {this.isProblem = false, this.actionLabel, this.action});

  final String text;

  /// Something wasn't done.
  final bool isProblem;

  final String? actionLabel;
  final VoidCallback? action;
}

/// The one name that has something typed in it that isn't written: the map's
/// title, or a layer's or a pin's name.
final class MapTextEntry {
  MapTextEntry._(this.item, this.start, this.controller, this._formatter, this._was);

  // The map when the typing began.
  final MapData _was;

  /// The layer or pin; null for the title.
  final String? item;
  final String start;
  final TextEditingController controller;
  final MapNameFormatter _formatter;
}

/// A map in Focus view: its data, the selection, the tool, and one method for
/// each thing the user can do. A key, a button and the panel call the same
/// method. A map that [isReadOnly] keeps what changes nothing.
///
/// It tells its listeners about all of that, and never about a pan or a zoom.
final class ActiveMap extends ChangeNotifier {
  ActiveMap({
    required this.boxId,
    required BoxCodec<MapData> codec,
    required this._data,
    required this.view,
    required this.loader,
    required this._canvas,
    required this.panel,
    required this._context,
    required this._store,
    required this.permission,
    required this.unavailable,
    required this.runner,
    required this.importer,
    this.pickPage,
    this._onAnnounce,
    this._isReadOnly = false,
  }) : _codec = codec,
       _live = LiveMap(codec) {
    _live.own = _record;
    _offerRemoval();
  }

  final String boxId;
  final MapViewController view;
  final MapLayerLoader loader;
  final MapPanelState panel;

  /// Null where the app gives none: there is no imagery then.
  final ImageryPermission? permission;

  /// Why this build can't show imagery, or null.
  final ImageryUnavailable? unavailable;

  /// Runs the reading of a layer; null for an isolate.
  final MapRunner? runner;

  /// Measures features too large for the UI thread, as the import's jobs run.
  late final MapSizeQueue sizes = MapSizeQueue(importer.run);

  /// The module's, which imports one thing at a time.
  final MapImporter importer;

  /// What asks for the page of a pin, or null.
  final PickMapPage? pickPage;

  final BoxCodec<MapData> _codec;
  final LiveMap _live;
  final CanvasController _canvas;
  final BuildContext? Function() _context;
  final AttachmentStore? Function() _store;
  final void Function(String words)? _onAnnounce;

  /// The place of the pointer on the drawing, or null. Not told with the rest:
  /// it moves all the time.
  final ValueNotifier<Offset?> pointer = ValueNotifier(null);

  /// Whether the middle of the drawing is marked, for the keyboard.
  final ValueNotifier<bool> crosshair = ValueNotifier(false);

  /// The pin that is being moved, where it is now; null while none is. Not told
  /// with the rest.
  final ValueNotifier<MapPinDrag?> dragged = ValueNotifier(null);

  MapData _data;
  bool _writing = false;
  bool _isDisposed = false;

  CanvasController get canvas => _canvas;
  MapData get data => _data;

  bool _isReadOnly;

  /// The page is read-only or the box is sealed: there is nothing that edits.
  bool get isReadOnly => _isReadOnly;

  /// A name that is open is written by who sets this, or before by the page.
  set isReadOnly(bool value) {
    if (value == _isReadOnly) return;
    _isReadOnly = value;
    if (value) {
      endImport();
      _endDrag();
      if (_tool == MapTool.pin) _tool = MapTool.select;
    }
    _gone.value = value;
    _tell();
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

  void announce(String words) => _onAnnounce?.call(words);

  @override
  void dispose() {
    _isDisposed = true;
    sizes.drop();
    _endText();
    _endRead();
    _gone.value = true;
    pointer.dispose();
    crosshair.dispose();
    _grab = null;
    dragged.dispose();
    super.dispose();
  }

  // Notices ---------------------------------------------------------------------

  MapNotice? _notice;
  MapNotice? _offer;

  MapNotice? get notice => _notice ?? (_isReadOnly ? null : _offer);

  void closeNotice() {
    if (_notice != null) {
      _notice = null;
    } else {
      _offer = null;
    }
    _tell();
  }

  /// Says why something wasn't done, or what was.
  void say(String words, {bool isProblem = false, String? actionLabel, VoidCallback? action}) {
    _notice = MapNotice(words, isProblem: isProblem, actionLabel: actionLabel, action: action);
    announce(words);
    _tell();
  }

  void refuse(String why) => say(why, isProblem: true);

  void _offerRemoval() {
    _offer = data.isWritable || data.hasUnwritableField
        ? null
        : MapNotice(
            '${mapCount(data.unwritableCount, 'entry', 'entries')} can\'t be saved, so this map can\'t be changed. '
            'Removing ${data.unwritableCount == 1 ? 'it' : 'them'} can\'t be undone.',
            isProblem: true,
            actionLabel: 'Remove',
            action: () => edit((c) => c.removeUnwritable()),
          );
  }

  // Data ------------------------------------------------------------------------

  /// Takes the page's [data] for the box, when it isn't what was written here.
  void load(MapData data) {
    final raw = _record;
    if (raw != null && identical(raw, _live.own)) return;
    _live.own = raw;
    if (data != _data) _loaded(data);
  }

  /// An import wrote [data]. What it added is shown.
  void committed(MapData data) {
    if (_isDisposed) return;
    final added = [
      for (final layer in data.layers)
        if (_data[layer.id] == null) layer,
    ];
    _live.own = _record;
    _take(data);
    final bounds = mapContentBounds(added, loader.stateOf);
    if (bounds != null) view.show(bounds);
    _tell();
  }

  // The map changed under the user.
  void _loaded(MapData data) {
    // A drag ends without a write: it was begun on what isn't there now.
    _endDrag();
    _take(data);
    final entry = _text;
    if (entry != null && entry.item != null && data[entry.item!] == null) {
      _endText();
      say('The map changed, so what you were typing was dropped.');
    }
    _tell();
  }

  void _take(MapData data) {
    final was = _data;
    _data = data;
    if (_selected case final id?) {
      final item = data[id];
      final isThere = _feature < 0
          ? item is MapPin && data.shownPins.contains(item)
          : item is MapLayer && item.isVisible;
      if (!isThere) _deselect();
    }
    // What is gone, hidden or read from something else is under no place any
    // more.
    if (_hits.any((hit) => !_isStillHit(hit, was))) _hits = const [];
    if (_openLayer case final id? when data[id] is! MapLayer) _openLayer = null;
    _offerRemoval();
  }

  bool _isStillHit(({String id, int feature}) hit, MapData was) => switch (data[hit.id]) {
    final MapPin pin => hit.feature < 0 && data.shownPins.contains(pin),
    final MapLayer layer =>
      hit.feature >= 0 &&
          layer.isVisible &&
          data.shownLayers.contains(layer) &&
          switch (was[hit.id]) {
            final MapLayer before => MapLayerLoader.isSameData(before, layer),
            _ => false,
          },
    _ => false,
  };

  /// Runs [change] on the page's data and writes what comes of it as one undo
  /// step. Null when it wasn't run: the page has other data, which is shown
  /// now, or takes no edit.
  MapOutcome? edit(MapOutcome Function(MapCommands commands) change, {String? done, bool isText = false}) {
    if (_writing || _isDisposed) return null;
    _writing = true;
    try {
      _notice = null;
      switch (_live.check(_canvas, boxId, data)) {
        case MapLiveState.blocked:
          refuse('This map can\'t be changed now.');
          return null;
        case MapLiveState.changed:
          _loaded(_live.outside!);
          // A name is for the one layer, if that is still there.
          if (!isText) {
            refuse('The map changed. Try again.');
            return null;
          }
        case MapLiveState.same:
          break;
      }
      final outcome = change(MapCommands(data));
      switch (outcome) {
        case MapRefused(:final message):
          refuse(message);
        case MapUnchanged():
          break;
        case MapChanged(data: final next, :final undo, :final note):
          final record = _canvas.editBox(boxId, next, undo: undo);
          if (record == null) {
            refuse('This map can\'t be changed now.');
            return null;
          }
          _live.own = record.data;
          _take(next);
          if (note != null) {
            say(note);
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

  void undo() {
    commitText();
    _canvas.undo();
  }

  void redo() {
    commitText();
    _canvas.redo();
  }

  // The open name ---------------------------------------------------------------

  MapTextEntry? _text;
  MapTextEntry? get text => _text;

  /// What the name of the layer or pin [item] is, or the map's title without
  /// one.
  String nameOf(String? item) => mapShown(item == null ? data.title : (data[item]?.name ?? ''));

  /// The user typed in the field for [item]'s name, or the title's.
  void typing(String? item, TextEditingController controller, MapNameFormatter formatter) {
    if (_isDisposed) return;
    final open = _text;
    if (open != null && identical(open.controller, controller)) return;
    commitText();
    _text = MapTextEntry._(item, nameOf(item), controller, formatter, data);
    // A name must not be lost with the view.
    _canvas.addEditorCommit(_hostCommit, boxId: boxId);
    _tell();
  }

  /// Writes what is typed, if it can be, and drops it if not.
  void commitText() {
    final entry = _text;
    if (entry == null || _writing) return;
    // The field leaves what is being composed alone, so it can be too long.
    final typed = entry._formatter.ended(entry.controller.value).text, item = entry.item;
    // What another device changed is known before the name is written.
    if (_live.check(_canvas, boxId, data) == MapLiveState.changed) _loaded(_live.outside!);
    if (identical(_text, entry) && typed != entry.start && (item == null || data[item] != null)) {
      final isPin = item != null && data[item] is MapPin;
      final name = savableName(typed.trim());
      MapOutcome change(MapCommands c) => item == null
          ? c.setTitle(name)
          : isPin
          ? c.renamePin(item, name)
          : c.renameLayer(item, name);
      if (_nameIn(data, item) != _nameIn(entry._was, item)) {
        _merge(entry._was, change);
      } else {
        edit(
          change,
          done: item == null
              ? 'Title changed'
              : isPin
              ? 'Pin renamed'
              : 'Layer renamed',
          isText: true,
        );
      }
    }
    if (identical(_text, entry)) _endText();
    _tell();
  }

  static String? _nameIn(MapData data, String? item) => item == null ? data.title : data[item]?.name;

  // Another device gave the name a new value while one was typed: [change] is
  // made to [was], the data it was typed in, and merged with what the page has
  // (0020), so the box holds both. It isn't an undo step.
  void _merge(MapData was, MapOutcome Function(MapCommands commands) change) {
    if (_live.check(_canvas, boxId, data) == MapLiveState.blocked) return refuse('This map can\'t be changed now.');
    final outcome = change(MapCommands(was));
    if (outcome is MapRefused) return refuse(outcome.message);
    if (outcome is! MapChanged) return;
    _writing = true;
    try {
      final page = _canvas.page, record = page.node(boxId)! as BoxRecord;
      // Stamped as the controller stamps an edit here.
      final now = DateTime.now().millisecondsSinceEpoch, device = _canvas.deviceName;
      final base = commitBox(record, _codec, was);
      final mine = commitBox(base, _codec, outcome.data, device: device, at: device == null ? null : now);
      final basePage = page.replaceNode(base), minePage = page.replaceNode(mine);
      final merged = mergePage(
        basePage,
        minePage,
        page,
        _canvas.modules.codecs,
        theirsTime: record.editedAt ?? now,
        markLanded: false,
      ).page;
      // A recorded version this build can't read stays (invariant 2).
      if (mergeLosesRecord(base: basePage, mine: minePage, theirs: page, merged: merged) != null) {
        return refuse('This map can\'t be changed now.');
      }
      _canvas.applyExternal(merged);
      if (_live.check(_canvas, boxId, data) == MapLiveState.changed) _take(_live.outside!);
      _live.own = _record;
      say('The map changed elsewhere too. Both versions are kept.');
    } finally {
      _writing = false;
    }
  }

  /// Leaves the field without writing.
  void dropText() {
    if (_text == null) return;
    _endText();
    _tell();
  }

  void _endText() {
    if (_text == null) return;
    _text = null;
    _canvas.removeEditorCommit(_hostCommit);
  }

  // The host asks before a page switch, an exit, a delete, or the end of
  // editing.
  void _hostCommit() => commitText();

  /// Focus view is left. A name is written and a measurement and a drag
  /// dropped.
  void leave() {
    _endDrag();
    commitText();
    _measure = null;
    _tool = MapTool.select;
  }

  // The panel -------------------------------------------------------------------

  MapPanelTab _tab = MapPanelTab.layers;
  String? _openLayer;
  String _query = '';

  MapPanelTab get tab => _tab;

  /// The layer whose settings show, or null.
  String? get openLayer => _openLayer;

  /// What the features list is filtered by.
  String get query => _query;

  void showTab(MapPanelTab tab) {
    commitText();
    _tab = tab;
    panel.isOpen = true;
    _tell();
  }

  void togglePanel() {
    commitText();
    panel.isOpen = !panel.isOpen;
    _tell();
  }

  void openSettings(String? layer) {
    commitText();
    _openLayer = layer;
    _tell();
  }

  set query(String value) {
    _query = value;
    _tell();
  }

  // Layers ------------------------------------------------------------------------

  void setVisible(String id, {required bool visible}) =>
      edit((c) => c.showLayer(id, visible: visible), done: visible ? 'Layer shown' : 'Layer hidden');

  /// Draws a layer over the next one, or under the one below.
  void moveLayer(String id, {required bool up}) =>
      edit((c) => up ? c.moveLayerUp(id) : c.moveLayerDown(id), done: up ? 'Layer moved up' : 'Layer moved down');

  void setColor(String id, int? color) => edit((c) => c.setLayerColor(id, color), done: 'Color changed');
  void setWidth(String id, double? width) => edit((c) => c.setLayerWidth(id, width), done: 'Line width changed');
  void setLabel(String id, String? field) => edit((c) => c.setLayerLabel(id, field), done: 'Labels changed');

  void removeLayer(String id) {
    commitText();
    edit((c) => c.removeLayer(id), done: 'Layer removed');
  }

  void deleteEntry(MapPlace place) => edit((c) => c.deleteEntry(place), done: 'Entry deleted');

  void zoomToLayer(MapLayer layer) {
    final bounds = switch (loader.stateOf(layer.id)) {
      MapLayerReady(layer: final prepared) => prepared.bounds,
      _ => layer.summary.bounds,
    };
    if (bounds == null) return refuse('Nothing in this layer has a place.');
    view.show(bounds);
  }

  /// Whether the app lets files be picked; without it they are only dropped.
  bool get canPick => importer.pickFiles != null;

  MapImportTarget _importTarget(AttachmentStore? attachments) => CanvasMapImportTarget(
    _canvas,
    boxId,
    attachments: attachments,
    codec: _codec,
    onCommitted: committed,
  );

  /// Imports the files the user picks, or [dropped] ones.
  Future<void> import([List<OfferedFile>? dropped]) async {
    final context = _context();
    if (context == null || (dropped == null && !canPick)) return;
    commitText();
    final target = _importTarget(_store());
    await (dropped == null ? importer.pick(context, target) : importer.import(context, target, dropped));
  }

  /// The map isn't open any more: an import into it is ended, with nothing
  /// added.
  void endImport() => importer.cancel(_importTarget(null));

  /// Takes another system for a layer whose system the user chose: the layer's
  /// files are read with it before it is taken, to show where it puts them and
  /// to refuse one that doesn't fit.
  Future<void> changeSystem(String id) async {
    final context = _context();
    if (context == null || data[id] is! MapLayer || _isReadOnly) return;
    commitText();
    final layer = data[id];
    if (layer is! MapLayer) return;
    // The answer is to the system the question named: another one isn't
    // replaced unseen.
    bool isReplaced() {
      final now = data[id];
      if (now is! MapLayer || jsonEquals(now.json['crs'], layer.json['crs'])) return false;
      refuse('This layer\'s coordinate system was changed meanwhile. Choose again to replace it.');
      return true;
    }

    // What the answer was last seen to do, and to which data.
    (MapData, String, MapBounds?)? seen;
    final entry = await askMapSystem(
      context,
      layer: mapLayerName(layer),
      current: mapShown(layer.system.name),
      gone: _gone,
      preview: (entry) async {
        final of = data;
        final placement = await _place(id, entry);
        if (placement.problem == null) seen = (of, entry.id, placement.bounds);
        return placement;
      },
    );
    if (entry == null || _isDisposed || isReplaced()) return;
    MapOutcome change(MapCommands c, MapBounds? bounds) =>
        c.changeLayerSystem(id, entry.id, name: entry.name, bounds: bounds);
    MapBounds? bounds;
    if (seen case (final of, final system, final found) when identical(of, data) && system == entry.id) {
      bounds = found;
    } else {
      say('Checking the coordinates…');
      final placement = await _place(id, entry);
      if (_isDisposed || isReplaced()) return;
      if (placement.problem case final why?) return refuse('The system wasn\'t changed. $why');
      bounds = placement.bounds;
    }
    edit((c) => change(c, bounds), done: 'Coordinate system changed');
  }

  // Where [entry] puts the layer, read as the loader reads it.
  Future<MapPlacement> _place(String id, MapCrsEntry entry) async {
    final tried = MapCommands(data).changeLayerSystem(id, entry.id, name: entry.name, bounds: null);
    if (tried case MapRefused(:final message)) return (bounds: null, problem: message);
    var taken = tried is MapChanged ? tried.data : data;
    // A hidden layer is read too: its bounds are asked for.
    if (MapCommands(taken).showLayer(id, visible: true) case MapChanged(data: final shown)) taken = shown;
    final layer = taken[id];
    if (layer is! MapLayer) return (bounds: null, problem: 'The map changed.');
    return switch (await _read(layer)) {
      MapLayerReady(layer: final prepared) => (bounds: prepared.bounds, problem: null),
      null => (bounds: null, problem: 'The map was closed.'),
      final state => (bounds: null, problem: mapStateWords(state)),
    };
  }

  // The one read that is under way, apart from what is shown, under the budget
  // the maps share. The layer's shown copy isn't counted against it, or one
  // over half the limit could never change.
  MapLayerLoader? _reader;
  Completer<MapLayerState?>? _reading;

  /// Null when it was ended before it was done.
  Future<MapLayerState?> _read(MapLayer layer) async {
    _endRead();
    if (_isDisposed) return null;
    final reader = _reader = MapLayerLoader(budget: loader.budget, runner: runner, instead: (loader, layer.id));
    final done = _reading = Completer<MapLayerState?>();
    reader.addListener(() {
      final state = reader.stateOf(layer.id);
      if (state is! MapLayerWaiting && state is! MapLayerReading && !done.isCompleted) done.complete(state);
    });
    reader.show([layer], PageMapFiles.of(_store()), onScreen: true, focused: true);
    final state = await done.future;
    if (identical(reader, _reader)) _endRead();
    return state;
  }

  void _endRead() {
    final reader = _reader, done = _reading;
    _reader = null;
    _reading = null;
    reader?.dispose();
    if (done != null && !done.isCompleted) done.complete(null);
  }

  /// Said to what was asked about this map, when it can't take the answer.
  final ValueNotifier<bool> _gone = ValueNotifier(false);

  // The map -----------------------------------------------------------------------

  void setUnits(MapUnits units) => edit((c) => c.setUnits(units), done: 'Units changed');

  /// Makes what is on the screen what the page shows.
  void showOnPage() {
    final bounds = view.shownBounds;
    if (bounds == null) return;
    edit((c) => c.setView(bounds), done: 'The page shows this area');
  }

  void fitOnPage() => edit((c) => c.clearView(), done: 'The page shows everything');

  /// Switches imagery, asking first on a device that hasn't allowed it.
  Future<void> toggleImagery() async {
    final permission = this.permission;
    if (data.isImageryOn) {
      edit((c) => c.setImagery(on: false), done: 'Imagery off');
      return;
    }
    if (permission == null) return;
    if (unavailable case final why?) return refuse(why.message);
    final isAllowed = permission.isAllowed(boxId);
    if (!isAllowed) {
      final context = _context();
      if (context == null || !await askImagery(context) || _isDisposed) return;
    }
    if (edit((c) => c.setImagery(on: true), done: 'Imagery on') is MapChanged && !isAllowed) permission.allow(boxId);
  }

  // Tools -----------------------------------------------------------------------

  MapTool _tool = MapTool.select;
  MapMeasure? _measure;

  MapTool get tool => _tool;
  MapMeasure? get measure => _measure;

  void setTool(MapTool tool) {
    if (tool == MapTool.pin && _isReadOnly) return;
    commitText();
    _endDrag();
    _tool = tool;
    _measure = switch (tool) {
      MapTool.distance || MapTool.area => MapMeasure(isArea: tool == MapTool.area),
      _ => null,
    };
    announce(switch (tool) {
      MapTool.select => 'Select',
      MapTool.pin => 'Drop a pin',
      MapTool.distance => 'Measure distance',
      MapTool.area => 'Measure area',
    });
    _tell();
  }

  void stepBack() {
    final measure = _measure;
    if (measure == null || measure.points.isEmpty) return;
    _measure = measure.stepBack();
    _sayMeasure();
  }

  void finishMeasure() {
    final measure = _measure;
    if (measure == null || measure.isFinished || measure.points.length < (measure.isArea ? 3 : 2)) return;
    _measure = measure.finish();
    _sayMeasure();
  }

  void clearMeasure() {
    final measure = _measure;
    if (measure == null) return;
    _measure = MapMeasure(isArea: measure.isArea);
    _sayMeasure();
  }

  void _sayMeasure() {
    announce(_measure!.words(data.units));
    _tell();
  }

  /// A point of the measurement at [at] of the drawing. A click on the last
  /// point, or on the first one of an area, finishes it.
  void _measureAt(Offset at, double radius) {
    var measure = _measure!;
    if (measure.isFinished) measure = MapMeasure(isArea: measure.isArea);
    final camera = view.camera;
    bool isAt(MapPosition point) {
      final screen = camera.toScreen(point.longitude, point.latitude);
      return (Offset(screen.x, screen.y) - at).distance <= radius;
    }

    final points = measure.points;
    if (points.isNotEmpty && (isAt(points.last) || measure.isArea && points.length >= 3 && isAt(points.first))) {
      _measure = measure;
      finishMeasure();
      return;
    }
    _measure = measure.add(camera.toLonLat(at.dx, at.dy));
    _sayMeasure();
  }

  // Selection -------------------------------------------------------------------

  // A pin's id with no feature, or a feature of a layer.
  String? _selected;
  int _feature = -1;
  List<({String id, int feature})> _hits = const [];
  int _hit = 0;
  Offset? _hitAt;
  MapCamera? _hitCamera;

  /// The layer of the selected feature, or null.
  String? get selectedLayer => _feature < 0 ? null : _selected;
  int get selectedFeature => _feature;

  /// The selected pin, or null.
  MapPin? get selectedPin => switch (_selected) {
    final id? when _feature < 0 => data[id] is MapPin ? data[id]! as MapPin : null,
    _ => null,
  };

  /// The selected feature's layer as it is drawn, or null when no feature is
  /// selected or its layer isn't read now.
  MapSceneLayer? get selected {
    if (_selected == null || _feature < 0) return null;
    for (final layer in loader.scene) {
      if (layer.id == _selected && _feature < layer.prepared.features.length) return layer;
    }
    return null;
  }

  /// Which of the features at the clicked place is selected, and how many
  /// there are. Those of a layer that isn't held now aren't counted until it is
  /// read again, but for the selected one.
  (int, int) get atPlace {
    final isDrawn = _drawn();
    final before = _hits.take(_hit).where(isDrawn).length, after = _hits.skip(_hit + 1).where(isDrawn).length;
    return (before + 1, _hits.isEmpty ? 0 : before + 1 + after);
  }

  // Whether a hit is on the drawing now. Its pin is, or it would have been
  // dropped.
  bool Function(({String id, int feature}) hit) _drawn() {
    final scene = {for (final layer in loader.scene) layer.id};
    return (hit) => hit.feature < 0 || scene.contains(hit.id);
  }

  /// A click, a tap or Enter at [at] of the drawing.
  void click(Offset at, {bool isTouch = false}) {
    commitText();
    _notice = null;
    final radius = isTouch ? mapTouchHitRadius : mapHitRadius;
    if (_tool == MapTool.pin) return _dropPin(at);
    if (_tool != MapTool.select) return _measureAt(at, radius);
    // Pins are over every layer, so they come first.
    final hits = [
      for (final pin in data.shownPins.reversed)
        if (hitsMapPin(view.camera, pin, at.dx, at.dy, radius: radius)) (id: pin.id, feature: -1),
      for (final hit in hitTestMap(loader.scene, view.camera, at.dx, at.dy, radius: radius))
        (id: hit.layer, feature: hit.feature),
    ];
    final isSame =
        _hitCamera == view.camera &&
        _hitAt != null &&
        (_hitAt! - at).distance <= radius &&
        hits.length == _hits.length &&
        _selected != null;
    _hitAt = at;
    _hitCamera = view.camera;
    _hits = hits;
    if (hits.isEmpty) return clearSelection();
    _hit = isSame ? (_hit + 1) % hits.length : 0;
    _select(hits[_hit].id, hits[_hit].feature);
  }

  /// The next pin or feature under the same place, or the one before.
  void cycle({bool back = false}) {
    if (_hits.length < 2) return;
    // It can take what another device changed, and the hits with it.
    commitText();
    final isDrawn = _drawn();
    for (var step = 1; step < _hits.length; step++) {
      final next = (_hit + (back ? -step : step)) % _hits.length;
      if (!isDrawn(_hits[next])) continue;
      _hit = next;
      return _select(_hits[next].id, _hits[next].feature);
    }
  }

  /// Selects a feature of the list and shows it.
  void selectFeature(String layer, int feature) {
    commitText();
    _hits = const [];
    _hit = 0;
    _hitAt = null;
    _select(layer, feature);
    zoomToSelection();
  }

  /// Selects a pin of the list and shows it.
  void selectPin(String id) {
    commitText();
    _hits = const [];
    _hit = 0;
    _hitAt = null;
    _select(id, -1);
    zoomToSelection();
  }

  void zoomToSelection() {
    final pin = selectedPin;
    final bounds = pin != null
        ? MapBounds.tryOf(pin.longitude, pin.latitude, pin.longitude, pin.latitude)
        : selected?.prepared.boundsOf(_feature);
    if (bounds != null) view.show(bounds);
  }

  void _select(String id, int feature) {
    view.letPinGo();
    _selected = id;
    _feature = feature;
    _tab = MapPanelTab.features;
    final (place, count) = atPlace;
    final many = count > 1 ? ', $place of $count here' : '';
    if (selectedPin case final pin?) {
      announce('Selected pin ${mapPinName(pin)}$many');
    } else if (selected case final shown?) {
      announce('Selected ${mapFeatureName(shown, feature)} in ${mapLayerName(data[id]! as MapLayer)}$many');
    }
    _tell();
  }

  // Pins ------------------------------------------------------------------------

  bool _wantsName = false;

  /// Whether a pin was just dropped, whose name is to be typed: once.
  bool takeNameRequest() {
    final wanted = _wantsName;
    _wantsName = false;
    return wanted;
  }

  void _dropPin(Offset at) {
    // The view stays: a pin must not move the map under the user.
    view.hold();
    final place = view.camera.toLonLat(at.dx, at.dy);
    final outcome = edit((c) => c.addPin(place.longitude, place.latitude), done: 'Pin added');
    if (outcome is! MapChanged) return;
    _tool = MapTool.select;
    _hits = const [];
    _hitAt = null;
    panel.isOpen = true;
    _wantsName = true;
    _select(outcome.created.single, -1);
    // The panel that opens takes room from the drawing.
    final pin = selectedPin!;
    view.keepPinInSight(pin.longitude, pin.latitude);
  }

  /// Takes the pin away: the name typed for it is written first.
  void deleteSelectedPin() {
    final pin = selectedPin;
    if (pin == null || _isReadOnly) return;
    commitText();
    view.hold();
    edit((c) => c.deletePin(pin.id), done: 'Pin deleted');
  }

  /// Moves the selected pin by [by] logical pixels.
  void nudgePin(Offset by) {
    final pin = selectedPin;
    if (pin == null || _isReadOnly) return;
    commitText();
    view
      ..hold()
      ..letPinGo();
    final from = view.camera.toScreen(pin.longitude, pin.latitude);
    final to = _movedTo(pin, Offset(from.x, from.y), by);
    edit((c) => c.movePin(pin.id, to.longitude, to.latitude), done: 'Pin moved');
  }

  /// Where [pin], with its tip at [from] of the view, is after a move by [by].
  /// What the move has no part in stays as stored: a place past the latitude
  /// the drawing ends at, say.
  ({double longitude, double latitude}) _movedTo(MapPin pin, Offset from, Offset by) {
    final to = view.camera.toLonLat(from.dx + by.dx, from.dy + by.dy);
    return (
      longitude: by.dx == 0 ? pin.longitude : to.longitude,
      latitude: by.dy == 0 ? pin.latitude : to.latitude,
    );
  }

  // The pin a press took, and where its tip was on the view.
  ({String pin, Offset from})? _grab;

  /// Whether a press at [at] takes a pin, to drag it: the selected one, or with
  /// a mouse or pen the one on top there. A finger that pans the map must not
  /// shift a pin by accident.
  bool grabPin(Offset at, {bool isTouch = false}) {
    if (_isReadOnly || _tool != MapTool.select) return false;
    final radius = isTouch ? mapTouchHitRadius : mapHitRadius;
    bool isHit(MapPin pin) => hitsMapPin(view.camera, pin, at.dx, at.dy, radius: radius);
    var pin = selectedPin;
    if (pin == null || !isHit(pin)) {
      pin = isTouch ? null : data.shownPins.reversed.where(isHit).firstOrNull;
      if (pin == null) return false;
    }
    final tip = view.camera.toScreen(pin.longitude, pin.latitude);
    _grab = (pin: pin.id, from: Offset(tip.x, tip.y));
    view.letPinGo();
    return true;
  }

  /// The pin is [by] from where it was taken.
  void dragPin(Offset by) {
    final grab = _grab;
    final pin = grab == null ? null : data[grab.pin];
    if (grab == null || pin is! MapPin) return;
    if (_selected != grab.pin) {
      commitText();
      _hits = const [];
      _hit = 0;
      _hitAt = null;
      _select(grab.pin, -1);
    }
    final at = _movedTo(pin, grab.from, by);
    dragged.value = (pin: grab.pin, longitude: at.longitude, latitude: at.latitude);
  }

  /// Lets go of the pin: with [drop] where it is now, as one undo step.
  void releasePin({required bool drop}) {
    final at = dragged.value;
    _endDrag();
    if (!drop || at == null) return;
    view.hold();
    edit((c) => c.movePin(at.pin, at.longitude, at.latitude), done: 'Pin moved');
  }

  // Ends a drag without a write.
  void _endDrag() {
    _grab = null;
    if (dragged.value != null) dragged.value = null;
  }

  // Links -----------------------------------------------------------------------

  /// Whether a pin can be linked here.
  bool get canLink => pickPage != null && !_isReadOnly;

  bool _isLinking = false;

  /// Asks for a page and links the selected pin to it.
  Future<void> linkPin() async {
    final context = _context(), host = notedLinkHost, pick = pickPage, id = selectedPin?.id;
    if (_isLinking || !canLink || context == null || host == null || pick == null || id == null) return;
    commitText();
    final was = data[id];
    if (was is! MapPin) return;
    _isLinking = true;
    LinkablePage? page;
    try {
      page = await pick(context, host);
    } on Object catch (e) {
      debugPrint('Noted: picking a page for a pin failed: ${e.runtimeType}');
    } finally {
      _isLinking = false;
    }
    // The map, the pin or the right to edit may be gone by now.
    if (page == null || _isDisposed || _isReadOnly) return;
    final pin = data[id], link = notedPageLink(page.id);
    if (pin is! MapPin) return;
    // The answer was given to the link the pin had: another one isn't replaced
    // unseen.
    if (!jsonEquals(pin.json['href'], was.json['href']) && pin.href != link) {
      return refuse(
        pin.json['href'] == null
            ? 'This pin\'s link was removed meanwhile. Choose again to link it.'
            : 'This pin was linked to another page meanwhile. Choose again to replace it.',
      );
    }
    edit((c) => c.linkPin(id, link), done: 'Page linked');
  }

  void unlinkPin() {
    final pin = selectedPin;
    if (pin == null || _isReadOnly) return;
    commitText();
    edit((c) => c.linkPin(pin.id, null), done: 'Link removed');
  }

  bool _isOpeningLink = false;

  /// What is said of a pin whose page didn't open, whatever the reason: it may
  /// be one the user must not learn (0253).
  static const String linkNotice = 'This page isn\'t available.';

  bool get _isInFocus => !_isDisposed && _canvas.focusViewId == boxId && _canvas.canFocusView(boxId);

  /// Opens the page of the selected pin.
  Future<void> openPinLink() async {
    // It leaves Focus view, so a name is written first.
    commitText();
    final pin = selectedPin;
    if (_isOpeningLink || pin == null) return;
    _isOpeningLink = true;
    NotedLinkResult? result;
    try {
      final link = parseNotedLink(pin.href ?? '');
      final host = notedLinkHost;
      if (link != null && link.kind == NotedLinkKind.page && host != null) {
        // Not by openNotedLink: it doesn't tell that the user chose to stay,
        // and its notices tell the reasons apart.
        try {
          result = await host.open(link);
        } on Object catch (e) {
          debugPrint('Noted: opening a pin failed: ${e.runtimeType}');
        }
        // The page is under this view.
        if (_isInFocus && link.id == _canvas.page.id) _canvas.leaveFocusView(boxId);
      }
      // Another page takes this one away with the next frame. The wait is the
      // same for every reason.
      await SchedulerBinding.instance.endOfFrame;
    } finally {
      _isOpeningLink = false;
    }
    if (_isInFocus && result != NotedLinkResult.cancelled) refuse(linkNotice);
  }

  void _deselect() {
    view.letPinGo();
    _selected = null;
    _feature = -1;
    _hits = const [];
    _hitAt = null;
  }

  void clearSelection() {
    if (_selected == null) return;
    _deselect();
    announce('Nothing selected');
    _tell();
  }

  /// Ends the innermost thing that is under way: a drag, a name, a notice, a
  /// measurement, the tool, the selection. False when there is nothing left:
  /// Focus view ends then.
  bool escape() {
    if (_grab != null) {
      _endDrag();
    } else if (_text != null) {
      dropText();
    } else if (_notice != null) {
      closeNotice();
    } else if (_measure != null && !_measure!.isFinished && _measure!.points.isNotEmpty) {
      clearMeasure();
    } else if (_tool != MapTool.select) {
      setTool(MapTool.select);
    } else if (_selected != null) {
      clearSelection();
    } else {
      return false;
    }
    return true;
  }
}

/// The map in Focus view, if any. It tells its listeners when that, or what
/// the map's commands show, may have changed.
final class MapInFocus extends ChangeNotifier {
  ActiveMap? _map;

  ActiveMap? get map => _map;

  void enter(ActiveMap map) {
    if (identical(map, _map)) return;
    _map?.removeListener(notifyListeners);
    _map = map..addListener(notifyListeners);
    notifyListeners();
  }

  /// [map] isn't in Focus view any more; nothing if another one is.
  void leave(ActiveMap map) {
    if (!identical(map, _map)) return;
    map.removeListener(notifyListeners);
    _map = null;
    notifyListeners();
  }
}
