// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// The tile client where `dart:io` is: everywhere but the browser.
library;

import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'imagery_address.dart';
import 'imagery_client.dart';
import 'imagery_text.dart';

/// Why this build has no imagery, or null where it has.
const ImageryUnavailable? imageryUnavailable = null;

TileClient createTileClient() => HttpTileClient();

/// The largest tile taken, counted as it arrives.
const int maxTileBytes = 1024 * 1024;

/// The longest a request may take, from start to last byte.
const Duration tileTimeout = Duration(seconds: 15);

/// The longest a `Retry-After` is obeyed for.
const Duration maxRetryAfter = Duration(minutes: 5);

/// The wait after a 429 or 503 that names none.
const Duration defaultRetryAfter = Duration(seconds: 30);

/// How long a tile is kept when the answer says nothing about it. Memory only,
/// so it ends with the app at the latest.
const Duration unstatedKeep = Duration(hours: 1);

/// Fetches over `dart:io`: the one host, no redirects, no cookies, no referrer
/// (the class sends none of its own) and a `User-Agent` that says nothing about
/// the user or the machine.
final class HttpTileClient implements TileClient {
  HttpTileClient({HttpClient? http, DateTime Function()? now})
    : _http = http ?? HttpClient(),
      _now = now ?? DateTime.now {
    _http
      ..userAgent = 'Noted'
      ..connectionTimeout = tileTimeout
      ..maxConnectionsPerHost = 4;
  }

  final HttpClient _http;
  final DateTime Function() _now;

  @override
  TileRequest get(TileAddress address) => _Request(_http, address.uri, _now);

  @override
  void close() => _http.close(force: true);
}

final class _Request implements TileRequest {
  _Request(HttpClient http, Uri uri, this._now) {
    _timer = Timer(tileTimeout, abort);
    unawaited(_run(http, uri));
  }

  final DateTime Function() _now;
  final Completer<TileReply> _reply = Completer<TileReply>();
  late final Timer _timer;
  HttpClientRequest? _request;
  StreamSubscription<List<int>>? _body;

  @override
  Future<TileReply> get reply => _reply.future;

  @override
  void abort() {
    if (_reply.isCompleted) return;
    _end(const TileMissing());
    _request?.abort();
  }

  void _end(TileReply reply) {
    if (_reply.isCompleted) return;
    _timer.cancel();
    unawaited(_body?.cancel());
    _reply.complete(reply);
  }

  Future<void> _run(HttpClient http, Uri uri) async {
    try {
      final request = await http.getUrl(uri);
      // Stopped while connecting: the request is never sent.
      if (_reply.isCompleted) return request.abort();
      _request = request;
      request.followRedirects = false;
      request.cookies.clear();
      request.headers.set(HttpHeaders.acceptHeader, 'image/*');
      final response = await request.close();
      // A body nobody listens to would hold its connection.
      try {
        if (!_reply.isCompleted) _read(response);
      } finally {
        if (_body == null) _discard(response);
      }
    } catch (_) {
      _end(const TileMissing());
    }
  }

  // Ends a body that isn't wanted, which closes its connection.
  void _discard(HttpClientResponse response) =>
      unawaited(response.listen(null, onError: (Object _) {}).cancel());

  void _read(HttpClientResponse response) {
    final status = response.statusCode;
    final headers = response.headers;
    if (status == HttpStatus.tooManyRequests || status == HttpStatus.serviceUnavailable) {
      return _end(TileBusy(_retryAfter(headers)));
    }
    if (status == HttpStatus.notFound) return _end(const TileMissing(isAbsent: true));
    if (status != HttpStatus.ok ||!_isImage(headers) || response.contentLength > maxTileBytes) {
      return _end(const TileMissing());
    }
    final keep = _keep(headers);
    final bytes = BytesBuilder(copy: false);
    _body = response.listen(
      (chunk) {
        if (bytes.length + chunk.length > maxTileBytes) return _end(const TileMissing());
        bytes.add(chunk);
      },
      onError: (Object _) => _end(const TileMissing()),
      onDone: () => _end(TileBytes(bytes.takeBytes(), keep: keep)),
      cancelOnError: true,
    );
  }

  // A service may send a header twice, which `HttpHeaders.value` throws on:
  // every line is taken here. `dart:io` keeps only the last line of
  // `Content-Type`, `Date` and `Expires`, so those are read with `value`.
  List<String> _lines(HttpHeaders headers, String name) => [
    for (final line in headers[name] ?? const <String>[]) line.trim(),
  ];

  // Not `HttpHeaders.contentType`, which throws on some. Whether it is an image
  // is seen from its bytes.
  bool _isImage(HttpHeaders headers) =>
      headers.value(HttpHeaders.contentTypeHeader)?.trim().toLowerCase().startsWith('image/') ?? false;

  DateTime? _date(String? value) {
    if (value == null) return null;
    try {
      return HttpDate.parse(value);
    } catch (_) {
      return null;
    }
  }

  // The longest wait any line names.
  Duration _retryAfter(HttpHeaders headers) {
    Duration? longest;
    for (final value in _lines(headers, HttpHeaders.retryAfterHeader)) {
      final seconds = int.tryParse(value);
      final wait = seconds == null
          ? _date(value)?.difference(_now())
          : Duration(seconds: seconds.clamp(0, maxRetryAfter.inSeconds));
      if (wait != null && (longest == null || wait > longest)) longest = wait;
    }
    if (longest == null) return defaultRetryAfter;
    if (longest > maxRetryAfter) return maxRetryAfter;
    return longest < const Duration(seconds: 1) ? const Duration(seconds: 1) : longest;
  }

  // `Cache-Control` decides over `Expires`. Without conditional requests,
  // `no-cache` is the same as `no-store`.
  Duration _keep(HttpHeaders headers) {
    final control = [
      for (final line in _lines(headers, HttpHeaders.cacheControlHeader))
        for (final part in line.split(',')) part.trim().toLowerCase(),
    ];
    if (control.any((d) => d == 'no-store' || d.startsWith('no-cache'))) return Duration.zero;
    // Of lines that differ, the one that keeps for the shortest time.
    final ages = [
      for (final directive in control)
        if (directive.startsWith('max-age=')) int.tryParse(directive.substring(8)) ?? 0,
    ];
    if (ages.isNotEmpty) {
      final age = _lines(headers, HttpHeaders.ageHeader).map((a) => int.tryParse(a) ?? 0).fold(0, max);
      final left = ages.reduce(min) - age;
      return Duration(seconds: left.clamp(0, const Duration(days: 365).inSeconds));
    }
    final expires = headers.value(HttpHeaders.expiresHeader);
    if (expires == null) return unstatedKeep;
    // A date that can't be read (`0`, `-1`) means already expired.
    final end = _date(expires);
    if (end == null) return Duration.zero;
    final left = end.difference(_date(headers.value(HttpHeaders.dateHeader)) ?? _now());
    return left.isNegative ? Duration.zero : left;
  }
}
