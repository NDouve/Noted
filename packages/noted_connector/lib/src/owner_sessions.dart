// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'store.dart';
import 'tokens.dart';

/// The owner's browser sessions, in memory only: a restart, and so a new owner
/// key, ends them all.
final class OwnerSessions {
  OwnerSessions(this._store, this._clock);

  final ConnectorStore _store;
  final DateTime Function() _clock;

  static const Duration life = Duration(minutes: 30);
  static const int _kept = 16;
  static const int _formsKept = 64;

  final Map<String, OwnerSession> _byHash = {};
  final String _formKey = newToken();

  /// A new session if [key] is the owner key, else null. [old] is the cookie the
  /// browser had, whose session ends.
  ({String cookie, OwnerSession session})? open(String key, {String? old}) {
    if (!sameText(hashOf(key), _store.state.ownerHash)) return null;
    if (old != null) _byHash.remove(hashOf(old));
    final cookie = newToken();
    final session = _byHash[hashOf(cookie)] = OwnerSession._(_clock().add(life));
    while (_byHash.length > _kept) {
      _byHash.remove(_byHash.keys.first);
    }
    return (cookie: cookie, session: session);
  }

  /// The live session of [cookie].
  OwnerSession? of(String? cookie) {
    if (cookie == null) return null;
    final session = _byHash[hashOf(cookie)];
    if (session == null || _clock().isBefore(session._ends)) return session;
    _byHash.remove(hashOf(cookie));
    return null;
  }

  /// The value in a sign-in form for the browser [visit], a random cookie:
  /// nothing is kept for it, so a stranger's visits never push the owner's out.
  String signInForm(String visit) => macOf(_formKey, visit);

  bool isSignInForm(String visit, String value) => sameText(value, signInForm(visit));
}

/// That a change was saved: the part of the setup page it is said in, and the
/// text.
typedef Saved = ({String place, String text});

/// One signed-in browser.
final class OwnerSession {
  OwnerSession._(this._ends);

  final DateTime _ends;
  final Set<String> _forms = {};

  /// The value of a new form. It works once.
  String newForm() {
    final value = newToken();
    _forms.add(value);
    if (_forms.length > OwnerSessions._formsKept) _forms.remove(_forms.first);
    return value;
  }

  bool useForm(String value) => _forms.remove(value);

  Saved? _saved;

  /// Keeps what the next setup page says of the change that was just made.
  void tell(Saved saved) => _saved = saved;

  /// What [tell] kept, once.
  Saved? takeSaved() {
    final saved = _saved;
    _saved = null;
    return saved;
  }
}
