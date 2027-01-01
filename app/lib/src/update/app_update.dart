// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The one owner of the app's own updating: when it looks, the click, the
// hand-over to the setup around the normal exit, and the start afterwards.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';

import '../app_settings.dart';
import '../app_version.dart';
import 'old_copies.dart';
import 'old_copies_run.dart';
import 'update_document.dart';
import 'update_feed.dart';
import 'update_file.dart';
import 'update_run.dart';
import 'update_test_hook.dart';
import 'update_windows.dart';

/// The updater of a Windows copy; null elsewhere. [close] posts the window's
/// close request, so the normal exit runs.
AppUpdate? createAppUpdate({
  required UpdateDocument document,
  required AppSettings settings,
  required Future<void> Function() close,
}) {
  if (!Platform.isWindows) return null;
  // A constant: a build without the define holds none of the test hook.
  if (updateTestDefine != '') {
    return createHookedUpdate(document: document, settings: settings, close: close);
  }
  final keys = updateKeys();
  final system = WindowsUpdateSystem();
  return AppUpdate(
    document: document,
    settings: settings,
    system: system,
    feed: UpdateFeed(keys: keys),
    oldCopiesScript: oldCopiesScriptOf(system),
    close: close,
  );
}

/// The script of old copies, as Windows runs it for this installed copy.
OldCopiesScript oldCopiesScriptOf(UpdateSystem system) =>
    PowerShellScript(systemDirectory: windowsSystemDirectory, programDirectory: () => system.programDirectory);

enum UpdateState { idle, offered, downloading, restarting, failed }

/// What "Check for updates" found.
enum UpdateAnswer { cannot, found, none, failed }

class UpdateTimes {
  const UpdateTimes({
    this.firstCheck = const Duration(seconds: 30),
    this.every = const Duration(hours: 24),
    this.ready = const Duration(seconds: 60),
    this.readyPoll = const Duration(milliseconds: 100),
    this.close = const Duration(seconds: 10),
    this.reopen = const Duration(seconds: 20),
  });

  /// From the first load to the first automatic check, and between checks.
  final Duration firstCheck;
  final Duration every;

  /// How long the setup has to say it is ready, and how often it and the end of
  /// the setup are looked for.
  final Duration ready;
  final Duration readyPoll;

  /// How long the close request has to reach the app.
  final Duration close;

  /// How long reopening the page may take before the start counts anyway.
  final Duration reopen;
}

const String _unsaved = "Not updated: some of your changes aren't saved yet.";
const String _notDownloaded = "Not updated: the update couldn't be downloaded.";
const String _notChecked = "Not updated: the download didn't pass its check.";
const String _notRun = "Not updated: Windows didn't let the new version's setup run.";
const String _notPrepared = "Not updated: Noted couldn't prepare the update.";
const String _notClosed = "Not updated: Noted didn't close.";
const String _notWhileMoving = 'Not updated: old copies of Noted are still being removed.';
const String _notWritten = "Not updated: Noted couldn't write to the disk.";

/// The sentence for a code of `ready` or `result.json`.
String _sentenceOf(String code) => switch (code) {
  'not-started' => "Not updated: the new version didn't start, so you have the old one back.",
  'busy-window' => 'Not updated: another Noted window is open.',
  'busy-server' => "Not updated: the AI server is using Noted's files.",
  'busy-setup' => 'Not updated: another Noted setup is running.',
  'unsaved' => _unsaved,
  _ => "Not updated: the new version couldn't be installed.",
};

class _Stop implements Exception {
  const _Stop(this.message);

  final String message;
}

// A setup that was started and may still be waiting.
class _HandOver {
  _HandOver(this.folder, this.process);

  final String folder;
  final RunningSetup process;
  bool ready = false;
}

class AppUpdate extends ChangeNotifier {
  AppUpdate({
    required this.document,
    required this.settings,
    required this.system,
    required this.feed,
    required this.close,
    this.times = const UpdateTimes(),
    this.oldCopiesScript,
    this.oldCopiesLimits = const OldCopiesLimits(),
    Future<AppVersion?> Function()? version,
    Future<void> Function()? firstFrame,
  }) : _loadVersion = version ?? loadAppVersion,
       _firstFrame = firstFrame ?? _endOfFrame;

  final UpdateDocument document;
  final AppSettings settings;
  final UpdateSystem system;
  final UpdateFeed feed;
  final Future<void> Function() close;
  final UpdateTimes times;
  final OldCopiesScript? oldCopiesScript;
  final OldCopiesLimits oldCopiesLimits;

  /// Old copies of Noted and the AI server's refresh: an installed copy's.
  late final OldCopies oldCopies = OldCopies(
    script: oldCopiesScript,
    settings: settings,
    installed: () => isInstalledCopy(system),
    limits: oldCopiesLimits,
  )..addListener(_changed);
  final Future<AppVersion?> Function() _loadVersion;
  final Future<void> Function() _firstFrame;

  static Future<void> _endOfFrame() => WidgetsBinding.instance.endOfFrame;

  UpdateState _state = UpdateState.idle;
  UpdateState get state => _state;

  UpdateOffer? _offer;

  /// The newer version the button offers; null for none.
  UpdateVersion? get offered => _offer?.release.version;

  UpdateVersion? _installed;

  /// The running version, once read.
  UpdateVersion? get installed => _installed;

  bool _canUpdate = false;

  /// Whether this copy can update itself (known after [start] began).
  bool get canUpdate => _canUpdate;

  bool get working => _state == UpdateState.downloading || _state == UpdateState.restarting;

  /// The download, 0 to 100.
  int get percent => _percent;
  int _percent = 0;

  /// The last sentence shown; empty for none.
  String get message => _message;
  String _message = '';
  String? _notice;

  /// The sentence still to be shown, once.
  String? takeNotice() {
    final notice = _notice;
    _notice = null;
    return notice;
  }

  /// Whether the start after an update, or any start, is done with.
  bool get started => _started;
  bool _started = false;

  // The close requests being answered now: a second one can arrive while a
  // question of the first is open.
  int _exits = 0;
  bool get _exiting => _exits > 0;
  // Why [mayExit] refused.
  String? _refusal;
  bool _disposed = false;
  // Counts the clicks and give-ups: a click that is no longer the newest stops.
  int _attempt = 0;
  _HandOver? _handOver;
  // Every setup started that may still run, given up or not.
  final _setups = <RunningSetup>[];
  Timer? _first;
  Timer? _again;
  Timer? _closeWatch;
  Future<void>? _checking;

  void _set(UpdateState state, {String? message}) {
    _state = state;
    if (message != null) {
      _message = message;
      _notice = message.isEmpty ? null : message;
    }
    _changed();
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _first?.cancel();
    _again?.cancel();
    _closeWatch?.cancel();
    for (final setup in _setups) {
      setup.stopWatching();
    }
    oldCopies.dispose();
    super.dispose();
  }

  // Starting -----------------------------------------------------------------

  /// Run once the first load has ended or shown its error. [afterUpdate]: the
  /// setup started this process, so the page it was on is opened again.
  Future<void> start({required bool afterUpdate}) async {
    final version = await _loadVersion();
    _installed = version == null ? null : UpdateVersion.parse(version.name, version.build);
    _canUpdate = _installed != null && feed.keys.isNotEmpty && isInstalledCopy(system);
    final r = _canUpdate ? system.updateDirectory : null;
    if (r != null) _readResult(joinPath(r, 'result.json'));
    final returnFile = r == null || !afterUpdate ? null : joinPath(r, 'return.json');
    // Read before the page is reopened, which removes the file.
    final updated = returnFile != null && _leadsHere(returnFile);
    _changed();
    await _firstFrame();
    if (document.loadError == null) {
      await _reopen(returnFile);
    } else if (returnFile != null) {
      unawaited(document.loadSucceeded.then((_) => _reopen(returnFile)));
    }
    _deleteTrial();
    // Neither holds up the start, and no exit waits for them.
    if (updated) unawaited(oldCopies.refresh());
    if (oldCopies.available && !settings.oldCopiesAsked) {
      unawaited(
        document.loadSucceeded.then((_) {
          if (!_disposed) unawaited(oldCopies.look());
        }),
      );
    }
    _started = true;
    _changed();
    if (_canUpdate) {
      unawaited(
        document.loadSucceeded.then((_) {
          if (_disposed) return;
          _first = Timer(times.firstCheck, () => unawaited(_automaticCheck()));
          _again = Timer.periodic(times.every, (_) => unawaited(_automaticCheck()));
        }),
      );
    }
  }

  // Whether the update that started this process was to the running version.
  bool _leadsHere(String returnFile) {
    final text = readSmall(returnFile);
    if (text == null || _installed == null) return false;
    try {
      final json = jsonDecode(text);
      return json is Map && json['to'] == '${_installed!.name}-build${_installed!.build}';
    } on FormatException {
      return false;
    }
  }

  void _readResult(String path) {
    final text = readSmall(path);
    if (text == null) return;
    removeIfThere(path);
    try {
      final json = jsonDecode(text);
      if (json is! Map) return;
      final result = json['result'];
      if (result is! String || result == 'updated') return;
      final build = json['build'];
      var message = _sentenceOf(result);
      if (result == 'not-started' && build is int) {
        try {
          settings.notStartedUpdateBuild = build;
        } on SettingsSaveException catch (e) {
          message = '$message ${e.message}';
        }
      }
      _set(_state, message: message);
    } on FormatException {
      // Not a result.
    }
  }

  Future<void> _reopen(String? returnFile) async {
    if (returnFile == null) return;
    final text = readSmall(returnFile);
    if (text == null) return;
    try {
      final json = jsonDecode(text);
      if (json is Map) {
        final page = json['page'];
        final cover = json['cover'];
        await document
            .show(page: page is String ? page : null, cover: cover is String ? cover : null)
            .timeout(times.reopen);
      }
    } on Object {
      // A page that can't be opened is skipped.
    }
    removeIfThere(returnFile);
  }

  // The new version's only signal to the setup that it has started.
  void _deleteTrial() => removeIfThere(joinPath(parentOf(system.runningExe), '.update-trial'));

  // Looking ------------------------------------------------------------------

  Future<void> _automaticCheck() async {
    if (!settings.checkForUpdates) return;
    await _check(automatic: true);
  }

  /// Help's "Check for updates".
  Future<UpdateAnswer> checkNow() async {
    if (!_canUpdate) return UpdateAnswer.cannot;
    if (working) return UpdateAnswer.found;
    try {
      await _checking;
      await _check(automatic: false);
    } on Object {
      return UpdateAnswer.failed;
    }
    return _offer == null ? UpdateAnswer.none : UpdateAnswer.found;
  }

  Future<void> _check({required bool automatic}) {
    final running = _checking;
    if (running != null || working) return running ?? Future<void>.value();
    final check = () async {
      try {
        var offer = await feed.find(_installed!);
        // A build that didn't start here is offered only when asked for.
        if (automatic && offer?.release.version.build == settings.notStartedUpdateBuild) offer = null;
        if (working || _disposed) return;
        _offer = offer;
        if (offer == null) {
          _set(UpdateState.idle);
        } else if (_state != UpdateState.failed) {
          _set(UpdateState.offered);
        } else {
          _changed();
        }
      } on Object {
        if (!automatic) rethrow; // an automatic check that fails is silent
      }
    }();
    _checking = check;
    return check.whenComplete(() => _checking = null);
  }

  // The click ----------------------------------------------------------------

  /// Until the window closes, a failure leaves Noted open and nothing changed.
  Future<void> update() async {
    final offer = _offer;
    if (offer == null || working || _exiting) return;
    // The move holds the lock a setup needs.
    if (oldCopies.moving) {
      _set(UpdateState.failed, message: _notWhileMoving);
      return;
    }
    final attempt = ++_attempt;
    bool current() => attempt == _attempt && !_disposed;
    _percent = 0;
    _set(UpdateState.downloading, message: '');
    String? folder;
    String? returnFile;
    try {
      final UpdateFile file;
      try {
        file = await feed.check(offer.release, _installed!);
      } on UpdateRefused {
        throw const _Stop(_notChecked);
      } on Object {
        throw const _Stop(_notDownloaded);
      }
      if (!current()) return;
      folder = newAttemptFolder(system);
      final part = File(joinPath(folder, 'setup.part'));
      try {
        await feed.download(offer.release, file, part, (percent) {
          _percent = percent;
          _changed();
        });
      } on Object {
        throw const _Stop(_notDownloaded);
      }
      part.renameSync(joinPath(folder, 'setup.exe'));
      if (!current()) return;
      await document.commitAndFlush();
      if (!await document.allSaved()) throw const _Stop(_unsaved);
      if (!current()) return;
      returnFile = joinPath(system.updateDirectory!, 'return.json');
      writeWhole(
        returnFile,
        asciiJson({
          if (document.coverPath case final cover?) 'cover': cover else 'page': document.pageId,
          'from': '${_installed!.name}-build${_installed!.build}',
          'to': '${file.version.name}-build${file.version.build}',
        }),
      );
      final RunningSetup? process;
      try {
        process = await startCheckedSetup(
          system,
          folder: folder,
          size: file.size,
          sha256: file.sha256,
          wanted: () => current() && !_exiting,
          poll: times.readyPoll,
        );
      } on SetupChanged {
        throw const _Stop(_notChecked);
      } on Object {
        throw const _Stop(_notRun);
      }
      if (process == null) {
        removeIfThere(returnFile);
        if (current()) _set(UpdateState.offered);
        return;
      }
      _setups
        ..removeWhere((setup) => setup.ended)
        ..add(process);
      final handOver = _handOver = _HandOver(folder, process);
      final answer = await _ready(handOver, current);
      if (!current()) return;
      if (answer != 'ok') {
        throw _Stop(switch (answer) {
          null => _notRun,
          'refused' => _notPrepared,
          _ => _sentenceOf(answer),
        });
      }
      handOver.ready = true;
      _set(UpdateState.restarting);
      // An exit the user began meanwhile takes the hand-over from here.
      if (_exiting) return;
      _closeWatch = Timer(times.close, () => _giveUp(_notClosed));
      await close();
    } on _Stop catch (stop) {
      if (current()) _giveUp(stop.message, returnFile: returnFile, folder: folder);
    } on Object {
      if (current()) _giveUp(_notPrepared, returnFile: returnFile, folder: folder);
    }
  }

  // `U\ready` as the setup writes it; null when it ends or takes too long
  // without.
  Future<String?> _ready(_HandOver handOver, bool Function() current) async {
    final path = joinPath(handOver.folder, 'ready');
    var left = times.ready.inMicroseconds ~/ times.readyPoll.inMicroseconds;
    while (current()) {
      final ended = handOver.process.ended;
      final answer = readSmall(path);
      if (answer != null) return answer;
      if (ended || left-- <= 0) return null;
      await Future<void>.delayed(times.readyPoll);
    }
    return null;
  }

  // Every way of giving up once a setup was started tells it to stop.
  void _giveUp(String message, {String? returnFile, String? folder}) {
    _attempt++;
    _closeWatch?.cancel();
    final handOver = _handOver;
    _handOver = null;
    if (handOver != null) _tell(handOver.folder, 'cancel', '');
    final r = system.updateDirectory;
    if (r != null) removeIfThere(joinPath(r, 'return.json'));
    // The download that failed, or can't be started.
    if (handOver == null && folder != null) {
      removeIfThere(joinPath(folder, 'setup.part'));
      removeIfThere(joinPath(folder, 'setup.exe'));
    }
    _set(UpdateState.failed, message: message);
  }

  bool _tell(String folder, String name, String text) {
    try {
      writeWhole(joinPath(folder, name), text);
      return true;
    } on FileSystemException {
      // The setup then ends without a change once Noted has.
      return false;
    }
  }

  // The normal exit ------------------------------------------------------------

  /// The app was asked to close.
  void exitStarted() {
    _exits++;
    _closeWatch?.cancel();
  }

  /// The user chose to stay, or the exit failed. The update is called off only
  /// when no other exit is still under way.
  void exitCancelled() {
    if (_exits > 0) _exits--;
    if (_exiting) return;
    final why = _refusal ?? _unsaved;
    _refusal = null;
    if (_handOver != null) _giveUp(why);
  }

  /// Asked before anything is ended for good: whether the exit may go on. A
  /// ready setup is told `abort` here, which [beforeExit] makes `install`. A
  /// disk that can't take that keeps Noted open, rather than end it with a
  /// setup that hears nothing; and if only the later write fails, `abort`
  /// stands and the old Noted is started again. Always true without a ready
  /// setup.
  ///
  /// [beforeSave]: the first question, before the notebook is made ready to close.
  /// A setup that isn't ready yet may still get so while it saves.
  bool mayExit({bool beforeSave = false}) {
    final handOver = _handOver;
    if (handOver == null) return true;
    if (!handOver.ready) {
      if (!beforeSave) _attempt++; // It stays unready, and [beforeExit] calls it off.
      return true;
    }
    if (_tell(handOver.folder, 'closing', 'abort')) {
      _refusal = null;
      return true;
    }
    _refusal = _notWritten;
    return false;
  }

  /// The last thing before the app says it will exit: tells a waiting setup
  /// whether to install. Saves nothing and never throws.
  Future<void> beforeExit() async {
    final handOver = _handOver;
    if (handOver != null) {
      if (!handOver.ready) {
        _attempt++;
        _tell(handOver.folder, 'cancel', '');
      } else {
        var saved = false;
        try {
          saved = await document.allSaved();
        } on Object {
          // Can't tell: nothing is installed.
        }
        _tell(handOver.folder, 'closing', saved ? 'install' : 'abort');
      }
    }
    _deleteTrial();
  }
}
