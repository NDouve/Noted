// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// What the tests of the box's widgets share: a page with one Map box, a
/// folder in memory and invented places in the middle of the Atlantic.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_box_map/noted_box_map.dart';
import 'package:noted_box_map/src/ui/imagery_store.dart';
import 'package:noted_box_map/src/ui/map_active.dart';
import 'package:noted_box_map/src/ui/map_box_view.dart';
import 'package:noted_box_map/src/ui/map_loader.dart';
import 'package:noted_box_map/src/ui/map_viewport.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

export 'package:noted_box_map/src/ui/map_active.dart';
export 'package:noted_box_map/src/ui/map_box_view.dart';

/// A page's folder in memory that tells lengths.
class MapFolder extends ChangeNotifier implements SizedAttachmentStore {
  MapFolder({this.storage = AttachmentStorage.folder});

  @override
  AttachmentStorage storage;

  final Map<String, Uint8List> files = {};
  final List<String> notices = [];
  final List<String> asked = [];

  @override
  Listenable get changes => this;

  /// Set to keep lengths from being told until it completes.
  Future<void>? held;

  @override
  Future<int?> length(String fileName) async {
    asked.add('length $fileName');
    await held;
    return files[fileName]?.length;
  }

  @override
  Future<Uint8List?> read(String fileName) async {
    asked.add('read $fileName');
    return files[fileName];
  }

  /// Puts [bytes] in the folder unless [isThere] is false, and gives the
  /// reference to them.
  Map<String, Object?> add(String name, Uint8List bytes, {bool isThere = true}) {
    final hash = contentHash(bytes), file = '$hash.${name.split('.').last}';
    if (isThere) files[file] = bytes;
    return {'name': name, 'size': bytes.length, 'hash': hash, 'file': file};
  }

  void arrive(String file, Uint8List bytes) {
    files[file] = bytes;
    notifyListeners();
  }

  @override
  Future<StoredAttachment> put(Uint8List bytes, {required String extension, AttachmentStorage? storage}) async {
    final hash = contentHash(bytes), name = attachmentFileName(hash, extension);
    if ((storage ?? this.storage) == AttachmentStorage.embedded && canEmbed(bytes)) {
      return StoredAttachment(hash: hash, fileName: name, embedded: bytes);
    }
    files[name] = bytes;
    return StoredAttachment(hash: hash, fileName: name);
  }

  @override
  bool exists(String fileName) => files.containsKey(fileName);

  @override
  void notify(String message) => notices.add(message);

  @override
  Future<List<IncomingFile>> pick({required bool imagesOnly}) async => const [];

  @override
  Future<void> open(String name, {String? fileName, Uint8List? bytes}) async {}

  @override
  Directory get cacheDirectory => throw UnimplementedError();
}

/// A folder that checks its files as the app's store does: a damaged one is set
/// aside, and a kept copy is put back where the file is gone.
final class CheckedMapFolder extends MapFolder implements VerifyingAttachmentStore {
  /// A page that can't be changed: nothing is renamed or put back.
  bool isReadOnly = false;

  /// Files that change while they are checked.
  final Set<String> moving = {};

  /// Files whose damaged copy can't be set aside; a kept copy is used for them.
  final Set<String> stuck = {};

  /// The copies kept for recovery: used where the folder has no good file.
  final Map<String, Uint8List> recovery = {};

  /// Files that are only a placeholder here: they exist and have no length.
  final Set<String> placeholders = {};

  @override
  bool exists(String fileName) =>
      super.exists(fileName) || placeholders.contains(fileName) || recovery.containsKey(fileName);

  @override
  Future<int?> length(String fileName) async => await super.length(fileName) ?? recovery[fileName]?.length;

  @override
  Future<VerifiedAttachment> verify(String fileName, {required int size}) {
    asked.add('verify $fileName');
    return _check(fileName, size);
  }

  @override
  Future<VerifiedAttachment> readVerified(String fileName, {required int size}) {
    asked.add('readVerified $fileName');
    return _check(fileName, size);
  }

  Future<VerifiedAttachment> _check(String file, int size) async {
    bool isGood(Uint8List bytes) => contentHash(bytes) == file.substring(0, 64);
    final kept = '$file.kept-1';
    if (!files.containsKey(file) && !isReadOnly && files.containsKey(kept)) {
      files[file] = files.remove(kept)!;
      notifyListeners();
    }
    final bytes = files[file];
    if (bytes == null || bytes.length < size || moving.contains(file)) {
      if (recovery[file] case final copy? when isGood(copy)) return VerifiedAttachment(AttachmentState.ok, bytes: copy);
      return const VerifiedAttachment(AttachmentState.syncing);
    }
    if (isGood(bytes)) return VerifiedAttachment(AttachmentState.ok, bytes: bytes);
    if (isReadOnly) return const VerifiedAttachment(AttachmentState.damaged);
    if (stuck.contains(file)) {
      final good = files[kept];
      return good == null
          ? VerifiedAttachment(AttachmentState.damaged, leftAt: file)
          : VerifiedAttachment(AttachmentState.ok, bytes: good, keptAs: kept, leftAt: file);
    }
    final aside = '$file.damaged-${contentHash(bytes).substring(0, 12)}';
    files[aside] = files.remove(file)!;
    notifyListeners();
    return VerifiedAttachment(AttachmentState.damaged, keptAs: aside, leftAt: aside);
  }
}

// The places: a few hundred meters of open sea.
const double seaLon = -40;
const double seaLat = 40;

String _point(String name, double lon, double lat, [Map<String, String> data = const {}]) =>
    '<Placemark><name>$name</name>${_extended(data)}<Point><coordinates>$lon,$lat</coordinates></Point></Placemark>';

String _extended(Map<String, String> data) => data.isEmpty
    ? ''
    : '<ExtendedData>${[for (final MapEntry(:key, :value) in data.entries) '<Data name="$key"><value>$value</value></Data>'].join()}</ExtendedData>';

String _ring(List<(double, double)> vertices) => [for (final (x, y) in vertices) '$x,$y'].join(' ');

String _area(String name, double lon, double lat, double side, [Map<String, String> data = const {}]) =>
    '<Placemark><name>$name</name>${_extended(data)}<Polygon><outerBoundaryIs><LinearRing><coordinates>'
    '${_ring([(lon, lat), (lon + side, lat), (lon + side, lat + side), (lon, lat + side), (lon, lat)])}'
    '</coordinates></LinearRing></outerBoundaryIs></Polygon></Placemark>';

Uint8List _kml(List<String> placemarks) => utf8.encode('<kml><Document>${placemarks.join()}</Document></kml>');

/// Two plots, one inside the other, and a third beside them.
Uint8List plotsKml() => _kml([
  _area('North plot', seaLon, seaLat, 0.004, {'Owner': 'A. Keeper', 'Plot': '1'}),
  _area('Inner plot', seaLon + 0.001, seaLat + 0.001, 0.002, {'Owner': 'B. Sailor', 'Plot': '2'}),
  _area('East plot', seaLon + 0.005, seaLat, 0.003, {'Owner': 'C. Gull', 'Plot': '3'}),
]);

/// A track and two buoys.
Uint8List trackKml() => _kml([
  '<Placemark><name>Boat track</name><LineString><coordinates>'
      '${_ring([(seaLon - 0.002, seaLat - 0.002), (seaLon + 0.008, seaLat + 0.006)])}'
      '</coordinates></LineString></Placemark>',
  _point('Red buoy', seaLon + 0.002, seaLat + 0.0045),
  _point('Green buoy', seaLon + 0.006, seaLat + 0.0045),
]);

/// The JSON of a KML layer with [bytes] in [folder], its summary as an import
/// writes it.
Map<String, Object?> kmlLayer(
  MapFolder folder,
  String id,
  String name,
  Uint8List bytes, {
  bool isThere = true,
  Map<String, Object?> more = const {},
}) {
  final features = readKml('$id.kml', bytes, MapLimits.desktop);
  final bounds = MapPreparedLayer(features).bounds;
  return {
    'id': id,
    'name': name,
    'format': 'kml',
    'files': {'kml': folder.add('$id.kml', bytes, isThere: isThere)},
    'crs': {'from': 'file', 'name': 'WGS84'},
    'summary': {
      'features': features.length,
      'bounds': ?bounds?.toJson(),
      'fields': [
        for (final field in features.fields) {'name': field.name, 'type': field.type.name},
      ],
    },
    ...more,
  };
}

/// The plots, with the track and buoys over them.
MapData seaMap(MapFolder folder, {Map<String, Object?> more = const {}, Map<String, Object?> plots = const {}}) =>
    MapData.read({
      'title': 'Sea plots',
      'units': 'metric',
      'layers': [
        kmlLayer(folder, 'plots', 'Plots', plotsKml(), more: plots),
        kmlLayer(folder, 'track', 'Track', trackKml()),
      ],
      ...more,
    });

Future<MapLayerRead> readHere(MapLayerRead Function() work) async => work();

/// A picker the user cancels, for a map that offers one.
Future<List<OfferedFile>> noPick() async => const [];

/// Runs an import's job at once, so that a widget test needs no isolate.
Future<R> importHere<R>(R Function() job) async => job();

/// A page with one Map box.
final class MapWorld {
  MapWorld(
    this.t,
    MapData data, {
    Size size = newMapBoxSize,
    MapFolder? folder,
    this.permission,
    this.pickFiles,
    PickMapPage? pickPage,
    this.tiles,
    ImageryUnavailable? unavailable,
    bool panel = false,
    this.toolbar = ToolbarStyle.contextual,
    String? raw,
    bool sealed = false,
    MapRunner? runner,
    MapImportRunner? importRunner,
    MapLimits? limits,
  }) : folder = folder ?? MapFolder() {
    module = MapModule(
      imagery: permission,
      pickFiles: pickFiles,
      pickPage: pickPage,
      limits: limits,
      runner: runner ?? readHere,
      importRunner: importRunner ?? importHere,
      imageryStore: tiles,
      imageryProblem: unavailable,
    );
    module.panel.isOpen = panel;
    final bounds = Bounds(40, 40, size.width, size.height);
    // With [raw] the page holds that text for the box, as from a file.
    var box = raw == null
        ? commitBox(createBox(module.codec, bounds), module.codec, data)
        : BoxRecord.create(
            id: '0123456789abcdef',
            typeId: module.codec.typeId,
            dataVersion: 1,
            bounds: bounds,
            data: RawJson.trusted(raw),
            snapshotText: '',
            rev: 'r1',
          );
    if (sealed) box = box.withSeal(BoxSeal(rev: box.rev, at: 5, by: 'steward'));
    id = box.id;
    c = CanvasController(
      NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(box),
      ModuleRegistry()..register(module, isDefault: true),
    );
    addTearDown(c.dispose);
  }

  final WidgetTester t;
  final MapFolder folder;
  final ImageryPermission? permission;
  final PickMapFiles? pickFiles;
  final ImageryStore? tiles;

  /// Set to show the page read-only without telling the controller.
  final ValueNotifier<bool> frozen = ValueNotifier(false);

  /// Set to show another page in the same place, as a page switch does.
  final ValueNotifier<CanvasController?> otherPage = ValueNotifier(null);
  final ToolbarStyle toolbar;
  late final MapModule module;
  late final CanvasController c;
  late final String id;
  final GlobalKey<PageCanvasState> canvas = GlobalKey();

  Future<void> pump({
    Size window = const Size(1100, 800),
    Brightness brightness = Brightness.light,
    bool touch = false,
    double textScale = 1,
  }) async {
    t.view.physicalSize = window;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: notedThemeData(brightness, touch: touch),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: Listenable.merge([c, otherPage, frozen]),
            builder: (_, _) => PageCanvas(
              key: canvas,
              readOnly: frozen.value,
              controller: otherPage.value ?? c,
              toolbar: toolbar.layout,
              disallowedTypes: (otherPage.value ?? c).disallowedTypes,
              attachments: folder,
            ),
          ),
        ),
      ),
    );
    await settle();
  }

  /// Lets layers be read and pictures be drawn.
  Future<void> settle() async {
    for (var i = 0; i < 30; i++) {
      await t.pump(const Duration(milliseconds: 1));
      if (i < 5) continue;
      final views = t.stateList<MapBoxViewState>(find.byType(MapBoxView));
      if (views.every((view) => !view.loader.isBusy && !view.picture.isDrawing && !view.selection.isDrawing)) break;
    }
    await t.pump();
  }

  Future<void> enter() async {
    expect(c.enterFocusView(id), isTrue);
    await settle();
  }

  MapBoxViewState get state => t.state(find.byType(MapBoxView));
  Finder get surface => find.byKey(mapSurfaceKey);
  ActiveMap get map => state.map!;
  MapViewController get view => state.view;
  BoxRecord? get record => c.page.node(id) as BoxRecord?;

  /// What the page holds.
  MapData get saved => module.codec.decode(record!.data!.decode(), 1);

  String get status => t.widget<Text>(find.byKey(mapStatusKey)).data!;

  /// The place in the window of a longitude and latitude.
  Offset place(double lon, double lat) {
    final at = view.camera.toScreen(lon, lat);
    return t.getTopLeft(surface) + Offset(at.x, at.y);
  }

  Offset get middle => t.getCenter(surface);

  Future<void> click(Offset at, {PointerDeviceKind kind = PointerDeviceKind.mouse}) async {
    await t.tapAt(at, kind: kind, buttons: kPrimaryButton);
    await t.pump(const Duration(milliseconds: 400));
    await settle();
  }

  Future<void> key(LogicalKeyboardKey key, {String? character}) async {
    await t.sendKeyEvent(key, character: character);
    await settle();
  }

  Future<void> tap(Finder finder) async {
    await t.ensureVisible(finder);
    await t.pump();
    await t.tap(finder);
    await t.pump(const Duration(milliseconds: 400));
    await settle();
  }

  Future<void> wheel(Offset at, double by) async {
    await t.sendEventToBinding(PointerScrollEvent(position: at, scrollDelta: Offset(0, by)));
    await settle();
  }

  /// Gives the page [data] for the box, as sync does.
  Future<void> outside(MapData data) async {
    c.applyExternal(
      c.page.replaceNode(commitBox(record!, module.codec, data, device: 'other', at: 1900000000000)),
      save: false,
    );
    await settle();
  }
}

/// What assistive technology is told from now on.
List<String> announced(WidgetTester t) {
  final said = <String>[], messenger = t.binding.defaultBinaryMessenger;
  messenger.setMockDecodedMessageHandler<Object?>(SystemChannels.accessibility, (message) async {
    if (message case {'type': 'announce', 'data': {'message': final String text}}) said.add(text);
    return null;
  });
  addTearDown(() => messenger.setMockDecodedMessageHandler<Object?>(SystemChannels.accessibility, null));
  return said;
}

/// The app's fonts, for what is looked at.
Future<void> loadFonts() async {
  final loader = FontLoader('Inter');
  for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
    final file = File('../../../app/assets/fonts/Inter/Inter-$weight.ttf');
    if (!file.existsSync()) return;
    loader.addFont(Future.value(ByteData.sublistView(file.readAsBytesSync())));
  }
  await loader.load();
  final icons = File(
    '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
  );
  await (FontLoader('MaterialIcons')..addFont(Future.value(ByteData.sublistView(icons.readAsBytesSync())))).load();
}

/// The bytes of [image] as PNG, for a tile.
Future<Uint8List> pngOf(ui.Image image) async =>
    (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();

/// A shapefile of one point at [x], [y].
Uint8List onePointShapefile(double x, double y) {
  final bytes = ByteData(100 + 8 + 20);
  bytes
    ..setInt32(0, 9994)
    ..setInt32(24, bytes.lengthInBytes ~/ 2)
    ..setInt32(28, 1000, Endian.little)
    ..setInt32(32, 1, Endian.little)
    ..setFloat64(36, x, Endian.little)
    ..setFloat64(44, y, Endian.little)
    ..setFloat64(52, x, Endian.little)
    ..setFloat64(60, y, Endian.little)
    ..setInt32(100, 1)
    ..setInt32(104, 10)
    ..setInt32(108, 1, Endian.little)
    ..setFloat64(112, x, Endian.little)
    ..setFloat64(120, y, Endian.little);
  return bytes.buffer.asUint8List();
}

/// One layer of one point, whose system (UTM zone 24N) the user chose.
MapData sparMap(MapFolder folder) => MapData.read({
  'layers': [
    {
      'id': 's',
      'name': 'Spar',
      'format': 'shapefile',
      'files': {'shp': folder.add('spar.shp', onePointShapefile(500000, 4400000))},
      'crs': {'from': 'user', 'id': 'EPSG:32624', 'name': 'WGS 84 / UTM zone 24N'},
      'summary': {'features': 1},
    },
  ],
});
