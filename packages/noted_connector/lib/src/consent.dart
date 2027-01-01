// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_mcp/noted_mcp.dart' show Binding, Fallback, Permission;

import 'authority.dart';
import 'clients.dart';
import 'owner_sessions.dart';
import 'pages.dart';
import 'state.dart';
import 'storage.dart';
import 'store.dart';
import 'tokens.dart';
import 'web.dart';

/// The names of the cookies. Their prefix makes a browser take them only over
/// HTTPS, for the whole host and from it alone.
const String ownerCookie = '__Host-owner';
const String visitCookie = '__Host-visit';

/// The header that sets a cookie which scripts can't read and other sites' forms
/// don't send.
Map<String, String> setCookie(String name, String value) => {'set-cookie': '$name=$value; Path=/; Secure; HttpOnly; SameSite=Lax'};

/// The browser's visit cookie, or a new one with the header that sets it.
({String visit, Map<String, String> headers}) visitOf(WebRequest request) {
  final had = request.cookie(visitCookie);
  if (had != null && RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(had)) return (visit: had, headers: const {});
  final made = newToken();
  return (visit: made, headers: setCookie(visitCookie, made));
}

/// `GET` and `POST /authorize`: the owner signs in and allows a client, or not.
/// A `GET` never gives anything.
final class ConsentPages {
  ConsentPages(this._store, this._authority, this._sessions, this._discover, {required this._canFile, this._changes});

  // As SetupPages has it. A new connection may ask for nothing either way.
  final ChangeSwitch? _changes;

  final ConnectorStore _store;
  final Authority _authority;
  final OwnerSessions _sessions;

  final Future<FoundBinders> Function() _discover;

  /// Whether this version can file at all, whatever a binder allows.
  final bool Function() _canFile;

  // What each page said the AI gets.
  final Expando<String> _shown = Expando();

  Future<Reply> show(WebRequest request) async {
    final (:visit, :headers) = visitOf(request);
    final asked = await _authority.ask(request.query(), visit: visit);
    final pending = asked.pending;
    if (pending == null) return ownerPage('Can\'t connect', notice(asked.problem!), status: 400, headers: headers);
    return switch (_sessions.of(request.cookie(ownerCookie))) {
      final session? => _consent(pending, session, headers: headers),
      null => _signIn(pending, visit, headers: headers),
    };
  }

  Future<Reply> answer(WebRequest request) async {
    final form = await request.form();
    final visit = request.cookie(visitCookie) ?? '';
    final pending = _authority.pendingOf(form['transaction'] ?? '', visit);
    final csrf = form['csrf'] ?? '';
    if (pending == null) {
      return ownerPage('Can\'t connect', notice(_gone), status: 400);
    }
    final session = _sessions.of(request.cookie(ownerCookie));
    final action = form['action'];
    if (action == 'sign_in') {
      if (!_sessions.isSignInForm(visit, csrf)) return _signIn(pending, visit, problem: _expired, status: 403);
      final opened = _sessions.open(form['owner_key'] ?? '', old: request.cookie(ownerCookie));
      if (opened == null) return _signIn(pending, visit, problem: wrongKey, status: 403);
      return _consent(pending, opened.session, headers: setCookie(ownerCookie, opened.cookie));
    }
    if (action != 'allow' && action != 'deny') return Reply.error(400, 'invalid_request');
    if (session == null) return _signIn(pending, visit, problem: _expired, status: 403);
    if (!session.useForm(csrf)) return _consent(pending, session, problem: _expired, status: 403);
    if (action == 'deny') return _leave(_authority.deny(pending));
    final found = await _discover();
    // From here to the change nothing else runs.
    if (_authority.pendingOf(pending.id, visit) == null) {
      return ownerPage('Can\'t connect', notice(_gone), status: 400);
    }
    if (_sessions.of(request.cookie(ownerCookie)) == null) return _signIn(pending, visit, problem: _expired, status: 403);
    // The owner allows what the page showed, not what was changed since.
    final now = _gets(_store.state, found);
    if (!found.settled) return _consent(pending, session, problem: 'Nothing was allowed. This is what the AI gets now.', status: 409);
    if (form['revision'] != '${_store.state.revision}' || !now.canAllow || now.list != _shown[pending]) {
      return _consent(pending, session, problem: 'The settings changed. This is what the AI gets now.', status: 409);
    }
    return _leave(_authority.allow(pending));
  }

  static const String _gone = 'This page is no longer valid. Start again in the app you were connecting.';

  /// What a wrong owner key is answered.
  static const String wrongKey = 'That isn\'t the owner key.';
  static const String _expired = 'The page had expired. Try again.';

  Reply _leave(Uri? to) => to == null
      ? ownerPage('Can\'t connect', notice('The address the answer goes to is no longer allowed.'), status: 400)
      : Reply.seeOther('$to');

  Reply _signIn(PendingConsent p, String visit, {String? problem, int status = 200, Map<String, String> headers = const {}}) => ownerPage(
    'Connect an AI to Noted',
    '${problem == null ? '' : notice(problem)}${_who(p)}'
        '<form method="post" action="/authorize">'
        '${hiddenFields({'transaction': p.id, 'csrf': _sessions.signInForm(visit), 'action': 'sign_in'})}'
        '$ownerKeyField<p><button class="main">Continue</button></p></form>',
    status: status,
    formTarget: _targetOf(p),
    headers: headers,
  );

  Future<Reply> _consent(
    PendingConsent p,
    OwnerSession session, {
    String? problem,
    int status = 200,
    Map<String, String> headers = const {},
  }) async {
    final found = await _discover();
    // Read after the wait, with the revision the form carries.
    final state = _store.state;
    final (:list, canAllow: one) = _gets(state, found);
    final canAllow = one && found.settled;
    _shown[p] = list;
    return ownerPage(
      'Connect an AI to Noted',
      '${problem == null ? '' : notice(problem)}${_who(p)}'
          '<h2>What it gets</h2>'
          '${list.isEmpty ? '<p>No binder yet. Choose binders on the <a href="/setup">setup page</a>.</p>' : '<ul>$list</ul>'}'
          '${state.defaults.keys.any(state.bindings.containsKey) ? '<p class="muted">$phraseText</p>' : ''}'
          '${_changes != null && state.storage == 'local' && list.isNotEmpty ? '<p class="muted">It can&#39;t ask for changes to your AI boxes. You can allow that for each binder on the setup page.</p>' : ''}'
          '${found.settled ? '' : notice('Nothing can be allowed now. ${found.unsettledText}')}'
          '${one ? '' : notice('Nothing can be allowed until then. Or remove the binder on the setup page.')}'
          '<p class="muted">You can change this or revoke the connection on the <a href="/setup">setup page</a> at any time.</p>'
          '<form method="post" action="/authorize" class="row">'
          '${hiddenFields({'transaction': p.id, 'csrf': session.newForm(), 'revision': '${state.revision}'})}'
          '<button name="action" value="deny">Deny</button>'
          '${canAllow ? '<button class="main" name="action" value="allow">Allow</button>' : ''}</form>',
      status: status,
      formTarget: _targetOf(p),
      headers: headers,
    );
  }

  // What a new connection gets, as list items, and whether all of it can be given.
  ({String list, bool canAllow}) _gets(ConnectorState state, FoundBinders found) {
    var canAllow = true;
    String binder(String id, BinderGrant allowed) {
      final place = found.placeOf(id, allowed.folderId);
      if (place.isAmbiguous) {
        canAllow = false;
        return '<li>${shownName(place.holding.first.name)}: ${twoFolders(place)}</li>';
      }
      final binding = state.bindings[id];
      final moved = movedText(found, allowed, place, binding: binding, canFile: _canFile);
      final waits = moved == null && allowed.permission == Permission.readAndFile && !_canFile();
      final permission = waits || moved != null ? Permission.read : allowed.permission;
      // Where the binder can't be read, or it isn't known whether it can.
      final away = 'Allowed in ${shownName(found.labelOf(allowed.folderId))}. '
          '${found.settled ? 'Nothing is given while the binder can&#39;t be read.' : 'Where the binder is now can&#39;t be checked.'}';
      return '<li>${escaped(binderName(state, id, place.at?.name))}: ${grantedText(permission, binding)}'
          '${moved == null ? '' : '. $moved'}'
          '${waits ? '. Filing to its inbox is allowed too${_inChats(binding)}, but this server can&#39;t do that now.' : ''}'
          '${place.at != null ? '' : '${waits ? '' : '.'} $away'}</li>';
    }

    return (list: [for (final d in state.defaults.entries) binder(d.key, d.value)].join(), canAllow: canAllow);
  }

  static String _targetOf(PendingConsent p) => Uri.parse(p.redirectUri).origin;

  // Who asks, and who says so.
  static String _who(PendingConsent p) {
    final app = p.kind == RedirectKind.ownerAllowed ? 'that app' : 'Claude';
    final host = Uri.parse(p.redirectUri).host;
    return '<section class="card"><dl>'
        '<dt>App</dt><dd>${shownName(p.client.name)}</dd>'
        '${confirmedBy(p.client.host)}'
        '<dt>Answer goes to</dt><dd>${escaped(host)}'
        '${p.kind == RedirectKind.thisComputer ? ' (a program on this computer; another program here could take the answer)' : ''}</dd>'
        '<dt>Asked</dt><dd>${shownTime(p.arrived)}</dd></dl></section>'
        '<p class="notice">Allow this only if you started connecting in $app yourself, just now. '
        'If someone sent you this link, choose Deny or close the page.</p>';
  }
}

/// Who says that an app has the name it gives: [host], or nobody. As HTML.
String confirmedBy(String? host) => host == null
    ? '<dt>Confirmed</dt><dd>Name not verified: the app gave it itself.</dd>'
    : '<dt>Confirmed by</dt><dd>${escaped(host)}</dd>';

/// What a project phrase is.
const String phraseText =
    'A project phrase is a text you make up and also put in the instructions of a project in the AI app. '
    'Then only the chats of that project get the binder\'s full access.';

/// The name of the binder [id]: [found] where it is read now, else the last one
/// the store has, or the start of its id, and with [status] that it can't be read.
String binderName(ConnectorState state, String id, String? found, {bool status = true}) {
  if (found != null) {
    final name = cleanName(found);
    return name.isEmpty ? 'Without a name' : name;
  }
  final name = state.names[id] ?? 'Binder ${cleanName(id.length > 8 ? id.substring(0, 8) : id)}';
  return status ? '$name (can\'t be read now)' : name;
}

/// That several folders hold [place]'s binder, which, and what to do. It can't be given,
/// or with [isRead] only to no other connection than those that have it. As HTML.
String twoFolders(BinderPlace place, {bool isRead = false}) {
  final two = place.holding.length == 2;
  return '${two ? 'Two' : '${place.holding.length}'} folders hold this binder${isRead ? '' : ', so it can&#39;t be given'}: ${foldersOf(place.holding)}. '
      '${isRead ? 'Each connection keeps the folder it was allowed in, and no other can be allowed the binder now. For that: ' : ''}'
      '${place.areChosen ? 'Keep one of them and remove the other${two ? '' : 's'} from the chosen folders' : 'Keep one of them in the storage folder, move the other${two ? '' : 's'} out of it'}, and load this page again.';
}

/// That the binder [allowed] is for is at [place] and not in the folder it was allowed
/// in, so that it is only read, and what is kept for that one. Null when it is there, or
/// nowhere. As HTML.
String? movedText(FoundBinders found, BinderGrant allowed, BinderPlace place, {required Binding? binding, required bool Function() canFile}) => switch (place.at) {
  final at? when at.folderId != allowed.folderId =>
    'Allowed in ${shownName(found.labelOf(allowed.folderId))}. '
        // Out of reach it may be back already, and an AI's call waits longer than a page.
        '${found.settled ? 'Now in ${shownName(at.folder)}. Reading only here.' : 'Last seen in ${shownName(at.folder)}. Reading only there.'}'
        '${keptText(found, allowed, binding: binding, canFile: canFile)}',
  _ => null,
};

/// That filing stays [allowed] in its own folder while the binder is read from another
/// one, and when it works again. Empty for a permission to read. As HTML.
String keptText(FoundBinders found, BinderGrant allowed, {required Binding? binding, required bool Function() canFile}) => switch (allowed.permission) {
  Permission.read => '',
  Permission.readAndFile =>
    ' Filing to its inbox stays allowed in ${shownName(found.labelOf(allowed.folderId))}${_inChats(binding)}: '
        'it works again when ${switch (found) {
          _ when found.areNames => 'the binder is back in a folder of that name',
          _ when found.isRemoved(allowed.folderId) => 'that same folder is chosen again and the binder is in it',
          _ => 'the binder is back in that same folder',
        }}${canFile() ? '' : ' and this server can file'}.',
};

/// What is [allowed] in a folder while the binder isn't read at all. As HTML.
String awayText(FoundBinders found, BinderGrant allowed, {required Binding? binding, required bool Function() canFile}) =>
    '${found.settled ? 'nothing now' : 'can&#39;t be checked now'}. '
    'Allowed in ${shownName(found.labelOf(allowed.folderId))}: ${grantedText(allowed.permission, binding)}.'
    '${allowed.permission == Permission.read || canFile() ? '' : ' This server can&#39;t file now.'}';

// For filing, which no chat without the phrase may do.
String _inChats(Binding? binding) => binding == null ? '' : ', only in chats with your project phrase';

/// The names of the folders of [binders], as HTML.
String foldersOf(Iterable<FoundBinder> binders) => (binders.map((b) => shownName(b.folder)).toList()..sort()).join(', ');

/// What [permission] allows in a binder with [binding], in words.
String grantedText(Permission permission, Binding? binding) =>
    '${permissionText(permission)}${switch (binding?.fallback) {
      null => '',
      Fallback.nothing => _inChats(binding),
      Fallback.readOnly when permission == Permission.read => '',
      Fallback.readOnly => ', without your project phrase only read',
    }}';

/// What [permission] allows, in words.
String permissionText(Permission permission) => switch (permission) {
  Permission.read => 'read',
  Permission.readAndFile => 'read and file to its inbox',
};
