// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:noted_auth/noted_auth.dart';
import 'package:noted_core/noted_core.dart' show contentHash, inboxFileName;
import 'package:noted_sync/noted_sync.dart';

import 'data_folder.dart';
import 'outgoing.dart';
import 'storage.dart';

/// Where Microsoft is. A test puts its own servers there.
final class MicrosoftAddresses {
  MicrosoftAddresses({Uri? graph, Uri? authority})
    : graph = graph ?? Uri.parse('https://graph.microsoft.com'),
      authority = authority ?? Uri.parse(AuthConfig.defaultAuthority);

  final Uri graph;
  final Uri authority;
}

/// The only way to Microsoft. What it sends where is decided here, whatever a
/// caller or an answer asks for:
///
/// - Graph is read with `GET`. It is written with the two requests of an inbox only:
///   a `POST` that opens an upload under the name `Inbox.md`, and a `PUT` that
///   commits it there.
/// - The sign-in gets `POST`, at the two addresses of a device code and of tokens.
/// - Any other address is a file's that Graph gave: it is read with `GET`, or gets
///   an inbox's bytes with one `PUT`, over `https`, without a token, and only when
///   every address of its host is public.
///
/// So nothing on OneDrive but an `Inbox.md` can be changed, no token leaves for
/// another host, and no request is repeated.
final class MicrosoftHttp extends http.BaseClient {
  MicrosoftHttp(this.addresses, {LookUp? lookUp, Dial? dial}) {
    final find = lookUp ?? InternetAddress.lookup, reach = dial ?? dialTls;
    _client
      ..findProxy = ((_) => 'DIRECT')
      ..userAgent = null
      ..connectionFactory = (target, proxyHost, proxyPort) async {
        final own = _isAt(target, addresses.graph) || _isAt(target, addresses.authority);
        final since = Stopwatch()..start();
        final found = await find(target.host);
        if (proxyHost != null || found.isEmpty || !own && !found.every(isPublicAddress)) {
          throw const SocketException('Not a public address.');
        }
        return connectionOf(dialInTurn(found, target.port, target.host, reach, () => _connectLimit - since.elapsed));
      };
  }

  static const Duration _connectLimit = Duration(seconds: 30);

  final MicrosoftAddresses addresses;
  final HttpClient _client = HttpClient();
  late final IOClient _sender = IOClient(_client);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final to = request.url;
    final hasToken = request.headers.keys.any((h) => h.toLowerCase() == 'authorization');
    final config = AuthConfig(clientId: '', authority: '${addresses.authority}');
    final bool allowed;
    if (to == config.deviceCodeEndpoint || to == config.tokenEndpoint) {
      allowed = request.method == 'POST' && !hasToken;
    } else {
      final sendsBytes = request.method == 'PUT' && !hasToken && _isWhole(request);
      if (_isAt(to, addresses.graph)) {
        // An upload address that is on Graph's host is beside its API.
        allowed = request.method == 'GET' || _isInboxWrite(request) || sendsBytes && !to.path.startsWith('/v1.0/');
      } else {
        allowed =
            (request.method == 'GET' || sendsBytes && !_isAt(to, addresses.authority)) && !hasToken && to.isScheme('https') && to.userInfo.isEmpty;
      }
    }
    if (!allowed) throw http.ClientException('This request is not one the server makes.');
    request.followRedirects = false;
    return _sender.send(request);
  }

  static final RegExp _session = RegExp(r'^/v1\.0/drives/[^/:]+/items/[^/:]+(:/Inbox\.md:)?/createUploadSession$');
  static final RegExp _commit = RegExp(r'^/v1\.0/drives/[^/:]+/items/[^/:]+:/Inbox\.md$');

  // One of the two writes to Graph, for the name of an inbox and nothing else (a
  // body that names another file would write that), and only over the version that
  // was read or where there is none.
  static bool _isInboxWrite(http.BaseRequest r) {
    if (r is! http.Request || r.url.hasQuery) return false;
    final Object? body;
    try {
      body = jsonDecode(r.body);
    } on FormatException {
      return false;
    }
    final isOver = (r.headers['If-Match'] ?? '*') != '*';
    bool names(Object? o) =>
        o is Map<String, Object?> &&
        o['name'] == inboxFileName &&
        !o.containsKey('parentReference') &&
        (isOver || o['@microsoft.graph.conflictBehavior'] == 'fail');
    return switch (r.method) {
      'POST' when _session.hasMatch(r.url.path) => body is Map<String, Object?> && body['deferCommit'] == true && names(body['item']),
      'PUT' when _commit.hasMatch(r.url.path) => names(body),
      _ => false,
    };
  }

  // The bytes of an upload, all in one request.
  static bool _isWhole(http.BaseRequest r) => switch (r.contentLength) {
    final length? => length > 0 && r.headers['Content-Range'] == 'bytes 0-${length - 1}/$length',
    null => false,
  };

  static bool _isAt(Uri u, Uri origin) => u.scheme == origin.scheme && u.host == origin.host && u.port == origin.port && u.userInfo.isEmpty;

  /// Ends every request that runs.
  @override
  void close() => _client.close(force: true);
}

/// The clock of everything that waits here: once it is closed, every wait ends
/// with an error and none keeps the program running.
final class StoppableClock implements Clock {
  StoppableClock([this._inner]);

  // A test's clock.
  final Clock? _inner;
  final Map<Completer<void>, Timer?> _waiting = {};
  bool _closed = false;

  @override
  DateTime now() => _inner?.now() ?? DateTime.now();

  @override
  Future<void> delay(Duration d) {
    final done = Completer<void>();
    if (_closed) return Future.error(const FileSystemException('The server is stopping.'));
    void end() {
      if (_waiting.containsKey(done)) done.complete();
      _waiting.remove(done);
    }

    _waiting[done] = _inner == null ? Timer(d, end) : null;
    if (_inner case final inner?) unawaited(inner.delay(d).then((_) => end()));
    return done.future;
  }

  void close() {
    _closed = true;
    for (final MapEntry(key: done, value: timer) in _waiting.entries.toList()) {
      timer?.cancel();
      done.completeError(const FileSystemException('The server is stopping.'));
    }
    _waiting.clear();
  }
}

/// The refresh token's place: one file in the data folder, for its owner only as
/// every file there. A write is whole or not there: the new file is flushed and
/// read back before it takes the old one's place, so a stop at any point leaves a
/// token that was given out last or just before.
final class FileTokenStore implements TokenStore {
  FileTokenStore(this.files);

  static const String name = 'ms.v1.json';

  final StoreFiles files;

  @override
  Future<String?> read(String key) async => _all()[key];

  @override
  Future<void> write(String key, String value) async => _publish({..._known(), key: value});

  @override
  Future<void> delete(String key) async {
    if (files.exists(name)) _publish(_known()..remove(key));
  }

  // What a write keeps: nothing of a file that can't be read, whose sign-in has
  // ended by that.
  Map<String, String> _known() {
    try {
      return _all();
    } on FormatException {
      return {};
    }
  }

  Map<String, String> _all() {
    if (!files.exists(name)) return {};
    return switch (jsonDecode(utf8.decode(files.read(name)))) {
      final Map<String, Object?> json when json.values.every((v) => v is String) => json.cast<String, String>(),
      _ => throw const FormatException('Not the sign-in\'s file.'),
    };
  }

  void _publish(Map<String, String> all) {
    const made = '$name.new';
    final text = jsonEncode(all);
    files.dropTemporary(made);
    files.create(made, utf8.encode(text));
    if (utf8.decode(files.read(made), allowMalformed: true) != text) throw const FileSystemException('A write did not arrive.');
    files.replace(made, name);
  }
}

/// A sign-in the owner has to finish: [userCode] is typed at [address] before
/// [ends].
typedef PendingSignIn = ({String userCode, Uri address, DateTime ends});

/// The server's sign-in to the owner's Microsoft account.
///
/// The owner starts it, finishes it in any browser with a code, and the server asks
/// Microsoft until then. Which account it is and whether it stays is in
/// [OneDriveChoices]; the refresh token is in [FileTokenStore]; the access token is
/// in memory only.
final class MicrosoftSignIn {
  MicrosoftSignIn({required this.clientId, required this._http, required StoreFiles files, required this._choices, required this._clock, required this._onSignedIn})
    : _store = FileTokenStore(files) {
    _tokens = TokenClient(AuthConfig(clientId: clientId ?? '', authority: '${_http.addresses.authority}'), client: _http);
    _session = AuthSession(tokens: _tokens, store: _store, now: _clock.now);
  }

  /// The id of the owner's app registration at Microsoft; null when none was set.
  final String? clientId;

  final MicrosoftHttp _http;
  final OneDriveChoices _choices;
  final Clock _clock;

  // Called when an account was recorded, before anything is asked with it.
  final void Function() _onSignedIn;
  final FileTokenStore _store;
  late final TokenClient _tokens;
  late AuthSession _session;

  // Counts what ends a sign-in that is under way.
  int _attempt = 0;
  bool _closed = false;
  bool _isAccepting = false;
  Future<void>? _polling;
  String? _last;

  /// The sign-in that waits for the owner.
  PendingSignIn? get pending => _pending;
  PendingSignIn? _pending;

  /// Why the last sign-in didn't come about.
  String? get problem => _problem;
  String? _problem;

  /// Whether Microsoft can be asked for the chosen account's files.
  bool get isSignedIn => (_choices.now?.isSignedIn ?? false) && _session.state == AuthState.signedIn;

  /// The account's name, for the owner's page only.
  String? get name => isSignedIn ? _session.displayName : null;

  /// Takes the sign-in up again after a start.
  Future<void> restore() async {
    await _session.restore();
    await follow();
  }

  /// Forgets a sign-in the owner ended, or one of another account than the one that
  /// was recorded.
  Future<void> follow() async {
    if (_isAccepting) return;
    final now = _choices.now;
    if (now != null && now.isSignedIn && (_session.accountKey == null || _hash(_session.accountKey!) == now.account.account)) return;
    if (_session.state == AuthState.signedOut) return;
    try {
      await _session.signOut();
    } on AuthException {
      _problem = 'The saved sign-in couldn\'t be deleted. Check the disk, then sign in and out again.';
    }
  }

  /// Asks Microsoft for a code and waits for the owner in the background.
  Future<void> begin() async {
    cancel();
    final attempt = ++_attempt;
    if (clientId == null || _closed) return;
    final DeviceCode code;
    try {
      code = await _tokens.startDeviceCode();
    } on AuthException catch (e) {
      if (attempt == _attempt) _problem = e.message;
      return;
    }
    if (attempt != _attempt) return;
    if (!_isMicrosoft(code.verificationUri.host)) {
      _problem = 'Microsoft sent an answer Noted could not read.';
      return;
    }
    _pending = (userCode: code.userCode, address: code.verificationUri, ends: _clock.now().add(code.expiresIn));
    final before = _polling;
    _polling = () async {
      await before;
      await _wait(code, attempt);
    }();
  }

  /// Ends a sign-in that waits.
  void cancel() {
    _attempt++;
    _pending = null;
    _problem = null;
  }

  // Never throws: nothing waits for it but [close].
  Future<void> _wait(DeviceCode code, int attempt) async {
    var every = code.interval;
    final ends = _clock.now().add(code.expiresIn);
    String? problem;
    try {
      while (true) {
        await _clock.delay(every);
        if (attempt != _attempt) return;
        if (!_clock.now().isBefore(ends)) {
          problem = 'The sign-in code ran out before it was used.';
          break;
        }
        final DevicePoll poll;
        try {
          poll = await _tokens.pollDeviceCode(code.deviceCode);
        } on AuthException catch (e) {
          // The code is still good.
          if (e.kind == AuthErrorKind.unreachable) continue;
          rethrow;
        }
        if (attempt != _attempt) return;
        if (poll.slowDown) every += const Duration(seconds: 5);
        if (poll.tokens case final tokens?) {
          await _accept(tokens, attempt);
          break;
        }
      }
    } on AuthException catch (e) {
      problem = e.message;
    } on Object {
      problem = 'The sign-in could not be finished. Try again.';
    }
    if (attempt != _attempt) return;
    _pending = null;
    _problem = problem;
  }

  Future<void> _accept(TokenResponse tokens, int attempt) async {
    // Which OneDrive it is, asked with this very sign-in: what was chosen in another
    // one isn't used for it.
    final graph = GraphClient(token: ({forceRefresh = false}) async => tokens.accessToken, origin: _http.addresses.graph, client: _http, clock: _clock);
    final id = tokens.idToken;
    if (id == null || tokens.refreshToken == null) {
      throw const AuthException(AuthErrorKind.rejected, 'Microsoft did not allow Noted to stay signed in.');
    }
    final key = IdClaims.fromIdToken(id).accountKey;
    final ({String id, String type}) drive;
    try {
      drive = await graph.myDrive();
    } on Exception {
      throw const AuthException(AuthErrorKind.unreachable, 'Signed in, but this account\'s OneDrive couldn\'t be opened. Try again.');
    }
    if (attempt != _attempt) return;
    // The account first: with a stop between the two, the token there is, if any,
    // isn't used for it ([follow]).
    _isAccepting = true;
    try {
      _choices.signedIn((account: _hash(key), drive: drive.id, isPersonal: drive.type == 'personal'));
      _onSignedIn();
      await _session.accept(tokens);
    } finally {
      _isAccepting = false;
      // Signed out meanwhile.
      await follow();
    }
  }

  /// A token for Graph. Throws a [SignedOutException] when only the owner can help.
  Future<String> token({bool forceRefresh = false}) async {
    try {
      final last = _last;
      return _last = forceRefresh && last != null ? await _session.tokenAfterRejection(last) : await _session.accessToken();
    } on AuthException catch (e) {
      // Microsoft wants the owner, or the new token couldn't be kept.
      if (_session.state != AuthState.signedIn) {
        await _forget();
        throw const SignedOutException();
      }
      throw GraphException(e.message);
    }
  }

  // Deletes a token that was refused, so that a restart doesn't take the server
  // for signed in while it can't ask.
  Future<void> _forget() async {
    final key = _session.accountKey;
    if (key == null) return;
    try {
      await _store.delete(AuthSession.refreshKey(key));
    } on Object {
      // Asked again after a restart, and refused again.
    }
  }

  Future<void> close() async {
    _closed = true;
    cancel();
    await _polling;
  }

  static bool _isMicrosoft(String host) =>
      const ['microsoft.com', 'microsoftonline.com', 'live.com'].any((d) => host == d || host.endsWith('.$d'));

  static String _hash(String accountKey) => contentHash(utf8.encode(accountKey));
}
