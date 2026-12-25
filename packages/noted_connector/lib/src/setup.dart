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
    final _Change change;
    try {
      change = await _changeOf(form);
    } on _Problem catch (e) {
      return _settings(session, problem: e.text, status: 400, callback: e.callback);
    }
    // From here to the change nothing else runs.
    if (_sessions.of(cookie) == null) return _again(request, _expired);
    if (form['revision'] != '${_store.state.revision}') return _settings(session, problem: _changed, status: 409);
    if (change.event case final event?) _store.change(event, change.data);
    session.tell((place: change.place, text: change.event == null ? change.now : 'Saved. ${change.now}'));
    return Reply.seeOther('/setup#saved');
  }

  static const String _expired = 'The page had expired. Nothing was changed. Try again.';
  static const String _changed = 'The settings changed meanwhile, so nothing was changed now. This is how they are.';

  // The event a form asks for, its values checked against what is there.
  Future<_Change> _changeOf(Map<String, String> form) async {
    final state = _store.state;
    final binder = form['binder'] ?? '', atBinder = 'binder:$binder';
    ConnectionRecord connection() => state.connections[form['connection']] ?? (throw const _Problem('That connection is gone.'));
    Permission permission() =>
        Permission.values.where((p) => p.name == form['permission']).firstOrNull ?? (throw const _Problem('Choose what is allowed.'));
    Future<FoundBinder> found() async {
      if (state.storage == null) throw const _Problem('Choose the storage first.');
      final all = await _storage.discover();
      if (!all.settled) throw _Problem(all.unsettledText);
      final place = all.placeOf(binder, state.folders[binder]);
      if (place.at case final at?) return at;
      throw _Problem(place.isAmbiguous ? 'Two folders hold that binder.' : 'That binder can\'t be read now.');
    }

    switch (form['action']) {
      case 'storage':
        if (form['kind'] != _storage.kind) throw const _Problem('Choose a storage.');
        return (event: 'storage', data: {'kind': _storage.kind}, place: 'storage', now: 'Now choose what AIs may do in each binder.');
      case 'default':
        if (form['permission'] == 'none') {
          if (!state.defaults.containsKey(binder)) {
            return (event: null, data: const <String, Object?>{}, place: atBinder, now: 'Nothing was changed: new connections get nothing from this binder.');
          }
          return (
            event: 'default',
            data: {'binder': binder, 'permission': null},
            place: atBinder,
            now: 'New connections get nothing from this binder. The ones you have keep theirs.',
          );
        }
        final allowed = permission(), at = await found();
        return (
          event: 'default',
          data: {'binder': binder, 'permission': allowed.name, 'folder': at.folderId, 'name': cleanName(at.name)},
          place: atBinder,
          now: 'New connections may ${_canDo(allowed)}',
        );
      case 'remove':
        final known = state.defaults.containsKey(binder) || state.connections.values.any((c) => c.grants.containsKey(binder));
        if (!known) throw const _Problem('No AI has that binder.');
        return (event: 'remove', data: {'binder': binder}, place: atBinder, now: 'No connection has the binder any more.');
      case 'bind':
        final phrase = (form['phrase'] ?? '').trim();
        if (phrase.isEmpty) throw const _Problem('Type the project phrase.');
        final fallback =
            Fallback.values.where((f) => f.name == form['fallback']).firstOrNull ??
            (throw const _Problem('Choose what a chat without the phrase gets.'));
        final at = await found();
        const owner = ''; // no connection has this id
        final release = _derivations.want(owner, phrase);
        try {
          final key = await _derivations.derive(owner, phrase, state.salt);
          return (
            event: 'bind',
            data: {'binder': binder, ...ConnectorState.bindingJson(Binding.forKey(key, fallback)), 'name': cleanName(at.name)},
            place: atBinder,
            now: 'The project phrase is set. Put it in the project\'s instructions in the AI app too.',
          );
        } finally {
          release();
        }
      case 'unbind':
        if (!state.bindings.containsKey(binder)) throw const _Problem('That binder has no project phrase.');
        return (event: 'unbind', data: {'binder': binder}, place: atBinder, now: 'The binder has no project phrase any more.');
      case 'label':
        final label = cleanName(form['label'] ?? '');
        if (label.isEmpty) throw const _Problem('Type a name.');
        final c = connection();
        return (event: 'label', data: {'connection': c.id, 'label': label}, place: 'connection:${c.id}', now: 'It has its new name.');
      case 'grant':
        final c = connection();
        if (form['permission'] == 'none') {
          if (!c.grants.containsKey(binder)) throw const _Problem('The connection doesn\'t have that binder.');
          return (
            event: 'grant',
            data: {'connection': c.id, 'binder': binder, 'permission': null},
            place: 'connection:${c.id}',
            now: 'It doesn\'t have the binder any more.',
          );
        }
        final allowed = permission(), at = await found();
        final name = cleanName(at.name);
        return (
          event: 'grant',
          data: {'connection': c.id, 'binder': binder, 'permission': allowed.name, 'folder': at.folderId, 'name': name},
          place: 'connection:${c.id}',
          now: 'In ${binderName(state, binder, at.name)} it may ${_canDo(allowed)}',
        );
      case 'revoke':
        final c = connection();
        return (event: 'revoke', data: {'connection': c.id}, place: 'connections', now: '${cleanName(c.label)} was revoked.');
      case 'callback':
        final uri = (form['uri'] ?? '').trim();
        final problem = callbackProblem(uri);
        if (problem != null) throw _Problem(problem, callback: uri);
        return (event: 'callback', data: {'uri': uri}, place: 'callbacks', now: 'Apps may use $uri.');
      case 'callback_removed':
        if (!state.callbacks.contains(form['uri'])) throw const _Problem('That address isn\'t in the list.');
        return (event: 'callback_removed', data: {'uri': form['uri']}, place: 'callbacks', now: 'Apps may not use ${form['uri']} any more.');
      default:
        throw const _Problem('Nothing was changed.');
    }
  }

  // What [allowed] comes to in this version, as the end of a sentence.
  String _canDo(Permission allowed) => allowed == Permission.readAndFile && !_storage.canFile
      ? '${permissionText(Permission.read)}. Filing to its inbox is allowed too, but this version can\'t do that yet.'
      : '${permissionText(allowed)}.';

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

  // [callback] is an address that was refused for [problem], said at its field.
  Future<Reply> _settings(OwnerSession session, {String? problem, int status = 200, String? callback}) async {
    final found = _store.state.storage == null ? FoundBinders.none : await _storage.discover();
    // Read after the wait, with the revision the forms carry.
    final saved = session.takeSaved();
    final refused = callback == null ? null : (uri: callback, problem: problem!);
    final page = _Page(_store.state, session.newForm(), found, _storage, problem == null ? saved : null, refused);
    return ownerPage('Set up AI access', '${problem == null || refused != null ? '' : notice(problem)}${page.body}', status: status);
  }
}

/// A change a form asks for, where the page then says that it was saved, and what
/// holds from now on. With no event nothing is to be changed.
typedef _Change = ({String? event, Map<String, Object?> data, String place, String now});

final class _Problem implements Exception {
  const _Problem(this.text, {this.callback});

  final String text;

  /// The callback address that is refused: the page says so at its field.
  final String? callback;
}

/// The settings as one page shows them.
final class _Page {
  _Page(this.state, this.csrf, FoundBinders all, this.storage, Saved? saved, this.refused) {
    for (final id in {for (final b in all.all) b.binderId}) {
      final place = all.placeOf(id, state.folders[id]);
      if (place.at case final at?) {
        found[id] = at;
        copies[id] = [...place.holding]..remove(at);
      } else if (place.isAmbiguous) {
        doubled[id] = place;
      }
    }
    gone = {...state.defaults.keys, for (final c in state.connections.values) ...c.grants.keys, ...state.bindings.keys}
      ..removeAll(found.keys)
      ..removeAll(doubled.keys);
    if (saved != null) {
      final shown = {
        for (final id in [...found.keys, ...doubled.keys, ...gone]) 'binder:$id',
        for (final id in state.connections.keys) 'connection:$id',
      };
      // What was changed may not be on the page any more.
      final list = switch (saved.place.split(':')) {
        ['binder', ...] => 'binders',
        ['connection', ...] => 'connections',
        _ => saved.place,
      };
      this.saved = (place: shown.contains(saved.place) ? saved.place : list, text: saved.text);
    }
  }

  final ConnectorState state;
  final String csrf;

  // The binders that are read, each with the other folders that hold it.
  final Map<String, FoundBinder> found = {};
  final Map<String, List<FoundBinder>> copies = {};

  // The binders several folders hold, none of them the one that was chosen.
  final Map<String, BinderPlace> doubled = {};

  // The binders something is set for that no folder holds now.
  late final Set<String> gone;
  final ConnectorStorage storage;
  Saved? saved;

  // A callback address that was typed and refused.
  final ({String uri, String problem})? refused;
  int _ids = 0;

  String get body => '$_storageSection${state.storage == null ? '' : _binders}$_connections$_callbacks';

  String _savedAt(String place) =>
      saved?.place == place ? '<p class="saved" id="saved" role="status">${escaped(saved!.text)}</p>' : '';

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

  // Taking access away: opened first, and it says what stops. [about] and
  // [stops] are HTML.
  String _taking(String text, String action, Map<String, String> fields, {required String about, required String stops, required String yes}) =>
      '<details><summary aria-label="${escaped(text)}: $about">${escaped(text)}</summary>'
      '${_form(action, fields, '<div>$stops</div><button class="danger" aria-label="${escaped(yes)}: $about">${escaped(yes)}</button>')}</details>';

  static final Map<String, String> _permissions = {for (final p in Permission.values) p.name: permissionText(p)};

  // For a label, which is escaped there.
  String _plain(String binderId, {bool status = true}) =>
      binderName(state, binderId, found[binderId]?.name ?? doubled[binderId]?.holding.first.name, status: status);

  String _nameOf(String binderId) => escaped(_plain(binderId));

  String get _storageSection {
    const local = 'Binder folders on this computer';
    if (state.storage != null) return '<h2>Storage</h2><section class="card">$local${_savedAt('storage')}</section>';
    return '<h2>Storage</h2><section class="card"><p>$local</p>'
        '${_form('storage', {'kind': storage.kind}, _button('Use this storage', main: true))}</section>';
  }

  String get _binders {
    final cards = [
      for (final b in found.values) _binder(b),
      for (final d in doubled.values)
        '<section class="card"><h3>${shownName(d.holding.first.name)}</h3>${_savedAt('binder:${d.holding.first.binderId}')}'
            '<p class="notice">${twoFolders(d)}</p>${_taken(d.holding.first.binderId)}</section>',
      for (final id in gone) '<section class="card"><h3>${_nameOf(id)}</h3>${_savedAt('binder:$id')}${_taken(id)}</section>',
    ];
    return '<h2>Binders</h2>${_savedAt('binders')}'
        '<p class="muted">What a new connection may do in each binder. The connections you have keep what they were given; their own lists are below.</p>'
        '${storage.canFile ? '' : '<p class="muted">This version can\'t file to an inbox yet: an AI that tries is told that nothing was filed.</p>'}'
        '${cards.isEmpty ? '<p>No binder was found.</p>' : cards.join()}';
  }

  String _binder(FoundBinder b) {
    final name = shownName(b.name), id = b.binderId;
    final chosen = state.defaults[id];
    final others = copies[id]!;
    return '<section class="card"><h3>$name</h3>${_savedAt('binder:$id')}<p class="muted">Folder: ${foldersOf([b])}</p>'
        '${others.isEmpty ? '' : '<p class="notice">${others.length == 1 ? 'Another folder holds a copy' : 'Other folders hold copies'} of this binder: ${foldersOf(others)}. '
                  'Pages that are in both are given to no AI.</p>'}'
        '${b.allGuarded ? '<p class="notice">All pages are Guarded, so AIs see nothing in this binder. Change that in Noted.</p>' : ''}'
        '${_form('default', {'binder': id}, '${_choice('New connections may', 'permission', {'none': 'nothing', ..._permissions}, chosen: chosen?.name ?? 'none')}'
            '${_button('Save', about: name, main: chosen == null)}')}'
        '${_taken(id)}'
        '${_form('bind', {'binder': id}, '${_field(state.bindings.containsKey(id) ? 'Another project phrase' : 'Project phrase (optional)', (f) => '<input id="$f" name="phrase" type="password" autocomplete="off" required>')}'
            '${_choice('A chat without it', 'fallback', const {'nothing': 'gets nothing', 'readOnly': 'may only read'}, chosen: state.bindings[id]?.fallback.name)}'
            '${_button('Set phrase', about: name)}')}'
        '<p class="muted">$phraseText${state.bindings.containsKey(id) ? ' Another phrase takes the place of the one that is set, which then stops working.' : ''}</p></section>';
  }

  // Taking back what a binder has. With no connection that has it there is only what
  // new ones get, which a binder that can be read has a choice for.
  String _taken(String id) {
    final name = _nameOf(id);
    final count = state.connections.values.where((c) => c.grants.containsKey(id)).length;
    final taking = switch (state.defaults.containsKey(id)) {
      _ when count > 0 => _taking('Remove from all', 'remove', {'binder': id}, about: name, stops: 'Every connection stops reading and filing here at once, and new ones get nothing from this binder.', yes: 'Remove the binder from all'),
      true when !found.containsKey(id) => _taking('Remove', 'remove', {'binder': id}, about: name, stops: 'New connections get nothing from this binder.', yes: 'Remove the binder'),
      _ => '',
    };
    final have = '$count ${count == 1 ? 'connection has' : 'connections have'} this binder.';
    return '${!state.bindings.containsKey(id) ? '' : '<p>A project phrase is set.</p>${_taking('Remove phrase', 'unbind', {'binder': id}, about: name, stops: 'The phrase stops working, and every chat of a connection with this binder gets the full access of that connection.', yes: 'Remove the phrase')}'}'
        '${count == 0 ? '' : '<p>$have</p>'}$taking';
  }

  String get _connections {
    final all = state.connections.values.toList()..sort((a, b) => b.created.compareTo(a.created));
    return '<h2>Connections</h2>${_savedAt('connections')}${all.isEmpty ? '<p>None yet.</p>' : all.map(_connection).join()}';
  }

  String _connection(ConnectionRecord c) {
    final name = shownName(c.label);
    final created = shownTime(DateTime.fromMillisecondsSinceEpoch(c.created, isUtc: true));
    final more = {
      for (final b in found.values)
        if (!c.grants.containsKey(b.binderId)) b.binderId: shownName(b.name),
    };
    return '<section class="card"><h3>$name</h3>${_savedAt('connection:${c.id}')}<dl>'
        '<dt>App</dt><dd>${shownName(c.clientName)}</dd>'
        '${confirmedBy(c.clientHost)}'
        '<dt>Answer went to</dt><dd>${escaped(c.redirectHost)}</dd>'
        '<dt>Allowed</dt><dd>$created</dd>'
        '<dt>State</dt><dd>${c.isSignedIn ? 'Signed in' : 'Not signed in. The app has to connect again.'}</dd></dl>'
        '${c.grants.isEmpty ? '<p>It has no binder.</p>' : ''}'
        '${[
          for (final g in c.grants.entries) ...[
            _form('grant', {'connection': c.id, 'binder': g.key}, '${_choice(_plain(g.key), 'permission', _permissions, chosen: g.value.name)}${_button('Change', about: '${_nameOf(g.key)}, $name')}'),
            _taking('Take ${_plain(g.key, status: false)} away', 'grant', {'connection': c.id, 'binder': g.key, 'permission': 'none'}, about: name, stops: 'This connection stops reading and filing in ${_nameOf(g.key)} at once.', yes: 'Take it away'),
          ],
        ].join()}'
        '${more.isEmpty ? '' : _form('grant', {'connection': c.id}, '${_choice('Another binder', 'binder', more)}${_choice('It may', 'permission', _permissions)}${_button('Add', about: name)}')}'
        '${_form('label', {'connection': c.id}, '${_field('Name', (id) => '<input id="$id" name="label" value="$name" maxlength="60" required>')}${_button('Rename', about: name)}')}'
        '${_taking('Revoke', 'revoke', {'connection': c.id}, about: name, stops: '$name stops working at once. To use it again you have to connect it again in the app.', yes: 'Revoke the connection')}</section>';
  }

  String get _callbacks =>
      '<h2>Other apps</h2>${_savedAt('callbacks')}'
      '<p class="muted">Claude can connect already. Another app can when its callback address is in this list. That is the address the app gets its answer at; the app or its help gives it.</p>'
      '${[
        for (final u in state.callbacks) '<section class="card"><div>${escaped(u)}</div>${_taking('Remove', 'callback_removed', {'uri': u}, about: escaped(u), stops: 'No app can connect with this address any more. The connections you have stay.', yes: 'Remove the address')}</section>',
      ].join()}'
      '${_form('callback', const {}, '${_field('Callback address', _callbackField)}${_button('Add address')}')}';

  // The field, with what is wrong with the address it has. The browser goes to it.
  String _callbackField(String id) => switch (refused) {
    null => '<input id="$id" name="uri" type="url" autocomplete="off" required>',
    (:final uri, :final problem) =>
      '<input id="$id" name="uri" type="url" autocomplete="off" required value="${escaped(uri)}" aria-invalid="true" aria-describedby="$id-problem" autofocus>'
          '<p class="notice" id="$id-problem" role="alert">${escaped(problem)}</p>',
  };
}
