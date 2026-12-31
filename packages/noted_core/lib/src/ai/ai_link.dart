// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// The local link between the MCP server and the running Noted app, protocol
/// `ai-link/3` (run 2026-12-04-02, replacing `ai-link/2`).
///
/// The server never writes a file and never decides who may read what. For a
/// write, and for every request that carries a code, it asks the app, which
/// decides (invariant 4).
///
/// - The app listens on 127.0.0.1 only, on a free port, and writes
///   [aiLinkFileName] in its data folder (next to settings.json):
///   `{"format":2,"port":N,"pid":P,"secret":S}`, where S is 32 random bytes in
///   base64url without padding, new at every launch. It deletes the file on a
///   clean exit. [readAiLink] reads the port and the secret from it;
///   [readAiLinkPort] reads only the port, from any format.
/// - The app proves itself before the client sends anything. The app's only
///   unasked line is the version, `{"noted":"ai-link/3"}` ([aiLinkGreeting]).
///   The client answers with a fresh random challenge,
///   `{"noted":"ai-link/3","op":"hello","challenge":C}` ([aiLinkHello]), and
///   the app returns `{"noted":"ai-link/3","proof":H,"features":[...]}` ([aiLinkProofLine]), an
///   HMAC-SHA256 keyed by S over the challenge and the port. `features` names
///   what this app takes beyond the base protocol ([aiLinkFeatures]); it is
///   absent from an older app, and a client sends a request key that needs a
///   feature only to an app that lists it ([readAiLinkFeatures]). The client
///   recomputes it from the file and compares in constant time
///   ([aiLinkProofMatches]). Only then does it send its request. A wrong or
///   missing proof means the client sends nothing more and reports
///   `not_running`: something else is listening on that port, and the code
///   must not be handed to it. No line on the wire contains S.
/// - A peer that greets another `ai-link/N` is a Noted of another version: the
///   client sends it nothing.
/// - One request per TCP connection: one UTF-8 JSON object on a single line
///   ending in `\n`, at most [aiLinkMaxRequestBytes]; the app answers with one
///   response line, then the connection closes.
/// - Every request has `"noted":"ai-link/3"`, `"op"`, `"code"` (the whole
///   code, `noted_<id>_<key>`), `"session"` (the server process's random id)
///   and optionally `"app"` (the MCP client's name). Ops ([AiLinkRequest]):
///   - `write_box`: `box`, `mode` (`append`|`replace_ai`|`replace`; the box's
///     Writer permission decides which are allowed, else `not_permitted`),
///     `content` (markdown), and optionally `expect_revision` (a content
///     revision from a read, [boxContentRevision]; every mode uses it,
///     an append only when the app lists `revision2`), and for an `append` `entry_id` (1 to 64 letters,
///     digits, `-` and `_`: a retry with the same id lands once, run
///     2026-12-13-02). Answer: `{"ok":true,"box":BOX_ID}`, with
///     `"revision"` (of the content this write made) when the box has one; the
///     answer gives no page id or title (an AI sees boxes by id only). A write
///     whose `expect_revision` isn't the revision of the box it would replace
///     is `stale` and changes nothing. An entry that had landed before is
///     answered with `"duplicate":true` and the revision it landed at, and
///     nothing is written.
///   - `access`: `action` (`read_box`|`read_page`|`list_pages`|`search`) and
///     optionally `target`. The app checks the code, its expiry and its
///     approval (once per code, 0108 as amended), logs the action, and answers with a grant: either
///     `{"ok":true,"grant":{"kind":"box","box":ID,"page":ID}}` or
///     `{"ok":true,"grant":{"kind":"pages","pages":[PAGE_ID,...]}}`. The
///     server then reads the saved files itself; content is never taken from
///     the live screen.
///   - `describe_code`: answer `{"ok":true,"kind":"box"|"page"|"binder",
///     "id":ID,"role":ROLE,"expires":ISO|null}`. An Organize code that is
///     approved is its binder, with the role `organize`.
///   - `merge_requests` (run 2026-11-01-04): the sync-conflict merges the
///     user asked the page AI for that this code reaches. A page or binder
///     code only; a Reader is enough. Answer `{"ok":true,"merges":[{"id":ID,
///     "page":PAGE_ID,"box":BOX_ID,"type":TYPE,"mine":VERSION,"theirs":
///     VERSION}]}` ([AiLinkMergeItem]); a VERSION is only a label,
///     `{"device":NAME|null,"at":MS}`. It is a grant, like `access`: the app
///     gives no content. The server reads the saved page file's conflict
///     record itself and renders both versions with its own checks
///     (invariant 4).
///   - `propose_merge`: `request` (an id from `merge_requests`), `content`
///     (the merged markdown). Answer `{"ok":true,"proposed":ID}`. It only
///     proposes: the user decides in Noted, and nothing changes until they
///     accept. A request that is gone (expired, withdrawn, already answered)
///     is `no_request`.
/// - Errors: `{"ok":false,"code":"<code>","message":"<text for the AI>"}`
///   ([AiLinkResponse], [AiLinkCode]).
///
/// What the app's listener must do:
/// - bind 127.0.0.1 only;
/// - send nothing but the greeting until a well-formed hello (at most 4 KiB,
///   the connection's first line) has arrived, answer it with the proof, and
///   take a request only after that; drop the connection, with no answer, if
///   anything else comes first or arrives before the proof is written;
/// - enforce [aiLinkMaxRequestBytes] while reading, not after;
/// - drop a connection whose first byte isn't `{`, and one whose line
///   [AiLinkRequest.parse] returns null for (not this protocol, such as an
///   HTTP request): close at once, with no answer;
/// - answer `bad_request` to an [AiLinkMalformed] request;
/// - time out a read after [aiLinkReadTimeout] (5 s), except while it waits
///   for the user to approve a session ([aiLinkApprovalTimeout]);
/// - hold at most [aiLinkMaxConnections] (8) connections at once;
/// - check the code before it looks up anything it points at;
/// - after an approval prompt returns (a session, or a write), check the code
///   again before it acts: it may have been revoked or expired meanwhile;
/// - make the secret random per launch (the pure helpers here don't make one).
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show Hmac, sha256;

import 'ai_code.dart' show AiCode;
import 'ai_entry_log.dart' show isAiEntryId;

/// The name of the file in the app's data folder that holds the port.
const String aiLinkFileName = 'ai-link.json';

/// The most bytes a request line may have, including the newline.
const int aiLinkMaxRequestBytes = 1 << 20;

/// How long the app waits for a request before it drops the connection.
const Duration aiLinkReadTimeout = Duration(seconds: 5);

/// How long a request may wait for the user to allow a session or a write
/// before the app answers `not_approved`.
const Duration aiLinkApprovalTimeout = Duration(seconds: 45);

/// The most connections the app serves at the same time.
const int aiLinkMaxConnections = 8;

/// The longest `session` and `app` a request may carry (they are shown to the
/// user and stored); longer ones parse as [AiLinkMalformed].
const int aiLinkMaxSessionLength = 128;
const int aiLinkMaxAppLength = 200;

/// The value of `"noted"` in a request and in the greeting.
const String aiLinkProtocol = 'ai-link/3';

/// The number of bytes in the link secret and in a proof.
const int aiLinkSecretBytes = 32;

/// The length of a challenge in base64url (32 bytes, no padding).
const int aiLinkChallengeLength = 43;

/// The most bytes the hello line may have (including the newline).
const int aiLinkMaxHelloBytes = 4096;

/// [bytes] in base64url without padding.
String aiLinkBase64(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

// The bytes in unpadded base64url text, or null if it isn't that.
Uint8List? _decodeBase64Url(String text) {
  try {
    return Uint8List.fromList(base64Url.decode(base64Url.normalize(text)));
  } on FormatException {
    return null;
  }
}

/// The port and secret in the text of [aiLinkFileName] (format 2), or null if
/// it is unreadable, of another format, or has no secret of exactly 32 bytes.
({int port, Uint8List secret})? readAiLink(String fileText) {
  try {
    final json = jsonDecode(fileText);
    if (json is! Map || json['format'] != 2) return null;
    final port = json['port'];
    final secret = json['secret'];
    if (port is! int || port <= 0 || port >= 65536) return null;
    if (secret is! String || secret.isEmpty) return null;
    final bytes = _decodeBase64Url(secret);
    if (bytes == null || bytes.length != aiLinkSecretBytes) return null;
    return (port: port, secret: bytes);
  } on FormatException {
    return null;
  }
}

/// The port in the text of [aiLinkFileName] of any format that is an integer
/// of 1 or more (the second guard asks only where to knock), or null.
int? readAiLinkPort(String fileText) {
  try {
    final json = jsonDecode(fileText);
    if (json is! Map) return null;
    final format = json['format'];
    if (format is! int || format < 1) return null;
    final port = json['port'];
    if (port is! int || port <= 0 || port >= 65536) return null;
    return port;
  } on FormatException {
    return null;
  }
}

/// The greeting line (without the newline) the app sends first, unasked. It
/// names the version and nothing else.
String aiLinkGreeting() => jsonEncode({'noted': aiLinkProtocol});

/// The `noted` value of a greeting line when it is well formed (`ai-link/`
/// and a number), whichever version it names, or null.
String? readAiLinkGreetingVersion(String line) {
  try {
    final json = jsonDecode(line.trim());
    if (json is! Map) return null;
    final noted = json['noted'];
    return noted is String && RegExp(r'^ai-link/[0-9]+$').hasMatch(noted) ? noted : null;
  } on FormatException {
    return null;
  }
}

/// The hello line (without the newline) a client sends after the greeting:
/// [challenge] is 32 fresh random bytes in base64url.
String aiLinkHello(String challenge) => jsonEncode({'noted': aiLinkProtocol, 'op': 'hello', 'challenge': challenge});

/// The challenge in a hello line, or null if it is not a well-formed hello
/// (the challenge must be exactly [aiLinkChallengeLength] base64url
/// characters).
String? readAiLinkHello(String line) {
  try {
    final json = jsonDecode(line.trim());
    if (json is! Map || json['noted'] != aiLinkProtocol || json['op'] != 'hello') return null;
    final c = json['challenge'];
    if (c is! String || !RegExp('^[A-Za-z0-9_-]{$aiLinkChallengeLength}\$').hasMatch(c)) return null;
    return c;
  } on FormatException {
    return null;
  }
}

/// The 32 bytes of the proof for [challenge] on [port], keyed by [secret].
List<int> aiLinkProofBytes(List<int> secret, String challenge, int port) {
  final message = utf8.encode('noted ai-link/3 proof\n$challenge\n$port');
  return Hmac(sha256, secret).convert(message).bytes;
}

/// The proof line's value: [aiLinkProofBytes] in base64url without padding.
String aiLinkProof(List<int> secret, String challenge, int port) =>
    aiLinkBase64(aiLinkProofBytes(secret, challenge, port));

/// The feature that says the app compares `expect_revision` and answers with
/// `revision` (task 7).
const String aiLinkFeatureRevision = 'revision1';

/// The feature that says the app writes an append with an `entry_id` once (run
/// 2026-12-13-02).
const String aiLinkFeatureEntry = 'entry1';

/// The feature that says the app saves a code under an alias and answers a
/// `request_writer_code` with the alias, never the code (0272).
const String aiLinkFeatureAlias = 'alias1';

/// The feature that says the app compares `grants` with the grants file right
/// before it changes anything ([AiLinkRequest.grants]).
const String aiLinkFeatureGrants = 'grants1';

/// The feature that says the app compares the `expect_revision` of a steward's
/// `edit_box` (an older app would replace without looking at it).
const String aiLinkFeatureCorrect = 'correct1';

/// The feature that says the app also compares `expect_revision` on an append
/// (0264, run 2026-12-16-01): an older app ignores it there, so the server
/// sends it on an append only to an app that lists this.
const String aiLinkFeatureRevisionAppend = 'revision2';

/// What this build of the app takes beyond the base protocol.
const List<String> aiLinkFeatures = [
  aiLinkFeatureRevision,
  aiLinkFeatureEntry,
  aiLinkFeatureAlias,
  aiLinkFeatureGrants,
  aiLinkFeatureCorrect,
  aiLinkFeatureRevisionAppend,
];

/// The proof line (without the newline) the app answers a hello with.
/// [features] is [aiLinkFeatures] for the app; an empty list is left out.
String aiLinkProofLine(List<int> secret, String challenge, int port, {List<String> features = const []}) => jsonEncode({
  'noted': aiLinkProtocol,
  'proof': aiLinkProof(secret, challenge, port),
  if (features.isNotEmpty) 'features': features,
});

/// The `features` in a proof line: the strings of the list, or none when the
/// key is absent or not a list of text (an older app).
Set<String> readAiLinkFeatures(String line) {
  try {
    final json = jsonDecode(line.trim());
    if (json is! Map) return const {};
    final f = json['features'];
    return f is List ? {for (final e in f) if (e is String) e} : const {};
  } on FormatException {
    return const {};
  }
}

/// The proof bytes in a proof line, or null if it is malformed or not 32
/// bytes.
Uint8List? readAiLinkProof(String line) {
  try {
    final json = jsonDecode(line.trim());
    if (json is! Map || json['noted'] != aiLinkProtocol) return null;
    final proof = json['proof'];
    if (proof is! String) return null;
    final bytes = _decodeBase64Url(proof);
    return bytes != null && bytes.length == aiLinkSecretBytes ? bytes : null;
  } on FormatException {
    return null;
  }
}

/// Whether two proofs are equal, in time that doesn't depend on where they
/// differ (a length difference is false at once).
bool aiLinkProofMatches(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

/// How a write changes the box, as `write_box`'s `mode` says it: `append`,
/// `replace_ai` (replace the box's AI-written text, keep the user's) or
/// `replace` (the whole box; empty content empties it). It mirrors
/// `AiWriteMode` ([replaceAi] is `AiWriteMode.replaceAiText`).
enum AiLinkMode {
  append('append'),
  replaceAi('replace_ai'),
  replace('replace');

  const AiLinkMode(this.wire);

  /// The value on the wire.
  final String wire;

  static AiLinkMode? fromWire(Object? wire) {
    for (final m in values) {
      if (m.wire == wire) return m;
    }
    return null;
  }
}

/// What an `access` request asks to do.
enum AiLinkAction {
  readBox('read_box'),
  readPage('read_page'),
  listPages('list_pages'),
  search('search');

  const AiLinkAction(this.wire);

  final String wire;

  static AiLinkAction? fromWire(Object? wire) {
    for (final a in values) {
      if (a.wire == wire) return a;
    }
    return null;
  }
}

/// A request from the MCP server to the app.
sealed class AiLinkRequest {
  const AiLinkRequest({required this.code, required this.session, this.app, this.grants, this.grantsFolder});

  /// The whole code, `noted_<id>_<key>`.
  final String code;

  /// The server process's random session id.
  final String session;

  /// The MCP client's name, if it said.
  final String? app;

  /// For a change that rests on the grants of this computer: the revision of
  /// the set it was allowed by. The app refuses it once the file holds another.
  /// Null for every other request, and not sent to an app that lacks
  /// [aiLinkFeatureGrants].
  final String? grants;

  /// Beside [grants], when one of them gave the request its code: the identity
  /// of the folder the user chose. The app changes nothing in another folder.
  final String? grantsFolder;

  /// The `op` on the wire.
  String get op;

  Map<String, Object?> _fields();

  /// The request as one line, without the newline.
  String encode() => jsonEncode({
    'noted': aiLinkProtocol,
    'op': op,
    'code': code,
    'session': session,
    if (app != null) 'app': app,
    if (grants != null) 'grants': grants,
    if (grantsFolder != null) 'grantsFolder': grantsFolder,
    ..._fields(),
  });

  /// Reads a request line.
  ///
  /// Returns null for anything that isn't a JSON object with
  /// `"noted":"ai-link/3"`: HTTP, other protocols, garbage. The listener
  /// drops such a connection without answering. A line that is this protocol
  /// but has an unknown `op` or a missing or mistyped field comes back as an
  /// [AiLinkMalformed], which the listener answers with `bad_request`.
  static AiLinkRequest? parse(String line) {
    final Object? json;
    try {
      json = jsonDecode(line.trim());
    } on FormatException {
      return null;
    }
    if (json is! Map || json['noted'] != aiLinkProtocol) return null;
    final code = json['code'];
    final session = json['session'];
    final appValue = json['app'];
    if (code is! String || session is! String || session.isEmpty) {
      return const AiLinkMalformed('The request needs a code and a session.');
    }
    if (session.length > aiLinkMaxSessionLength) {
      return const AiLinkMalformed('The session is too long.');
    }
    if (json.containsKey('app') && appValue is! String) {
      return const AiLinkMalformed('The app name must be text.');
    }
    if (appValue is String && appValue.length > aiLinkMaxAppLength) {
      return const AiLinkMalformed('The app name is too long.');
    }
    final app = appValue as String?;
    final grants = json['grants'];
    if (grants != null && (grants is! String || grants.isEmpty || grants.length > 64)) {
      return const AiLinkMalformed('grants must be text of at most 64 characters.');
    }
    final folder = json['grantsFolder'];
    if (folder != null && (grants == null || folder is! String || folder.isEmpty || folder.length > 64)) {
      return const AiLinkMalformed('grantsFolder must be text of at most 64 characters, beside grants.');
    }
    switch (json['op']) {
      case 'write_box':
        final box = json['box'];
        final content = json['content'];
        final mode = AiLinkMode.fromWire(json['mode']);
        if (box is! String || content is! String || mode == null) {
          return const AiLinkMalformed('write_box needs box, mode (append, replace_ai or replace) and content.');
        }
        final expect = json['expect_revision'];
        if (json.containsKey('expect_revision') && expect != null && (expect is! String || expect.length > 64)) {
          return const AiLinkMalformed('expect_revision must be text of at most 64 characters.');
        }
        final entry = json['entry_id'];
        if (entry != null) {
          if (entry is! String || !isAiEntryId(entry)) return const AiLinkMalformed(aiEntryIdText);
          if (mode != AiLinkMode.append) return const AiLinkMalformed(aiEntryAppendOnlyText);
        }
        return AiLinkWriteBox(
          code: code,
          session: session,
          app: app,
          grants: grants as String?,
          grantsFolder: folder as String?,
          box: box,
          mode: mode,
          content: content,
          expectRevision: expect as String?,
          entryId: entry as String?,
        );
      case 'access':
        final action = AiLinkAction.fromWire(json['action']);
        final target = json['target'];
        if (action == null || (json.containsKey('target') && target != null && target is! String)) {
          return const AiLinkMalformed('access needs an action: read_box, read_page, list_pages or search.');
        }
        if ((action == AiLinkAction.readBox || action == AiLinkAction.readPage) &&
            (target is! String || target.isEmpty)) {
          return const AiLinkMalformed('read_box and read_page need a target.');
        }
        return AiLinkAccess(
          code: code,
          session: session,
          app: app,
          action: action,
          target: target as String?,
        );
      case 'describe_code':
        return AiLinkDescribeCode(code: code, session: session, app: app);
      case 'steward':
        final stewardOp = json['stewardOp'];
        final args = json['args'];
        if (stewardOp is! String || !aiLinkStewardOps.contains(stewardOp) || (args != null && args is! Map)) {
          return const AiLinkMalformed(aiLinkStewardOpUnknownText);
        }
        return AiLinkSteward(
          code: code,
          session: session,
          app: app,
          grants: grants as String?,
          grantsFolder: folder as String?,
          stewardOp: stewardOp,
          args: args == null ? const {} : {for (final e in (args as Map).entries) '${e.key}': e.value},
        );
      case 'merge_requests':
        return AiLinkMergeRequests(code: code, session: session, app: app);
      case 'propose_merge':
        final request = json['request'];
        final content = json['content'];
        if (request is! String || request.isEmpty || content is! String) {
          return const AiLinkMalformed('propose_merge needs request and content.');
        }
        return AiLinkProposeMerge(
          code: code,
          session: session,
          app: app,
          grants: grants as String?,
          grantsFolder: folder as String?,
          request: request,
          content: content,
        );
    }
    return const AiLinkMalformed('Unknown op.');
  }
}

/// A request to write to an AI box.
final class AiLinkWriteBox extends AiLinkRequest {
  const AiLinkWriteBox({
    required super.code,
    required super.session,
    super.app,
    super.grants,
    super.grantsFolder,
    required this.box,
    required this.mode,
    required this.content,
    this.expectRevision,
    this.entryId,
  });

  final String box;
  final AiLinkMode mode;

  /// Markdown.
  final String content;

  /// The content revision the AI read ([boxContentRevision]): a write of any
  /// mode is refused as `stale` unless the box as saved has
  /// it. Not sent to an app that lacks [aiLinkFeatureRevision], and on an
  /// append not sent to an app that lacks [aiLinkFeatureRevisionAppend]; the
  /// write is then refused as `not_supported`. Without one the revision check
  /// is skipped.
  final String? expectRevision;

  /// The AI's own id for this append ([isAiEntryId]): sent again, the entry is
  /// not written twice. Only for an append, and not sent to an app that lacks
  /// [aiLinkFeatureEntry].
  final String? entryId;

  @override
  String get op => 'write_box';

  @override
  Map<String, Object?> _fields() => {
    'box': box,
    'mode': mode.wire,
    'content': content,
    if (expectRevision != null) 'expect_revision': expectRevision,
    if (entryId != null) 'entry_id': entryId,
  };
}

/// A request for permission to read: the app answers with a grant.
final class AiLinkAccess extends AiLinkRequest {
  const AiLinkAccess({
    required super.code,
    required super.session,
    super.app,
    required this.action,
    this.target,
  });

  final AiLinkAction action;

  /// The box id for `read_box`, the page id for `read_page`; unused (or the
  /// query, for the activity log) for the other actions.
  final String? target;

  @override
  String get op => 'access';

  @override
  Map<String, Object?> _fields() => {'action': action.wire, if (target != null) 'target': target};
}

/// A request for what a code points at and may do.
final class AiLinkDescribeCode extends AiLinkRequest {
  const AiLinkDescribeCode({required super.code, required super.session, super.app});

  @override
  String get op => 'describe_code';

  @override
  Map<String, Object?> _fields() => const {};
}

/// A request for the merges the page AI was asked to do that the code
/// reaches.
final class AiLinkMergeRequests extends AiLinkRequest {
  const AiLinkMergeRequests({required super.code, required super.session, super.app});

  @override
  String get op => 'merge_requests';

  @override
  Map<String, Object?> _fields() => const {};
}

/// The merged text for one merge request. It is only a proposal.
final class AiLinkProposeMerge extends AiLinkRequest {
  const AiLinkProposeMerge({
    required super.code,
    required super.session,
    super.app,
    super.grants,
    super.grantsFolder,
    required this.request,
    required this.content,
  });

  /// The id of the request, from `merge_requests`.
  final String request;

  /// The merged box content, as markdown.
  final String content;

  @override
  String get op => 'propose_merge';

  @override
  Map<String, Object?> _fields() => {'request': request, 'content': content};
}

/// The steward tools that go to the running app (0239).
const List<String> aiLinkStewardOps = [
  'steward_info',
  'list_binder',
  'read_inbox',
  'add_inbox_entry',
  'update_inbox_entry',
  'request_delete',
  'create_page',
  'rename_page',
  'move_page',
  'create_box',
  'edit_box',
  'move_box',
  // A flow box's create and edit with ops: their own ops, so an app that
  // doesn't know flow writes refuses them instead of making a note box.
  'create_flow_box',
  'edit_flow_box',
  // An AI box's create is its own op for the same reason. Writer codes for AI
  // boxes are asked for with request_writer_code, which only the running app
  // can answer: the user allows it in Noted, and the app issues the codes.
  'create_ai_box',
  'request_writer_code',
  // A box label (task 6): its own op, sent after a create or alone, so an app
  // that doesn't know labels refuses it and the server says so ("Update Noted
  // to set labels.") instead of dropping the label.
  'set_box_label',
  // Rollover (task 8): copy a box's entries to a sealed archive copy, verify,
  // then clear them from the live box. An app that doesn't know it answers
  // "unknown op", which the server reports as "Update Noted."
  'rollover_box',
  // Switches a page to managed layout and brings the steward's boxes in. An
  // app that doesn't know it answers "unknown op", which the server reports
  // as "Update Noted." (no link version change).
  'set_page_layout',
];

/// What the app answers (`bad_request`) to a steward op it doesn't know: an
/// app older than the server. The only `bad_request` the server reads as
/// "Noted is older".
const String aiLinkStewardOpUnknownText = 'steward needs a known stewardOp and args as an object.';

/// A steward tool, sent with an Organize code (0239): `stewardOp` is one of
/// [aiLinkStewardOps] and `args` its arguments as the AI gave them. The app
/// grants a read (the server renders the saved files) and answers a write with
/// what it changed ([AiLinkStewardDone]). An older app answers `bad_request`.
final class AiLinkSteward extends AiLinkRequest {
  const AiLinkSteward({
    required super.code,
    required super.session,
    super.app,
    super.grants,
    super.grantsFolder,
    required this.stewardOp,
    this.args = const {},
  });

  final String stewardOp;
  final Map<String, Object?> args;

  @override
  String get op => 'steward';

  @override
  Map<String, Object?> _fields() => {'stewardOp': stewardOp, 'args': args};
}

/// A line in this protocol that the app can't act on. It is not sent, only
/// returned by [AiLinkRequest.parse]; answer it with `bad_request`.
final class AiLinkMalformed extends AiLinkRequest {
  const AiLinkMalformed(this.message) : super(code: '', session: '');

  /// What was wrong, for the answer.
  final String message;

  @override
  String get op => '';

  @override
  Map<String, Object?> _fields() => const {};
}

/// Why a request failed.
enum AiLinkCode {
  badRequest('bad_request', 'The request was not understood.'),

  /// Unknown, revoked or malformed.
  badCode('bad_code', 'The code is not valid. It may have been revoked.'),

  /// Past its expiry.
  expired('expired', 'The code has expired.'),

  /// The user did not allow it: denied.
  notApproved('not_approved', 'The user did not allow this.'),

  /// A question was shown and nobody answered in time; the AI may ask again.
  timeout('timeout', 'No answer in time. You can ask again.'),

  /// A Reader tried to write, or a code was used for what it doesn't cover
  /// (a box code for pages).
  wrongRole('wrong_role', 'This code does not allow that.'),

  /// No such box, or its page is not one the code reaches: the same answer
  /// either way.
  noBox('no_box', 'No such box.'),

  /// The box is conflicted (0020).
  conflict('conflict', 'The box has a sync conflict and cannot be written to.'),

  /// The page can't be edited: a locked binder or a read-only page.
  locked('locked', 'The page cannot be edited right now.'),
  notWritable('not_writable', 'This box does not take writes from an AI.'),

  /// A merge request that is gone: expired, withdrawn or already answered, or
  /// not one this code reaches (the same answer either way).
  noRequest('no_request', 'No such merge request. It may have expired or been withdrawn.'),

  /// The mode is outside the box's Writer permission (append, edit or full).
  notPermitted(
    'not_permitted',
    "This box's Writer permission doesn't allow that. Ask the user to change it in the box.",
  ),
  saveFailed('save_failed', 'The app could not save the change.'),

  /// A write's `expect_revision` isn't the box's current content revision: it
  /// changed since the AI read it. Nothing was changed (task 7).
  stale('stale', 'The box changed since you read it. Read it again, then write.'),

  /// Used by the client only: the app is older than the server and would
  /// ignore `expect_revision` (on an append: an app without `revision2`), so
  /// the write was not sent.
  notSupported(
    'not_supported',
    'Noted is older than this server, so it cannot check expect_revision. Update Noted, or write without expect_revision.',
  ),

  /// The app can't take a request yet (it is still opening the notebook, or
  /// can't read its codes for a moment): nothing was changed.
  busy('busy', 'Noted is busy (it may still be starting), so nothing was changed. Try again in a moment.'),

  /// Used by the client only, when the app can't be reached.
  notRunning(
    'not_running',
    'This needs Noted running: codes are checked by the app. Open Noted and try again.',
  ),

  /// A code from a newer app that this build doesn't know (see
  /// [AiLinkError.wireCode]). Never sent by this build.
  unknown('unknown', 'The request failed.');

  const AiLinkCode(this.wire, this.defaultMessage);

  /// The name on the wire.
  final String wire;
  final String defaultMessage;

  /// The known code named [wire], or null (including for `unknown`).
  static AiLinkCode? fromWire(Object? wire) {
    for (final c in values) {
      if (c != unknown && c.wire == wire) return c;
    }
    return null;
  }
}

/// What an `access` request is granted: how the server reads saved files.
sealed class AiLinkGrant {
  const AiLinkGrant();

  Map<String, Object?> toJson();

  static AiLinkGrant? fromJson(Object? json) {
    if (json is! Map) return null;
    switch (json['kind']) {
      case 'box':
        final box = json['box'];
        final page = json['page'];
        return box is String && page is String ? AiLinkBoxGrant(box: box, page: page) : null;
      case 'pages':
        final pages = json['pages'];
        if (pages is! List || pages.any((p) => p is! String)) return null;
        return AiLinkPagesGrant(pages: List<String>.unmodifiable(pages.cast<String>()));
    }
    return null;
  }
}

/// One box, and the page it is on (for the server to find the saved file).
final class AiLinkBoxGrant extends AiLinkGrant {
  const AiLinkBoxGrant({required this.box, required this.page});

  final String box;
  final String page;

  @override
  Map<String, Object?> toJson() => {'kind': 'box', 'box': box, 'page': page};
}

/// The ids of the pages the code lets the AI read, besides the Open ones.
final class AiLinkPagesGrant extends AiLinkGrant {
  const AiLinkPagesGrant({required this.pages});

  final List<String> pages;

  @override
  Map<String, Object?> toJson() => {'kind': 'pages', 'pages': pages};
}

/// The app's answer to an [AiLinkRequest].
sealed class AiLinkResponse {
  const AiLinkResponse();

  /// The answer to a `write_box`.
  const factory AiLinkResponse.written({required String box, bool rolloverDue, String? revision, bool duplicate}) = AiLinkWritten;

  /// The answer to an `access`.
  const factory AiLinkResponse.granted(AiLinkGrant grant) = AiLinkGranted;

  /// The answer to a `describe_code`.
  const factory AiLinkResponse.described({
    required String kind,
    required String id,
    required String role,
    String? expires,
  }) = AiLinkDescribed;

  /// The answer to a `merge_requests`.
  const factory AiLinkResponse.merges(List<AiLinkMergeItem> items) = AiLinkMerges;

  /// The answer to a `propose_merge`.
  const factory AiLinkResponse.proposed({required String request}) = AiLinkProposed;

  /// A failure.
  factory AiLinkResponse.error(AiLinkCode code, [String? message]) = AiLinkError;

  bool get ok => this is! AiLinkError;

  /// The response as one line, without the newline.
  String encode();

  /// Reads a response line, or null if it is malformed.
  static AiLinkResponse? decode(String line) {
    final Object? json;
    try {
      json = jsonDecode(line.trim());
    } on FormatException {
      return null;
    }
    if (json is! Map) return null;
    if (json['ok'] == true) {
      if (json.containsKey('merges')) {
        final list = json['merges'];
        if (list is! List) return null;
        final items = <AiLinkMergeItem>[];
        for (final e in list) {
          final item = AiLinkMergeItem.fromJson(e);
          if (item == null) return null;
          items.add(item);
        }
        return AiLinkMerges(List.unmodifiable(items));
      }
      if (json.containsKey('steward')) {
        final result = json['steward'];
        return result is Map ? AiLinkStewardDone({for (final e in result.entries) '${e.key}': e.value}) : null;
      }
      if (json.containsKey('proposed')) {
        final id = json['proposed'];
        return id is String ? AiLinkProposed(request: id) : null;
      }
      if (json.containsKey('grant')) {
        final grant = AiLinkGrant.fromJson(json['grant']);
        return grant == null ? null : AiLinkGranted(grant);
      }
      if (json.containsKey('kind')) {
        final kind = json['kind'];
        final id = json['id'];
        final role = json['role'];
        final expires = json['expires'];
        if (kind is! String || id is! String || role is! String) return null;
        if (expires != null && expires is! String) return null;
        return AiLinkDescribed(kind: kind, id: id, role: role, expires: expires as String?);
      }
      final box = json['box'];
      final revision = json['revision'];
      return box is String
          ? AiLinkWritten(
              box: box,
              rolloverDue: json['rollover_due'] == true,
              revision: revision is String ? revision : null,
              duplicate: json['duplicate'] == true,
            )
          : null;
    }
    if (json['ok'] != false) return null;
    // A code from a newer app is a failure this build doesn't know: keep its
    // wire code and the app's message, which still says what happened.
    final code = AiLinkCode.fromWire(json['code']);
    final message = json['message'];
    if (code == null) {
      final wire = json['code'];
      return wire is String && message is String ? AiLinkError(AiLinkCode.unknown, message, wire) : null;
    }
    return AiLinkError(code, message is String ? message : null);
  }
}

/// A write went through.
final class AiLinkWritten extends AiLinkResponse {
  const AiLinkWritten({required this.box, this.rolloverDue = false, this.revision, this.duplicate = false});

  final String box;

  /// The box is in Size-limit rollover mode and now over its limit (task 8): the
  /// writer is told so, and the steward rolls it over. Absent on the wire when
  /// false, so an older server reads the answer as before.
  final bool rolloverDue;

  /// The revision of the content this write made ([boxContentRevision]), for a
  /// box that has one: the file's differs when a synced change was merged in.
  /// Absent on the wire when null.
  final String? revision;

  /// The entry (`entry_id`) had landed before and nothing was written now;
  /// [revision] is then the one it landed at, not the box's current one, so it
  /// can't be used to replace text that arrived after the entry. Absent on the wire when
  /// false.
  final bool duplicate;

  @override
  String encode() => jsonEncode({
    'ok': true,
    'box': box,
    if (rolloverDue) 'rollover_due': true,
    if (revision != null) 'revision': revision,
    if (duplicate) 'duplicate': true,
  });
}

/// A steward tool's answer (0239). From the app: for a read, `{"granted":
/// true}` (the server builds the answer from the saved files); for a write,
/// what changed (`page`, `box`, `entry`). From the server's closed path, the
/// read's answer itself, built from the saved files.
final class AiLinkStewardDone extends AiLinkResponse {
  const AiLinkStewardDone(this.result);

  final Map<String, Object?> result;

  @override
  String encode() => jsonEncode({'ok': true, 'steward': result});
}

/// What an `access` is granted.
final class AiLinkGranted extends AiLinkResponse {
  const AiLinkGranted(this.grant);

  final AiLinkGrant grant;

  @override
  String encode() => jsonEncode({'ok': true, 'grant': grant.toJson()});
}

/// What a code is.
final class AiLinkDescribed extends AiLinkResponse {
  const AiLinkDescribed({
    required this.kind,
    required this.id,
    required this.role,
    this.expires,
  });

  /// What [code] is.
  AiLinkDescribed.of(AiCode code)
    : this(kind: code.target.kindName, id: code.target.id, role: code.roleName, expires: code.expires?.toUtc().toIso8601String());

  /// `box`, `page` or `binder`.
  final String kind;

  /// The box id, the page id, or a stable binder id (no title).
  final String id;

  /// The role as stored (`writer`, `reader`, `organize`, or one this build doesn't know).
  final String role;

  /// ISO 8601, or null for a code that doesn't expire.
  final String? expires;

  @override
  String encode() => jsonEncode({'ok': true, 'kind': kind, 'id': id, 'role': role, 'expires': expires});
}

/// The label of one side of a merge request: who wrote it and when. The
/// content is not here: the server reads it from the saved page file.
final class AiLinkMergeVersion {
  const AiLinkMergeVersion({required this.at, this.device});

  /// When it was saved, in ms since the epoch.
  final int at;

  /// The computer that wrote it, if known.
  final String? device;

  Map<String, Object?> toJson() => {'device': device, 'at': at};

  static AiLinkMergeVersion? fromJson(Object? json) {
    if (json is! Map) return null;
    final at = json['at'];
    final device = json['device'];
    if (at is! int || (device != null && device is! String)) return null;
    return AiLinkMergeVersion(at: at, device: device as String?);
  }
}

/// A merge the user asked the page AI to do: the box's two versions.
final class AiLinkMergeItem {
  const AiLinkMergeItem({
    required this.id,
    required this.page,
    required this.box,
    required this.type,
    required this.mine,
    required this.theirs,
  });

  /// The request id, for `propose_merge`.
  final String id;
  final String page;
  final String box;

  /// The box type (`noted.note` or `noted.ai`).
  final String type;

  /// The version on this computer, and the other one from the sync conflict.
  final AiLinkMergeVersion mine;
  final AiLinkMergeVersion theirs;

  Map<String, Object?> toJson() => {
    'id': id,
    'page': page,
    'box': box,
    'type': type,
    'mine': mine.toJson(),
    'theirs': theirs.toJson(),
  };

  static AiLinkMergeItem? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    final page = json['page'];
    final box = json['box'];
    final type = json['type'];
    final mine = AiLinkMergeVersion.fromJson(json['mine']);
    final theirs = AiLinkMergeVersion.fromJson(json['theirs']);
    if (id is! String || page is! String || box is! String || type is! String || mine == null || theirs == null) {
      return null;
    }
    return AiLinkMergeItem(id: id, page: page, box: box, type: type, mine: mine, theirs: theirs);
  }
}

/// The merges a code reaches.
final class AiLinkMerges extends AiLinkResponse {
  const AiLinkMerges(this.items);

  final List<AiLinkMergeItem> items;

  @override
  String encode() => jsonEncode({
    'ok': true,
    'merges': [for (final i in items) i.toJson()],
  });
}

/// A proposal was taken.
final class AiLinkProposed extends AiLinkResponse {
  const AiLinkProposed({required this.request});

  final String request;

  @override
  String encode() => jsonEncode({'ok': true, 'proposed': request});
}

/// A request that failed.
final class AiLinkError extends AiLinkResponse {
  /// [wireCode] is only for [AiLinkCode.unknown]: the code as the app wrote
  /// it.
  AiLinkError(this.code, [String? message, String? wireCode])
    : message = message ?? code.defaultMessage,
      wireCode = code == AiLinkCode.unknown ? (wireCode ?? code.wire) : code.wire;

  final AiLinkCode code;
  final String message;

  /// The code as it is on the wire: [AiLinkCode.wire], or for an unknown code
  /// from a newer app, the text it sent.
  final String wireCode;

  @override
  String encode() => jsonEncode({'ok': false, 'code': wireCode, 'message': message});
}

/// What a `stale` answer says when the saved box's content revision is
/// [revision]; without one (the box has unsaved changes in the app) it says to
/// read again in a moment. The same text on both sides of the link, so the
/// server can rebuild it from the revision alone ([aiStaleRevisionIn]).
String aiStaleText(String? revision) => revision == null
    ? aiStaleUnsavedText
    : 'The box changed since you read it (now revision $revision). Nothing was changed. Read it again, then write.';

/// The `stale` text for a box with unsaved changes in the app: no revision.
const String aiStaleUnsavedText =
    'The box has unsaved changes in Noted. Nothing was changed. Read it again in a moment.';

/// The revision named in a `stale` [message] built by [aiStaleText], or null.
String? aiStaleRevisionIn(String message) {
  final m = RegExp(r'\(now revision ([0-9a-f]{16})\)').firstMatch(message);
  return m?.group(1);
}

/// `busy` when the box asks before each write and this write was not put to
/// the user: it asked after the app decided not to (the file the write was
/// judged on says so). Nothing was written and no unfinished try is left.
const String aiAskChangedText = 'This box now asks before each write. Send it again.';

/// `busy` for a write judged on the saved pages when a page above the box's page
/// was read and can't be understood: damaged, half written by a sync, or saved by
/// a newer Noted. It names no page: the code may not read it.
const String aiPageAboveUnreadableText =
    "A page above this one can't be read in Noted now, so nothing was changed. Sending this again only helps once it can be read.";

/// `save_failed` when the app holds the change on screen or in recovery: sent
/// again, an append would land twice. The same text on both sides of the link.
const String aiKeptText = "Noted kept the change on screen but couldn't save it; don't retry an append.";

/// `save_failed` when a replace may or may not have reached the file.
const String aiReplaceUnsureText =
    "The page couldn't be saved, and Noted can't tell whether the change was written. Read the box again before another try.";

/// The text when a write was published but the page could not be confirmed to
/// hold it: it may have been saved. `busy` from the server while Noted is
/// closed, `save_failed` from the app. The same text on both sides of the link.
const String aiPublicationUnsureText = 'The change may have been saved. Read the box before retrying.';

/// Said with a rollover's refusal once its archive copy was made or found. The
/// copy isn't looked up for the answer: that could decode a box whose type was
/// just refused.
const String aiRolloverCopyText = 'A copy may be on the archive page: check it before trying again.';

/// The same with what is known unless the clear itself is in doubt.
const String aiRolloverNotClearedText = '$aiRolloverCopyText The live entries were not cleared.';

/// Why a rollover stopped when its archive copy doesn't pass its check.
const String aiRolloverUnverifiedText = 'The archive copy could not be verified.';

/// The one answer to a rollover refused for [why] after its archive copy was
/// made or found. The same on both sides of the link.
String aiRolloverStoppedText(String why) {
  if (why.contains(aiRolloverCopyText)) return why;
  final reason = why.replaceAll(', so nothing was changed.', '.').replaceAll(' Nothing was changed.', '');
  return '$reason ${why == aiPublicationUnsureText ? aiRolloverCopyText : aiRolloverNotClearedText}';
}

/// `save_failed` for an entry whose earlier try never said how it ended, on a
/// box that has changed since.
const String aiEntryUnsureText =
    "Noted can't tell whether this entry was written. Read the box; if it is missing, send it with a new entry_id.";

/// `bad_request` for an `entry_id` used before with other content.
const String aiEntryOtherContentText = 'This entry_id was used with other content.';

/// `bad_request` for an `entry_id` of another form, and for one with a replace.
const String aiEntryIdText = 'entry_id must be 1 to 64 letters, digits, "-" or "_".';
const String aiEntryAppendOnlyText = 'entry_id is only for mode "append".';

/// `busy` when the log of entries can't be read or written: nothing is written
/// without it.
const String aiEntryLogText = "Noted's log of entries can't be read or written right now, so nothing was written. Try again in a moment.";

/// `busy` from the server while Noted is closed, for an entry the app started
/// or kept: only the app can look in its recovery.
const String aiEntryOpenNotedText = 'Open Noted: it may still hold this entry.';

/// `not_supported` for an `entry_id` sent to an older app.
const String aiEntryNotSupportedText =
    'Noted is older than this server, so it cannot check entry_id. Update Noted, or write without entry_id.';
