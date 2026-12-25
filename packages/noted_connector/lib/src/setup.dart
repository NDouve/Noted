// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_mcp/noted_mcp.dart' show Binding, Fallback, Permission;

import 'clients.dart';
import 'consent.dart';
import 'derivations.dart';
import 'owner_sessions.dart';
import 'pages.dart';
import 'state.dart';
import 'storage.dart';
import 'store.dart';
import 'web.dart';

/// `GET` and `POST /setup`: the owner signs in and says where the binders are,
/// what AIs may do in each, and which connections stay.
///
/// Every form carries the page's one-time value and the revision the page shows.
/// A change is made only at that revision, in one step with that check.
final class SetupPages {
  SetupPages(this._store, this._sessions, this._storage, this._derivations);

  final ConnectorStore _store;
  final OwnerSessions _sessions;
  final ConnectorStorage _storage;
  final Derivations _derivations;

  Future<Reply> show(WebRequest request) async {
    if (_sessions.of(request.cookie(ownerCookie)) case final session?) return _settings(session);
    final (:visit, :headers) = visitOf(request);
    return _signIn(visit, headers: headers);
  }

  Future<Reply> answer(WebRequest request) async {
    final form = await request.form();
    final csrf = form['csrf'] ?? '';
    final cookie = request.cookie(ownerCookie);
    if (form['action'] == 'login') {
      final visit = request.cookie(visitCookie) ?? '';
      if (!_sessions.isSignInForm(visit, csrf)) return _again(request, _expired);
      final opened = _sessions.open(form['owner_key'] ?? '', old: cookie);
      if (opened == null) return _again(request, ConsentPages.wrongKey);
      return Reply.seeOther('/setup', headers: setCookie(ownerCookie, opened.cookie));
    }
    final session = _sessions.of(cookie);
    if (session == null) return _again(request, _expired);
    if (!session.useForm(csrf)) return _settings(session, problem: _expired, status: 403);
    if (form['revision'] != '${_store.state.revision}') return _settings(session, problem: _changed, status: 409);
    final (String, Map<String, Object?>) change;
    try {
      change = await _changeOf(form);
    } on _Problem catch (e) {
      return _settings(session, problem: e.text, status: 400);
    }
    // From here to the change nothing else runs.
    if (_sessions.of(cookie) == null) return _again(request, _expired);
    if (form['revision'] != '${_store.state.revision}') return _settings(session, problem: _changed, status: 409);
    _store.change(change.$1, change.$2);
    return Reply.seeOther('/setup');
  }

  static const String _expired = 'The page had expired. Nothing was changed. Try again.';
  static const String _changed = 'The settings changed meanwhile, so nothing was changed now. This is how they are.';

  // The event a form asks for, its values checked against what is there.
  Future<(String, Map<String, Object?>)> _changeOf(Map<String, String> form) async {
    final state = _store.state;
    final binder = form['binder'] ?? '';
    ConnectionRecord connection() => state.connections[form['connection']] ?? (throw const _Problem('That connection is gone.'));
    Permission permission() =>
        Permission.values.where((p) => p.name == form['permission']).firstOrNull ?? (throw const _Problem('Choose what is allowed.'));
    Future<String> folder() async {
      if (state.storage == null) throw const _Problem('Choose the storage first.');
      final place = (await _storage.discover()).placeOf(binder, state.folders[binder]);
      if (place.at case final at?) return at.folderId;
      throw _Problem(place.isAmbiguous ? 'Two folders hold that binder.' : 'That binder can\'t be read now.');
    }

    switch (form['action']) {
      case 'storage':
        if (form['kind'] != _storage.kind) throw const _Problem('Choose a storage.');
        return ('storage', {'kind': _storage.kind});
      case 'default':
        return ('default', {'binder': binder, 'permission': permission().name, 'folder': await folder()});
      case 'remove':
        final known = state.defaults.containsKey(binder) || state.connections.values.any((c) => c.grants.containsKey(binder));
        if (!known) throw const _Problem('No AI has that binder.');
        return ('remove', {'binder': binder});
      case 'bind':
        final phrase = (form['phrase'] ?? '').trim();
        if (phrase.isEmpty) throw const _Problem('Type the project phrase.');
        final fallback =
            Fallback.values.where((f) => f.name == form['fallback']).firstOrNull ??
            (throw const _Problem('Choose what a chat without the phrase gets.'));
        await folder();
        const owner = ''; // no connection has this id
        final release = _derivations.want(owner, phrase);
        try {
          final key = await _derivations.derive(owner, phrase, state.salt);
          return ('bind', {'binder': binder, ...ConnectorState.bindingJson(Binding.forKey(key, fallback))});
        } finally {
          release();
        }
      case 'unbind':
        if (!state.bindings.containsKey(binder)) throw const _Problem('That binder has no project phrase.');
        return ('unbind', {'binder': binder});
      case 'label':
        final label = cleanName(form['label'] ?? '');
        if (label.isEmpty) throw const _Problem('Type a name.');
        return ('label', {'connection': connection().id, 'label': label});
      case 'grant':
        final c = connection();
        if (form['permission'] == 'none') {
          if (!c.grants.containsKey(binder)) throw const _Problem('The connection doesn\'t have that binder.');
          return ('grant', {'connection': c.id, 'binder': binder, 'permission': null});
        }
        return ('grant', {'connection': c.id, 'binder': binder, 'permission': permission().name, 'folder': await folder()});
      case 'revoke':
        return ('revoke', {'connection': connection().id});
      case 'callback':
        final uri = (form['uri'] ?? '').trim();
        final problem = callbackProblem(uri);
        if (problem != null) throw _Problem(problem);
        return ('callback', {'uri': uri});
      case 'callback_removed':
        if (!state.callbacks.contains(form['uri'])) throw const _Problem('That address isn\'t in the list.');
        return ('callback_removed', {'uri': form['uri']});
      default:
        throw const _Problem('Nothing was changed.');
    }
  }

  Reply _again(WebRequest request, String problem) {
    final (:visit, :headers) = visitOf(request);
    return _signIn(visit, problem: problem, status: 403, headers: headers);
  }

  Reply _signIn(String visit, {String? problem, int status = 200, Map<String, String> headers = const {}}) => ownerPage(
    'Set up AI access',
    '${problem == null ? '' : notice(problem)}'
        '<form method="post" action="/setup">'
        '${hiddenFields({'csrf': _sessions.signInForm(visit), 'action': 'login'})}'
        '$ownerKeyField<p><button class="main">Continue</button></p></form>',
    status: status,
    headers: headers,
  );

  Future<Reply> _settings(OwnerSession session, {String? problem, int status = 200}) async {
    final found = _store.state.storage == null ? FoundBinders.none : await _storage.discover();
    // Read after the wait, with the revision the forms carry.
    final page = _Page(_store.state, session.newForm(), found, _storage);
    return ownerPage('Set up AI access', '${problem == null ? '' : notice(problem)}${page.body}', status: status);
  }
}

final class _Problem implements Exception {
  const _Problem(this.text);

  final String text;
}

/// The settings as one page shows them.
final class _Page {
  _Page(this.state, this.csrf, FoundBinders all, this.storage) {
    for (final id in {for (final b in all.all) b.binderId}) {
      final place = all.placeOf(id, state.folders[id]);
      if (place.at case final at?) {
        found[id] = at;
        copies[id] = [...place.holding]..remove(at);
      } else if (place.isAmbiguous) {
        doubled[id] = place;
      }
    }
  }

  final ConnectorState state;
  final String csrf;

  // The binders that are read, each with the other folders that hold it.
  final Map<String, FoundBinder> found = {};
  final Map<String, List<FoundBinder>> copies = {};

  // The binders several folders hold, none of them the one that was chosen.
  final Map<String, BinderPlace> doubled = {};
  final ConnectorStorage storage;
  int _ids = 0;

  String get body => '$_storageSection${state.storage == null ? '' : _binders}$_connections$_callbacks';

  String _form(String action, Map<String, String> fields, String content, {bool row = true}) =>
      '<form method="post" action="/setup"${row ? ' class="row"' : ''}>'
      '${hiddenFields({'csrf': csrf, 'revision': '${state.revision}', 'action': action, ...fields})}$content</form>';

  // A labelled field: [make] gets its id.
  String _field(String label, String Function(String id) make) {
    final id = 'f${_ids++}';
    return '<div><label for="$id">${escaped(label)}</label>${make(id)}</div>';
  }

  String _choice(String label, String name, Map<String, String> options, {String? chosen}) => _field(
    label,
    (id) =>
        '<select id="$id" name="$name">'
        '${[for (final o in options.entries) '<option value="${escaped(o.key)}"${o.key == chosen ? ' selected' : ''}>${o.value}</option>'].join()}'
        '</select>',
  );

  // A button that says to a screen reader what it is about.
  static String _button(String text, {String? about, bool main = false}) =>
      '<button${main ? ' class="main"' : ''}${about == null ? '' : ' aria-label="${escaped(text)}: $about"'}>${escaped(text)}</button>';

  static final Map<String, String> _permissions = {for (final p in Permission.values) p.name: permissionText(p)};

  String _nameOf(String binderId) => shownName(
    found[binderId]?.name ?? doubled[binderId]?.holding.first.name ?? '',
    fallback: 'A binder that can\'t be read now (${state.folders[binderId]?.split('/').last ?? binderId})',
  );

  String get _storageSection {
    const local = 'Binder folders on this computer';
    if (state.storage != null) return '<h2>Storage</h2><section class="card">$local</section>';
    return '<h2>Storage</h2><section class="card"><p>$local</p>'
        '${_form('storage', {'kind': storage.kind}, _button('Use this storage', main: true))}</section>';
  }

  String get _binders {
    final gone = {...state.defaults.keys, for (final c in state.connections.values) ...c.grants.keys, ...state.bindings.keys}
      ..removeAll(found.keys)
      ..removeAll(doubled.keys);
    final cards = [
      for (final b in found.values) _binder(b),
      for (final d in doubled.values)
        '<section class="card"><h3>${shownName(d.holding.first.name)}</h3>'
            '<p class="notice">${twoFolders(d)}</p>${_taken(d.holding.first.binderId)}</section>',
      for (final id in gone) '<section class="card"><h3>${_nameOf(id)}</h3>${_taken(id)}</section>',
    ];
    return '<h2>Binders</h2>'
        '<p class="muted">New connections get these binders. Each connection\'s own list is below.</p>'
        '${storage.canFile ? '' : '<p class="muted">This version can\'t file to an inbox yet: an AI that tries is told that nothing was filed.</p>'}'
        '${cards.isEmpty ? '<p>No binder was found.</p>' : cards.join()}';
  }

  String _binder(FoundBinder b) {
    final name = shownName(b.name), id = b.binderId;
    final chosen = state.defaults[id];
    final others = copies[id]!;
    return '<section class="card"><h3>$name</h3><p class="muted">Folder: ${foldersOf([b])}</p>'
        '${others.isEmpty ? '' : '<p class="notice">${others.length == 1 ? 'Another folder holds a copy' : 'Other folders hold copies'} of this binder: ${foldersOf(others)}. '
                  'Pages that are in both are given to no AI.</p>'}'
        '${b.allGuarded ? '<p class="notice">All pages are Guarded, so AIs see nothing in this binder. Change that in Noted.</p>' : ''}'
        '${_form('default', {'binder': id}, '${_choice('New connections may', 'permission', _permissions, chosen: chosen?.name)}'
            '${_button(chosen == null ? 'Allow' : 'Change', about: name, main: chosen == null)}')}'
        '${chosen == null ? '<p class="muted">New connections don\'t get this binder.</p>' : ''}'
        '${_taken(id)}'
        '${_form('bind', {'binder': id}, '${_field(state.bindings.containsKey(id) ? 'Another project phrase' : 'Project phrase (optional)', (f) => '<input id="$f" name="phrase" type="password" autocomplete="off" required>')}'
            '${_choice('A chat without it', 'fallback', const {'nothing': 'gets nothing', 'readOnly': 'may only read'}, chosen: state.bindings[id]?.fallback.name)}'
            '${_button('Set phrase', about: name)}')}'
        '<p class="muted">With a phrase, only chats whose project instructions hold it get the binder\'s full access.</p></section>';
  }

  // Taking back what a binder has.
  String _taken(String id) {
    final name = _nameOf(id);
    final count = state.connections.values.where((c) => c.grants.containsKey(id)).length;
    return '${!state.bindings.containsKey(id) ? '' : _form('unbind', {'binder': id}, '<div>A project phrase is set.</div>${_button('Remove phrase', about: name)}')}'
        '${!state.defaults.containsKey(id) && count == 0 ? '' : _form('remove', {'binder': id}, '<div>$count ${count == 1 ? 'connection has' : 'connections have'} this binder.</div>${_button('Remove from all', about: name)}')}';
  }

  String get _connections {
    final all = state.connections.values.toList()..sort((a, b) => b.created.compareTo(a.created));
    return '<h2>Connections</h2>${all.isEmpty ? '<p>None yet.</p>' : all.map(_connection).join()}';
  }

  String _connection(ConnectionRecord c) {
    final name = shownName(c.label);
    final created = DateTime.fromMillisecondsSinceEpoch(c.created, isUtc: true).toIso8601String().substring(0, 16).replaceFirst('T', ' ');
    final more = {
      for (final b in found.values)
        if (!c.grants.containsKey(b.binderId)) b.binderId: shownName(b.name),
    };
    return '<section class="card"><h3>$name</h3><dl>'
        '<dt>App</dt><dd>${shownName(c.clientName)}</dd>'
        '<dt>Confirmed by</dt><dd>${c.clientHost == null ? 'Nobody. The app gave this name itself.' : escaped(c.clientHost!)}</dd>'
        '<dt>Answer went to</dt><dd>${escaped(c.redirectHost)}</dd>'
        '<dt>Allowed</dt><dd>$created UTC</dd>'
        '<dt>State</dt><dd>${c.isSignedIn ? 'Signed in' : 'Not signed in. The app has to connect again.'}</dd></dl>'
        '${c.grants.isEmpty ? '<p>It has no binder.</p>' : ''}'
        '${[
          for (final g in c.grants.entries) _form('grant', {'connection': c.id, 'binder': g.key}, '${_choice(_plain(g.key), 'permission', {..._permissions, 'none': 'nothing'}, chosen: g.value.name)}${_button('Change', about: '${_nameOf(g.key)}, $name')}'),
        ].join()}'
        '${more.isEmpty ? '' : _form('grant', {'connection': c.id}, '${_choice('Another binder', 'binder', more)}${_choice('It may', 'permission', _permissions)}${_button('Add', about: name)}')}'
        '${_form('label', {'connection': c.id}, '${_field('Name', (id) => '<input id="$id" name="label" value="$name" maxlength="60" required>')}${_button('Rename', about: name)}')}'
        '${_form('revoke', {'connection': c.id}, _button('Revoke', about: name))}</section>';
  }

  // The name for a label, which is escaped there.
  String _plain(String binderId) {
    final name = cleanName(found[binderId]?.name ?? doubled[binderId]?.holding.first.name ?? '');
    return name.isEmpty ? 'A binder that can\'t be read now' : name;
  }

  String get _callbacks =>
      '<h2>Other apps</h2>'
      '<p class="muted">Claude\'s addresses are allowed already. Another app can connect when its callback address is in this list.</p>'
      '${[
        for (final u in state.callbacks) _form('callback_removed', {'uri': u}, '<div>${escaped(u)}</div>${_button('Remove', about: escaped(u))}'),
      ].join()}'
      '${_form('callback', const {}, '${_field('Callback address', (id) => '<input id="$id" name="uri" type="url" autocomplete="off" required>')}${_button('Allow')}')}';
}
