// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Old copies of Noted on this PC, and the AI server's refresh after an update.
// old-copies.ps1 does all the work; here are its answers, read strictly, and
// what the band and the dialog show.
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../app_settings.dart';
import 'old_copies_run.dart';

/// A shortcut or a file association that opens another noted.exe.
class OldOpen {
  const OldOpen({required this.kind, required this.name, required this.where, required this.target});

  final String kind;
  final String name;
  final String where;
  final String target;
}

class OldList {
  const OldList({required this.copies, required this.opens, required this.token, required this.json});

  final List<String> copies;
  final List<OldOpen> opens;
  final String token;

  /// The answer as read, for the test build's hook.
  final Map<String, Object?> json;

  bool get isEmpty => copies.isEmpty && opens.isEmpty;
}

class OldMove {
  const OldMove({
    required this.result,
    required this.moved,
    required this.removed,
    required this.left,
    required this.json,
  });

  final String result;
  final List<OldOpen> moved;
  final List<String> removed;
  final List<({String path, String why})> left;
  final Map<String, Object?> json;
}

// Anything not in the contract is a failure: each reader throws.
T _fail<T>() => throw const FormatException('not an answer');

Map<String, Object?> _object(Object? value, Set<String> keys) {
  if (value is! Map<String, Object?> || value.length != keys.length || !value.keys.every(keys.contains)) {
    return _fail();
  }
  return value;
}

List<T> _list<T>(Object? value, T Function(Object?) each) => value is List ? [for (final v in value) each(v)] : _fail();

final _control = RegExp(r'[\x00-\x1f\x7f]');

String _text(Object? value) => value is String && value.isNotEmpty && !_control.hasMatch(value) ? value : _fail();

String _oneOf(Object? value, Set<String> allowed) => value is String && allowed.contains(value) ? value : _fail();

OldOpen _open(Object? value) {
  final o = _object(value, const {'kind', 'name', 'where', 'target'});
  final kind = _oneOf(o['kind'], const {'shortcut', 'association'});
  final where = kind == 'shortcut' ? const {'desktop', 'startmenu', 'startup', 'taskbar'} : const {''};
  return OldOpen(kind: kind, name: _text(o['name']), where: _oneOf(o['where'], where), target: _text(o['target']));
}

T? _read<T>(List<int>? bytes, T Function(Object?) parse) {
  // UTF-8 with no byte order mark.
  if (bytes == null || (bytes.isNotEmpty && bytes.first == 0xEF)) return null;
  try {
    return parse(jsonDecode(utf8.decode(bytes)));
  } on FormatException {
    return null;
  }
}

OldList? parseOldList(List<int>? bytes) => _read(bytes, (value) {
  final o = _object(value, const {'copies', 'opens', 'token'});
  final token = _text(o['token']);
  if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(token)) _fail<void>();
  return OldList(
    copies: _list(o['copies'], (c) => _text(_object(c, const {'path'})['path'])),
    opens: _list(o['opens'], _open),
    token: token,
    json: o,
  );
});

OldMove? parseOldMove(List<int>? bytes) => _read(bytes, (value) {
  final o = _object(value, const {'result', 'moved', 'removed', 'left'});
  return OldMove(
    result: _oneOf(o['result'], const {'done', 'changed', 'busy', 'failed'}),
    moved: _list(o['moved'], _open),
    removed: _list(o['removed'], _text),
    left: _list(o['left'], (l) {
      final left = _object(l, const {'path', 'why'});
      final why = _oneOf(left['why'], const {'open', 'link', 'files', 'readonly', 'opened', 'failed'});
      return (path: _text(left['path']), why: why);
    }),
    json: o,
  );
});

String? parseRefresh(List<int>? bytes) => _read(bytes, (value) {
  final o = _object(value, const {'result'});
  return _oneOf(o['result'], const {'none', 'current', 'updated', 'left', 'failed'});
});

/// What a move that didn't finish is called in the dialog.
enum OldCopiesNote { none, changed, busy, failed, unfinished }

class OldCopiesLimits {
  const OldCopiesLimits({
    this.list = const Duration(minutes: 1),
    this.move = const Duration(minutes: 5),
    this.refresh = const Duration(minutes: 5),
  });

  final Duration list;
  final Duration move;
  final Duration refresh;
}

const String serverNotUpdated = "The AI server couldn't be updated. Noted works as before.";

class OldCopies extends ChangeNotifier {
  OldCopies({
    required this.script,
    required this.settings,
    required this.installed,
    this.limits = const OldCopiesLimits(),
  });

  final OldCopiesScript? script;
  final AppSettings settings;
  final OldCopiesLimits limits;
  final bool Function() installed;

  /// Only an installed copy runs the script, or offers to.
  late final bool available = script != null && installed();

  /// The last list; null before one and after one that couldn't be read.
  OldList? get found => _found;
  OldList? _found;

  bool get looking => _looking != null;
  Future<void>? _looking;

  bool get moving => _moving;
  bool _moving = false;

  /// A finished move, until the dialog that showed it is closed.
  OldMove? get outcome => _outcome;
  OldMove? _outcome;

  OldCopiesNote get note => _note;
  OldCopiesNote _note = OldCopiesNote.none;

  // Also when the settings couldn't keep it.
  bool _answered = false;

  /// Whether the band has something to ask.
  bool get offer => available && !_answered && !settings.oldCopiesAsked && !_moving && _found?.isEmpty == false;

  /// Whether a move, or its result, is still to be shown: nothing is looked up
  /// again over it.
  bool get kept => _moving || _outcome != null || _note != OldCopiesNote.none;

  /// The refresh's answer (`failed` also when there was none); null before.
  String? get refreshResult => _refreshResult;
  String? _refreshResult;
  String? _notice;

  /// The sentence still to be shown, once.
  String? takeNotice() {
    final notice = _notice;
    _notice = null;
    return notice;
  }

  bool _disposed = false;

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  Future<void> look() {
    if (!available) return Future.value();
    final running = _looking;
    if (running != null) return running;
    _note = OldCopiesNote.none;
    _found = null;
    final look = () async {
      final found = parseOldList(await script!.run(const ['-List'], limits.list));
      _found = found;
      _looking = null;
      _changed();
    }();
    _looking = look;
    _changed();
    return look;
  }

  /// The button: does nothing without a list to name.
  Future<OldMove?> move() async {
    final list = _found;
    if (!available || _moving || list == null) return null;
    _moving = true;
    _note = OldCopiesNote.none;
    _changed();
    final answer = parseOldMove(await script!.run(['-Move', '-Token', list.token], limits.move));
    switch (answer?.result) {
      case 'done':
        _outcome = answer;
        _found = null;
        try {
          settings.oldCopiesAsked = true;
        } on SettingsSaveException {
          // Closing the dialog tries again, and says so.
        }
      case 'changed':
        await look();
        _note = OldCopiesNote.changed;
      case 'busy':
        _note = OldCopiesNote.busy;
      case 'failed':
        _note = OldCopiesNote.failed;
      default:
        // The list may be out of date by now, and the script may still run.
        _found = null;
        _note = OldCopiesNote.unfinished;
    }
    _moving = false;
    _changed();
    return answer;
  }

  /// "Not now", or the dialog was closed: the band isn't shown again. A result
  /// that was on screen is done with; a move still running sets its own later.
  /// An answer that couldn't be saved is said, where there was something to answer.
  void answered() {
    final asked = offer || kept;
    _answered = true;
    try {
      settings.oldCopiesAsked = true;
    } on SettingsSaveException catch (e) {
      if (asked) _notice = e.message;
    }
    _outcome = null;
    _note = OldCopiesNote.none;
    _changed();
  }

  /// After an update: brings an installed AI server up to this version. None is
  /// installed by it, and only a failure says anything.
  Future<void> refresh() async {
    if (!available) return;
    final result = parseRefresh(await script!.run(const ['-RefreshServer'], limits.refresh)) ?? 'failed';
    _refreshResult = result;
    if (result == 'failed') _notice = serverNotUpdated;
    _changed();
  }
}
