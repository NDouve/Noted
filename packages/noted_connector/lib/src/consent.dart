// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_mcp/noted_mcp.dart' show Fallback, Permission;

import 'authority.dart';
import 'clients.dart';
import 'owner_sessions.dart';
import 'pages.dart';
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
  ConsentPages(this._store, this._authority, this._sessions, this._binderNames);

  final ConnectorStore _store;
  final Authority _authority;
  final OwnerSessions _sessions;

  /// The names of the binders that can be read now, by id.
  final Future<Map<String, String>> Function() _binderNames;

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
      return ownerPage('Can\'t connect', notice('This page is no longer valid. Start again in the app you were connecting.'), status: 400);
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
    // The owner allows what the page showed, not what was changed since.
    if (form['revision'] != '${_store.state.revision}') {
      return _consent(pending, session, problem: 'The settings changed. This is what the AI gets now.', status: 409);
    }
    return _leave(_authority.allow(pending));
  }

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
    final names = await _binderNames();
    // Read after the wait, with the revision the form carries.
    final state = _store.state;
    String binder(String id, Permission permission) {
      final without = switch (state.bindings[id]?.fallback) {
        null => '',
        Fallback.nothing => ', only in chats with your project phrase',
        Fallback.readOnly when permission == Permission.read => '',
        Fallback.readOnly => ', without your project phrase only read',
      };
      return '<li>${shownName(names[id] ?? '', fallback: 'A binder that can\'t be read now')}: ${permissionText(permission)}$without</li>';
    }

    final list = [for (final d in state.defaults.entries) binder(d.key, d.value)].join();
    return ownerPage(
      'Connect an AI to Noted',
      '${problem == null ? '' : notice(problem)}${_who(p)}'
          '<h2>What it gets</h2>'
          '${list.isEmpty ? '<p>No binder yet. Choose binders in <a href="/setup">setup</a>.</p>' : '<ul>$list</ul>'}'
          '<p class="muted">You can change this or revoke the connection in <a href="/setup">setup</a> at any time.</p>'
          '<form method="post" action="/authorize" class="row">'
          '${hiddenFields({'transaction': p.id, 'csrf': session.newForm(), 'revision': '${state.revision}'})}'
          '<button name="action" value="deny">Deny</button>'
          '<button class="main" name="action" value="allow">Allow</button></form>',
      status: status,
      formTarget: _targetOf(p),
      headers: headers,
    );
  }

  static String _targetOf(PendingConsent p) => Uri.parse(p.redirectUri).origin;

  // Who asks, and who says so.
  static String _who(PendingConsent p) {
    final app = p.kind == RedirectKind.ownerAllowed ? 'that app' : 'Claude';
    final host = Uri.parse(p.redirectUri).host;
    return '<section class="card"><dl>'
        '<dt>App</dt><dd>${shownName(p.client.name)}</dd>'
        '<dt>Confirmed by</dt><dd>${p.client.host == null ? 'Nobody. The app gave this name itself.' : escaped(p.client.host!)}</dd>'
        '<dt>Answer goes to</dt><dd>${escaped(host)}'
        '${p.kind == RedirectKind.thisComputer ? ' (a program on this computer; another program here could take the answer)' : ''}</dd>'
        '<dt>Asked</dt><dd>${p.arrived.toIso8601String().substring(0, 16).replaceFirst('T', ' ')} UTC</dd></dl></section>'
        '<p class="notice">Allow this only if you started connecting in $app yourself, just now. '
        'If someone sent you this link, choose Deny or close the page.</p>';
  }
}

/// What [permission] allows, in words.
String permissionText(Permission permission) => switch (permission) {
  Permission.read => 'read',
  Permission.readAndFile => 'read and file to its inbox',
};
