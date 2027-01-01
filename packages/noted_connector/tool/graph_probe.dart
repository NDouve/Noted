// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:noted_auth/noted_auth.dart';
import 'package:noted_connector/src/data_folder.dart' show DataFolderProblem;
import 'package:noted_connector/src/journal.dart' show StoreUnavailable;
import 'package:noted_connector/src/microsoft.dart';
import 'package:noted_connector/src/onedrive.dart' show OneDriveStorage;
import 'package:noted_connector/src/storage.dart' show OneDriveAccount;
import 'package:noted_core/noted_core.dart' show contentHash, inboxFileName, inboxNewFileBytes;
import 'package:noted_sync/noted_sync.dart';

import 'store.dart' show readAccount;

// Checks on a real personal OneDrive what filing relies on and Microsoft doesn't
// document. Run by a person who signs in, on a scratch folder; nothing else runs it,
// and it isn't in the container's image.

const String probeUsage = '''
dart run tool/graph_probe.dart [--data-dir DIR | --account MARK] FOLDER

Checks how OneDrive answers the writes of --onedrive-filing. FOLDER is a scratch
folder of a personal OneDrive, such as "Noted probe", without an Inbox.md. It writes
only that Inbox.md, and only over what it wrote there itself. It can't delete or
rename a file: near the end it asks you to do that. It stops at the first check that
fails. Nothing is kept on this computer. NOTED_MS_CLIENT_ID is the id of your app
registration at Microsoft. With --data-dir it goes on only with the account the
connector of that data folder is signed in to; nothing there is changed. With --account
it goes on only with the account and drive of MARK, as "store account" prints it.
''';

Future<void> main(List<String> arguments) async {
  final http = MicrosoftHttp(MicrosoftAddresses());
  final (rest, acceptAccount) = probeAccount(arguments);
  exitCode = await runProbe(
    rest,
    http,
    clientId: Platform.environment['NOTED_MS_CLIENT_ID'],
    out: stdout,
    acceptAccount: acceptAccount,
  );
  http.close();
}

/// The arguments without the option that says which account the probe is for, and what
/// takes that account only: null without one.
(List<String>, bool Function(OneDriveAccount account)?) probeAccount(List<String> arguments) => switch (arguments) {
  ['--data-dir', final dir, ...final rest] => (rest, (a) => a == readAccount(dir)),
  ['--account', final mark, ...final rest] => (rest, (a) => OneDriveStorage.markOf(a) == mark),
  _ => (arguments, null),
};

/// Signs in and does every check. Returns 0 when all of them passed. Nothing is written
/// for an account [acceptAccount] doesn't take.
Future<int> runProbe(
  List<String> arguments,
  MicrosoftHttp http, {
  required String? clientId,
  required StringSink out,
  Clock clock = const SystemClock(),
  Duration timeout = const Duration(seconds: 60),
  bool Function(OneDriveAccount account)? acceptAccount,
}) async {
  if (arguments.length != 1 || arguments.single.startsWith('-') || clientId == null || clientId.trim().isEmpty) {
    out.write(probeUsage);
    return 64;
  }
  try {
    final tokens = await _signIn(TokenClient(AuthConfig(clientId: clientId.trim(), authority: '${http.addresses.authority}'), client: http), out, clock);
    final graph = GraphClient(token: ({forceRefresh = false}) async => tokens.accessToken, origin: http.addresses.graph, client: http, clock: clock, timeout: timeout);
    final drive = await graph.myDrive();
    if (drive.type != 'personal') {
      out.writeln('This isn\'t a personal OneDrive. Nothing was written.');
      return 1;
    }
    if (acceptAccount != null) {
      final id = tokens.idToken;
      // As MicrosoftSignIn names it.
      final account = id == null ? null : contentHash(utf8.encode(IdClaims.fromIdToken(id).accountKey));
      if (account == null || !acceptAccount((account: account, drive: drive.id, isPersonal: true))) {
        out.writeln('This isn\'t the account the connector is signed in to. Nothing was written.');
        return 1;
      }
    }
    final folder = await _folder(graph, drive.id, arguments.single);
    if (folder == null) {
      out.writeln('There is no such folder. Nothing was written.');
      return 1;
    }
    final probe = GraphProbe(graph, http, drive.id, folder, out, clock);
    if (await probe.inbox.read(folder) is! RemoteInboxMissing) {
      out.writeln('The folder has an $inboxFileName already. Choose another folder. Nothing was written.');
      return 1;
    }
    final isGood = await probe.run();
    out.writeln(isGood ? 'Every check passed.' : 'Not every check passed: leave --onedrive-filing off.');
    out.writeln(await probe.whatIsLeft());
    return isGood ? 0 : 1;
  } on AuthException catch (e) {
    out.writeln(e.message);
  } on DataFolderProblem catch (e) {
    out.writeln(e.message);
  } on StoreUnavailable catch (e) {
    out.writeln(e.message);
  } on Exception catch (e) {
    // The messages of GraphClient hold no address and no token.
    out.writeln('$e');
  }
  return 1;
}

// The tokens are in memory only, and the one that renews them isn't used.
Future<TokenResponse> _signIn(TokenClient tokens, StringSink out, Clock clock) async {
  final code = await tokens.startDeviceCode();
  out.writeln('Open ${code.verificationUri} and enter ${code.userCode}');
  final ends = clock.now().add(code.expiresIn);
  var every = code.interval;
  while (clock.now().isBefore(ends)) {
    await clock.delay(every);
    final poll = await tokens.pollDeviceCode(code.deviceCode);
    if (poll.slowDown) every += const Duration(seconds: 5);
    if (poll.tokens case final t?) return t;
  }
  throw const AuthException(AuthErrorKind.rejected, 'The sign-in code ran out before it was used.');
}

Future<String?> _folder(GraphClient graph, String drive, String path) async {
  String? at;
  for (final name in path.split(RegExp(r'[/\\]')).where((p) => p.isNotEmpty)) {
    at = (await graph.listFolders(parentItemId: at, driveId: drive)).where((f) => f.name == name).firstOrNull?.id;
    if (at == null) return null;
  }
  return at;
}

/// The checks, with the code that files ([GraphInbox]) as two writers of one inbox.
///
/// Whatever else comes into the folder stays: a write is over a version whose bytes
/// were seen to be the ones written here, or makes a file where there is none.
final class GraphProbe {
  GraphProbe(this._graph, this._http, this._drive, this._folder, this._out, this._clock)
    : _other = GraphInbox(_graph, _drive, client: _http) {
    inbox = GraphInbox(_graph, _drive, client: _steps);
  }

  final GraphClient _graph;
  final http.Client _http;
  final String _drive;
  final String _folder;
  final StringSink _out;
  final Clock _clock;

  late final _Steps _steps = _Steps(_http);
  late final GraphInbox inbox;

  // The other writer, who comes between the steps of [inbox].
  final GraphInbox _other;

  final List<Uint8List> _made = [];

  // Contents nothing had before.
  Uint8List _next() {
    final bytes = Uint8List.fromList([...inboxNewFileBytes(), ...utf8.encode('Probe ${_made.length + 1}\n')]);
    _made.add(bytes);
    return bytes;
  }

  // The bytes that were last seen to be in the inbox, or null while there is none.
  Uint8List? _written;

  static bool _yes() => true;

  // The inbox at a version that was written here.
  Future<RemoteInboxFile> _own() async => switch (await _other.read(_folder)) {
    final RemoteInboxFile f when _written != null && _same(f.bytes, _written!) => f,
    RemoteInboxMissing() => throw const _Failed('there is no inbox now'),
    _ => throw const _Failed('the inbox isn\'t the one this check wrote'),
  };

  // Whether there is no inbox. One that isn't from here ends the checks.
  Future<bool> _isGone() async {
    if (await _other.read(_folder) is RemoteInboxMissing) return true;
    await _own();
    return false;
  }

  Future<RemoteInboxFile> _holds(Uint8List bytes, String whose) async => switch (await _other.read(_folder)) {
    final RemoteInboxFile f when _same(f.bytes, bytes) => (f, _written = bytes).$1,
    _ => throw _Failed('$whose isn\'t what the inbox holds'),
  };

  Future<void> _put(Uint8List bytes) async {
    _is(await _other.replace(_folder, await _own(), bytes, _yes), RemoteWriteEnd.landed, 'the other writer\'s edit');
    await _holds(bytes, 'the other writer\'s edit');
  }

  Future<void> _create(Uint8List bytes) async {
    _is(await _other.create(_folder, bytes, _yes), RemoteWriteEnd.landed, 'the other writer\'s new file');
    await _holds(bytes, 'the other writer\'s new file');
  }

  static void _is(RemoteWrite w, RemoteWriteEnd end, String what, {bool wasSent = true}) {
    if (w.end != end || w.wasSent != wasSent) throw _Failed('$what: ${w.end.name}, ${w.wasSent ? 'at' : 'before'} the commit');
  }

  Future<bool> run() async {
    final all = <(String, Future<void> Function())>[
      ('a file that appears before the commit is not replaced (conflictBehavior: fail)', _appears),
      ('a file that is there is not replaced by a new one, already at the session', _isThere),
      ('a stale If-Match is refused when the session is made', _stale),
      ('an edit between the session and the commit survives, and the commit fails', _between),
      ('a commit that is repeated doesn\'t land twice, nor over a later edit', _repeated),
      ('a file that was deleted between the session and the commit stays deleted', _deleted),
      ('a file that was renamed between the session and the commit doesn\'t come back', _renamed),
    ];
    for (final (what, check) in all) {
      _steps.clear();
      try {
        await check();
        _out.writeln('ok: $what');
      } on Exception catch (e) {
        _out.writeln('FAILED: $what: $e');
        return false;
      }
    }
    return true;
  }

  /// What the person is told to do with the inbox that is there now.
  Future<String> whatIsLeft() async {
    try {
      switch (await _other.read(_folder)) {
        case RemoteInboxMissing():
          return 'That folder has no $inboxFileName now. A file you renamed is still there.';
        case final RemoteInboxFile f when _made.any((m) => _same(m, f.bytes)):
          return 'Delete the $inboxFileName in that folder by hand, if its last line is still "${_lastLine(f.bytes)}".';
        default:
          return 'The $inboxFileName in that folder isn\'t the one this check wrote. Leave it as it is.';
      }
    } on Exception {
      return 'OneDrive didn\'t show what is in that folder now. Look into an $inboxFileName there before you do anything with it.';
    }
  }

  Future<void> _appears() async {
    final theirs = _next();
    final mine = await inbox.create(
      _folder,
      _next(),
      _yes,
      mayCommit: () async {
        if (await _other.read(_folder) is! RemoteInboxMissing) throw const _Failed('the bytes were published before the commit');
        await _create(theirs);
        return true;
      },
    );
    await _holds(theirs, 'the other writer\'s file');
    _is(mine, RemoteWriteEnd.changed, 'the commit');
  }

  Future<void> _isThere() async {
    final before = await _own();
    final mine = await inbox.create(_folder, _next(), _yes);
    await _holds(before.bytes, 'the file that was there');
    _is(mine, RemoteWriteEnd.changed, 'the session', wasSent: false);
    _atSession();
  }

  Future<void> _stale() async {
    final old = await _own(), theirs = _next();
    await _put(theirs);
    final mine = await inbox.replace(_folder, old, _next(), _yes);
    await _holds(theirs, 'the other writer\'s edit');
    _is(mine, RemoteWriteEnd.changed, 'the session', wasSent: false);
    _atSession();
  }

  void _atSession() {
    if (_steps.sent.length != 1) throw const _Failed('it was refused only after the bytes were sent');
  }

  Future<void> _between() async {
    final found = await _own(), theirs = _next();
    final mine = await inbox.replace(
      _folder,
      found,
      _next(),
      _yes,
      mayCommit: () async {
        await _put(theirs);
        return true;
      },
    );
    await _holds(theirs, 'the other writer\'s edit');
    _is(mine, RemoteWriteEnd.changed, 'the commit');
  }

  Future<void> _repeated() async {
    final mine = _next(), theirs = _next();
    _is(await inbox.replace(_folder, await _own(), mine, _yes), RemoteWriteEnd.landed, 'the first commit');
    await _holds(mine, 'the first commit\'s file');
    await _repeat(mine);
    await _put(theirs);
    await _repeat(theirs);
  }

  // Sends the commit again while the inbox holds [bytes]. Only a 404 or a 412 says that
  // it was refused: after another answer, a file that is unchanged proves nothing.
  Future<void> _repeat(Uint8List bytes) async {
    final before = await _own();
    final status = await _steps.repeatCommit();
    final after = await _holds(bytes, 'what was there before the repeated commit');
    if (after.version != before.version) throw const _Failed('the repeated commit wrote again');
    if (status != 404 && status != 412) throw _Failed('the repeated commit: HTTP $status; only 404 or 412 shows that it was refused');
  }

  static String _lastLine(Uint8List bytes) => const LineSplitter().convert(utf8.decode(bytes)).last;

  // A 404 is a refusal here too: there is no file any more.
  Future<void> _deleted() => _byHand('Delete the $inboxFileName in that folder now, by hand.', const {412, 404}, (file) async {
    if (await _item(file.id) != null) throw const _Failed('the file wasn\'t deleted: it is there under another name or in another folder');
  });

  Future<void> _renamed() async {
    await _create(_next());
    await _byHand('Rename the $inboxFileName in that folder now, by hand, to any other name.', const {412}, (file) async {
      final now = await _item(file.id);
      if (now == null) throw const _Failed('the file was deleted, not renamed');
      if (now.name == null || now.name == inboxFileName) throw const _Failed('the file has no other name');
      if (!_same(await _graph.downloadBytes(_drive, file.id, limit: file.bytes.length), file.bytes)) {
        throw const _Failed('the renamed file isn\'t the one this check wrote');
      }
    });
  }

  // The item, wherever it is now, or null when it is gone.
  Future<RemoteItem?> _item(String id) async {
    try {
      final item = await _graph.getItem(_drive, id);
      return item.deleted ? null : item;
    } on GraphNotFound {
      return null;
    }
  }

  // A commit for an inbox that a person took away after its session was made. Only
  // [refusals] say that it was refused for that, and [check] looks at what the
  // person did with the file.
  Future<void> _byHand(String ask, Set<int> refusals, Future<void> Function(RemoteInboxFile file) check) async {
    final found = await _own();
    // Waited for before the commit's request starts: that may take only a minute.
    Future<bool> person() async {
      _out.writeln('$ask Its last line is "${_lastLine(found.bytes)}"; leave any other one as it is. This goes on when it is gone.');
      final ends = _clock.now().add(_patience);
      while (!await _isGone()) {
        if (!_clock.now().isBefore(ends)) throw const _Failed('the file was still there after ten minutes');
        await _clock.delay(const Duration(seconds: 3));
      }
      _written = null;
      return true;
    }

    final mine = await inbox.replace(_folder, found, _next(), _yes, mayCommit: person);
    final status = _steps.commitStatus;
    if (!mine.wasSent || !refusals.contains(status)) {
      throw _Failed('the commit: ${mine.end.name}, ${status == null ? 'no answer' : 'HTTP $status'}; only ${refusals.join(' or ')} shows that it was refused for that');
    }
    await check(found);
    if (await _other.read(_folder) is! RemoteInboxMissing) throw const _Failed('an inbox is there again');
  }

  static const Duration _patience = Duration(minutes: 10);

  static bool _same(Uint8List a, Uint8List b) => a.length == b.length && Iterable<int>.generate(a.length).every((i) => a[i] == b[i]);
}

final class _Failed implements Exception {
  const _Failed(this.what);

  final String what;

  @override
  String toString() => what;
}

// The requests of one writer: tells how a commit was answered, and repeats one.
final class _Steps extends http.BaseClient {
  _Steps(this._inner);

  final http.Client _inner;
  final List<http.Request> sent = [];

  /// The answer to the last commit, or null when none came.
  int? commitStatus;

  void clear() {
    sent.clear();
    commitStatus = null;
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final r = request as http.Request;
    sent.add(r);
    final answer = await _inner.send(r);
    if (r.url.path.endsWith(':/$inboxFileName')) commitStatus = answer.statusCode;
    return answer;
  }

  /// Sends the last commit again, and gives the status of the answer.
  Future<int> repeatCommit() async {
    final commit = sent.last;
    final again = await _inner.send(
      http.Request(commit.method, commit.url)
        ..headers.addAll(commit.headers)
        ..bodyBytes = commit.bodyBytes,
    );
    await again.stream.drain<void>();
    return again.statusCode;
  }
}
