// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dart_mcp/server.dart';
import 'package:dart_mcp/stdio.dart';
import 'package:noted_mcp/noted_mcp.dart' show RemoteOutput, RemoteTools, ToolOutput;

import 'authority.dart';
import 'change_requests.dart';
import 'cut.dart';
import 'derivations.dart';
import 'store.dart';
import 'web.dart';

/// Runs a tool for a connection, as it was when its request was authenticated
/// ([RemoteTools.call]).
typedef RunTool = Future<RemoteOutput> Function(String connectionId, String tool, Map<String, Object?> arguments, {required String revision});

/// `/mcp`: MCP's Streamable HTTP, one message in a `POST` and one JSON answer.
/// It keeps no session, so a restart loses nothing.
///
/// The messages are answered by `dart_mcp` over a channel in memory, made for the
/// one request. Only what is listed here reaches it, and no text of it or of a
/// request comes back in an error.
final class McpEndpoint {
  McpEndpoint(this._authority, this._grants, this._derivations, this._run, this._logRefused, {required this._canFile, this._requests});

  // Null without `--change-requests`.
  final ChangeRequests? _requests;

  bool _offers(String connectionId) => _requests?.offers(connectionId) ?? false;

  final Authority _authority;
  final ConnectionGrants _grants;
  final Derivations _derivations;
  final RunTool _run;

  /// Logs a call that is refused before the tools get it.
  final void Function(String connectionId, Object? tool, String outcome) _logRefused;

  /// Whether what this server says of filing is that it can.
  final bool Function() _canFile;

  // The sockets of the tool calls that run.
  final Set<Socket> _open = {};

  static const String latest = '2025-11-25';
  static const Set<String> versions = {'2025-03-26', '2025-06-18', latest};

  /// The outcomes of a filing or a change request: given out even when the grants changed since, so
  /// what was sent is never told as something else.
  static const Set<String> _outcomes = {'filed', 'already_filed', 'not_filed', 'unknown', 'queued', 'already_queued', 'not_queued'};

  void close() {
    for (final s in [..._open]) {
      s.destroy();
    }
  }

  Reply get _unauthorized => Reply.error(
    401,
    'invalid_token',
    headers: {'www-authenticate': 'Bearer resource_metadata="${_authority.origin}/.well-known/oauth-protected-resource/mcp"'},
  );

  Future<Reply?> handle(WebRequest r) async {
    final bearer = RegExp(r'^[Bb]earer ([A-Za-z0-9_-]+)$').firstMatch(r.header('authorization') ?? '');
    final caller = bearer == null ? null : _authority.callerOf(bearer[1]!);
    if (caller == null) return _unauthorized;
    // In one step with the check above: what the whole call stands on.
    final revision = _grants.revisionOf(caller.connectionId)!;
    // No stream is offered, and there is no session to end.
    if (r.method != 'POST') return Reply.error(405, 'method_not_allowed', headers: const {'allow': 'POST'});
    // Read before anything of it is refused: a tool call has its line in the log
    // then too.
    final message = await r.json();
    bool isCall(Object? m) => m is Map<String, Object?> && m['method'] == 'tools/call';
    final call = isCall(message) || message is List<Object?> && message.any(isCall);
    Reply refused(Reply reply, String outcome) {
      if (call) _logRefused(caller.connectionId, null, outcome);
      return reply;
    }

    if (!_takesJson(r.header('accept'))) return refused(Reply.error(406, 'not_acceptable'), 'not_acceptable');
    final version = r.header('mcp-protocol-version') ?? '2025-03-26';
    if (!versions.contains(version)) {
      return refused(Reply.error(400, 'unsupported_protocol_version'), 'unsupported_protocol_version');
    }
    if (message is! Map<String, Object?> || message['jsonrpc'] != '2.0') return refused(_invalid, 'invalid_request');
    final id = message['id'], method = message['method'];
    if (method == null) {
      return message.containsKey('result') || message.containsKey('error') ? Reply(202) : _invalid;
    }
    if (method is! String) return _invalid;
    // Nothing waits for an answer, so a tool isn't run either.
    if (!message.containsKey('id')) return refused(Reply(202), 'invalid_request');
    if (id is! String && id is! int) return refused(_invalid, 'invalid_request');
    final params = message['params'] ?? const <String, Object?>{};
    if (params is! Map<String, Object?>) return refused(_error(id, -32602, 'Invalid params'), 'invalid_arguments');
    switch (method) {
      case 'initialize':
        final asked = params['protocolVersion'];
        if (asked is! String) return _error(id, -32602, 'Invalid params');
        return Reply.json(await _dispatch(id, method, const {}, versions.contains(asked) ? asked : latest, caller.connectionId));
      case 'ping' || 'tools/list':
        return Reply.json(await _dispatch(id, method, const {}, version, caller.connectionId));
      case 'tools/call':
        final tool = params['name'], arguments = params['arguments'] ?? const <String, Object?>{};
        final known = RemoteTools.tools.any((t) => t.name == tool) || _offers(caller.connectionId) && ChangeRequests.names.contains(tool);
        if (arguments is! Map<String, Object?> || !known) {
          _logRefused(caller.connectionId, tool, known ? 'invalid_arguments' : 'no_such_tool');
          return _error(id, -32602, 'Unknown tool or invalid arguments');
        }
        await _call(r, id, caller, revision, tool! as String, arguments, version);
        return null;
      default:
        return _error(id, -32601, 'Method not found');
    }
  }

  static bool _takesJson(String? accept) =>
      accept == null ||
      accept.split(',').any((a) => const {'application/json', 'application/*', '*/*'}.contains(a.split(';').first.trim().toLowerCase()));

  static final Reply _invalid = Reply.json({
    'jsonrpc': '2.0',
    'id': null,
    'error': {'code': -32600, 'message': 'Invalid request'},
  }, status: 400);

  static Reply _error(Object? id, int code, String message) => Reply.json(_problem(id, code, message));

  static Map<String, Object?> _problem(Object? id, int code, String message) => {
    'jsonrpc': '2.0',
    'id': id,
    'error': {'code': code, 'message': message},
  };

  // Runs a tool on the request's own socket, taken from the HTTP server to
  // see its client go.
  Future<void> _call(
    WebRequest r,
    Object? id,
    Caller caller,
    String revision,
    String tool,
    Map<String, Object?> arguments,
    String version,
  ) async {
    final key = arguments['project_key'];
    final release = key is String && key.isNotEmpty ? _derivations.want(caller.connectionId, key) : () {};
    final Socket socket;
    try {
      socket = await r.raw.response.detachSocket(writeHeaders: false);
    } on Object {
      release();
      rethrow;
    }
    _open.add(socket);
    socket.listen((_) {}, onDone: release, onError: (_) => release(), cancelOnError: true);
    unawaited(socket.done.then<void>((_) {}, onError: (_) {}));
    try {
      String? status;
      final json = await _dispatch(id, 'tools/call', {'name': tool, 'arguments': arguments}, version, caller.connectionId, (name, args) async {
        final out = ChangeRequests.names.contains(name)
            ? await _requests!.call(caller.connectionId, name, args, revision: revision)
            : await _run(caller.connectionId, name, args, revision: revision);
        status = (jsonDecode(out.text) as Map<String, Object?>)['status']! as String;
        return (text: cutAnswer(name, out), isError: out.isError);
      });
      final changed = Reply.json(
        _result(id, {
          'content': [
            {
              'type': 'text',
              'text': jsonEncode({'status': 'try_again'}),
            },
          ],
          'isError': true,
        }),
      );
      final answer = Reply.json(json);
      // One uninterrupted step: what the owner has taken back meanwhile isn't
      // given out.
      final Reply reply;
      if (_outcomes.contains(status) && (status != 'not_filed' && status != 'not_queued' || _authority.stands(caller))) {
        reply = answer;
      } else if (!_authority.stands(caller)) {
        reply = _unauthorized;
      } else {
        // That the storage gives nothing holds nothing of it, and a refusal the call
        // itself met has changed the revision.
        reply = status == 'storage_unavailable' || _grants.revisionOf(caller.connectionId) == revision ? answer : changed;
      }
      socket.add(httpBytes(reply));
    } on Object {
      // The store can't be read: nothing is given out.
      socket.add(httpBytes(Reply.error(503, 'unavailable')));
    } finally {
      release();
      try {
        await socket.flush();
        await socket.close();
      } on Object {
        // The client has gone.
      }
      socket.destroy();
      _open.remove(socket);
    }
  }

  static Map<String, Object?> _result(Object? id, Object? result) => {'jsonrpc': '2.0', 'id': id, 'result': result};

  // Has a server made for this request answer it.
  Future<Map<String, Object?>> _dispatch(
    Object? id,
    String method,
    Map<String, Object?> params,
    String version,
    String connectionId, [
    Future<ToolOutput> Function(String tool, Map<String, Object?> arguments)? run,
  ]) async {
    final input = StreamController<List<int>>(), output = StreamController<List<int>>();
    final server = _Server(stdioChannel(input: input.stream, output: output.sink), run, canFile: _canFile(), requests: _offers(connectionId));
    final answers = StreamIterator(output.stream.transform(utf8.decoder).transform(const LineSplitter()));
    Future<Object?> ask(String method, Map<String, Object?> params) async {
      input.add(utf8.encode('${jsonEncode({'jsonrpc': '2.0', 'id': 1, 'method': method, 'params': params})}\n'));
      while (await answers.moveNext()) {
        final a = jsonDecode(answers.current) as Map<String, Object?>;
        if (a['id'] == 1) return a['result'];
      }
      return null;
    }

    try {
      final first = await ask('initialize', {
        'protocolVersion': version,
        'capabilities': const <String, Object?>{},
        'clientInfo': const {'name': 'client', 'version': '0'},
      });
      Object? result = first;
      if (method == 'initialize') {
        // The library also offers changes of the list, which this transport can't tell.
        result = {
          ...first! as Map<String, Object?>,
          'capabilities': {'tools': const <String, Object?>{}},
        };
      } else {
        input.add(utf8.encode('${jsonEncode({'jsonrpc': '2.0', 'method': 'notifications/initialized'})}\n'));
        result = await ask(method, params);
      }
      return result == null ? _problem(id, -32603, 'Internal error') : _result(id, result);
    } finally {
      await server.shutdown();
      await answers.cancel();
      await input.close();
    }
  }
}

base class _Server extends MCPServer with ToolsSupport {
  _Server(super.channel, this._run, {required bool canFile, required bool requests})
    : _tools = [...RemoteTools.toolsFor(canFile: canFile), if (requests) ...ChangeRequests.tools],
      super.fromStreamChannel(
        implementation: Implementation(name: 'noted', version: '1.0.0'),
        instructions: '${RemoteTools.instructionsFor(canFile: canFile)}${requests ? ' ${ChangeRequests.instructions}' : ''}',
      );

  final List<Tool> _tools;
  final Future<ToolOutput> Function(String tool, Map<String, Object?> arguments)? _run;

  @override
  FutureOr<InitializeResult> initialize(InitializeRequest request) {
    for (final tool in _tools) {
      registerTool(tool, (r) async {
        final out = await _run!(tool.name, r.arguments ?? const {});
        return CallToolResult(
          content: [TextContent(text: out.text)],
          isError: out.isError,
        );
      }, validateArguments: false);
    }
    return super.initialize(request);
  }
}
