// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:noted_canvas/noted_canvas.dart' show AttachmentState, VerifiedAttachment;
import 'package:noted_core/noted_core.dart';

import '../../map_model.dart';
import '../model/json_value.dart';
import 'map_file_check.dart';
import 'map_off_ui.dart';

/// The page's folder, as far as a map needs it. The view connects it to the
/// page's attachment store; one that can't tell a length without reading has no
/// files for a map.
abstract interface class MapFileStore {
  /// The size of the folder file, or null if it isn't there.
  Future<int?> length(String fileName);

  /// Its bytes, or null if it isn't there.
  Future<Uint8List?> read(String fileName);

  /// Notifies when files arrive in or leave the folder.
  Listenable get changes;
}

/// A folder that checks a file against the hash in its name, sets a damaged one
/// aside and puts a kept copy back. Its files are read through that check.
abstract interface class MapCheckedFiles implements MapFileStore {
  Future<VerifiedAttachment> verify(String fileName, {required int size});
  Future<VerifiedAttachment> readVerified(String fileName, {required int size});

  /// Whether there is anything under the name, a placeholder that isn't
  /// downloaded too.
  bool exists(String fileName);

  /// What was found in this folder so far.
  MapFilesFound get found;

  /// Tells the user.
  void notify(String message);
}

/// Runs the reading of a layer away from the screen.
typedef MapRunner = Future<MapLayerRead> Function(MapLayerRead Function() work);

/// Starts a timer, as [Timer.new] does.
typedef MapTimer = Timer Function(Duration wait, void Function() then);

/// The least time between reading one layer again for bytes that were not what
/// the map saved.
const Duration mapRetryPause = Duration(seconds: 10);

// Outside the loader, so that the work holds the request and nothing else.
Future<MapLayerRead> _run(MapRunner runner, MapLayerRequest request) => runner(() => readMapLayer(request));

/// Where a layer's data is.
sealed class MapLayerState {
  const MapLayerState();
}

/// Not read yet: another is read first, or the map is off the screen.
final class MapLayerWaiting extends MapLayerState {
  const MapLayerWaiting();
}

final class MapLayerReading extends MapLayerState {
  const MapLayerReading();
}

final class MapLayerReady extends MapLayerState {
  const MapLayerReady(this.layer);
  final MapPreparedLayer layer;
}

/// A file isn't there, or not all of it: it is read when it comes.
final class MapLayerMissing extends MapLayerState {
  const MapLayerMissing();
}

final class MapLayerDamaged extends MapLayerState {
  const MapLayerDamaged(this.reason);
  final String reason;
}

/// Over a cap of this device.
final class MapLayerTooLarge extends MapLayerState {
  const MapLayerTooLarge(this.reason);
  final String reason;
}

/// It doesn't fit in the memory for maps beside what is shown.
final class MapLayerNoRoom extends MapLayerState {
  const MapLayerNoRoom();
}

final class MapLayerNeedsNewer extends MapLayerState {
  const MapLayerNeedsNewer();
}

final class _Entry {
  _Entry(this.layer);

  MapLayer layer;
  MapLayerState state = const MapLayerWaiting();

  /// What it took when it last didn't fit.
  MapCost? need;

  /// Whether a file changed while it was read.
  bool changed = false;

  /// The length of each folder file as the last read found it; null when a read
  /// failed before all were known, or for a reason that may pass.
  Map<String, int>? lengths;

  /// A folder file didn't hold what the map saved. The right one can be as long,
  /// or come back under any name the folder's check knows, so every change in
  /// the folder reads the layer again, once.
  bool isOtherBytes = false;

  /// It waits to be read again for such bytes, so others are read first.
  bool isAgain = false;

  /// Runs from the end of such a read; [isDue] is a change that came meanwhile.
  Timer? pause;
  bool isDue = false;

  void rest() {
    pause?.cancel();
    pause = null;
    isDue = isAgain = false;
  }
}

/// Reads the visible layers of one map, one at a time, and holds them within the
/// budget. It tells its listeners when a layer's state changes, never from
/// [show].
final class MapLayerLoader extends ChangeNotifier {
  /// With [instead], reads a layer another loader holds, without counting that
  /// copy against it ([MapBudget.share]).
  MapLayerLoader({required this.budget, MapRunner? runner, this.timer = Timer.new, (MapLayerLoader, String)? instead})
    : _runner = runner ?? (runOffUi<MapLayerRead>) {
    _share = budget.share(
      onEvicted: _evicted,
      onRoom: _roomCame,
      instead: instead == null ? null : (instead.$1._share, instead.$2),
    );
  }

  final MapBudget budget;
  final MapRunner _runner;
  final MapTimer timer;
  late final MapShare _share;

  List<MapLayer> _layers = const [];
  final Map<String, _Entry> _entries = {};
  MapFileStore? _store;
  Listenable? _changes;
  bool _onScreen = false;
  bool _isBusy = false;
  bool _isDisposed = false;

  MapLimits get _limits => budget.limits;

  /// Reads begun, and files read, for the tests.
  int reads = 0;
  int filesRead = 0;

  bool get isBusy => _isBusy;

  /// The state of the visible layer with [id]; waiting for any other.
  MapLayerState stateOf(String id) => _entries[id]?.state ?? const MapLayerWaiting();

  /// The data of [layer] where it is held for the same files, for an export
  /// that would otherwise read it a second time.
  MapPreparedLayer? readyFor(MapLayer layer) {
    final entry = _entries[layer.id];
    if (entry == null || !isSameData(entry.layer, layer)) return null;
    return switch (entry.state) {
      MapLayerReady(layer: final prepared) => prepared,
      _ => null,
    };
  }

  /// The layers that are ready, in the order they are drawn.
  List<MapSceneLayer> get scene => [
    for (final (place, layer) in _layers.indexed)
      if (_entries[layer.id]?.state case MapLayerReady(layer: final prepared)) MapSceneLayer.of(layer, place, prepared),
  ];

  /// Takes the map's [layers] as they are now, hidden ones too, its files, and
  /// where the map is. Nothing is read for a map that is off the screen.
  void show(List<MapLayer> layers, MapFileStore? store, {bool onScreen = true, bool focused = false}) {
    if (_isDisposed) return;
    _layers = layers;
    // Another store object is another folder: give the same one for the same.
    if (!identical(store, _store)) _follow(store);
    _onScreen = onScreen;
    _share.show(onScreen: onScreen, focused: focused);

    final visible = {
      for (final layer in layers)
        if (layer.isVisible) layer.id: layer,
    };
    for (final id in [..._entries.keys]) {
      final now = visible[id];
      if (now != null && isSameData(_entries[id]!.layer, now)) {
        _entries[id]!.layer = now;
      } else {
        _entries.remove(id)?.rest();
        _share.release(id);
      }
    }
    for (final MapEntry(:key, :value) in visible.entries) {
      _entries.putIfAbsent(key, () => _Entry(value));
    }
    _retryNoRoom();
    _pump();
  }

  /// Whether [a] and [b] are read from the same, however they are drawn.
  static bool isSameData(MapLayer a, MapLayer b) =>
      identical(a.json, b.json) ||
      (a.format == b.format &&
          a.member == b.member &&
          a.system.from == b.system.from &&
          a.system.id == b.system.id &&
          jsonEquals(a.json['files'], b.json['files']));

  void _follow(MapFileStore? store) {
    _store = store;
    final changes = store?.changes;
    if (!identical(changes, _changes)) {
      _changes?.removeListener(_filesChanged);
      _changes = changes?..addListener(_filesChanged);
    }
    // Another folder: what failed in the old one is tried in this one.
    for (final entry in _entries.values) {
      entry.rest();
      switch (entry.state) {
        case MapLayerReading():
          entry.changed = true;
        case MapLayerMissing() || MapLayerDamaged() || MapLayerTooLarge():
          entry
            ..lengths = null
            ..state = const MapLayerWaiting();
        case _:
          break;
      }
    }
  }

  // A file came or went.
  void _filesChanged() {
    for (final entry in _entries.values) {
      switch (entry.state) {
        case MapLayerReading():
          entry.changed = true;
        case MapLayerMissing():
          entry.state = const MapLayerWaiting();
        case MapLayerDamaged() when entry.isOtherBytes:
          _readAgain(entry);
        case MapLayerDamaged() || MapLayerTooLarge():
          _retryIfResized(entry);
        case _:
          break;
      }
    }
    _pump();
  }

  // For other bytes: at once, or when the pause since the last such read ends.
  void _readAgain(_Entry entry) {
    if (entry.pause != null) {
      entry.isDue = true;
      return;
    }
    entry
      ..isAgain = true
      ..state = const MapLayerWaiting();
  }

  void _rested(_Entry entry) {
    entry.pause = null;
    if (!entry.isDue || !_isWanted(entry)) return;
    entry.isDue = false;
    if (entry.state is! MapLayerDamaged) return;
    _readAgain(entry);
    notifyListeners();
    _pump();
  }

  // A damaged or too large layer is read again only when one of its files isn't
  // as long as it was: any other change in the folder says nothing about it.
  Future<void> _retryIfResized(_Entry entry) async {
    final state = entry.state, lengths = entry.lengths, store = _store;
    var isResized = lengths == null;
    try {
      for (final MapEntry(key: file, value: length) in (lengths ?? const <String, int>{}).entries) {
        isResized = isResized || await store?.length(file) != length;
      }
    } on Object catch (e) {
      debugPrint('Noted: asking for a map file failed: ${e.runtimeType}');
    }
    if (!isResized || !_isWanted(entry) || !identical(entry.state, state)) return;
    entry.state = const MapLayerWaiting();
    _pump();
  }

  bool _retryNoRoom() {
    var any = false;
    for (final entry in _entries.values) {
      if (entry.state is MapLayerNoRoom && _share.fits(entry.need!)) {
        entry.state = const MapLayerWaiting();
        any = true;
      }
    }
    return any;
  }

  // Another map let go of something. It can be in the middle of a build, so
  // nothing is told here.
  void _roomCame() {
    if (!_isDisposed && _retryNoRoom()) _pump();
  }

  void _evicted(String id) {
    final entry = _entries[id];
    if (entry == null) return;
    if (entry.state case MapLayerReady(:final layer)) {
      entry
        ..need = _costOf(layer)
        ..state = _onScreen ? const MapLayerNoRoom() : const MapLayerWaiting();
      notifyListeners();
    }
  }

  static MapCost _costOf(MapPreparedLayer layer) =>
      (bytes: layer.heldBytes, features: layer.features.length, vertices: layer.features.vertexCount);

  Future<void> _pump() async {
    if (_isBusy) return;
    _isBusy = true;
    // Not while a widget is built.
    await null;
    while (!_isDisposed && _onScreen) {
      // The first that waits, one that is read again only when no other does.
      _Entry? next;
      for (final layer in _layers) {
        final entry = _entries[layer.id];
        if (entry == null || entry.state is! MapLayerWaiting) continue;
        next ??= entry;
        if (!entry.isAgain) {
          next = entry;
          break;
        }
      }
      if (next == null) break;
      await _readInto(next);
    }
    _isBusy = false;
  }

  bool _isWanted(_Entry entry) => !_isDisposed && identical(_entries[entry.layer.id], entry);

  Future<void> _readInto(_Entry entry) async {
    final isAgain = entry.isAgain;
    entry
      ..state = const MapLayerReading()
      ..changed = false
      ..isAgain = false;
    notifyListeners();
    final MapLayerState state;
    final need = entry.need;
    if (need != null && !_share.fits(need)) {
      // It is known not to fit: its files aren't read to find that out again.
      state = const MapLayerNoRoom();
    } else {
      state = await _load(entry);
    }
    // Hidden, removed or changed meanwhile: nobody waits for it.
    if (!_isWanted(entry)) return;
    if (state case MapLayerReady(:final layer)) {
      final cost = _costOf(layer);
      if (_share.take(entry.layer.id, cost)) {
        entry
          ..need = null
          ..state = state;
      } else {
        entry
          ..need = cost
          ..state = const MapLayerNoRoom();
      }
    } else if (entry.changed && state is MapLayerMissing) {
      entry.state = const MapLayerWaiting();
    } else {
      entry.state = state;
      final isOther = state is MapLayerDamaged && entry.isOtherBytes;
      if (isOther && isAgain) entry.pause = timer(mapRetryPause, () => _rested(entry));
      if (entry.changed && isOther) {
        _readAgain(entry);
      } else if (entry.changed && (state is MapLayerDamaged || state is MapLayerTooLarge)) {
        _retryIfResized(entry);
      }
    }
    notifyListeners();
  }

  Future<MapLayerState> _load(_Entry entry) async {
    final layer = entry.layer, store = _store;
    if (layer.system.from == MapSystemSource.user && findMapCrs(layer.system.id!) == null) {
      return const MapLayerNeedsNewer();
    }
    reads++;
    entry
      ..lengths = null
      ..isOtherBytes = false;
    final inFolder = <String, int>{};
    final checked = store is MapCheckedFiles ? store : null;
    try {
      final keys = _keysOf(layer);
      for (final key in keys) {
        final ref = layer.files[key]!;
        if (ref['data'] is String) continue;
        final file = ref['file']! as String, name = ref['name']! as String;
        // No change in the folder makes it a name, or the name of this file.
        entry.lengths = const {};
        if (!isAttachmentFileName(file)) {
          return const MapLayerDamaged('This layer names a file that can\'t be in the page\'s folder.');
        }
        if (file.split('.').first != ref['hash']) {
          if (checked != null && checked.found.isNewMisnamed(file)) checked.notify(otherFileNotice(shownFileName(name)));
          throw MapFileException.damaged(name, 'points to a file with other content, so it isn’t read.');
        }
      }
      entry.lengths = null;

      // Every length before any byte.
      final lengths = <String, int>{};
      for (final key in keys) {
        final ref = layer.files[key]!;
        final saved = _savedLength(ref);
        var length = saved;
        if (ref['data'] is! String) {
          final file = ref['file']! as String;
          var size = await store?.length(file);
          if (!_isWanted(entry)) return const MapLayerWaiting();
          var isGood = false;
          if (checked != null && (size == null || size < saved)) {
            // Gone or too short, but there can be a good copy, which the check
            // reads whole: not one over a cap. What was saved doesn't change
            // with the folder.
            entry.lengths = const {};
            _checkLengths(layer, {for (final key in keys) key: _savedLength(layer.files[key]!)});
            entry.lengths = null;
            final found = await checked.verify(file, size: saved);
            _tell(checked, ref, found);
            if (!_isWanted(entry)) return const MapLayerWaiting();
            if (found.state == AttachmentState.damaged) return _damaged(entry, ref);
            isGood = found.state == AttachmentState.ok;
            size = await checked.length(file);
            if (!_isWanted(entry)) return const MapLayerWaiting();
          }
          // Shorter than it was saved: still arriving.
          if (size == null || (size < saved && !isGood)) return _notHere(entry, ref, checked);
          // The good copy is as long as it was saved, whatever the folder's is.
          if (size > saved) length = size;
          inFolder[file] = size;
        }
        lengths[key] = length;
      }
      entry.lengths = inFolder;
      _checkLengths(layer, lengths);

      final parts = <String, MapPartData>{};
      for (final key in keys) {
        final ref = layer.files[key]!;
        final data = ref['data'];
        Uint8List? bytes;
        if (data is! String) {
          final file = ref['file']! as String;
          if (checked == null) {
            bytes = await store!.read(file);
          } else {
            final found = await checked.readVerified(file, size: ref['size']! as int);
            // Said though the layer is gone: the file was renamed all the same.
            _tell(checked, ref, found);
            if (found.state == AttachmentState.damaged) return _damaged(entry, ref);
            bytes = found.bytes;
          }
          if (!_isWanted(entry)) return const MapLayerWaiting();
          if (bytes == null) return _notHere(entry, ref, checked);
          filesRead++;
          // It can have grown since.
          checkFileLength(ref['name']! as String, bytes.length, _capOf(key));
        }
        parts[key] = (
          name: ref['name']! as String,
          hash: ref['hash']! as String,
          bytes: bytes,
          data: data is String ? data : null,
        );
      }
      final read = await _run(_runner, (
        format: layer.format,
        member: layer.member,
        system: layer.system,
        parts: parts,
        limits: _limits,
      ));
      // Bytes embedded in the page don't change with the folder.
      entry.isOtherBytes = read is MapLayerReadFailed && read.isOtherBytes && inFolder.isNotEmpty;
      return switch (read) {
        MapLayerReadDone(:final layer) => MapLayerReady(layer),
        MapLayerReadFailed(problem: MapReadProblem.needsNewer) => const MapLayerNeedsNewer(),
        MapLayerReadFailed(problem: MapReadProblem.tooLarge, :final reason) => MapLayerTooLarge(reason),
        MapLayerReadFailed(:final reason) => MapLayerDamaged(reason),
      };
    } on MapFileException catch (e) {
      return e.problem == MapFileProblem.tooLarge ? MapLayerTooLarge(e.message) : MapLayerDamaged(e.message);
    } on Object catch (e) {
      // The name of a file is the user's: only the kind of failure is logged.
      debugPrint('Noted: reading a map layer failed: ${e.runtimeType}');
      // It may pass: any change in the folder tries again.
      entry.lengths = null;
      return const MapLayerDamaged('This layer\'s files can\'t be read.');
    }
  }

  static void _tell(MapCheckedFiles files, Map<String, Object?> ref, VerifiedAttachment found) {
    final notice = files.found.take(shownFileName(ref['name']! as String), ref['file']! as String, found);
    if (notice != null) files.notify(notice);
  }

  static MapLayerState _damaged(_Entry entry, Map<String, Object?> ref) {
    entry.isOtherBytes = true;
    return MapLayerDamaged(otherBytes(ref['name']! as String).message);
  }

  // One that was set aside is gone, and until something is there under its name
  // again nothing is on its way.
  static MapLayerState _notHere(_Entry entry, Map<String, Object?> ref, MapCheckedFiles? checked) {
    final file = ref['file']! as String;
    return checked != null && checked.found.isAside(file) && !checked.exists(file)
        ? _damaged(entry, ref)
        : const MapLayerMissing();
  }

  /// How long a file is as the page has it: embedded, or as it was saved.
  static int _savedLength(Map<String, Object?> ref) => switch (ref['data']) {
    final String data => data.length ~/ 4 * 3 - (data.endsWith('==') ? 2 : (data.endsWith('=') ? 1 : 0)),
    _ => ref['size']! as int,
  };

  /// The files that are read: those this version knows.
  static List<String> _keysOf(MapLayer layer) {
    final known = switch (layer.format) {
      MapLayerFormat.kml => const ['kml'],
      MapLayerFormat.kmz => const ['kmz'],
      MapLayerFormat.shapefile =>
        layer.files.containsKey('zip') ? const ['zip'] : const ['shp', 'shx', 'dbf', 'prj', 'cpg'],
    };
    return [
      for (final key in known)
        if (layer.files.containsKey(key)) key,
    ];
  }

  int _capOf(String key) => switch (key) {
    'shp' => _limits.shpBytes,
    'dbf' => _limits.dbfBytes,
    'shx' => MapLimits.shxBytes,
    'prj' => MapLimits.prjBytes,
    'cpg' => MapLimits.cpgBytes,
    'kml' => _limits.kmlBytes,
    _ => _limits.zipBytes,
  };

  void _checkLengths(MapLayer layer, Map<String, int> lengths) {
    String name(String key) => layer.files[key]!['name']! as String;
    if (lengths['shp'] case final shp?) {
      final file = name('shp'), dot = file.lastIndexOf('.');
      checkShapefileLengths(dot > 0 ? file.substring(0, dot) : file, (
        shp: shp,
        shx: lengths['shx'],
        dbf: lengths['dbf'],
      ), _limits);
    }
    for (final MapEntry(:key, :value) in lengths.entries) {
      checkFileLength(name(key), value, _capOf(key));
    }
  }

  @override
  void dispose() {
    _isDisposed = true;
    _changes?.removeListener(_filesChanged);
    for (final entry in _entries.values) {
      entry.rest();
    }
    _entries.clear();
    _share.dispose();
    super.dispose();
  }
}
