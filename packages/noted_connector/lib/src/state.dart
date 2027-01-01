// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:noted_mcp/noted_mcp.dart' show Binding, Fallback, InboxProgress, InboxReceipt, Permission;

import 'request_writer.dart' show RequestReceipt;
import 'storage.dart' show OneDriveAccount, OneDriveChoice, folderNameOf;

/// What is allowed in a binder, and the one folder it is allowed in:
/// `<binder id>/<the folder's key>`.
typedef BinderGrant = ({Permission permission, String folderId});

/// Which changes a connection may ask for in a binder's AI boxes: to add, or every
/// mode.
enum RequestLevel { append, change }

/// A connection may ask for changes in one binder, in the folder it was allowed in,
/// which had [identity] then. With [ask], each change is to be asked about.
typedef RequestGrant = ({RequestLevel level, bool ask, String folderId, String identity});

/// An authorization code that was given out: its hash and all it is bound to.
final class IssuedCode {
  const IssuedCode({required this.hash, required this.challenge, required this.redirectUri, required this.expires});

  final String hash;

  /// The PKCE S256 challenge.
  final String challenge;
  final String redirectUri;

  /// In milliseconds since the epoch, as every time here.
  final int expires;
}

/// One AI's connection as the store keeps it. Codes and tokens are hashes.
final class ConnectionRecord {
  const ConnectionRecord({
    required this.id,
    required this.label,
    required this.clientName,
    required this.clientHost,
    required this.clientHash,
    required this.redirectHost,
    required this.resource,
    required this.scope,
    required this.created,
    required this.revision,
    required this.grants,
    this.code,
    this.codeUsed = false,
    this.refresh,
    this.previousRefresh,
    this.spentRefresh = const [],
    this.access = const {},
    this.requests = const {},
  });

  final String id;
  final String label;

  /// What the client calls itself.
  final String clientName;

  /// The host whose metadata document named the client; null for one that
  /// registered itself, which nothing vouches for.
  final String? clientHost;
  final String clientHash;
  final String redirectHost;

  /// The address its tokens are for.
  final String resource;
  final String scope;
  final int created;

  /// The number of the last change to what the connection may do, the end of its
  /// tokens too.
  final int revision;

  /// What it may do in each binder, by binder id.
  final Map<String, BinderGrant> grants;

  final IssuedCode? code;
  final bool codeUsed;

  /// The refresh token to be used next; null when the connection has no tokens.
  final String? refresh;

  /// The one before it, which may be sent again while [refresh] wasn't used.
  final String? previousRefresh;
  final List<String> spentRefresh;

  /// In which binders it may ask for changes, by binder id. Nothing by default, and
  /// only where it may read.
  final Map<String, RequestGrant> requests;

  /// The access tokens given out, with the time each ends.
  final Map<String, int> access;

  bool get isSignedIn => refresh != null;

  ConnectionRecord _with({
    String? label,
    int? revision,
    Map<String, BinderGrant>? grants,
    Map<String, RequestGrant>? requests,
    bool? codeUsed,
    ({String? refresh, String? previous, List<String> spent, Map<String, int> access})? tokens,
  }) => ConnectionRecord(
    id: id,
    label: label ?? this.label,
    clientName: clientName,
    clientHost: clientHost,
    clientHash: clientHash,
    redirectHost: redirectHost,
    resource: resource,
    scope: scope,
    created: created,
    revision: revision ?? this.revision,
    grants: grants ?? this.grants,
    code: code,
    codeUsed: codeUsed ?? this.codeUsed,
    refresh: tokens == null ? refresh : tokens.refresh,
    previousRefresh: tokens == null ? previousRefresh : tokens.previous,
    spentRefresh: tokens == null ? spentRefresh : tokens.spent,
    access: tokens == null ? access : tokens.access,
    // Only beside a permission to read, in the same folder.
    requests: {
      for (final r in (requests ?? this.requests).entries)
        if ((grants ?? this.grants)[r.key]?.folderId == r.value.folderId) r.key: r.value,
    },
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'label': label,
    'clientName': clientName,
    'clientHost': clientHost,
    'clientHash': clientHash,
    'redirectHost': redirectHost,
    'resource': resource,
    'scope': scope,
    'created': created,
    'revision': revision,
    'grants': _grantsJson(grants),
    if (code case final c?) 'code': {'hash': c.hash, 'challenge': c.challenge, 'redirectUri': c.redirectUri, 'expires': c.expires},
    'codeUsed': codeUsed,
    'refresh': refresh,
    'previousRefresh': previousRefresh,
    'spentRefresh': spentRefresh,
    'access': access,
    // Left out when there are none, so that a store without them is as before.
    if (requests.isNotEmpty)
      'requests': {
        for (final r in requests.entries)
          r.key: {'level': r.value.level.name, 'ask': r.value.ask, 'folder': r.value.folderId, 'identity': r.value.identity},
      },
  };

  static ConnectionRecord fromJson(Map<String, Object?> j, {int? revision, Map<String, BinderGrant>? grants}) {
    final code = j['code'];
    return ConnectionRecord(
      id: j['id']! as String,
      label: j['label']! as String,
      clientName: j['clientName']! as String,
      clientHost: j['clientHost'] as String?,
      clientHash: j['clientHash']! as String,
      redirectHost: j['redirectHost']! as String,
      resource: j['resource']! as String,
      scope: j['scope']! as String,
      created: j['created']! as int,
      revision: revision ?? j['revision']! as int,
      grants: grants ?? _grants(j['grants']),
      code: code is Map<String, Object?>
          ? IssuedCode(
              hash: code['hash']! as String,
              challenge: code['challenge']! as String,
              redirectUri: code['redirectUri']! as String,
              expires: code['expires']! as int,
            )
          : null,
      codeUsed: j['codeUsed'] as bool? ?? false,
      refresh: j['refresh'] as String?,
      previousRefresh: j['previousRefresh'] as String?,
      spentRefresh: [for (final s in j['spentRefresh'] as List<Object?>? ?? const []) s! as String],
      access: {for (final e in (j['access'] as Map<String, Object?>? ?? const {}).entries) e.key: e.value! as int},
      requests: {
        for (final e in (j['requests'] as Map<String, Object?>? ?? const {}).entries)
          e.key: _requestGrant(e.key, e.value! as Map<String, Object?>),
      },
    );
  }
}

/// Everything the connector keeps: the owner key's hash, the settings and the
/// connections. A change gives a new state ([after]); the old one stays as it
/// is.
final class ConnectorState {
  const ConnectorState._({
    required this.ownerHash,
    required this.salt,
    required this.registrationKey,
    this.storage,
    this.oneDrive,
    this.revision = 0,
    this.names = const {},
    this.defaults = const {},
    this.bindings = const {},
    this.callbacks = const [],
    this.connections = const {},
    this.filings = const {},
    this.asked = const {},
  });

  final String ownerHash;

  /// The one salt of every project phrase here.
  final String salt;

  /// The key of the MAC in a registered client's id.
  final String registrationKey;

  /// The kind of storage the owner chose; null before that.
  final String? storage;

  /// The OneDrive account the server was last signed in to, and the folders chosen
  /// in it.
  final OneDriveChoice? oneDrive;

  /// The number of the last change the setup page shows. Tokens don't count.
  final int revision;

  /// Each binder's name when the owner last set something for it, by binder id:
  /// what a page calls one that can't be read.
  final Map<String, String> names;

  /// What a new connection may do, by binder id.
  final Map<String, BinderGrant> defaults;
  final Map<String, Binding> bindings;

  /// The redirect addresses the owner allowed beside Claude's.
  final List<String> callbacks;
  final Map<String, ConnectionRecord> connections;

  /// The receipts of each connection's filings, by its own entry ids. Only one
  /// whose write may still land has the entry's text.
  final Map<String, Map<String, InboxReceipt>> filings;

  /// The receipts of each connection's change requests, by request id.
  final Map<String, Map<String, RequestReceipt>> asked;

  /// The state after the change [event] with [data], recorded as number [seq].
  /// [before] is null for the first. Throws a [FormatException] for a change
  /// that can't be: nothing unknown is passed over.
  static ConnectorState after(ConnectorState? before, int seq, String event, Map<String, Object?> data) {
    try {
      return _after(before, seq, event, data);
    } on TypeError {
      throw FormatException('Not a "$event" change.');
    }
  }

  static ConnectorState _after(ConnectorState? before, int seq, String event, Map<String, Object?> d) {
    if (event == 'snapshot') return _fromJson(d);
    if (event == 'init') {
      if (before != null) throw const FormatException('A second start.');
      return ConnectorState._(ownerHash: d['owner']! as String, salt: d['salt']! as String, registrationKey: d['registration']! as String);
    }
    final s = before;
    if (s == null) throw const FormatException('Not a first change.');
    ConnectionRecord connection() => s.connections[d['connection']! as String] ?? (throw const FormatException('No such connection.'));
    ConnectorState put(ConnectionRecord c, {bool settings = false}) =>
        s._with(connections: {...s.connections, c.id: c}, revision: settings ? seq : null);
    Map<String, String>? named(String binder) => switch (d['name'] as String?) {
      final name? when name.isNotEmpty => {...s.names, binder: name},
      _ => null,
    };

    switch (event) {
      case 'owner':
        return s._with(ownerHash: d['owner']! as String);
      case 'storage':
        final kind = d['kind']! as String;
        return (s.storage == null || s.storage == kind ? s : s._withoutBinders)._with(storage: kind, revision: seq, touched: (seq, null));
      case 'account':
        final account = _account(d), had = s.oneDrive;
        // The same account goes on with what was chosen. What was allowed in
        // another one's binders is not allowed in this one's.
        return had?.account == account
            ? s._with(oneDrive: had!.copyWith(isSignedIn: true), revision: seq, touched: (seq, null))
            : (had == null ? s : s._withoutBinders)._with(oneDrive: OneDriveChoice(account), revision: seq, touched: (seq, null));
      case 'signed_out':
        final had = s.oneDrive ?? (throw const FormatException('No account.'));
        return s._with(
          oneDrive: had.copyWith(isSignedIn: false),
          revision: seq,
          touched: (seq, null),
        );
      case 'folder':
        final had = s.oneDrive ?? (throw const FormatException('No account.'));
        final item = d['item']! as String;
        final next = had.copyWith(folders: {...had.folders, item: d['name']! as String});
        // Only another name for one that is chosen.
        if (had.folders.containsKey(item)) return s._with(oneDrive: next);
        return s._with(
          oneDrive: next,
          revision: seq,
          touched: (seq, null),
        );
      case 'folder_removed':
        final had = s.oneDrive ?? (throw const FormatException('No account.'));
        final item = d['item']! as String;
        // Its key, which versions before this one didn't write.
        final removed = switch ((d['folder'] as String?, had.folders[item])) {
          (final key?, final name?) => {...had.removed, key: name},
          _ => had.removed,
        };
        return s._with(
          oneDrive: had.copyWith(folders: {...had.folders}..remove(item), removed: removed),
          revision: seq,
          touched: (seq, null),
        );
      case 'default':
        final binder = d['binder']! as String;
        // For new connections; the others keep what they have.
        if (d['permission'] == null) return s._with(defaults: {...s.defaults}..remove(binder), revision: seq);
        return s._with(names: named(binder), defaults: {...s.defaults, binder: _grant(binder, d)}, revision: seq);
      case 'callback':
        final uri = d['uri']! as String;
        return s._with(callbacks: {...s.callbacks, uri}.toList(), revision: seq);
      case 'callback_removed':
        return s._with(
          callbacks: [
            for (final c in s.callbacks)
              if (c != d['uri']) c,
          ],
          revision: seq,
        );
      case 'remove':
        final binder = d['binder']! as String;
        return s._with(
          defaults: {...s.defaults}..remove(binder),
          connections: {
            for (final c in s.connections.values)
              c.id: c.grants.containsKey(binder) ? c._with(revision: seq, grants: {...c.grants}..remove(binder)) : c,
          },
          revision: seq,
        );
      case 'bind':
        final binder = d['binder']! as String;
        final binding = _binding(d);
        return s._with(bindings: {...s.bindings, binder: binding}, names: named(binder), revision: seq, touched: (seq, binder));
      case 'unbind':
        final binder = d['binder']! as String;
        return s._with(bindings: {...s.bindings}..remove(binder), revision: seq, touched: (seq, binder));
      case 'connect':
        // A copy of the defaults as they are at this row.
        // It may ask for no changes, whatever the row says.
        final c = ConnectionRecord.fromJson(d, revision: seq, grants: {...s.defaults})._with(requests: const {});
        if (c.id.isEmpty || s.connections.containsKey(c.id) || c.code == null) throw const FormatException('Not a new connection.');
        return put(c, settings: true);
      case 'label':
        return put(connection()._with(label: d['label']! as String, revision: seq), settings: true);
      case 'grant':
        final c = connection();
        final binder = d['binder']! as String;
        final next = c._with(
          revision: seq,
          grants: d['permission'] == null ? ({...c.grants}..remove(binder)) : {...c.grants, binder: _grant(binder, d)},
        );
        return s._with(names: named(binder), connections: {...s.connections, c.id: next}, revision: seq);
      case 'requests':
        final c = connection();
        final binder = d['binder']! as String;
        final RequestGrant? asked = d['level'] == null ? null : _requestGrant(binder, d);
        // It stands beside a permission to read, in that folder.
        if (asked != null && c.grants[binder]?.folderId != asked.folderId) throw const FormatException('Not a folder it may read.');
        final next = c._with(
          revision: seq,
          requests: asked == null ? ({...c.requests}..remove(binder)) : {...c.requests, binder: asked},
        );
        return s._with(connections: {...s.connections, c.id: next}, revision: seq);
      case 'revoke':
        final id = connection().id;
        return s._with(
          connections: {...s.connections}..remove(id),
          filings: {...s.filings}..remove(id),
          asked: {...s.asked}..remove(id),
          revision: seq,
        );
      case 'asked':
        final id = connection().id;
        // What finished 90 days before this change is let go of.
        final before = (d['now']! as int) - requestReceiptsKept.inMilliseconds;
        return s._with(
          asked: {
            for (final c in s.asked.entries) c.key: _unexpired(c.value, before),
            id: {..._unexpired(s.asked[id] ?? const {}, before), d['id']! as String: _requestReceipt(d)},
          },
        );
      case 'filing':
        final id = connection().id;
        return s._with(
          filings: {
            ...s.filings,
            id: {...?s.filings[id], d['entry']! as String: _receipt(d)},
          },
        );
      case 'exchange':
        final c = connection();
        if (c.codeUsed || c.code == null) throw const FormatException('A code used twice.');
        return put(
          c._with(
            codeUsed: true,
            tokens: (
              refresh: d['refresh']! as String,
              previous: null,
              spent: const [],
              access: {d['access']! as String: d['expires']! as int},
            ),
          ),
        );
      case 'refresh':
        // Also a refresh whose answer was lost, asked for again: `again`.
        final c = connection();
        final now = d['now']! as int, access = d['access']! as String, expires = d['expires']! as int;
        final live = {
          for (final a in c.access.entries)
            if (a.value > now) a.key: a.value,
          access: expires,
        };
        if (c.refresh == null) throw const FormatException('No tokens to refresh.');
        if (d['again'] == true) {
          return put(c._with(tokens: (refresh: c.refresh, previous: c.previousRefresh, spent: c.spentRefresh, access: live)));
        }
        return put(
          c._with(
            tokens: (refresh: d['refresh']! as String, previous: c.refresh, spent: [...c.spentRefresh, ?c.previousRefresh], access: live),
          ),
        );
      case 'end_tokens':
        // A new revision: a filing that is under way isn't written.
        return put(
          connection()._with(revision: seq, codeUsed: true, tokens: (refresh: null, previous: null, spent: const [], access: const {})),
        );
      default:
        throw const FormatException('An unknown change.');
    }
  }

  // For another storage or account: whatever was set was for the binders of the one
  // before, and a binder there can have the id of one here. The [filings] stay: each
  // is of one folder of one account, and says when that comes back what was filed.
  ConnectorState get _withoutBinders => _with(
    names: const {},
    defaults: const {},
    bindings: const {},
    connections: {for (final c in connections.values) c.id: c._with(grants: const {})},
  );

  // [touched] is the number of a change that every connection granted a binder
  // (or, with no binder, every connection) is changed by.
  ConnectorState _with({
    String? ownerHash,
    String? storage,
    OneDriveChoice? oneDrive,
    int? revision,
    Map<String, String>? names,
    Map<String, BinderGrant>? defaults,
    Map<String, Binding>? bindings,
    List<String>? callbacks,
    Map<String, ConnectionRecord>? connections,
    Map<String, Map<String, InboxReceipt>>? filings,
    Map<String, Map<String, RequestReceipt>>? asked,
    (int, String?)? touched,
  }) {
    final all = connections ?? this.connections;
    var choice = oneDrive ?? this.oneDrive;
    if (choice != null && choice.removed.isNotEmpty) {
      final allowed = {
        for (final grants in [defaults ?? this.defaults, for (final c in all.values) c.grants])
          for (final g in grants.values) folderNameOf(g.folderId),
      };
      choice = choice.copyWith(removed: {...choice.removed}..removeWhere((key, _) => !allowed.contains(key)));
    }
    return ConnectorState._(
      ownerHash: ownerHash ?? this.ownerHash,
      salt: salt,
      registrationKey: registrationKey,
      storage: storage ?? this.storage,
      oneDrive: choice,
      revision: revision ?? this.revision,
      names: names ?? this.names,
      defaults: defaults ?? this.defaults,
      bindings: bindings ?? this.bindings,
      callbacks: callbacks ?? this.callbacks,
      filings: filings ?? this.filings,
      asked: asked ?? this.asked,
      connections: touched == null
          ? all
          : {for (final c in all.values) c.id: touched.$2 == null || c.grants.containsKey(touched.$2) ? c._with(revision: touched.$1) : c},
    );
  }

  Map<String, Object?> toJson() => {
    'owner': ownerHash,
    'salt': salt,
    'registration': registrationKey,
    'storage': storage,
    if (oneDrive case final o?)
      'oneDrive': {
        'account': o.account.account,
        'drive': o.account.drive,
        'personal': o.account.isPersonal,
        'signedIn': o.isSignedIn,
        'folders': o.folders,
        if (o.removed.isNotEmpty) 'removedFolders': o.removed,
      },
    'revision': revision,
    if (names.isNotEmpty) 'names': names,
    'defaults': _grantsJson(defaults),
    'bindings': {for (final b in bindings.entries) b.key: bindingJson(b.value)},
    'callbacks': callbacks,
    'connections': [for (final c in connections.values) c.toJson()],
    if (filings.isNotEmpty)
      'filings': [
        for (final c in filings.entries)
          for (final r in c.value.entries) receiptJson(c.key, r.key, r.value),
      ],
    if (asked.isNotEmpty)
      'asked': [
        for (final c in asked.entries)
          for (final r in c.value.entries) requestJson(c.key, r.key, r.value),
      ],
  };

  static ConnectorState _fromJson(Map<String, Object?> d) => ConnectorState._(
    ownerHash: d['owner']! as String,
    salt: d['salt']! as String,
    registrationKey: d['registration']! as String,
    storage: d['storage'] as String?,
    oneDrive: switch (d['oneDrive']) {
      null => null,
      final o => _choice(o as Map<String, Object?>),
    },
    revision: d['revision']! as int,
    names: {for (final e in (d['names'] as Map<String, Object?>? ?? const {}).entries) e.key: e.value! as String},
    defaults: _grants(d['defaults']),
    bindings: {for (final e in (d['bindings']! as Map<String, Object?>).entries) e.key: _binding(e.value! as Map<String, Object?>)},
    callbacks: [for (final c in d['callbacks']! as List<Object?>) c! as String],
    connections: {
      for (final c in d['connections']! as List<Object?>)
        (c! as Map<String, Object?>)['id']! as String: ConnectionRecord.fromJson(c as Map<String, Object?>),
    },
    filings: _filings(d['filings'] as List<Object?>? ?? const []),
    asked: _asked(d['asked'] as List<Object?>? ?? const []),
  );

  /// What an `asked` change holds of the receipt [r] of a connection's request.
  static Map<String, Object?> requestJson(String connection, String id, RequestReceipt r) => {
    'connection': connection,
    'id': id,
    'binder': r.binderId,
    'folder': r.folderId,
    'page': r.page,
    'box': r.box,
    'hash': r.hash,
    'at': r.at,
    'label': r.label,
    'file': ?r.file,
    'base': ?r.base,
    if (r.isLanded) 'landed': true,
    'done': ?r.done,
  };

  /// What a `filing` change holds of the receipt [r] of a connection's entry.
  static Map<String, Object?> receiptJson(String connection, String entry, InboxReceipt r) => {
    'connection': connection,
    'entry': entry,
    'binder': r.binderId,
    'folder': r.folderId,
    'content': r.content,
    'version': r.version,
    'progress': r.progress.name,
    if (r.progress == InboxProgress.pending) 'text': base64Encode(r.entry),
  };

  /// What a `bind` change holds of [b].
  static Map<String, Object?> bindingJson(Binding b) => {'salt': b.salt, 'hash': b.hash, 'fallback': b.fallback.name};
}

InboxReceipt _receipt(Map<String, Object?> d) {
  final progress = InboxProgress.values.where((p) => p.name == d['progress']).firstOrNull ?? (throw const FormatException('Not a filing.'));
  return InboxReceipt(
    binderId: d['binder']! as String,
    folderId: d['folder']! as String,
    content: d['content']! as String,
    entry: progress == InboxProgress.pending ? base64Decode(d['text']! as String) : Uint8List(0),
    version: d['version']! as String,
    progress: progress,
  );
}

Map<String, Map<String, InboxReceipt>> _filings(List<Object?> all) {
  final out = <String, Map<String, InboxReceipt>>{};
  for (final f in all.cast<Map<String, Object?>>()) {
    (out[f['connection']! as String] ??= {})[f['entry']! as String] = _receipt(f);
  }
  return out;
}

OneDriveAccount _account(Map<String, Object?> d) =>
    (account: d['account']! as String, drive: d['drive']! as String, isPersonal: d['personal']! as bool);

OneDriveChoice _choice(Map<String, Object?> d) => OneDriveChoice(
  _account(d),
  isSignedIn: d['signedIn']! as bool,
  folders: {for (final f in (d['folders']! as Map<String, Object?>).entries) f.key: f.value! as String},
  removed: {for (final f in (d['removedFolders'] as Map<String, Object?>? ?? const {}).entries) f.key: f.value! as String},
);

Permission _permission(Object? name) =>
    Permission.values.where((p) => p.name == name).firstOrNull ?? (throw const FormatException('Not a permission.'));

// What [d] allows in [binder]: only in a folder of that binder.
BinderGrant _grant(String binder, Map<String, Object?> d) {
  final folder = d['folder']! as String, end = folder.lastIndexOf('/');
  if (end <= 0 || folder.substring(0, end) != binder || end == folder.length - 1) throw const FormatException('Not a folder of the binder.');
  return (permission: _permission(d['permission']), folderId: folder);
}

Map<String, BinderGrant> _grants(Object? json) => {
  for (final e in (json! as Map<String, Object?>).entries) e.key: _grant(e.key, e.value! as Map<String, Object?>),
};

/// How long the receipt of a finished request is kept.
const Duration requestReceiptsKept = Duration(days: 90);

Map<String, RequestReceipt> _unexpired(Map<String, RequestReceipt> of, int before) => {
  for (final r in of.entries)
    if ((r.value.done ?? before) >= before) r.key: r.value,
};

RequestReceipt _requestReceipt(Map<String, Object?> d) => RequestReceipt(
  binderId: d['binder']! as String,
  folderId: d['folder']! as String,
  page: d['page']! as String,
  box: d['box']! as String,
  hash: d['hash']! as String,
  at: d['at']! as String,
  label: d['label']! as String,
  file: d['file'] as String?,
  base: d['base'] as String?,
  isLanded: d['landed'] == true,
  done: d['done'] as int?,
);

Map<String, Map<String, RequestReceipt>> _asked(List<Object?> all) {
  final out = <String, Map<String, RequestReceipt>>{};
  for (final Object? raw in all) {
    final r = raw! as Map<String, Object?>;
    (out[r['connection']! as String] ??= {})[r['id']! as String] = _requestReceipt(r);
  }
  return out;
}

RequestGrant _requestGrant(String binder, Map<String, Object?> d) {
  final folder = d['folder']! as String, end = folder.lastIndexOf('/');
  if (end <= 0 || folder.substring(0, end) != binder || end == folder.length - 1) throw const FormatException('Not a folder of the binder.');
  final level = RequestLevel.values.where((l) => l.name == d['level']).firstOrNull ?? (throw const FormatException('Not a level.'));
  // A missing `ask` asks.
  return (level: level, ask: d['ask'] != false, folderId: folder, identity: d['identity']! as String);
}

Map<String, Object?> _grantsJson(Map<String, BinderGrant> grants) => {
  for (final g in grants.entries) g.key: {'permission': g.value.permission.name, 'folder': g.value.folderId},
};

Binding _binding(Map<String, Object?> d) => Binding(
  d['salt']! as String,
  d['hash']! as String,
  Fallback.values.where((f) => f.name == d['fallback']).firstOrNull ?? (throw const FormatException('Not a fallback.')),
);
