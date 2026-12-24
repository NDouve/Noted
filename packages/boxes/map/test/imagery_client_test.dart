// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/src/ui/imagery_address.dart';
import 'package:noted_box_map/src/ui/imagery_client.dart';
import 'package:noted_box_map/src/ui/imagery_client_io.dart';

import 'imagery_support.dart';

final _address = TileAddress.at(3, 2, 5)!;
final _now = DateTime.utc(2026, 12, 24, 12);

({FakeHttp http, TileRequest request}) _ask() {
  final http = FakeHttp();
  return (http: http, request: HttpTileClient(http: http, now: () => _now).get(_address));
}

/// The reply to a request that is answered with [response].
Future<TileReply> _replyTo(FakeResponse response) async {
  final (:http, :request) = _ask();
  await http.connect();
  http.request.respond(response);
  return request.reply;
}

Future<Duration> _keep(Map<String, Object> headers) async =>
    ((await _replyTo(FakeResponse(headers: headers, chunks: [
              [1],
            ])))
            as TileBytes)
        .keep;

void main() {
  blockNetwork();

  test('no test can make a real client', () {
    expect(HttpClient.new, throwsStateError);
    expect(HttpTileClient.new, throwsStateError);
  });

  test('an address is on the one host, level then row then column', () {
    expect(
      _address.uri.toString(),
      'https://basemap.nationalmap.gov/arcgis/rest/services/USGSImageryOnly/MapServer/tile/3/2/5',
    );
  });

  test('there is no address outside the service', () {
    expect(TileAddress.at(0, 0, 0), isNotNull);
    expect(TileAddress.at(16, 65535, 65535), isNotNull);
    for (final (level, row, column) in [(-1, 0, 0), (17, 0, 0), (3, -1, 0), (3, 8, 0), (3, 0, -1), (3, 0, 8)]) {
      expect(TileAddress.at(level, row, column), isNull, reason: '$level $row $column');
    }
    expect(_address.toString(), isNot(contains(RegExp(r'\d'))));
  });

  test('a request names nothing of the user and follows no redirect', () async {
    final (:http, :request) = _ask();
    await http.connect();
    expect(http.url, _address.uri);
    expect(http.userAgent, 'Noted');
    expect(http.maxConnectionsPerHost, 4);
    expect(http.request.followRedirects, isFalse);
    expect(http.request.cookies, isEmpty);
    expect(http.request.headers.values, {'accept': 'image/*'});
    expect(http.request.sent, isTrue);
    request.abort();
  });

  test('an image is taken whole', () async {
    final reply = await _replyTo(FakeResponse(chunks: [
      [1, 2],
      [3],
    ]));
    expect((reply as TileBytes).bytes, [1, 2, 3]);
  });

  for (final status in [301, 302, 404, 500]) {
    test('a $status has no tile', () async {
      final response = FakeResponse(status: status, chunks: [
        [1],
      ]);
      expect(await _replyTo(response), isA<TileMissing>());
      expect(response.cancelled, isTrue);
    });
  }

  test('what isn\'t an image is not read', () async {
    final response = FakeResponse(headers: {'content-type': 'text/html'}, chunks: [
      [1],
    ]);
    expect(await _replyTo(response), isA<TileMissing>());
    expect(response.cancelled, isTrue);
  });

  test('a tile that says it is over 1 MiB is not read', () async {
    final response = FakeResponse(contentLength: maxTileBytes + 1, chunks: [
      [1],
    ]);
    expect(await _replyTo(response), isA<TileMissing>());
    expect(response.cancelled, isTrue);
  });

  test('1 MiB is counted as it arrives', () async {
    final most = await _replyTo(FakeResponse(chunks: [Uint8List(maxTileBytes)]));
    expect((most as TileBytes).bytes.length, maxTileBytes);
    final over = FakeResponse(chunks: [Uint8List(maxTileBytes), Uint8List(1)]);
    expect(await _replyTo(over), isA<TileMissing>());
    expect(over.cancelled, isTrue);
  });

  for (final status in [429, 503]) {
    test('a $status is waited for as long as it says, at most 5 minutes', () async {
      Future<Duration> wait(String? after) async => ((await _replyTo(
            FakeResponse(status: status, headers: {'retry-after': ?after}),
          )) as TileBusy)
          .wait;
      expect(await wait('12'), const Duration(seconds: 12));
      expect(await wait('100000'), maxRetryAfter);
      expect(await wait(HttpDate.format(_now.add(const Duration(seconds: 90)))), const Duration(seconds: 90));
      expect(await wait(HttpDate.format(_now.add(const Duration(days: 1)))), maxRetryAfter);
      expect(await wait('0'), const Duration(seconds: 1));
      expect(await wait('soon'), defaultRetryAfter);
      expect(await wait(null), defaultRetryAfter);
    });
  }

  test('no-store and no-cache keep nothing', () async {
    expect(await _keep({'cache-control': 'max-age=600, no-store'}), Duration.zero);
    expect(await _keep({'cache-control': 'no-cache'}), Duration.zero);
  });

  test('max-age, less the Age, decides over Expires', () async {
    final expires = HttpDate.format(_now.add(const Duration(days: 1)));
    expect(
      await _keep({'cache-control': 'public, max-age=600', 'age': '100', 'expires': expires}),
      const Duration(seconds: 500),
    );
    expect(await _keep({'cache-control': 'max-age=60', 'age': '100'}), Duration.zero);
  });

  test('Expires is read against the Date of the answer', () async {
    final date = DateTime.utc(2020);
    expect(
      await _keep({'date': HttpDate.format(date), 'expires': HttpDate.format(date.add(const Duration(minutes: 7)))}),
      const Duration(minutes: 7),
    );
    expect(await _keep({'expires': '-1'}), Duration.zero);
    expect(await _keep({'expires': HttpDate.format(date)}), Duration.zero);
    expect(await _keep({}), unstatedKeep);
  });

  test('an Age sent twice is read, the older one counting', () async {
    expect(
      await _keep({'cache-control': 'max-age=600', 'age': ['100', '200']}),
      const Duration(seconds: 400),
    );
  });

  test('of max-age or Expires lines that differ, the shortest keeps', () async {
    expect(await _keep({'cache-control': ['max-age=600', 'max-age=60']}), const Duration(seconds: 60));
    final date = HttpDate.format(_now);
    String after(int minutes) => HttpDate.format(_now.add(Duration(minutes: minutes)));
    expect(
      await _keep({'date': [date, date], 'expires': [after(9), after(3)]}),
      const Duration(minutes: 3),
    );
    expect(await _keep({'expires': [after(9), '0']}), Duration.zero);
  });

  test('a Content-Type sent twice is an image if every line says so', () async {
    Future<TileReply> reply(List<String> types) => _replyTo(FakeResponse(
      headers: {'content-type': types},
      chunks: [
        [1],
      ],
    ));
    expect(await reply(['image/jpeg', 'image/png']), isA<TileBytes>());
    expect(await reply(['image/jpeg', 'text/html']), isA<TileMissing>());
  });

  test('a Content-Type that can\'t be parsed is not thrown on', () async {
    final reply = await _replyTo(FakeResponse(
      headers: {'content-type': 'image/jpeg; ="'},
      chunks: [
        [1],
      ],
    ));
    expect(reply, isA<TileBytes>());
  });

  test('a body is let go when reading its headers throws', () async {
    final response = FakeResponse(broken: true, chunks: [
      [1],
    ]);
    expect(await _replyTo(response), isA<TileMissing>());
    expect(response.cancelled, isTrue);
  });

  for (final status in [429, 503]) {
    test('of two Retry-After lines on a $status the longest valid one counts', () async {
      Future<Duration> wait(List<String> after) async =>
          ((await _replyTo(FakeResponse(status: status, headers: {'retry-after': after}))) as TileBusy).wait;
      expect(await wait(['12', '90']), const Duration(seconds: 90));
      expect(await wait(['soon', '20']), const Duration(seconds: 20));
      expect(await wait(['-4', '20']), const Duration(seconds: 20));
      expect(await wait(['100000', '5']), maxRetryAfter);
      expect(await wait(['soon', 'later']), defaultRetryAfter);
    });
  }

  testWidgets('a request ends after 15 seconds in all', (tester) async {
    final (:http, :request) = _ask();
    TileReply? reply;
    unawaited(request.reply.then((r) => reply = r));
    await http.connect();
    final response = FakeResponse(chunks: [
      [1],
    ], ends: false);
    http.request.respond(response);
    await tester.pump(const Duration(seconds: 14));
    expect(reply, isNull);
    await tester.pump(const Duration(seconds: 1));
    expect(reply, isA<TileMissing>());
    expect(response.cancelled, isTrue);
  });

  test('stopped while connecting, it is never sent', () async {
    final (:http, :request) = _ask();
    request.abort();
    await http.connect();
    expect(http.request.sent, isFalse);
    expect(http.request.aborted, isTrue);
    expect(await request.reply, isA<TileMissing>());
  });

  test('stopped while waiting, the request is aborted and a late answer not read', () async {
    final (:http, :request) = _ask();
    await http.connect();
    request.abort();
    expect(http.request.aborted, isTrue);
    final response = FakeResponse(chunks: [
      [1],
    ]);
    http.request.respond(response);
    await pumpEventQueue();
    expect(response.cancelled, isTrue);
    expect(await request.reply, isA<TileMissing>());
  });

  test('stopped while reading, the body is cancelled', () async {
    final (:http, :request) = _ask();
    await http.connect();
    final response = FakeResponse(ends: false);
    http.request.respond(response);
    await pumpEventQueue();
    expect(response.cancelled, isFalse);
    request.abort();
    expect(response.cancelled, isTrue);
  });

  test('a failed connection has no tile', () async {
    final (:http, :request) = _ask();
    http.connection.completeError(const SocketException('refused'));
    expect(await request.reply, isA<TileMissing>());
  });

  test('closing ends every connection', () {
    final http = FakeHttp();
    HttpTileClient(http: http).close();
    expect(http.forced, isTrue);
  });
}

class FakeHttp implements HttpClient {
  final Completer<HttpClientRequest> connection = Completer<HttpClientRequest>();
  final FakeHttpRequest request = FakeHttpRequest();
  Uri? url;
  bool? forced;

  @override
  String? userAgent;
  @override
  Duration? connectionTimeout;
  @override
  int? maxConnectionsPerHost;

  Future<void> connect() async {
    connection.complete(request);
    await Future<void>.value();
  }

  @override
  Future<HttpClientRequest> getUrl(Uri url) {
    this.url = url;
    return connection.future;
  }

  @override
  void close({bool force = false}) => forced = force;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeHttpRequest implements HttpClientRequest {
  final Completer<HttpClientResponse> _response = Completer<HttpClientResponse>();
  bool sent = false;
  bool aborted = false;

  @override
  bool followRedirects = true;
  @override
  final List<Cookie> cookies = [Cookie('a', 'b')];
  @override
  final FakeHeaders headers = FakeHeaders({});

  void respond(HttpClientResponse response) => _response.complete(response);

  @override
  Future<HttpClientResponse> close() {
    sent = true;
    return _response.future;
  }

  @override
  void abort([Object? exception, StackTrace? stackTrace]) => aborted = true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Headers as `dart:io` has them: a value is a line, or a list of lines for a
/// header sent twice, which [value] throws on.
class FakeHeaders implements HttpHeaders {
  FakeHeaders(this.values, {this.broken = false});

  final Map<String, Object> values;

  /// Reading any line throws.
  final bool broken;

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) => values[name] = '$value';

  @override
  String? value(String name) {
    final lines = this[name];
    if (lines != null && lines.length > 1) throw HttpException('More than one value for header $name');
    return lines?.first;
  }

  @override
  List<String>? operator [](String name) {
    if (broken) throw const HttpException('unreadable');
    return switch (values[name]) {
      null => null,
      final List<String> lines => lines,
      final line => ['$line'],
    };
  }

  @override
  ContentType? get contentType {
    final lines = this['content-type'];
    return lines == null ? null : ContentType.parse(lines.first);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A body of [chunks]; one that doesn't end stays open until cancelled.
class FakeResponse extends Stream<List<int>> implements HttpClientResponse {
  FakeResponse({
    this.status = 200,
    Map<String, Object> headers = const {},
    this.chunks = const [],
    this.contentLength = -1,
    this.ends = true,
    bool broken = false,
  }) : headers = FakeHeaders({'content-type': 'image/jpeg', ...headers}, broken: broken);

  final int status;
  final List<List<int>> chunks;
  final bool ends;
  bool cancelled = false;

  @override
  final int contentLength;
  @override
  final FakeHeaders headers;

  @override
  int get statusCode => status;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    final body = StreamController<List<int>>(onCancel: () => cancelled = true);
    chunks.forEach(body.add);
    if (ends) unawaited(body.close());
    return body.stream.listen(onData, onError: onError, onDone: onDone, cancelOnError: cancelOnError);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
