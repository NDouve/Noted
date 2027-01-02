// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:noted_core/noted_core_read.dart';
// ignore: implementation_imports
import 'package:noted_core/src/model/ids.dart' show randomBytesBase64Url;

import 'running_probe.dart';

/// The one way the server asks the app for anything (invariant 4): a request
/// over the local link (`ai_link.dart` in the core, protocol `ai-link/3`).
/// Every request that carries a code goes this way, so the app checks the
/// code, its expiry and its approval and logs the use; while Noted runs the
/// server never decides, and never writes a file.
///
/// This is the only file in the server that opens a socket, and it connects
/// to `127.0.0.1` only; the invariant tests check both.
///
/// The code is sent only after the peer has proved it holds this launch's
/// secret from `ai-link.json` (an HMAC over a fresh challenge), so it isn't a
/// stranger on a stale port. The code never appears in anything this returns.
final class AiLinkClient {
  AiLinkClient(
    this.dataDir, {
    required this.session,
    this.app,
    this.connectTimeout = const Duration(seconds: 2),
    this.greetingTimeout = const Duration(seconds: 2),
    // The app may wait for the user to allow a new session (up to
    // [aiLinkApprovalTimeout]) before it answers.
    this.responseTimeout = const Duration(seconds: 55),
    this.onProved,
  });

  /// The app's data folder, where `ai-link.json` is.
  final Directory dataDir;

  /// This server process's random session id, sent with every request.
  final String session;

  /// The MCP client's name, sent with every request if known.
  final String? app;

  final Duration connectTimeout;
  final Duration greetingTimeout;
  final Duration responseTimeout;

  /// Called when the app has proved itself: whether its handshake lacks a
  /// feature this build has, which only an older app does.
  final void Function(bool older)? onProved;

  /// The failure for an app that can't be reached.
  static AiLinkError get notRunning => AiLinkError(AiLinkCode.notRunning);

  /// The failure for an app that was reached but gave no usable answer.
  static AiLinkError get noAnswer => AiLinkError(
    AiLinkCode.unknown,
    "Noted didn't answer. If you were writing, the write may not have happened.",
    'no_answer',
  );

  /// The failure for a write with `expect_revision` to an app that doesn't list
  /// the feature: it would ignore the key, so nothing was sent.
  static AiLinkError get revisionNotSupported => AiLinkError(
    AiLinkCode.notSupported,
    'Noted is older than this server, so it cannot check expect_revision. Update Noted, or write without expect_revision.',
  );

  /// The same for a change that rests on the grants of this computer: the app
  /// couldn't tell that they changed.
  static AiLinkError get grantsNotSupported => AiLinkError(AiLinkCode.notSupported, localGrantsNotSupportedText);

  /// The same for a write with an `entry_id`.
  static AiLinkError get entryNotSupported => AiLinkError(AiLinkCode.notSupported, aiEntryNotSupportedText);

  /// The failure for a request for Writer codes to an app that doesn't save
  /// them under an alias: it would answer with the codes, so nothing was sent.
  static AiLinkError get aliasNotSupported => AiLinkError(
    AiLinkCode.notSupported,
    'Noted is older than this server, so it cannot answer a request for codes with aliases. Update Noted. Nothing was sent.',
  );

  /// The failure for an app of another protocol version: nothing was sent.
  static AiLinkError get otherVersion => AiLinkError(
    AiLinkCode.unknown,
    'Noted and the AI server are different versions, so they cannot talk to each other. '
        'Update them so they match. Nothing was sent.',
    'version_mismatch',
  );

  /// Sends [request] and returns the app's answer, or an [AiLinkError] with
  /// [AiLinkCode.notRunning] if the app can't be reached or can't prove it is
  /// Noted (nothing that matters is then sent: at most the hello), or
  /// [otherVersion], or [noAnswer].
  Future<AiLinkResponse> send(AiLinkRequest request) async {
    final line = request.encode();
    if (utf8.encode(line).length + 1 > aiLinkMaxRequestBytes) {
      return AiLinkError(
        AiLinkCode.badRequest,
        'The request is too long to send in one piece. For a write, send it in smaller parts with mode "append".',
      );
    }
    final text = await _readFile();
    final link = text == null ? null : readAiLink(text);
    // Not a usable format-2 file: the greeting alone can still tell an app of
    // another version. Nothing is sent to it, whatever it says.
    final port = link?.port ?? (text == null ? null : readAiLinkPort(text));
    if (port == null) return notRunning;

    final socket = await _connect(port);
    if (socket == null) return notRunning;
    final lines = _Lines(StreamIterator(socket));
    final features = <String>{};
    try {
      switch (await _handshake(socket, lines, link, features)) {
        case _Handshake.proved:
          onProved?.call(!aiLinkFeatures.every(features.contains));
          break;
        case _Handshake.otherVersion:
          return otherVersion;
        case _Handshake.failed || _Handshake.unproven:
          return notRunning;
      }

      // A request key the app doesn't know is dropped by it, so a write that
      // relies on one is sent only to an app that says it takes it.
      if (request is AiLinkWriteBox && request.expectRevision != null && !features.contains(aiLinkFeatureRevision)) {
        return revisionNotSupported;
      }
      // An app without `revision2` ignores the key on an append.
      if (request is AiLinkWriteBox &&
          request.mode == AiLinkMode.append &&
          request.expectRevision != null &&
          !features.contains(aiLinkFeatureRevisionAppend)) {
        return revisionNotSupported;
      }
      if (request is AiLinkWriteBox && request.entryId != null && !features.contains(aiLinkFeatureEntry)) {
        return entryNotSupported;
      }
      if (request is AiLinkSteward && request.stewardOp == 'request_writer_code' && !features.contains(aiLinkFeatureAlias)) {
        return aliasNotSupported;
      }
      if (request is AiLinkSteward && request.args.containsKey(stewardExpectRevisionKey) && !features.contains(aiLinkFeatureCorrect)) {
        return revisionNotSupported;
      }
      if (request.grants != null && !features.contains(aiLinkFeatureGrants)) return grantsNotSupported;
      socket.write('$line\n');
      await socket.flush().timeout(responseTimeout);
      final answer = await lines.next(aiLinkMaxRequestBytes).timeout(responseTimeout, onTimeout: () => null);
      if (answer == null) return noAnswer;
      return AiLinkResponse.decode(answer) ?? noAnswer;
    } on Object {
      return noAnswer;
    } finally {
      await lines.close();
      socket.destroy();
    }
  }

  /// Whether Noted seems to be running on the port in the link file. Nothing
  /// that matters is sent (at most the hello). The greeting decides: another
  /// version's greeting is true; an `ai-link/3` greeting is true when the file
  /// is not a usable format 2 (nothing sent), and otherwise only for a valid
  /// proof; no answer, garbage or a bad proof is false.
  Future<bool> greets() async {
    final text = await _readFile();
    final port = text == null ? null : readAiLinkPort(text);
    if (port == null) return false;
    final link = readAiLink(text!);
    final socket = await _connect(port);
    if (socket == null) return false;
    final lines = _Lines(StreamIterator(socket));
    try {
      return switch (await _handshake(socket, lines, link, <String>{})) {
        _Handshake.proved || _Handshake.otherVersion || _Handshake.unproven => true,
        _Handshake.failed => false,
      };
    } on Object {
      return false;
    } finally {
      await lines.close();
      socket.destroy();
    }
  }

  // The greeting, and for an `ai-link/3` peer with a usable [link] the hello
  // and the proof, all inside one [greetingTimeout] from now (the connect).
  // Writes only the hello, and only after a well-formed `ai-link/3` greeting
  // with a usable [link].
  Future<_Handshake> _handshake(
    Socket socket,
    _Lines lines,
    ({int port, Uint8List secret})? link,
    Set<String> features,
  ) async {
    var late = false;
    try {
      return await _exchange(socket, lines, link, features, () => late).timeout(
        greetingTimeout,
        onTimeout: () {
          late = true;
          return _Handshake.failed;
        },
      );
    } on Object {
      return _Handshake.failed;
    }
  }

  // [late] says the deadline has passed (then nothing more is written).
  Future<_Handshake> _exchange(
    Socket socket,
    _Lines lines,
    ({int port, Uint8List secret})? link,
    Set<String> features,
    bool Function() late,
  ) async {
    final greeting = await lines.next(4096);
    if (greeting == null || late()) return _Handshake.failed;
    final version = readAiLinkGreetingVersion(greeting);
    if (version == null) return _Handshake.failed;
    if (version != aiLinkProtocol) return _Handshake.otherVersion;
    if (link == null) return _Handshake.unproven;
    final challenge = randomBytesBase64Url(aiLinkSecretBytes);
    socket.write('${aiLinkHello(challenge)}\n');
    await socket.flush();
    final proofLine = await lines.next(4096);
    final proof = proofLine == null ? null : readAiLinkProof(proofLine);
    if (proof == null) return _Handshake.failed;
    final expected = aiLinkProofBytes(link.secret, challenge, link.port);
    if (!aiLinkProofMatches(proof, expected)) return _Handshake.failed;
    features.addAll(readAiLinkFeatures(proofLine!));
    return _Handshake.proved;
  }

  // The one connection this client makes: loopback only.
  Future<Socket?> _connect(int port) async {
    try {
      return await Socket.connect(InternetAddress.loopbackIPv4, port, timeout: connectTimeout);
    } on Object {
      return null;
    }
  }

  Future<String?> _readFile() async {
    try {
      // Never the running-lock file itself (a synced link to it).
      final identity = await LockIdentity.of(dataDir);
      final bytes = await identity.readBytes('${dataDir.path}${Platform.pathSeparator}$aiLinkFileName');
      if (bytes == null) return null;
      return utf8.decode(bytes);
    } on Object {
      return null;
    }
  }
}

/// How a handshake ended.
enum _Handshake {
  /// A valid proof (`ai-link/3`, format 2): the peer is this launch's Noted.
  proved,

  /// No greeting, garbage, a bad or missing proof, or the deadline.
  failed,

  /// A well-formed greeting of another `ai-link/N`. Nothing was sent.
  otherVersion,

  /// An `ai-link/3` greeting with no usable format 2 file. Nothing was sent.
  unproven,
}

/// Newline-terminated lines from a byte stream, each at most a given size.
final class _Lines {
  _Lines(this._it);

  final StreamIterator<List<int>> _it;
  final List<int> _buf = [];

  /// The next line without its newline, or null if the stream ends or the
  /// line is longer than [max] bytes.
  Future<String?> next(int max) async {
    while (true) {
      final i = _buf.indexOf(10);
      if (i > max || (i < 0 && _buf.length > max)) return null;
      if (i >= 0) {
        final line = utf8.decode(_buf.sublist(0, i), allowMalformed: true);
        _buf.removeRange(0, i + 1);
        return line;
      }
      if (!await _it.moveNext()) return null;
      _buf.addAll(_it.current);
    }
  }

  Future<void> close() async {
    try {
      await _it.cancel();
    } on Object {
      // Already closed.
    }
  }
}
