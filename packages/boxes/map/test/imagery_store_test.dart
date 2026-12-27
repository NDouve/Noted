// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/src/ui/imagery_address.dart';
import 'package:noted_box_map/src/ui/imagery_client.dart';
import 'package:noted_box_map/src/ui/imagery_store.dart';

import 'imagery_support.dart';

TileAddress _at(int column) => TileAddress.at(5, 1, column)!;

Future<void> _turn() => Future<void>.delayed(const Duration(milliseconds: 20));

/// A store held by one map, and one session of it.
final class _Rig {
  _Rig({int capacity = imageryCacheBytes}) {
    store = ImageryStore(open: () => (client..closed = false), now: () => now, capacity: capacity)..hold();
    session = ImagerySession(store, failed);
  }

  final client = FakeClient();
  final failed = <TileAddress>{};
  var now = DateTime.utc(2026, 12, 24);
  late final ImageryStore store;
  late ImagerySession session;

  /// What became of the wish: its bytes, its error, or nothing yet.
  List<Object> ask(int column, [ImagerySession? from]) {
    final result = <Object>[];
    (from ?? session).want(_at(column)).bytes.then(result.add, onError: (Object e) => result.add(e));
    return result;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  blockNetwork();

  test('at most 4 requests are under way', () async {
    final rig = _Rig();
    final results = [for (var i = 0; i < 6; i++) rig.ask(i)];
    expect(rig.client.requests, hasLength(4));
    rig.client.requests.first.answer(TileBytes(tile(), keep: Duration.zero));
    await _turn();
    expect(results.first.single, isA<Uint8List>());
    expect(rig.client.requests, hasLength(5));
  });

  test('one request serves all who want the tile', () async {
    final rig = _Rig();
    final other = ImagerySession(rig.store, {});
    final first = rig.ask(0);
    final second = rig.ask(0, other);
    expect(rig.client.requests, hasLength(1));
    other.close();
    expect(rig.client.requests.single.aborted, isFalse);
    rig.client.answerAll();
    await _turn();
    expect(first.single, isA<Uint8List>());
    expect(second, isEmpty);
  });

  test('closing aborts what is under way and sends nothing more', () async {
    final rig = _Rig();
    final results = [for (var i = 0; i < 6; i++) rig.ask(i)];
    rig.session.close();
    await _turn();
    expect(rig.client.requests, hasLength(4));
    expect(rig.client.requests.map((r) => r.aborted), everyElement(isTrue));
    expect(results, everyElement(isEmpty));
    rig.ask(7);
    expect(rig.client.requests, hasLength(4));
  });

  test('a wish cancelled alone frees its place for the next', () async {
    final rig = _Rig();
    final first = rig.session.want(_at(0));
    for (var i = 1; i < 5; i++) {
      rig.ask(i);
    }
    first.cancel();
    await _turn();
    expect(rig.client.requests.first.aborted, isTrue);
    expect(rig.client.requests, hasLength(5));
    expect(rig.client.open, hasLength(4));
  });

  test('a kept tile is not asked for again until it is stale', () async {
    final rig = _Rig();
    rig.ask(0);
    rig.client.answerAll(keep: const Duration(minutes: 10));
    await _turn();
    final again = rig.ask(0);
    await _turn();
    expect(again.single, isA<Uint8List>());
    expect(rig.client.requests, hasLength(1));
    rig.now = rig.now.add(const Duration(minutes: 10));
    rig.ask(0);
    expect(rig.client.requests, hasLength(2));
  });

  test('a tile that may not be kept is not', () async {
    final rig = _Rig();
    rig.ask(0);
    rig.client.answerAll(keep: Duration.zero);
    await _turn();
    expect(rig.store.cachedBytes, 0);
    rig.ask(0);
    expect(rig.client.requests, hasLength(2));
  });

  test('the cache holds 64 MiB and drops the least used first', () async {
    expect(imageryCacheBytes, 64 * 1024 * 1024);
    final size = tile().length;
    final rig = _Rig(capacity: 2 * size);
    for (final column in [0, 1]) {
      rig.ask(column);
      rig.client.answerAll();
      await _turn();
    }
    rig.ask(0); // Used again, so 1 is the oldest.
    rig.ask(2);
    rig.client.answerAll();
    await _turn();
    expect(rig.store.cachedBytes, 2 * size);
    rig.ask(0);
    expect(rig.client.requests, hasLength(3));
    rig.ask(1);
    expect(rig.client.requests, hasLength(4));
  });

  test('with the last map the cache and the connections go', () async {
    final rig = _Rig();
    rig.store.hold();
    rig.ask(0);
    rig.client.answerAll();
    await _turn();
    rig.ask(1);
    rig.store.release();
    expect(rig.store.cachedBytes, greaterThan(0));
    expect(rig.client.closed, isFalse);
    rig.store.release();
    expect(rig.store.cachedBytes, 0);
    expect(rig.client.closed, isTrue);
    expect(rig.client.requests.last.aborted, isTrue);
  });

  test('nothing is sent for a store no map holds', () async {
    final rig = _Rig();
    rig.store.release();
    rig.ask(0);
    await _turn();
    expect(rig.client.requests, isEmpty);
  });

  for (final (name, bytes) in [
    ('of another size', tile(512)),
    ('that is no image', Uint8List.fromList([1, 2, 3])),
  ]) {
    test('a tile $name is refused and not kept', () async {
      final rig = _Rig();
      final result = rig.ask(0);
      rig.client.answerAll(bytes: bytes);
      await _turn();
      expect(result.single, isA<TileUnavailable>());
      expect(rig.store.cachedBytes, 0);
    });
  }

  test('a failed tile is not asked for again until the owner forgets it', () async {
    final rig = _Rig();
    final first = rig.ask(0);
    rig.client.requests.single.answer(const TileMissing());
    await _turn();
    expect(first.single.toString(), 'Imagery tile unavailable');
    final again = rig.ask(0);
    await _turn();
    expect(again.single, isA<TileUnavailable>());
    expect(rig.client.requests, hasLength(1));
    rig.failed.clear();
    rig.ask(0);
    expect(rig.client.requests, hasLength(2));
  });

  test('a busy service gets nothing until its time is over, then the tile once more', () async {
    final rig = _Rig();
    final result = rig.ask(0);
    rig.client.requests.single.answer(const TileBusy(Duration(milliseconds: 200)));
    await _turn();
    rig.ask(1);
    expect(rig.client.requests, hasLength(1));
    rig.now = rig.now.add(const Duration(seconds: 1));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(rig.client.requests.map((r) => r.address), [_at(0), _at(0), _at(1)]);
    rig.client.requests[1].answer(const TileBusy(Duration(milliseconds: 1)));
    await _turn();
    expect(result.single, isA<TileUnavailable>());
  });

  test('a longer wait that comes later holds', () async {
    final rig = _Rig();
    rig.ask(0);
    rig.ask(1);
    rig.client.requests[0].answer(const TileBusy(Duration(milliseconds: 100)));
    await _turn();
    rig.client.requests[1].answer(const TileBusy(Duration(minutes: 1)));
    await _turn();
    rig.now = rig.now.add(const Duration(seconds: 1));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(rig.client.requests, hasLength(2));
    rig.store.release();
  });

  test('the wait outlasts the maps that were there', () async {
    final rig = _Rig();
    rig.ask(0);
    rig.client.requests.single.answer(const TileBusy(Duration(minutes: 1)));
    await _turn();
    rig.store.release();
    rig.store.hold();
    final session = ImagerySession(rig.store, {});
    rig.ask(1, session);
    expect(rig.client.requests, hasLength(1));
    session.close();
    rig.store.release();
  });
}
