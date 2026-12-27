// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A page with a map box, its files, and the files a user gives.

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_box_map/noted_box_map.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'reader_support.dart';

/// A module that only holds the codec: the view is another task's.
final class TestMapModule extends BoxModule<MapData> {
  @override
  final BoxCodec<MapData> codec = const MapCodec();

  @override
  Widget buildEditor(BuildContext context, BoxContext<MapData> box) => const SizedBox.expand();

  @override
  Widget buildView(BuildContext context, BoxContext<MapData> box) => const SizedBox.expand();
}

/// The page's files, kept in memory.
class FakeStore extends ChangeNotifier implements AttachmentStore {
  @override
  AttachmentStorage storage = AttachmentStorage.folder;

  final Map<String, Uint8List> folder = {};
  final List<String> notices = [];
  int puts = 0;

  /// Makes the put with this number, counted from 1, fail.
  int? failPut;

  /// Holds every put until completed.
  Completer<void>? putGate;

  @override
  Future<StoredAttachment> put(Uint8List bytes, {required String extension, AttachmentStorage? storage}) async {
    final number = ++puts;
    await putGate?.future;
    if (number == failPut) throw const FileSystemException('The folder rejects new files');
    final hash = contentHash(bytes), name = attachmentFileName(hash, extension);
    if ((storage ?? this.storage) == AttachmentStorage.embedded && canEmbed(bytes)) {
      return StoredAttachment(hash: hash, fileName: name, embedded: bytes);
    }
    folder[name] = bytes;
    return StoredAttachment(hash: hash, fileName: name);
  }

  @override
  Future<Uint8List?> read(String fileName) async => folder[fileName];

  @override
  bool exists(String fileName) => folder.containsKey(fileName);

  @override
  Listenable get changes => this;

  @override
  Directory get cacheDirectory => throw UnimplementedError();

  @override
  void notify(String message) => notices.add(message);

  @override
  Future<void> open(String name, {String? fileName, Uint8List? bytes}) async {}

  @override
  Future<List<IncomingFile>> pick({required bool imagesOnly}) async => throw UnimplementedError();
}

/// A file the user gave, and how often it was read.
final class Given {
  Given(this.name, this.bytes, {int? length, this.onRead}) : length = length ?? bytes.length;

  final String name;
  Uint8List bytes;
  final int length;
  int reads = 0;

  /// Runs before a read answers; it can throw, or wait.
  FutureOr<void> Function(int read)? onRead;

  late final OfferedFile file = OfferedFile(
    name,
    length: length,
    read: () async {
      final number = ++reads;
      await onRead?.call(number);
      return bytes;
    },
  );
}

List<OfferedFile> offered(List<Given> files) => [for (final given in files) given.file];

/// The files of a fixture shapefile, `.prj` included unless [without] has it.
List<Given> shapefile(String name, {Set<String> without = const {}, String? as}) => [
  for (final part in ['shp', 'shx', 'dbf', 'prj', 'cpg'])
    if (!without.contains(part) && File('test/fixtures/$name.$part').existsSync())
      Given('${as ?? name}.$part', fixture('$name.$part')),
];

Given text(String name, String content) => Given(name, Uint8List.fromList(content.codeUnits));

/// Runs a job at once, so that a widget test needs no isolate.
Future<R> inline<R>(R Function() job) async => job();

/// Not the drawing's palette: what the import takes is a parameter.
const List<int> testPalette = [0xFF110000, 0xFF002200, 0xFF000033];

const String nad27Prj =
    'GEOGCS["GCS_North_American_1927",DATUM["D_North_American_1927",SPHEROID["Clarke_1866",6378206.4,294.9786982]],'
    'PRIMEM["Greenwich",0],UNIT["Degree",0.0174532925199433]]';

/// An open page with one map box, in Focus view.
final class MapPage {
  MapPage({MapData? data}) {
    final box = commitBox(
      createBox(module.codec, const Bounds(40, 40, 480, 360)),
      module.codec,
      data ?? MapData.empty(),
    );
    id = box.id;
    c = CanvasController(
      NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(box),
      ModuleRegistry()..register(module, isDefault: true),
    );
    addTearDown(() {
      if (!c.isDisposed) c.dispose();
    });
  }

  final TestMapModule module = TestMapModule();
  final FakeStore store = FakeStore();
  late final CanvasController c;
  late final String id;

  /// What was committed by an import.
  final List<MapData> committed = [];

  late final CanvasMapImportTarget target = CanvasMapImportTarget(
    c,
    id,
    attachments: store,
    onCommitted: committed.add,
  );

  BoxRecord? get record => c.page.node(id) as BoxRecord?;

  /// What the page holds.
  MapData get saved => module.codec.decode(record!.data!.decode(), 1);

  /// Gives the page [data] for the box, as sync does.
  void outside(MapData data) => c.applyExternal(
    c.page.replaceNode(commitBox(record!, module.codec, data, device: 'other', at: 1900000000000)),
    save: false,
  );

  void delete() => c.applyExternal(c.page.removeNode(id), save: false);
}

/// Loads the app's font and the icons, for pictures.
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
