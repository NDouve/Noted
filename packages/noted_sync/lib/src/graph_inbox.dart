// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:noted_core/noted_core.dart'
    show QuickXorHash, binderFileName, inboxFileMaxBytes, inboxFileName;

import 'graph_client.dart';
import 'remote_driver.dart';
import 'remote_inbox.dart';
import 'remote_item.dart';

/// [RemoteInbox] on OneDrive, the only code here that writes there.
///
/// A write is an upload session that is told not to publish what it gets, one
/// `PUT` of all the bytes to the address Graph gives for it (another host, which
/// gets no token), and a commit under the file's name. The session and the
/// commit carry the version that was read as `If-Match`, or `fail` for a name
/// that is taken. No request is repeated, except one for a session that was
/// refused for an old token. Whether one may go is asked when its connection is
/// there, with nothing between the question and its first byte.
final class GraphInbox implements RemoteInbox {
  /// [graph] reads, and gives the token; [client] sends the writes and must not
  /// repeat a request by itself.
  ///
  /// [onFolderRefused] is called when Graph refuses to list a folder, and
  /// [onSignInRefused] when it refuses the sign-in for good: both before the
  /// failure reaches the caller. No other refusal says anything about them, nor
  /// does a 401 of a request without the token or of a commit.
  GraphInbox(
    this._graph,
    this.driveId, {
    required this._client,
    this.onFolderRefused,
    this.onSignInRefused,
  });

  final void Function()? onFolderRefused;
  final void Function()? onSignInRefused;

  final GraphClient _graph;
  final String driveId;
  final http.Client _client;

  static const String _behavior = '@microsoft.graph.conflictBehavior';

  Uri _at(String path) => _graph.origin.resolve(
    '/v1.0/drives/${Uri.encodeComponent(driveId)}/items/$path',
  );

  Uri _named(String folderId) =>
      _at('${Uri.encodeComponent(folderId)}:/$inboxFileName');

  // What a call that sends the token gives.
  Future<T> _signedIn<T>(Future<T> call) async {
    try {
      return await call;
    } on SignedOutException {
      onSignInRefused?.call();
      rethrow;
    } on GraphUnauthorized {
      onSignInRefused?.call();
      rethrow;
    }
  }

  Future<List<RemoteItem>> _childrenOf(String folderId) async {
    try {
      return await _signedIn(_graph.children(driveId, folderId));
    } on GraphException catch (e) {
      if (e.statusCode == 403) onFolderRefused?.call();
      rethrow;
    }
  }

  @override
  Future<RemoteInboxState> read(String folderId) async {
    final named = [
      for (final i in await _childrenOf(folderId))
        if (!i.deleted &&
            (i.name ?? '').toLowerCase() == inboxFileName.toLowerCase())
          i,
    ];
    if (named.isEmpty) return const RemoteInboxMissing();
    final item = named.where((i) => i.name == inboxFileName).firstOrNull;
    if (item == null || named.length > 1) {
      return const RemoteInboxUnusable(RemoteInboxProblem.otherCase);
    }
    if (item.isFolder) {
      return const RemoteInboxUnusable(RemoteInboxProblem.folder);
    }
    if (item.isSpecial) {
      return const RemoteInboxUnusable(RemoteInboxProblem.notAFile);
    }
    if (item.size > inboxFileMaxBytes) {
      return const RemoteInboxUnusable(RemoteInboxProblem.tooLarge);
    }
    final version = item.eTag;
    if (version == null || version.isEmpty) {
      throw GraphException('OneDrive sent a file without its version');
    }
    final bytes = await _signedIn(
      _graph.downloadBytes(driveId, item.id, limit: inboxFileMaxBytes),
    );
    // The bytes are those of the listed version only if it is still there, in
    // this folder and under this name.
    final RemoteItem after = await _signedIn(_graph.getItem(driveId, item.id));
    if (after.deleted ||
        after.eTag != version ||
        after.name != inboxFileName ||
        after.parentId != folderId ||
        after.size != bytes.length) {
      throw RemoteChanged('The inbox changed while it was read');
    }
    final hash = after.quickXorHash;
    if (hash != null && hash != QuickXorHash.ofBytes(bytes)) {
      throw RemoteChanged('The inbox did not arrive whole');
    }
    return RemoteInboxFile(id: item.id, bytes: bytes, version: version);
  }

  @override
  Future<bool> hasBinderFile(String folderId, List<int> bytes) async {
    bool isIt(RemoteItem i) =>
        !i.deleted &&
        !i.isFolder &&
        !i.isSpecial &&
        i.name == binderFileName &&
        i.parentId == folderId &&
        i.size == bytes.length;
    final item = await _signedIn(
      _graph.childNamed(driveId, folderId, binderFileName),
    );
    if (item == null || !isIt(item)) return false;
    final now = await _signedIn(
      _graph.downloadBytes(driveId, item.id, limit: bytes.length),
    );
    if (now.length != bytes.length) return false;
    for (var i = 0; i < now.length; i++) {
      if (now[i] != bytes[i]) return false;
    }
    final after = await _signedIn(_graph.getItem(driveId, item.id));
    return isIt(after) && after.eTag == item.eTag;
  }

  @override
  Future<RemoteWrite> create(
    String folderId,
    Uint8List bytes,
    bool Function() mayGo, {
    Future<bool> Function()? mayCommit,
  }) => _write(
    session: _named(folderId)
        .replace(path: '${_named(folderId).path}:/createUploadSession'),
    folderId: folderId,
    behavior: 'fail',
    version: null,
    bytes: bytes,
    mayGo: mayGo,
    mayCommit: mayCommit,
  );

  @override
  Future<RemoteWrite> replace(
    String folderId,
    RemoteInboxFile found,
    Uint8List bytes,
    bool Function() mayGo, {
    Future<bool> Function()? mayCommit,
  }) => _write(
    session: _at('${Uri.encodeComponent(found.id)}/createUploadSession'),
    folderId: folderId,
    behavior: 'replace',
    version: found.version,
    bytes: bytes,
    mayGo: mayGo,
    mayCommit: mayCommit,
  );

  Future<RemoteWrite> _write({
    required Uri session,
    required String folderId,
    required String behavior,
    required String? version,
    required Uint8List bytes,
    required bool Function() mayGo,
    required Future<bool> Function()? mayCommit,
  }) async {
    const stopped = (end: RemoteWriteEnd.stopped, wasSent: false);

    // 1. The session.
    _Answer? made;
    for (final refresh in [false, true]) {
      final token = await _signedIn(_graph.token(forceRefresh: refresh));
      made = await _before(
        _request('POST', session, mayGo, token: token, ifMatch: version)
          ..headers['Content-Type'] = 'application/json'
          ..body = jsonEncode({
            'item': {_behavior: behavior, 'name': inboxFileName},
            'deferCommit': true,
          }),
      );
      if (made == null) return stopped;
      if (made.status != 401) break;
    }
    if (made!.status == 401) onSignInRefused?.call();
    if (made.status != 200 && made.status != 201) {
      return (end: _refusal(made), wasSent: false);
    }
    final upload = _uploadAddress(made.json['uploadUrl']);

    // 2. The bytes. They are published by the commit only.
    final sent = await _before(
      _request('PUT', upload, mayGo)
        ..headers['Content-Range'] =
            'bytes 0-${bytes.length - 1}/${bytes.length}'
        ..bodyBytes = bytes,
    );
    if (sent == null) return stopped;
    if (sent.status < 200 || sent.status > 299) {
      return (end: _refusal(sent), wasSent: false);
    }
    // An answer with an item says that they were published already, against what
    // was asked for: only a look at the inbox can tell what is there now.
    if (sent.json['id'] != null) {
      return (end: RemoteWriteEnd.unanswered, wasSent: true);
    }

    // 3. The commit, sent once whatever the answer is.
    final token = await _signedIn(_graph.token());
    if (mayCommit != null && !await mayCommit()) return stopped;
    final commit = _request('PUT', _named(folderId), mayGo, token: token, ifMatch: version)
      ..headers['Content-Type'] = 'application/json'
      ..body = jsonEncode({
        'name': inboxFileName,
        _behavior: behavior,
        '@microsoft.graph.sourceUrl': '$upload',
      });
    final _Answer done;
    try {
      done = await _send(commit);
    } on _NotSent {
      return stopped;
    } on Exception catch (e) {
      if (!commit.hasGone) throw GraphTransportException(e);
      return (end: RemoteWriteEnd.unanswered, wasSent: true);
    }
    final end = switch (done.status) {
      200 || 201 => RemoteWriteEnd.landed,
      507 => RemoteWriteEnd.full,
      // A time-out or a throttle of a gateway doesn't say how far it came.
      408 || 429 => RemoteWriteEnd.unanswered,
      // Refused before anything was done, and not asked again.
      401 => RemoteWriteEnd.refused,
      >= 400 && < 500 => _refusal(done),
      _ => RemoteWriteEnd.unanswered,
    };
    return (end: end, wasSent: true);
  }

  // What an answer that refuses says. Throws when it says nothing about the
  // write: throttled, out of order, a redirect.
  RemoteWriteEnd _refusal(_Answer a) => switch (a.status) {
    412 => RemoteWriteEnd.changed,
    409 when a.code == 'nameAlreadyExists' => RemoteWriteEnd.changed,
    507 => RemoteWriteEnd.full,
    401 => throw GraphUnauthorized('Unauthorized'),
    429 || 503 => throw GraphThrottled('Throttled'),
    >= 400 && < 500 && != 408 => RemoteWriteEnd.refused,
    _ => throw GraphException('HTTP ${a.status}', statusCode: a.status),
  };

  // Where the bytes go: a pre-authorised address, so it is never in a message.
  Uri _uploadAddress(Object? json) {
    final uri = json is String ? Uri.tryParse(json) : null;
    if (uri == null || uri.host.isEmpty || uri.userInfo.isNotEmpty) {
      throw GraphRefusedLink('An upload address was refused');
    }
    return uri.isScheme('https') ? uri : _graph.checkLink(uri);
  }

  _Request _request(
    String method,
    Uri uri,
    bool Function() mayGo, {
    String? token,
    String? ifMatch,
  }) {
    final r = _Request(method, uri, mayGo)..followRedirects = false;
    if (token != null) r.headers['Authorization'] = 'Bearer $token';
    if (ifMatch != null) r.headers['If-Match'] = ifMatch;
    return r;
  }

  // A request before the commit: without an answer nothing has changed. Null when
  // it might not go.
  Future<_Answer?> _before(_Request request) async {
    try {
      return await _send(request);
    } on _NotSent {
      return null;
    } on Exception catch (e) {
      // It can hold the address.
      throw GraphTransportException(e);
    }
  }

  Future<_Answer> _send(_Request request) async {
    final http.StreamedResponse r;
    try {
      r = await _client.send(request).timeout(_graph.timeout);
    } on TimeoutException {
      request.isGivenUp = true;
      rethrow;
    }
    final body = <int>[];
    try {
      await for (final part in r.stream.timeout(_graph.timeout)) {
        body.addAll(part);
        if (body.length > _maxAnswer) break;
      }
    } on Exception {
      // The status has said it; a missing address is found where it is needed.
    }
    Object? json;
    try {
      json = jsonDecode(utf8.decode(body, allowMalformed: true));
    } on FormatException {
      json = null;
    }
    return _Answer(
      r.statusCode,
      json is Map<String, dynamic> ? json : const {},
    );
  }

  static const int _maxAnswer = 1024 * 1024;
}

/// A write that asks whether it may go when a client starts to take its body,
/// which it does once it is connected and before it sends the headers.
final class _Request extends http.Request {
  _Request(super.method, super.url, this._mayGo);

  final bool Function() _mayGo;

  /// Whether nobody waits for it any more: it doesn't go when a connection comes
  /// late.
  bool isGivenUp = false;

  /// Whether any of it may have been sent.
  bool hasGone = false;

  @override
  http.ByteStream finalize() => http.ByteStream(_Body(super.finalize(), this));

  void _go() {
    if (isGivenUp || !_mayGo()) throw const _NotSent();
    hasGone = true;
  }
}

final class _Body extends StreamView<List<int>> {
  const _Body(super.stream, this._request);

  final _Request _request;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> value)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    _request._go();
    return super.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }
}

final class _NotSent implements Exception {
  const _NotSent();
}

final class _Answer {
  const _Answer(this.status, this.json);

  final int status;
  final Map<String, dynamic> json;

  String? get code => switch (json['error']) {
    {'code': final String code} => code,
    _ => null,
  };
}
