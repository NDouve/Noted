// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/ai/ai_link_server.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_mcp/noted_mcp.dart' show AiLinkClient;
import 'package:noted_core/noted_core.dart';
import 'support/notebook_folder.dart';
import 'support/real_io.dart';

void main() {
  late Directory root;
  late File linkFile;
  late List<AiLinkRequest> seen;
  late List<AiLinkServer> servers;
  late List<Socket> sockets;

  // Every byte the server wrote across the test, to check none holds the secret.
  late List<int> everythingWritten;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_ailink');
    linkFile = File('${root.path}/data/$aiLinkFileName');
    seen = [];
    servers = [];
    sockets = [];
    everythingWritten = [];
  });

  tearDown(() async {
    // No byte the server wrote holds a secret: raw, base64url or hex.
    final text = latin1.decode(everythingWritten);
    for (final s in servers) {
      final secret = s.secret;
      if (secret == null) continue;
      expect(text, isNot(contains(aiLinkBase64(secret))));
      expect(text, isNot(contains(base64.encode(secret))));
      expect(text, isNot(contains(secret.map((b) => b.toRadixString(16).padLeft(2, '0')).join())));
      expect(text, isNot(contains(latin1.decode(secret))));
    }
    for (final s in sockets) {
      s.destroy();
    }
    for (final s in servers) {
      await s.dispose();
    }
    await deleteTestFolder(root);
  });

  // A server that refuses a client (drops it, or finds it gone) shows up on the
  // client side as a reset or a broken pipe. The OS error code tells which: on
  // Linux EPIPE is 32 and ECONNRESET 104, on macOS EPIPE is 32 and ECONNRESET
  // 54, on Windows WSAECONNABORTED is 10053 and WSAECONNRESET 10054. Any other
  // error is still a failure.
  bool isRefusal(Object e) {
    if (e is! SocketException) return false;
    const codes = {32, 54, 104, 10053, 10054};
    final code = e.osError?.errorCode;
    if (code != null) return codes.contains(code);
    final m = e.message.toLowerCase();
    return m.contains('broken pipe') || m.contains('connection reset');
  }

  // Runs [body], letting a refusal that surfaces as an uncaught socket error
  // (a write to a connection the other side already closed) pass.
  Future<void> acceptingRefusal(Future<void> Function() body) {
    final result = Completer<void>();
    runZonedGuarded(() async {
      try {
        await body();
        if (!result.isCompleted) result.complete();
      } on Object catch (e, st) {
        if (!result.isCompleted) result.completeError(e, st);
      }
    }, (e, st) {
      if (isRefusal(e)) return;
      if (!result.isCompleted) {
        result.completeError(e, st);
      } else {
        // Too late to fail the awaiting test: report it as uncaught.
        Zone.root.handleUncaughtError(e, st);
      }
    });
    return result.future;
  }

  Future<AiLinkServer> start({
    AiLinkHandler? handler,
    Duration? readTimeout,
    int? maxRequestBytes,
    int? maxConnections,
  }) async {
    final s = AiLinkServer(
      file: linkFile,
      handler:
          handler ??
          (r, _) async {
            seen.add(r);
            return AiLinkResponse.written(box: (r as AiLinkWriteBox).box);
          },
      readTimeout: readTimeout ?? aiLinkReadTimeout,
      maxRequestBytes: maxRequestBytes ?? aiLinkMaxRequestBytes,
      maxConnections: maxConnections ?? aiLinkMaxConnections,
    );
    servers.add(s);
    await s.start();
    return s;
  }


  // Connects and collects everything the server says (lines) until it closes.
  Future<_Conn> connect(AiLinkServer s) async {
    final socket = await Socket.connect(InternetAddress.loopbackIPv4, s.port!);
    sockets.add(socket);
    final c = _Conn(socket, everythingWritten);
    return c;
  }

  // The hello for [challenge], as the client sends it.
  String hello([String? challenge]) => aiLinkHello(challenge ?? randomBytesBase64Url(32));

  // Reads the greeting, sends a hello and checks the proof. Returns the
  // challenge used.
  Future<String> handshake(AiLinkServer s, _Conn c) async {
    await c.waitForLines(1);
    expect(c.out[0], aiLinkGreeting());
    final challenge = randomBytesBase64Url(32);
    c.socket.add(utf8.encode('${aiLinkHello(challenge)}\n'));
    await c.waitForLines(2);
    final proof = readAiLinkProof(c.out[1])!;
    expect(proof, aiLinkProofBytes(s.secret!, challenge, s.port!));
    c.out.removeAt(1); // the proof is not part of "the greeting and the answer"
    return challenge;
  }

  // One connection: the handshake (unless [shake] is false), then [send].
  // Returns the greeting and then whatever the server said after the proof.
  Future<List<String>> exchange(AiLinkServer s, String? send, {bool sendRaw = false, bool shake = true}) async {
    final c = await connect(s);
    if (shake) {
      try {
        await handshake(s, c);
      } on TimeoutException {
        return c.out;
      }
    }
    if (send != null) c.socket.add(utf8.encode(sendRaw ? send : '$send\n'));
    await c.closed.timeout(const Duration(seconds: 10));
    return c.out;
  }

  AiLinkWriteBox request({String box = 'b1', String content = 'hi'}) => AiLinkWriteBox(
    code: 'noted_${'a' * 16}_${'B' * 43}',
    session: 'session-1',
    app: 'Test client',
    box: box,
    mode: AiLinkMode.append,
    content: content,
  );

  test('writes ai-link.json (format 2, a 32-byte secret) and deletes it on dispose', () async {
    final s = await start();
    final link = readAiLink(linkFile.readAsStringSync())!;
    expect(link.port, s.port);
    expect(link.secret, s.secret);
    final json = jsonDecode(linkFile.readAsStringSync()) as Map;
    expect(json['format'], 2);
    expect(json['pid'], pid);
    expect(json.containsKey('nonce'), isFalse);
    // 32 bytes, base64url, no padding.
    expect(json['secret'], matches(RegExp(r'^[A-Za-z0-9_-]{43}$')));
    expect(link.secret, hasLength(32));
    await s.dispose();
    expect(linkFile.existsSync(), isFalse);
  });

  test('the secret is new at every start', () async {
    final a = await start();
    final first = a.secret;
    await a.dispose();
    final b = await start();
    expect(b.secret, isNot(first));
  });

  test('listens on 127.0.0.1 only', () async {
    final s = await start();
    final socket = await Socket.connect(InternetAddress.loopbackIPv4, s.port!);
    socket.destroy();
    expect(s.port, isNonZero);
  });

  test('a client that closes before the greeting raises no uncaught error', () async {
    final s = await start();
    // SO_LINGER on, with a zero timeout, makes closing send a reset, so the
    // server's greeting write fails the same way on every platform. An
    // uncaught error fails the test itself.
    final linger = Platform.isLinux
        ? RawSocketOption(
            1, // SOL_SOCKET
            13, // SO_LINGER
            Uint8List.fromList([1, 0, 0, 0, 0, 0, 0, 0]), // struct linger {1, 0}
          )
        : RawSocketOption(
            0xffff, // SOL_SOCKET
            0x0080, // SO_LINGER
            // Windows: two u_short; macOS: two int. {1, 0} either way.
            Uint8List.fromList(
              Platform.isWindows ? [1, 0, 0, 0] : [1, 0, 0, 0, 0, 0, 0, 0],
            ),
          );
    for (var i = 0; i < 50; i++) {
      final socket = await Socket.connect(InternetAddress.loopbackIPv4, s.port!);
      socket.setRawOption(linger);
      socket.destroy();
      if (i % 10 == 0) await Future<void>.delayed(Duration.zero);
    }
    await Future<void>.delayed(const Duration(milliseconds: 500));
    // The server still answers.
    final out = await exchange(s, request().encode());
    expect(AiLinkResponse.decode(out[1])!.ok, isTrue);
  });

  test('the greeting is the version only, and comes first, before any request', () async {
    final s = await start();
    final c = await connect(s);
    await c.waitForLines(1);
    expect(c.out.first, '{"noted":"ai-link/3"}');
    // Nothing else is sent unasked.
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(c.out, hasLength(1));
    expect(seen, isEmpty);
  });

  test('the proof line lists the features the app takes: revision1 (task 7)', () async {
    final s = await start();
    final c = await connect(s);
    await c.waitForLines(1);
    c.socket.add(utf8.encode('${aiLinkHello(randomBytesBase64Url(32))}\n'));
    await c.waitForLines(2);
    expect(readAiLinkFeatures(c.out[1]), contains('revision1'));
    expect(readAiLinkProof(c.out[1]), isNotNull, reason: 'the proof still reads');
  });

  test('one request, one answer, then it closes', () async {
    final s = await start();
    final out = await exchange(s, request().encode());
    expect(out.first, aiLinkGreeting());
    expect(out, hasLength(2));
    final r = AiLinkResponse.decode(out[1])!;
    expect(r.ok, isTrue);
    expect((r as AiLinkWritten).box, 'b1');
    final got = seen.single as AiLinkWriteBox;
    expect(got.content, 'hi');
    expect(got.mode, AiLinkMode.append);
    expect(got.session, 'session-1');
    expect(got.app, 'Test client');
  });

  test('a request of this protocol that is not understood gets bad_request', () async {
    final s = await start();
    final out = await exchange(
      s,
      '{"noted":"ai-link/3","op":"delete_everything","code":"x","session":"s"}',
    );
    expect(AiLinkResponse.decode(out[1])!.code, AiLinkCode.badRequest);
    expect(seen, isEmpty);
  });

  test('a first byte that is not { drops the connection without an answer', () async {
    final s = await start();
    final out = await exchange(s, 'GET / HTTP/1.1\r\n\r\n');
    expect(out, hasLength(1), reason: 'only the greeting');
    expect(seen, isEmpty);
  });

  test('a JSON line that is not ai-link/3 is dropped without an answer', () async {
    final s = await start();
    for (final line in [
      '{"noted":"ai-link/2","op":"write_box"}',
      '{"hello":"world"}',
      '{"jsonrpc":"2.0","id":1,"method":"tools/list"}',
      '{ not json',
    ]) {
      final out = await exchange(s, line);
      expect(out, hasLength(1), reason: '$line: only the greeting');
    }
    expect(seen, isEmpty);
  });

  test('an oversize request is stopped while it is read', () async {
    final s = await start(maxRequestBytes: 1000);
    final c = await connect(s);
    await handshake(s, c);
    c.socket.add(utf8.encode('{"x":"${'a' * 5000}'));
    await c.closed.timeout(const Duration(seconds: 10));
    expect(c.out, hasLength(2));
    expect(AiLinkResponse.decode(c.out[1])!.code, AiLinkCode.badRequest);
    expect(seen, isEmpty);
  });

  test('a request of exactly the limit is accepted; one byte more is not', () async {
    final s = await start(maxRequestBytes: 400);
    final base = request().encode();
    final pad = 400 - 1 - utf8.encode(base).length;
    final okLine = request(content: 'x' * (2 + pad)).encode();
    expect(utf8.encode(okLine).length + 1, 400);
    expect(AiLinkResponse.decode((await exchange(s, okLine))[1])!.ok, isTrue);
    final tooBig = '$okLine ';
    expect(AiLinkResponse.decode((await exchange(s, tooBig))[1])!.code, AiLinkCode.badRequest);
  });

  test('a silent client is dropped after the read timeout', () async {
    final s = await start(readTimeout: const Duration(milliseconds: 200));
    final watch = Stopwatch()..start();
    final out = await exchange(s, null);
    expect(out, hasLength(1), reason: 'only the greeting');
    expect(watch.elapsedMilliseconds, lessThan(5000));
    // A partial request that never ends is dropped too.
    final partial = await exchange(s, '{"noted":', sendRaw: true);
    expect(partial, hasLength(1));
    expect(seen, isEmpty);
  });

  test('at most maxConnections at once', () async {
    final s = await start(maxConnections: 2);
    final a = await connect(s);
    final b = await connect(s);
    await a.waitForLines(1);
    await b.waitForLines(1);
    late List<String> out;
    await acceptingRefusal(() async => out = await exchange(s, request().encode()));
    expect(out, isEmpty, reason: 'no greeting, no answer for the third');
    expect(seen, isEmpty);
    // A place frees up when one goes.
    a.socket.destroy();
    await realIoPause(300);
    final again = await exchange(s, request().encode());
    expect(AiLinkResponse.decode(again[1])!.ok, isTrue);
  });

  group('the handshake', () {
    test('a request as the first line, with no hello, is dropped without an answer and not handled', () async {
      final s = await start();
      final out = await exchange(s, request().encode(), shake: false);
      expect(out, [aiLinkGreeting()], reason: 'only the greeting');
      expect(seen, isEmpty);
    });

    test('a hello is answered with a proof that holds for its challenge and this port, new for each challenge', () async {
      final s = await start();
      final proofs = <String>[];
      for (var i = 0; i < 2; i++) {
        final c = await connect(s);
        final challenge = await handshake(s, c);
        expect(challenge, hasLength(43));
        proofs.add(aiLinkProof(s.secret!, challenge, s.port!));
        c.socket.destroy();
      }
      expect(proofs[0], isNot(proofs[1]));
    });

    test('a second hello, an oversized hello and a bad challenge length are dropped with no proof and no answer', () async {
      final s = await start();
      // A second hello after the proof.
      final c = await connect(s);
      await handshake(s, c);
      c.socket.add(utf8.encode('${hello()}\n'));
      await c.closed.timeout(const Duration(seconds: 10));
      expect(c.out, [aiLinkGreeting()]);
      // Oversized: more than 4 KiB before the newline.
      final big = await exchange(s, '{"noted":"ai-link/3","op":"hello","challenge":"${'A' * 5000}"}', shake: false);
      expect(big, [aiLinkGreeting()]);
      // Bad challenge lengths and shapes.
      for (final bad in ['A' * 42, 'A' * 44, '${'A' * 42}=', '${'A' * 42}+', '']) {
        final out = await exchange(s, '{"noted":"ai-link/3","op":"hello","challenge":"$bad"}', shake: false);
        expect(out, [aiLinkGreeting()], reason: 'challenge "$bad"');
      }
      expect(seen, isEmpty);
    });

    test('bytes after the hello in the same write, before the proof, drop the connection with no proof', () async {
      final s = await start();
      final out = await exchange(s, '${hello()}\n${request().encode()}', shake: false);
      expect(out, [aiLinkGreeting()], reason: 'no proof and no answer');
      expect(seen, isEmpty);
    });

    test('a valid exchange still answers write_box', () async {
      final s = await start();
      final out = await exchange(s, request().encode());
      expect(AiLinkResponse.decode(out[1])!.ok, isTrue);
      expect(seen, hasLength(1));
    });
  });

  test('a squatter on the port after a crash cannot replay anything it collected from the live app', () async {
    final s = await start();
    final port = s.port!;
    final fileText = linkFile.readAsStringSync();
    // Collect everything the app says, unasked and to two hellos (a proof oracle).
    final collected = <String>[];
    final random = Random.secure();
    for (var i = 0; i < 2; i++) {
      final challenge = base64Url.encode(List<int>.generate(32, (_) => random.nextInt(256))).replaceAll('=', '');
      final socket = await Socket.connect(InternetAddress.loopbackIPv4, port);
      final lines = <String>[];
      final sub = socket.cast<List<int>>().transform(utf8.decoder).transform(const LineSplitter()).listen(lines.add);
      socket.write('{"noted":"ai-link/3","op":"hello","challenge":"$challenge"}\n');
      await socket.flush();
      for (var t = 0; t < 100 && lines.length < 2; t++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      collected.addAll(lines);
      // The client closes first, so TIME_WAIT lands on its port, not on the server's.
      await socket.close();
      await sub.cancel();
      socket.destroy();
    }
    expect(collected, isNotEmpty);
    // Wait until the server has no open connections, then crash it (the file stays).
    for (var t = 0; t < 100 && s.openConnections > 0; t++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    await s.dispose();
    linkFile.writeAsStringSync(fileText);

    // The squatter binds the same port (a just-closed port can be briefly unavailable).
    ServerSocket? squat;
    for (var t = 0; t < 40 && squat == null; t++) {
      try {
        squat = await ServerSocket.bind(InternetAddress.loopbackIPv4, port);
      } on SocketException {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
    expect(squat, isNotNull, reason: 'the squatter must bind the freed port');
    addTearDown(squat!.close);
    final received = <String>[];
    serveSquatter(squat, collected, received);

    final client = AiLinkClient(
      linkFile.parent,
      session: 'SQUATTER-SESSION',
      app: 'App',
      greetingTimeout: const Duration(milliseconds: 500),
    );
    final r = await client.send(request());
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect((r as AiLinkError).code, AiLinkCode.notRunning);
    final code = request().code;
    expect(received, hasLength(1), reason: 'only the hello reached the squatter');
    for (final line in received) {
      expect(line, isNot(contains(code)));
      expect(line, isNot(contains('SQUATTER-SESSION')));
      expect(line, isNot(contains('write_box')));
      final json = jsonDecode(line) as Map;
      expect(json['op'], 'hello', reason: 'only a hello may reach the squatter');
    }
  });

  test('the squatter tolerates a client that already aborted', () async {
    final squat = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(squat.close);
    final gate = Completer<void>();
    final errors = <Object>[];
    await runZonedGuarded(() async {
      serveSquatter(squat, List.filled(50, '{"noted":"ai-link/3","op":"hello"}'), <String>[], gate: gate.future);
      final socket = await Socket.connect(InternetAddress.loopbackIPv4, squat.port);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      socket.destroy(); // the client aborts before the squatter writes
      await Future<void>.delayed(const Duration(milliseconds: 100));
      gate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }, (e, _) => errors.add(e));
    expect(errors, isEmpty);
  });

  test('a handler that throws gives save_failed and the app runs on', () async {
    final s = await start(handler: (_, _) async => throw StateError('secret content'));
    final out = await exchange(s, request().encode());
    final r = AiLinkResponse.decode(out[1])!;
    expect(r.code, AiLinkCode.saveFailed);
    expect(r.message, aiReplaceUnsureText, reason: 'a box write may be in the file');
    expect(AiLinkResponse.decode((await exchange(s, request().encode()))[1])!.code, AiLinkCode.saveFailed);
  });

  test('a stale file is left alone by a dispose of another launch', () async {
    final s = await start();
    linkFile.writeAsStringSync(jsonEncode({'format': 2, 'port': 1234, 'pid': 1, 'secret': aiLinkBase64(List.filled(32, 9))}));
    await s.dispose();
    expect(linkFile.existsSync(), isTrue);
  });

  test('with the real notebook: a bad code gives bad_code; a good one is asked about, then answered', () async {
    final dir = await Directory('${root.path}/pages').create();
    final service = AiAccessService(dataFolder: Directory('${root.path}/data'));
    final nb = Notebook(
      PageStore(dir),
      buildModules(),
      saveDelay: Duration.zero,
      bindersFile: File('${root.path}/app/binders.json'),
      aiAccess: service,
    );
    addTearDown(() async {
      await nb.flush();
      nb.dispose();
      service.dispose();
    });
    await nb.load();
    final questions = <String>[];
    nb.aiApprover = (r) async {
      questions.add(r.message);
      return true;
    };
    final s = await start(handler: nb.handleAiLink);
    final out = await exchange(s, request(box: 'no-such-box').encode());
    expect(AiLinkResponse.decode(out[1])!.code, AiLinkCode.badCode);
    expect(questions, isEmpty);

    final code = await service.issue(AiCodeTarget.box('no-such-box'), role: AiCodeRole.writer, label: 'x');
    final good = AiLinkWriteBox(
      code: code,
      session: 'session-1',
      app: 'Test client',
      box: 'no-such-box',
      mode: AiLinkMode.append,
      content: '',
    );
    final out2 = await exchange(s, good.encode());
    expect(AiLinkResponse.decode(out2[1])!.code, AiLinkCode.noBox);
    expect(questions, ['An app that says it is "Test client" wants to read and write x. Allow?']);
  });

  test('ai-link.json is written again if it goes missing, but another file is never replaced', () async {
    final s = AiLinkServer(
      file: linkFile,
      handler: (r, _) async => AiLinkResponse.written(box: 'b'),
      recheckInterval: const Duration(milliseconds: 50),
    );
    servers.add(s);
    await s.start();
    linkFile.deleteSync();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(linkFile.existsSync(), isTrue);
    final link = readAiLink(linkFile.readAsStringSync())!;
    expect(link.port, s.port);
    expect(link.secret, s.secret);

    final other = jsonEncode({'format': 2, 'port': 1234, 'pid': 1, 'secret': aiLinkBase64(List.filled(32, 9))});
    linkFile.writeAsStringSync(other);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(linkFile.readAsStringSync(), other);
    // After dispose it does not come back.
    await s.dispose();
    linkFile.deleteSync();
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(linkFile.existsSync(), isFalse);
  });

  test('startAiLink returns null instead of throwing when it cannot start', () async {
    final dir = await Directory('${root.path}/pages').create();
    final nb = Notebook(PageStore(dir), buildModules(), saveDelay: Duration.zero);
    addTearDown(nb.dispose);
    // The data "folder" is a file, so ai-link.json can't be written.
    final blocker = File('${root.path}/blocker')..writeAsStringSync('x');
    final server = await startAiLink(nb, Directory(blocker.path));
    expect(server, isNull);
  });
}

extension on AiLinkResponse {
  AiLinkCode? get code => this is AiLinkError ? (this as AiLinkError).code : null;
  String? get message => this is AiLinkError ? (this as AiLinkError).message : null;
}

// A client connection: the lines the server wrote, and when it closed.
class _Conn {
  _Conn(this.socket, List<int> written) {
    socket.listen(
      (chunk) {
        written.addAll(chunk);
        _buf.addAll(chunk);
        while (true) {
          final i = _buf.indexOf(10);
          if (i < 0) break;
          out.add(utf8.decode(_buf.sublist(0, i)));
          _buf.removeRange(0, i + 1);
        }
      },
      onDone: () => _closed.complete(),
      onError: (Object e) {
        if (_closed.isCompleted) return;
        _closed.complete();
      },
      cancelOnError: false,
    );
  }

  final Socket socket;
  final List<String> out = [];
  final List<int> _buf = [];
  final Completer<void> _closed = Completer<void>();

  Future<void> get closed => _closed.future;

  // Ends at once when the server closed the connection: no line comes after that.
  Future<void> waitForLines(int n) async {
    final end = DateTime.now().add(const Duration(seconds: 5) * realIoScale);
    while (out.length < n) {
      if (_closed.isCompleted || DateTime.now().isAfter(end)) throw TimeoutException('no line $n');
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }
}

/// A squatter's connection handler: replays [collected] to anyone who connects
/// (after [gate], when given) and records what the client sends in [received].
void serveSquatter(ServerSocket squat, List<String> collected, List<String> received, {Future<void>? gate}) {
  squat.listen((c) async {
    // A client that already aborted makes the write fail; the squatter ignores that.
    unawaited(c.done.catchError((Object _) {}));
    if (gate != null) await gate;
    // Replays every line it collected, as soon as anyone connects.
    try {
      for (final l in collected) {
        c.write('$l\n');
      }
      await c.flush();
    } on SocketException {
      // Still reads what the client sent before it went.
    }
    c.cast<List<int>>().transform(utf8.decoder).transform(const LineSplitter()).listen(
      received.add,
      onError: (Object _) {},
    );
  });
}
