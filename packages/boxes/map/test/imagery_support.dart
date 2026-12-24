// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// What the imagery tests share. No test touches the network.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_box_map/noted_box_map.dart';
import 'package:noted_box_map/src/ui/imagery_address.dart';
import 'package:noted_box_map/src/ui/imagery_client.dart';
import 'package:noted_box_map/src/ui/imagery_store.dart';

/// Any `HttpClient` made while a test runs fails it.
void blockNetwork() {
  HttpOverrides? before;
  setUp(() {
    before = HttpOverrides.current;
    HttpOverrides.global = _NoNetwork();
  });
  tearDown(() => HttpOverrides.global = before);
}

final class _NoNetwork extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) => throw StateError('A test used the network.');
}

/// A tile source that answers when the test says so.
final class FakeClient implements TileClient {
  final List<FakeRequest> requests = [];
  bool closed = false;

  /// The requests neither answered nor stopped.
  List<FakeRequest> get open => [
    for (final r in requests)
      if (!r.isDone) r,
  ];

  @override
  TileRequest get(TileAddress address) {
    final request = FakeRequest(address);
    requests.add(request);
    return request;
  }

  @override
  void close() => closed = true;

  void answerAll({Duration keep = const Duration(hours: 1), Uint8List? bytes}) {
    for (final request in open) {
      request.answer(TileBytes(bytes ?? tile(), keep: keep));
    }
  }
}

final class FakeRequest implements TileRequest {
  FakeRequest(this.address);

  final TileAddress address;
  final Completer<TileReply> _reply = Completer<TileReply>();
  bool aborted = false;

  bool get isDone => _reply.isCompleted;

  @override
  Future<TileReply> get reply => _reply.future;

  @override
  void abort() {
    aborted = true;
    if (!_reply.isCompleted) _reply.complete(const TileMissing());
  }

  void answer(TileReply reply) => _reply.complete(reply);
}

final class FakePermission extends ChangeNotifier implements ImageryPermission {
  FakePermission([Iterable<String> allowed = const ['box']]) : _allowed = {...allowed};

  final Set<String> _allowed;

  @override
  bool isAllowed(String boxId) => _allowed.contains(boxId);

  @override
  void allow(String boxId) {
    _allowed.add(boxId);
    notifyListeners();
  }

  void revoke(String boxId) {
    _allowed.remove(boxId);
    notifyListeners();
  }
}

MapData mapData({bool on = true, String? source}) => MapData.read({
  'units': 'metric',
  'imagery': {'on': on, 'source': ?source},
});

/// A PNG of one grey, [side] pixels square.
Uint8List tile([int side = 256]) {
  final rows = Uint8List((side + 1) * side);
  for (var y = 0; y < side; y++) {
    rows.fillRange(y * (side + 1) + 1, (y + 1) * (side + 1), 128);
  }
  Uint8List chunk(String type, List<int> data) {
    final body = [...type.codeUnits, ...data];
    var crc = 0xffffffff;
    for (final byte in body) {
      crc ^= byte;
      for (var i = 0; i < 8; i++) {
        crc = crc.isOdd ? (crc >> 1) ^ 0xedb88320 : crc >> 1;
      }
    }
    return (BytesBuilder()
          ..add(_word(data.length))
          ..add(body)
          ..add(_word(crc ^ 0xffffffff)))
        .takeBytes();
  }

  return (BytesBuilder()
        ..add([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])
        ..add(chunk('IHDR', [..._word(side), ..._word(side), 8, 0, 0, 0, 0]))
        ..add(chunk('IDAT', zlib.encode(rows)))
        ..add(chunk('IEND', const [])))
      .takeBytes();
}

List<int> _word(int value) => [(value >> 24) & 255, (value >> 16) & 255, (value >> 8) & 255, value & 255];

/// One map on a page, and what surrounds it. At longitude and latitude 0 the
/// view's middle is a corner of four tiles.
final class ImageryPage {
  ImageryPage(this.tester) {
    store = ImageryStore(open: () => client);
  }

  final WidgetTester tester;
  final client = FakeClient();
  late final ImageryStore store;
  FakePermission? permission = FakePermission();
  MapData data = mapData();
  bool offscreen = false;
  bool encrypted = false;
  bool hidden = false;
  bool open = true;
  double longitude = 0;
  double latitude = 0;
  double zoom = 10;
  Size size = const Size(256, 256);
  Offset pan = Offset.zero;
  Widget Function(Widget map) around = (map) => map;

  Widget _map() => MapImagery(
    boxId: 'box',
    data: data,
    permission: permission,
    offscreen: offscreen,
    inEncryptedBox: encrypted,
    longitude: longitude,
    latitude: latitude,
    zoom: zoom,
    size: size,
    store: store,
  );

  Future<void> draw() => tester.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: Align(
        alignment: Alignment.topLeft,
        child: open
            ? Offstage(
                offstage: hidden,
                child: Transform.translate(offset: pan, child: around(_map())),
              )
            : const SizedBox(),
      ),
    ),
  );

  /// Drawn, measured, and what that leads to drawn.
  Future<void> show() async {
    await draw();
    await settle(tester);
  }

  bool get layer => find.byType(TileLayer).evaluate().isNotEmpty;
}

void lifecycle(WidgetTester tester, AppLifecycleState state) => tester.binding.handleAppLifecycleStateChanged(state);

/// Lets the engine's image work, which real time runs, finish and be drawn.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump();
  }
}

/// Answers every open request with a tile, and draws what comes of it.
Future<void> deliver(WidgetTester tester, FakeClient client) async {
  client.answerAll();
  await settle(tester);
}
