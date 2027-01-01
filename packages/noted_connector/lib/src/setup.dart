// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/src/storage/exclusive_publish.dart' show folderIdentity; // ignore: implementation_imports
import 'package:noted_mcp/noted_mcp.dart' show Binding, Fallback, Permission, StorageUnavailable;

import 'clients.dart';
import 'consent.dart';
import 'derivations.dart';
import 'onedrive.dart';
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
  SetupPages(this._store, this._sessions, this._storage, this._derivations, {this._changes});

  // Null: the server was started without the switch, and the page says nothing of
  // requests.
  final ChangeSwitch? _changes;

  // Only for binder folders on this computer.
  ChangeSwitch? get _offered => _storage.kind == 'local' && _store.state.storage == _storage.kind ? _changes : null;

  final ConnectorStore _store;
  final OwnerSessions _sessions;
  final ConnectorStorage _storage;
  final Derivations _derivations;

  Future<Reply> show(WebRequest request) async {
    if (_sessions.of(request.cookie(ownerCookie)) case final session?) return _settings(session, folder: request.query()['folder']);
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
      return _settings(session, problem: e.text, status: e.status, callback: e.callback, isOfFolder: form['action'] == 'folder');
    }
    // From here to the change nothing else runs.
    if (_sessions.of(cookie) == null) return _again(request, _expired);
    if (form['revision'] != '${_store.state.revision}') return _settings(session, problem: _changed, status: 409);
    if (change.event case final event?) {
      _store.change(event, change.data);
      if (_storage case final OneDriveStorage drive) drive.follow();
    }
    session.tell((place: change.place, text: change.event == null ? change.now : 'Saved. ${change.now}'));
    return Reply.seeOther('/setup#saved');
  }

  static const String _kept = 'The chosen folders and the permissions are kept for when you sign in with the same account again.';
  static const String _expired = 'The page had expired. Nothing was changed. Try again.';
  static const String _changed = 'The settings changed meanwhile, so nothing was changed now. This is how they are.';

  // The event a form asks for, its values checked against what is there.
  Future<_Change> _changeOf(Map<String, String> form) async {
    final state = _store.state;
    OneDriveStorage drive() => switch (_storage) {
      final OneDriveStorage s when state.storage == s.kind => s,
      _ => throw const _Problem('Choose OneDrive as the storage first.'),
    };
    // The folder the page showed for the binder, where one is allowed something in it.
    final shown = form['folder'] ?? '', end = shown.lastIndexOf('/');
    final binder = form['binder'] ?? (end < 0 ? '' : shown.substring(0, end)), atBinder = 'binder:$binder';
    ConnectionRecord connection() => state.connections[form['connection']] ?? (throw const _Problem('That connection is gone.'));
    Permission permission() =>
        Permission.values.where((p) => p.name == form['permission']).firstOrNull ?? (throw const _Problem('Choose what is allowed.'));
    Future<FoundBinders> foundAll() async {
      if (state.storage != _storage.kind) throw const _Problem('Choose the storage first.');
      final all = await _storage.discover();
      if (!all.settled) throw _Problem(all.unsettledText);
      return all;
    }

    // Allows something only in the one folder that is meant, and that the owner saw.
    Future<FoundBinder> foundAsShown({String? known}) async {
      final place = (await foundAll()).placeOf(binder, known ?? _folderShown(state, binder));
      final at = place.at;
      if (at == null) throw _Problem(place.isAmbiguous ? 'Two folders hold that binder.' : 'That binder can\'t be read now.');
      if (at.folderId != shown) throw const _Problem('The binder is in another folder now, so nothing was changed. This is where it is.', status: 409);
      return at;
    }

    switch (form['action']) {
      case 'storage':
        if (form['kind'] != _storage.kind) throw const _Problem('Choose a storage.');
        return (event: 'storage', data: {'kind': _storage.kind}, place: 'storage', now: _storage is OneDriveStorage ? 'Now sign in to Microsoft.' : 'Now choose what AIs may do in each binder.');
      case 'microsoft-start':
        await drive().signIn.begin();
        return (event: null, data: const <String, Object?>{}, place: 'storage', now: drive().signIn.pending == null ? 'The sign-in didn\'t start.' : 'The sign-in has started.');
      case 'microsoft-cancel':
        drive().signIn.cancel();
        return (event: null, data: const <String, Object?>{}, place: 'storage', now: 'The sign-in was cancelled.');
      case 'microsoft-signout':
        drive().signIn.cancel();
        if (!(state.oneDrive?.isSignedIn ?? false)) throw const _Problem('The server isn\'t signed in to Microsoft.');
        return (event: 'signed_out', data: const <String, Object?>{}, place: 'storage', now: 'The server is signed out of Microsoft, and its copies of the binders are deleted. $_kept');
      case 'folder':
        final item = form['item'] ?? '';
        if (state.oneDrive?.folders.containsKey(item) ?? false) throw const _Problem('That folder is chosen already.');
        final CloudFolder at;
        try {
          at = await drive().browse(item);
        } on StorageUnavailable catch (e) {
          throw _Problem(e.message);
        }
        if (!at.isBinder) throw const _Problem('That folder holds no binder.');
        return (event: 'folder', data: {'item': at.item, 'name': at.path}, place: 'storage', now: 'The server copies the folder. Now choose what AIs may do in its binder.');
      case 'folder_removed':
        final item = form['item'] ?? '';
        if (!(state.oneDrive?.folders.containsKey(item) ?? false)) throw const _Problem('That folder isn\'t chosen.');
        return (event: 'folder_removed', data: {'item': item, 'folder': OneDriveStorage.keyOf(state.oneDrive!.account, item)}, place: 'storage', now: 'AIs don\'t get anything from the folder any more, and its copy is deleted.');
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
        final allowed = permission(), at = await foundAsShown();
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
        // A phrase gives nothing, so it doesn't matter which folder is meant.
        final all = await foundAll(), holding = _holding(all, binder);
        if (holding.isEmpty) throw const _Problem('That binder can\'t be read now.');
        final name = all.placeOf(binder, _folderShown(state, binder)).at?.name ?? (state.names.containsKey(binder) ? '' : holding.first.name);
        const owner = ''; // no connection has this id
        final release = _derivations.want(owner, phrase);
        try {
          final key = await _derivations.derive(owner, phrase, state.salt);
          return (
            event: 'bind',
            data: {'binder': binder, ...ConnectorState.bindingJson(Binding.forKey(key, fallback)), 'name': cleanName(name)},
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
        final allowed = permission(), at = await foundAsShown(known: c.grants[binder]?.folderId);
        final name = cleanName(at.name);
        return (
          event: 'grant',
          data: {'connection': c.id, 'binder': binder, 'permission': allowed.name, 'folder': at.folderId, 'name': name},
          place: 'connection:${c.id}',
          now: 'In ${binderName(state, binder, at.name)} it may ${_canDo(allowed)}',
        );
      case 'requests' when _offered != null:
        final c = connection(), place = 'connection:${c.id}';
        final read = c.grants[binder] ?? (throw const _Problem('The connection doesn\'t have that binder.'));
        if (form['level'] == 'none') {
          return (
            event: c.requests.containsKey(binder) ? 'requests' : null,
            data: {'connection': c.id, 'binder': binder, 'level': null},
            place: place,
            now: 'It may ask for no changes there.',
          );
        }
        final level = RequestLevel.values.where((l) => l.name == form['level']).firstOrNull ?? (throw const _Problem('Choose what is allowed.'));
        final at = await foundAsShown(known: read.folderId);
        if (at.folderId != read.folderId) {
          throw const _Problem('The binder isn\'t in the folder it is allowed to read, so changes can\'t be asked for.');
        }
        final identity =
            folderIdentity(_offered!.pathOf(at.folderId)) ??
            (throw const _Problem('This drive can\'t tell one folder from another, so changes can\'t be asked for here.'));
        return (
          event: 'requests',
          data: {'connection': c.id, 'binder': binder, 'level': level.name, 'ask': form['ask'] != 'no', 'folder': at.folderId, 'identity': identity},
          place: place,
          now: 'In ${binderName(state, binder, at.name)} it ${_requestText[level]!.toLowerCase()}.',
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

  // What [allowed] comes to on this server, as the end of a sentence.
  String _canDo(Permission allowed) => allowed == Permission.readAndFile && !_storage.canFile
      ? '${permissionText(Permission.read)}. Filing to its inbox is allowed too, but this server can\'t do that now.'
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
  // [folder] is the folder on OneDrive the owner looks into, empty for its top. With
  // [isOfFolder] the problem is one of choosing it, said there while it is shown.
  Future<Reply> _settings(
    OwnerSession session, {
    String? problem,
    int status = 200,
    String? callback,
    String? folder,
    bool isOfFolder = false,
  }) async {
    final isChosen = _store.state.storage == _storage.kind;
    CloudFolder? open;
    String? noFolder;
    if (_storage case final OneDriveStorage drive when isChosen && folder != null) {
      try {
        open = await drive.browse(folder.isEmpty ? null : folder);
      } on StorageUnavailable catch (e) {
        noFolder = e.message;
      }
    }
    final found = isChosen ? await _storage.discover() : FoundBinders.none;
    // Read after the wait, with the revision the forms carry.
    final saved = session.takeSaved();
    final refused = callback == null ? null : (uri: callback, problem: problem!);
    final isAtFolders = isOfFolder && switch (_storage) {
      final OneDriveStorage drive => isChosen && drive.signIn.isSignedIn,
      _ => false,
    };
    if (isAtFolders) noFolder = problem;
    final page = _Page(_store.state, session.newForm(), found, _storage, problem == null ? saved : null, refused, open, noFolder, offersRequests: _offered != null);
    return ownerPage('Set up AI access', '${problem == null || refused != null || isAtFolders ? '' : notice(problem)}${page.body}', status: status);
  }
}

const Map<RequestLevel, String> _requestText = {RequestLevel.append: 'May ask to add', RequestLevel.change: 'May ask to change'};

/// A change a form asks for, where the page then says that it was saved, and what
/// holds from now on. With no event nothing is to be changed.
typedef _Change = ({String? event, Map<String, Object?> data, String place, String now});

// The folder that tells which of several is the binder on its card: the one new
// connections get it in, or else the one all connections that have it got it in.
// Only what the page shows goes by it, never what a connection may do.
String? _folderShown(ConnectorState state, String binderId) {
  if (state.defaults[binderId] case final d?) return d.folderId;
  final all = {for (final c in state.connections.values) ?c.grants[binderId]?.folderId};
  return all.length == 1 ? all.single : null;
}

// Every folder that holds the binder.
List<FoundBinder> _holding(FoundBinders all, String binderId) => [
  for (final b in all.all)
    if (b.binderId == binderId) b,
];

final class _Problem implements Exception {
  const _Problem(this.text, {this.callback, this.status = 400});

  final String text;
  final int status;

  /// The callback address that is refused: the page says so at its field.
  final String? callback;
}

/// The settings as one page shows them.
final class _Page {
  _Page(this.state, this.csrf, this.all, this.storage, Saved? saved, this.refused, this.open, this.noFolder, {required this.offersRequests})
    : unsettled = all.settled ? null : all.unsettledText {
    for (final id in {for (final b in all.all) b.binderId}) {
      final place = all.placeOf(id, _folderShown(state, id));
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
  final FoundBinders all;

  // The binders that are read, each with the other folders that hold it.
  final Map<String, FoundBinder> found = {};
  final Map<String, List<FoundBinder>> copies = {};

  // The binders several folders hold, none of them the one that was chosen.
  final Map<String, BinderPlace> doubled = {};

  // The binders something is set for that no folder holds now.
  late final Set<String> gone;
  final ConnectorStorage storage;

  // Whether the server takes change requests for these binders.
  final bool offersRequests;
  Saved? saved;

  // A callback address that was typed and refused.
  final ({String uri, String problem})? refused;

  // The folder on OneDrive that is looked into, or why it can't be.
  final CloudFolder? open;
  final String? noFolder;

  // Why the binders can't be read now.
  final String? unsettled;
  int _ids = 0;

  bool get _isChosen => state.storage == storage.kind;

  String get body => '$_storageSection${_isChosen ? _binders : ''}$_connections$_callbacks';

  String _savedAt(String place) =>
      saved?.place == place ? '<p class="saved" id="saved" role="status">${escaped(saved!.text)}</p>' : '';

  // [at] is the part of the page an answer that isn't a new page is seen at.
  String _form(String action, Map<String, String> fields, String content, {bool row = true, String at = ''}) =>
      '<form method="post" action="/setup$at"${row ? ' class="row"' : ''}>'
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

  // Whether a connection reads the binder, in the folder it was allowed in or the only one.
  bool _isRead(String id) => state.connections.values.any((c) => switch (c.grants[id]) {
    final grant? => all.placeOf(id, grant.folderId).at != null,
    null => false,
  });

  String _nameOf(String binderId) => escaped(_plain(binderId));

  String get _storageSection {
    final drive = switch (storage) {
      final OneDriveStorage s => s,
      _ => null,
    };
    final name = drive == null ? 'Binder folders on this computer' : 'Binder folders on OneDrive';
    if (_isChosen) return '<h2>Storage</h2><section class="card">$name${_savedAt('storage')}${drive == null ? '' : _oneDrive(drive)}</section>';
    return '<h2>Storage</h2><section class="card"><p>$name</p>'
        '${state.storage == null ? '' : '<p class="notice">The settings you have are for another storage. With this one, no connection has a binder until you give it one again.</p>'}'
        '${_form('storage', {'kind': storage.kind}, _button('Use this storage', main: true))}</section>';
  }

  String _oneDrive(OneDriveStorage drive) {
    final signIn = drive.signIn, choice = state.oneDrive;
    final chosen = choice?.folders ?? const <String, String>{};
    const start = 'Sign in to Microsoft';
    final hasEnded = choice != null && choice.isSignedIn && !signIn.isSignedIn;
    final account = switch (signIn.pending) {
      _ when signIn.clientId == null => '<p class="notice">The server has no Microsoft app id, so it can&#39;t sign in. Set NOTED_MS_CLIENT_ID as the documentation says, and start it again.</p>',
      final p? =>
        '<p>Open <a href="${escaped('${p.address}')}" target="_blank" rel="noreferrer">${escaped('${p.address}')}</a> and type this code before ${shownTime(p.ends)}:</p>'
            '<p><strong>${escaped(p.userCode)}</strong></p>'
            '<p class="muted">Type it only there, and only because you started this sign-in yourself.</p>'
            '<p>Microsoft hasn&#39;t confirmed the sign-in yet. That can take a few seconds after you typed the code: <a href="/setup">look again</a>.</p>${_form('microsoft-cancel', const {}, _button('Cancel the sign-in'))}',
      _ when signIn.isSignedIn =>
        '<p>Signed in to Microsoft${signIn.name == null ? '' : ' as ${shownName(signIn.name!)}'}.</p>'
            '${choice!.account.isPersonal ? '' : '<p class="notice">This is a work or school account. AIs can read its binders, but filing to an inbox isn&#39;t possible there.</p>'}',
      _ =>
        '${hasEnded ? '<p class="notice">Microsoft doesn&#39;t take the server&#39;s sign-in any more. AIs get nothing until you sign in to Microsoft again.</p>' : ''}'
            '${_form('microsoft-start', const {}, _button(hasEnded ? '$start again' : start, main: true))}',
    };
    final out = choice == null || !choice.isSignedIn
        ? ''
        : _taking('Sign out of Microsoft', 'microsoft-signout', const {}, about: 'OneDrive', stops: 'AIs get nothing from any binder at once, and the server deletes its copies. ${SetupPages._kept} To end the sign-in at Microsoft too, remove the app from your account there.', yes: 'Sign out');
    final folders = [
      for (final f in chosen.entries)
        '<li>${shownName(f.value)}${_taking('Remove', 'folder_removed', {'item': f.key}, about: shownName(f.value), stops: 'AIs get nothing from this folder at once, and the server deletes its copy.', yes: 'Remove the folder')}</li>',
    ].join();
    final left = drive.leftFiles;
    return '${signIn.problem == null ? '' : notice(signIn.problem!)}$account$out'
        '<p class="muted">The server keeps a copy of the folders you choose, and its sign-in. Anyone who can open its data folder can read the copies, and can read, change and delete everything in this OneDrive, whether filing is on or off. Keep that folder and its backups private.</p>'
        '${left.isEmpty ? '' : '<p class="notice">These files of old copies in the data folder could not be deleted, or aren&#39;t the server&#39;s: ${left.map(escaped).join(', ')}</p>'}'
        '${choice == null || !choice.isSignedIn ? '' : '<h3 id="folders">Chosen folders</h3><p class="muted">A restriction has to be on the page in a folder you choose: one set only on a copy in another folder doesn&#39;t hold here.</p>${folders.isEmpty ? '<p>None yet.</p>' : '<ul>$folders</ul>'}${signIn.isSignedIn ? _picker(chosen) : ''}'}';
  }

  // Looking for a binder's folder: links go into folders, a button chooses one.
  String _picker(Map<String, String> chosen) {
    String into(String text, String? item) => '<a href="/setup?folder=${escaped(Uri.encodeQueryComponent(item ?? ''))}#folders">$text</a>';
    if (noFolder case final problem?) return '${notice(problem)}<p>${into('Choose a folder', null)}</p>';
    final at = open;
    if (at == null) return '<p>${into('Choose a folder', null)}</p>';
    String choose(String item, String name, bool isBinder) => switch (isBinder) {
      _ when chosen.containsKey(item) => ' (chosen)',
      true => _form('folder', {'item': item}, _button('Choose', about: shownName(name)), at: '#folders'),
      false => '',
    };
    final rows = [
      for (final f in at.folders) '<li>${into(shownName(f.name), f.item)}${choose(f.item, f.name, f.isBinder)}</li>',
    ].join();
    return '<h3>${at.path.isEmpty ? 'Your OneDrive' : shownName(at.path)}</h3>'
        '${at.above == null ? '' : '<p>${into('Up', at.above!.item)}</p>'}'
        '${at.isBinder ? '<p>This folder holds a binder.</p>${choose(at.item, at.path, true)}' : ''}'
        '${rows.isEmpty ? '<p>No folders in here.</p>' : '<ul>$rows</ul>'}'
        '<p class="muted">A folder can be chosen when it holds a binder.${at.isAllChecked ? '' : ' Only the first 50 were looked into. Open another one to choose it.'}</p>'
        '<p><a href="/setup#folders">Done</a></p>';
  }

  String get _binders {
    final cards = [
      for (final b in found.values) _binder(b),
      for (final d in doubled.values)
        '<section class="card"><h3>${shownName(d.holding.first.name)}</h3>${_savedAt('binder:${d.holding.first.binderId}')}'
            '<p class="notice">${twoFolders(d, isRead: _isRead(d.holding.first.binderId))}</p>'
            '${_newOnes(d.holding.first.binderId)}${_taken(d.holding.first.binderId)}${_phrase(d.holding.first.binderId)}</section>',
      for (final id in gone)
        '<section class="card"><h3>${escaped(_plain(id, status: !_isRead(id)))}</h3>${_savedAt('binder:$id')}${_newOnes(id)}${_taken(id)}${_holding(all, id).isEmpty ? '' : _phrase(id)}</section>',
    ];
    return '<h2>Binders</h2>${_savedAt('binders')}'
        '<p class="muted">What a new connection may do in each binder. The connections you have keep what they were given; their own lists are below.</p>'
        '<p class="muted">$_filing</p>'
        '${unsettled == null ? '' : '<p class="notice">${escaped(unsettled!)}</p>'}'
        '${cards.isNotEmpty ? cards.join() : unsettled == null ? '<p>${_hasNoFolder ? 'Choose a binder&#39;s folder above first.' : 'No binder was found.'}</p>' : ''}';
  }

  bool get _hasNoFolder => storage is OneDriveStorage && (state.oneDrive?.folders.isEmpty ?? true);

  // What filing does on this server, or why it does nothing. As HTML.
  String get _filing => switch (storage.whyNoFiling) {
    final why? => escaped(why).replaceAll(OneDriveStorage.filingOption, '<code>${OneDriveStorage.filingOption}</code>'),
    null => 'Filing adds the entry to Inbox.md in the binder&#39;s folder${storage is OneDriveStorage ? ' on your OneDrive' : ''}, and makes that file when there is none.',
  };

  String _binder(FoundBinder b) {
    final name = shownName(b.name), id = b.binderId;
    final chosen = state.defaults[id];
    final others = copies[id]!;
    final moved = chosen == null ? null : _moved(id, chosen, BinderPlace(b, const []));
    return '<section class="card"><h3>$name</h3>${_savedAt('binder:$id')}<p class="muted">Folder: ${foldersOf([b])}</p>'
        '${others.isEmpty ? '' : '<p class="notice">${others.length == 1 ? 'Another folder holds a copy' : 'Other folders hold copies'} of this binder: ${foldersOf(others)}. '
                  'Pages that are in both are given to no AI.</p>'}'
        '${b.allGuarded ? '<p class="notice">All pages are Guarded, so AIs see nothing in this binder. Change that in Noted.</p>' : ''}'
        '${moved == null ? '' : '<p class="notice">$moved</p>'}'
        '${_form('default', {'binder': id, 'folder': b.folderId}, '${_choice('New connections may', 'permission', {'none': 'nothing', ..._permissions}, chosen: chosen?.permission.name ?? 'none')}'
            '${_button('Save', about: name, main: chosen == null)}')}'
        '${_taken(id)}${_phrase(id)}</section>';
  }

  // What a permission in the binder [id] comes to where it isn't read from its own folder.
  String? _moved(String id, BinderGrant grant, BinderPlace place) =>
      movedText(all, grant, place, binding: state.bindings[id], canFile: () => storage.canFile);
  String _away(String id, BinderGrant grant) => awayText(all, grant, binding: state.bindings[id], canFile: () => storage.canFile);

  // What new connections get in a binder that isn't read for them.
  String _newOnes(String id) => switch (state.defaults[id]) {
    final grant? => '<p>New connections: ${_away(id, grant)}</p>',
    null => '',
  };

  // Setting the phrase of a binder that any folder holds.
  String _phrase(String id) =>
      '${_form('bind', {'binder': id}, '${_field(state.bindings.containsKey(id) ? 'Another project phrase' : 'Project phrase (optional)', (f) => '<input id="$f" name="phrase" type="password" autocomplete="off" required>')}'
          '${_choice('A chat without it', 'fallback', const {'nothing': 'gets nothing', 'readOnly': 'may only read'}, chosen: state.bindings[id]?.fallback.name)}'
          '${_button('Set phrase', about: escaped(_plain(id, status: false)))}')}'
      '<p class="muted">$phraseText${state.bindings.containsKey(id) ? ' Another phrase takes the place of the one that is set, which then stops working.' : ''}</p>';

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
        '${count == 0 ? '' : '<p>$have</p>${_folders(id)}'}$taking';
  }

  // Where each connection has the binder, when that isn't the one folder of its card.
  String _folders(String id) {
    final holding = _holding(all, id);
    if (holding.isEmpty || holding.length == 1 && found.containsKey(id)) return '';
    String folder(BinderGrant grant) => switch (all.placeOf(id, grant.folderId).at) {
      null => _away(id, grant),
      final at when at.folderId != grant.folderId =>
        '${all.settled ? '${shownName(at.folder)}, reading only' : 'last seen in ${shownName(at.folder)}, reading only there'}.'
            '${keptText(all, grant, binding: state.bindings[id], canFile: () => storage.canFile)}',
      final at => shownName(at.folder),
    };
    return '<ul>${[
      for (final c in state.connections.values)
        if (c.grants[id] case final grant?) '<li>${_nameFor(c)}: ${folder(grant)}</li>',
    ].join()}</ul>';
  }

  static DateTime _allowed(ConnectionRecord c) => DateTime.fromMillisecondsSinceEpoch(c.created, isUtc: true);

  // The connections with the name of [c], as the page shows it.
  List<ConnectionRecord> _alike(ConnectionRecord c) => [
    for (final o in state.connections.values)
      if (shownName(o.label) == shownName(c.label)) o,
  ];

  // Its name, and where others have the same one what tells it from them. As HTML.
  String _nameFor(ConnectionRecord c) {
    final name = shownName(c.label), alike = _alike(c);
    if (alike.length < 2) return name;
    final time = shortTime(_allowed(c));
    final at = [
      for (final o in alike)
        if (shortTime(_allowed(o)) == time) o.id,
    ];
    return '$name (allowed $time${at.length < 2 ? '' : ', ${at.indexOf(c.id) + 1} of ${at.length}'})';
  }

  String get _connections {
    final all = state.connections.values.toList()..sort((a, b) => b.created.compareTo(a.created));
    return '<h2>Connections</h2>${_savedAt('connections')}${all.isEmpty ? '<p>None yet.</p>' : all.map(_connection).join()}';
  }

  // What a connection may do in a binder it has, in the folder it got it in.
  String _granted(ConnectionRecord c, String id, BinderGrant grant, String name) {
    final place = all.placeOf(id, grant.folderId);
    final moved = place.at == null && _isChosen ? _away(id, grant) : _moved(id, grant, place), binder = _plain(id, status: place.at == null);
    final what = switch (place.at) {
      final at? when _alike(c).length > 1 => '$binder (in the folder ${cleanName(at.folder)})',
      _ => binder,
    };
    return '${moved == null ? '' : '<p class="notice">${escaped(binder)}: $moved</p>'}'
        '${_form('grant', {'connection': c.id, 'binder': id, 'folder': place.at?.folderId ?? grant.folderId}, '${_choice(what, 'permission', _permissions, chosen: grant.permission.name)}${_button('Change', about: '${escaped(what)}, $name')}')}';
  }

  // Whether the connection may ask for changes in a binder it may read. As for
  // reading, the folder is the one it was allowed in.
  String _requests(ConnectionRecord c, String id, BinderGrant read, String name) {
    if (!offersRequests) return '';
    final asked = c.requests[id], binder = _plain(id, status: false);
    return '${_form('requests', {'connection': c.id, 'binder': id, 'folder': all.placeOf(id, read.folderId).at?.folderId ?? read.folderId}, '${_choice('Changes it may ask for in the AI boxes of $binder', 'level', {'none': 'nothing', for (final l in RequestLevel.values) l.name: _requestText[l]!}, chosen: asked?.level.name ?? 'none')}'
        '${_choice('Ask me each time', 'ask', const {'yes': 'yes', 'no': 'no'}, chosen: asked?.ask ?? true ? 'yes' : 'no')}'
        '${_button('Save', about: '${escaped(binder)}, $name')}')}'
        '${asked == null ? '' : '<p class="muted">A request waits in the binder&#39;s folder until Noted applies it. No Noted applies requests yet.${state.bindings.containsKey(id) ? ' Only chats with your project phrase may ask.' : ''}</p>'}';
  }

  String _connection(ConnectionRecord c) {
    final name = _nameFor(c);
    final created = shownTime(_allowed(c));
    final more = {
      for (final b in found.values)
        if (!c.grants.containsKey(b.binderId)) b.folderId: shownName(b.name),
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
            _granted(c, g.key, g.value, name),
            _requests(c, g.key, g.value, name),
            _taking('Take ${_plain(g.key, status: false)} away', 'grant', {'connection': c.id, 'binder': g.key, 'permission': 'none'}, about: name, stops: 'This connection stops reading and filing in ${escaped(_plain(g.key, status: false))} at once.', yes: 'Take it away'),
          ],
        ].join()}'
        '${more.isEmpty ? '' : _form('grant', {'connection': c.id}, '${_choice('Another binder', 'folder', more)}${_choice('It may', 'permission', _permissions)}${_button('Add', about: name)}')}'
        '${_form('label', {'connection': c.id}, '${_field('Name', (id) => '<input id="$id" name="label" value="${shownName(c.label)}" maxlength="60" required>')}${_button('Rename', about: name)}')}'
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
