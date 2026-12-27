// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// The tiles of every map: the queue of requests and the cache, in memory only.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'imagery_address.dart';
import 'imagery_client.dart';
import 'imagery_platform.dart';

/// The most the cache holds.
const int imageryCacheBytes = 64 * 1024 * 1024;

/// The most requests under way at once, for all maps together.
const int imageryRequestsAtOnce = 4;

/// The most often a tile is asked for while the service answers that it is busy.
const int _busyTries = 2;

/// No tile. It names no address, which would tell the area looked at.
final class TileUnavailable implements Exception {
  const TileUnavailable({this.isAbsent = false});

  /// The service has no tile there.
  final bool isAbsent;

  @override
  String toString() => 'Imagery tile unavailable';
}

/// One wish for one tile. [bytes] never completes once [cancel] is called.
final class TileWish {
  TileWish._(this.bytes, this.cancel);

  final Future<Uint8List> bytes;
  final void Function() cancel;
}

final class _Job {
  _Job(this.address);

  final TileAddress address;
  final Set<Completer<Uint8List>> waiting = {};

  /// Set while a request is under way.
  TileRequest? request;
  int tries = 0;
}

final class _Kept {
  _Kept(this.bytes, this.until);

  final Uint8List bytes;
  final DateTime until;
}

/// Shared by every map, which [hold]s it while shown and [release]s it after:
/// with the last one the cache is dropped and every connection ended.
final class ImageryStore {
  ImageryStore({TileClient Function()? open, DateTime Function()? now, this.capacity = imageryCacheBytes})
    : _open = open ?? createTileClient,
      _now = now ?? DateTime.now;

  static final ImageryStore shared = ImageryStore();

  final TileClient Function() _open;
  final DateTime Function() _now;
  final int capacity;

  TileClient? _client;
  int _holders = 0;
  int _underWay = 0;
  final Map<TileAddress, _Job> _jobs = {};
  final Queue<_Job> _queue = Queue<_Job>();

  // Oldest use first.
  final Map<TileAddress, _Kept> _cache = {};
  int _cached = 0;

  // Kept when the last map goes: the service asked, not a map.
  DateTime? _pausedUntil;
  Timer? _wake;

  /// The bytes in the cache.
  int get cachedBytes => _cached;

  void hold() => _holders++;

  void release() {
    if (--_holders > 0) return;
    for (final job in _jobs.values) {
      job.request?.abort();
    }
    _jobs.clear();
    _queue.clear();
    _underWay = 0;
    _wake?.cancel();
    _wake = null;
    _cache.clear();
    _cached = 0;
    _client?.close();
    _client = null;
  }

  /// The tile, from the cache or the service. Ask through an [ImagerySession].
  TileWish _want(TileAddress address) {
    final completer = Completer<Uint8List>();
    final kept = _take(address);
    if (kept != null) {
      completer.complete(kept);
      return TileWish._(completer.future, () {});
    }
    var job = _jobs[address];
    if (job == null) {
      job = _jobs[address] = _Job(address);
      _queue.add(job);
    }
    job.waiting.add(completer);
    final wanted = job;
    _pump();
    return TileWish._(completer.future, () => _drop(wanted, completer));
  }

  void _drop(_Job job, Completer<Uint8List> completer) {
    if (!job.waiting.remove(completer) || job.waiting.isNotEmpty) return;
    if (!identical(_jobs[job.address], job)) return;
    _jobs.remove(job.address);
    _queue.remove(job);
    final request = job.request;
    if (request != null) {
      job.request = null;
      _underWay--;
      request.abort();
    }
    if (_queue.isEmpty) {
      _wake?.cancel();
      _wake = null;
    }
    // Later, so that a map that drops all its tiles sends none of them first.
    scheduleMicrotask(_pump);
  }

  void _pump() {
    while (_holders > 0 && _underWay < imageryRequestsAtOnce && _queue.isNotEmpty) {
      final pause = _pausedUntil?.difference(_now()) ?? Duration.zero;
      if (pause > Duration.zero) {
        // The wait may have been made longer meanwhile: it is read again.
        _wake ??= Timer(pause, () {
          _wake = null;
          _pump();
        });
        return;
      }
      unawaited(_run(_queue.removeFirst()));
    }
  }

  Future<void> _run(_Job job) async {
    _underWay++;
    final TileRequest request;
    try {
      request = (_client ??= _open()).get(job.address);
    } catch (_) {
      _underWay--;
      return _fail(job);
    }
    job.request = request;
    final reply = await request.reply;
    // Dropped in the meantime: already counted out.
    if (!identical(_jobs[job.address], job)) return;
    job.request = null;
    _underWay--;
    switch (reply) {
      case TileBytes(:final bytes, :final keep):
        final fits = await _isTile(bytes);
        if (!identical(_jobs[job.address], job)) break;
        if (!fits) {
          _fail(job);
          break;
        }
        _jobs.remove(job.address);
        _put(job.address, bytes, keep);
        for (final waiting in job.waiting) {
          waiting.complete(bytes);
        }
      case TileBusy(:final wait):
        final until = _now().add(wait);
        if (_pausedUntil == null || until.isAfter(_pausedUntil!)) _pausedUntil = until;
        if (++job.tries < _busyTries) {
          _queue.addFirst(job);
        } else {
          _fail(job);
        }
      case TileMissing(:final isAbsent):
        _fail(job, isAbsent: isAbsent);
    }
    _pump();
  }

  void _fail(_Job job, {bool isAbsent = false}) {
    if (identical(_jobs[job.address], job)) _jobs.remove(job.address);
    for (final waiting in job.waiting) {
      waiting.completeError(TileUnavailable(isAbsent: isAbsent));
    }
  }

  // The size is read from the file's header, before anything is decoded.
  Future<bool> _isTile(Uint8List bytes) async {
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? image;
    try {
      buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      image = await ui.ImageDescriptor.encoded(buffer);
      return image.width == imageryTileSide && image.height == imageryTileSide;
    } catch (_) {
      return false;
    } finally {
      image?.dispose();
      buffer?.dispose();
    }
  }

  Uint8List? _take(TileAddress address) {
    final kept = _cache.remove(address);
    if (kept == null) return null;
    if (!_now().isBefore(kept.until)) {
      _cached -= kept.bytes.length;
      return null;
    }
    _cache[address] = kept;
    return kept.bytes;
  }

  void _put(TileAddress address, Uint8List bytes, Duration keep) {
    if (keep <= Duration.zero || bytes.length > capacity) return;
    final old = _cache.remove(address);
    if (old != null) _cached -= old.bytes.length;
    _cache[address] = _Kept(bytes, _now().add(keep));
    _cached += bytes.length;
    while (_cached > capacity) {
      _cached -= _cache.remove(_cache.keys.first)!.bytes.length;
    }
  }
}

/// What one imagery layer asks for, from when it may fetch until it may not.
/// Nothing is asked for after [close].
final class ImagerySession {
  /// [failed] are the tiles that aren't asked for again; the owner empties it
  /// when the view changes. [absent] are those of them the service doesn't have.
  ImagerySession(this._store, this.failed, [Set<TileAddress>? absent]) : absent = absent ?? {};

  final ImageryStore _store;
  final Set<TileAddress> failed;
  final Set<TileAddress> absent;
  final Set<TileWish> _open = {};
  bool _closed = false;

  bool get isClosed => _closed;

  /// The wish for [address]. After [close] its bytes never complete.
  TileWish want(TileAddress address) {
    if (_closed) return TileWish._(Completer<Uint8List>().future, () {});
    if (failed.contains(address)) {
      return TileWish._(Future<Uint8List>.error(TileUnavailable(isAbsent: absent.contains(address))), () {});
    }
    final shared = _store._want(address);
    final answer = Completer<Uint8List>();
    var cancelled = false;
    late final TileWish wish;
    wish = TileWish._(answer.future, () {
      cancelled = true;
      _open.remove(wish);
      shared.cancel();
    });
    _open.add(wish);
    shared.bytes.then(
      (bytes) {
        if (cancelled) return;
        _open.remove(wish);
        answer.complete(bytes);
      },
      onError: (Object error, StackTrace stack) {
        if (cancelled) return;
        _open.remove(wish);
        failed.add(address);
        if (error is TileUnavailable && error.isAbsent) absent.add(address);
        answer.completeError(error, stack);
      },
    );
    return wish;
  }

  /// Drops every wish, which stops the requests no one else wants.
  void close() {
    if (_closed) return;
    _closed = true;
    for (final wish in _open.toList()) {
      wish.cancel();
    }
  }
}
