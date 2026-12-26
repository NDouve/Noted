// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// An answer, written by the server with the headers every answer has.
final class Reply {
  Reply(this.status, {this.type, this.body = '', this.headers = const {}});

  Reply.json(Object? json, {int status = 200, Map<String, String> headers = const {}})
    : this(status, type: 'application/json', body: jsonEncode(json), headers: headers);

  /// A refusal by a fixed word.
  Reply.error(int status, String error, {Map<String, String> headers = const {}})
    : this.json({'error': error}, status: status, headers: headers);

  Reply.page(String html, {int status = 200, Map<String, String> headers = const {}})
    : this(status, type: 'text/html; charset=utf-8', body: html, headers: headers);

  /// The browser's next page.
  Reply.seeOther(String location, {Map<String, String> headers = const {}}) : this(303, headers: {...headers, 'location': location});

  final int status;
  final String? type;
  final String body;
  final Map<String, String> headers;
}

/// Ends a request with [reply].
final class Refusal implements Exception {
  Refusal(this.reply);

  final Reply reply;
}

/// The headers of every answer: nothing of this server is kept anywhere.
const Map<String, String> commonHeaders = {
  'cache-control': 'no-store',
  'pragma': 'no-cache',
  'x-content-type-options': 'nosniff',
  'referrer-policy': 'same-origin',
};

/// The largest request body.
const int maxBodyBytes = 1024 * 1024;

/// How long a whole request body may take. One that trickles in gets no longer.
const Duration maxBodyTime = Duration(seconds: 30);

/// A request as the endpoints read it. Every getter refuses what is there twice
/// or malformed.
final class WebRequest {
  WebRequest(this.raw, {this._bodyTime = maxBodyTime});

  final HttpRequest raw;
  final Duration _bodyTime;

  String get method => raw.method;
  String get path => raw.uri.path;

  /// The only value of the header [name], or null.
  String? header(String name) {
    final values = raw.headers[name];
    if (values == null || values.isEmpty) return null;
    return values.length == 1 ? values.single : throw Refusal(Reply.error(400, 'invalid_request'));
  }

  Map<String, String> query() => _single(raw.uri.query);

  /// The first cookie called [name].
  String? cookie(String name) {
    for (final line in raw.headers['cookie'] ?? const <String>[]) {
      for (final part in line.split(';')) {
        final cut = part.indexOf('=');
        if (cut > 0 && part.substring(0, cut).trim() == name) return part.substring(cut + 1).trim();
      }
    }
    return null;
  }

  Future<Map<String, String>> form() async => _single(await _text('application/x-www-form-urlencoded'));

  /// The body as JSON.
  Future<Object?> json() async {
    final text = await _text('application/json');
    try {
      return jsonDecode(text) as Object?;
    } on FormatException {
      throw Refusal(Reply.error(400, 'invalid_request'));
    }
  }

  static Map<String, String> _single(String query) {
    try {
      final all = Uri(query: query).queryParametersAll;
      if (all.values.any((v) => v.length != 1)) throw const FormatException('Twice.');
      return {for (final e in all.entries) e.key: e.value.single};
    } on FormatException {
      throw Refusal(Reply.error(400, 'invalid_request'));
    } on ArgumentError {
      throw Refusal(Reply.error(400, 'invalid_request'));
    }
  }

  Future<String> _text(String mimeType) async {
    final ContentType? type;
    try {
      type = switch (header('content-type')) {
        final t? => ContentType.parse(t),
        null => null,
      };
    } on Object catch (e) {
      throw e is Refusal ? e : Refusal(Reply.error(415, 'unsupported_media_type'));
    }
    if (type?.mimeType != mimeType || !const {null, 'utf-8'}.contains(type?.charset?.toLowerCase()) || header('content-encoding') != null) {
      throw Refusal(Reply.error(415, 'unsupported_media_type'));
    }
    final tooLarge = Refusal(Reply.error(413, 'too_large', headers: const {'connection': 'close'}));
    if (raw.contentLength > maxBodyBytes) throw tooLarge;
    // Not ended when it is refused: that would cut the connection before the answer. The
    // server cuts it after.
    final bytes = BytesBuilder(copy: false), parts = StreamIterator(raw), since = Stopwatch()..start();
    Future<bool> more() => switch (_bodyTime - since.elapsed) {
      final left when left > Duration.zero => parts.moveNext().timeout(left),
      _ => throw TimeoutException(null),
    };
    try {
      while (await more()) {
        bytes.add(parts.current);
        if (bytes.length > maxBodyBytes) throw tooLarge;
      }
    } on TimeoutException {
      throw Refusal(Reply.error(408, 'too_slow', headers: const {'connection': 'close'}));
    }
    try {
      return utf8.decode(bytes.takeBytes());
    } on FormatException {
      throw Refusal(Reply.error(400, 'invalid_request'));
    }
  }
}

/// [reply] as an HTTP/1.1 answer in one piece, for a socket that was taken from the
/// HTTP server and is closed after it.
List<int> httpBytes(Reply reply) {
  final body = utf8.encode(reply.body);
  final head = {...commonHeaders, ...reply.headers, 'content-type': ?reply.type, 'content-length': '${body.length}', 'connection': 'close'};
  final reason = switch (reply.status) {
    200 => 'OK',
    401 => 'Unauthorized',
    503 => 'Service Unavailable',
    _ => 'Error',
  };
  return [
    ...ascii.encode(['HTTP/1.1 ${reply.status} $reason', for (final h in head.entries) '${h.key}: ${h.value}', '', ''].join('\r\n')),
    ...body,
  ];
}
