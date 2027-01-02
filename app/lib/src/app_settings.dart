// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart' show ContextMenuStyle, DesignMetrics, ToolbarStyle;
import 'package:noted_core/noted_core.dart' show PageStore, binderFileName;

import 'device_storage.dart';
import 'notebook.dart' show defaultPagesDirectory;
import 'save_trouble.dart' show describeError;
import 'sidebar_geometry.dart';

/// The settings file format version this build reads and writes.
const int settingsFormatVersion = 1;

/// Which theme the app uses.
enum ThemeSetting {
  system('system', 'Follow system', ThemeMode.system),
  light('light', 'Light', ThemeMode.light),
  // The dark theme is named Precision; its stored value stays "dark".
  dark('dark', 'Precision', ThemeMode.dark);

  const ThemeSetting(this.value, this.label, this.mode);

  /// How the setting is written in `settings.json`.
  final String value;
  final String label;
  final ThemeMode mode;

  static ThemeSetting? parse(Object? value) {
    for (final s in values) {
      if (s.value == value) return s;
    }
    return null;
  }
}

/// The units a new box that measures starts with. A box keeps its own from then
/// on.
enum UnitSystem {
  metric('metric', 'Metric'),
  imperial('imperial', 'Imperial');

  const UnitSystem(this.value, this.label);

  /// How the setting is written in `settings.json`.
  final String value;
  final String label;

  static UnitSystem? parse(Object? value) => values.where((s) => s.value == value).firstOrNull;
}

/// This device's settings file, `settings.json`: beside `binders.json` on desktop,
/// in `<support>/Noted` on a device.
File defaultSettingsFile() {
  final support = deviceSupportDirectory();
  if (support != null) return File('${support.path}${Platform.pathSeparator}settings.json');
  final pages = defaultPagesDirectory().absolute;
  return File('${pages.parent.path}${Platform.pathSeparator}settings.json');
}

/// Settings that belong to this device, not to the notebook: kept in
/// `settings.json` as `{"format":1,"theme":"system"|"light"|"dark",
/// "toolbar":"tabs"|"contextual","contextMenu":"list"|"radial"}`.
///
/// Fields this build doesn't know are kept when the file is rewritten. A
/// missing, damaged or unreadable file gives the defaults and is left alone
/// until a setting is changed.
///
/// A new profile (no `settings.json`, no [profileMarker] file and no page or
/// binder data in the [profileData] or [profileBinders] folder) starts in
/// Light, and that is saved once. Any other missing theme is Follow system.
class AppSettings extends ChangeNotifier {
  /// Reads [file] (null: settings that aren't saved anywhere). [profileMarker]
  /// is the file whose absence, beside a missing [file], says this is a new
  /// profile (`binders.json`); without it no profile counts as new.
  AppSettings(this.file, {File? profileMarker, Directory? profileData, Directory? profileBinders}) {
    _profileData = profileData;
    _profileBinders = profileBinders;
    _profileMarker = profileMarker;
    _read();
  }

  final File? file;

  /// Told once, in words for the user, when a setting they changed can't be
  /// saved. The write is tried again every [retryAfter]; until it lands nothing
  /// more is said.
  void Function(String message)? onUnsaved;

  @visibleForTesting
  static Duration retryAfter = const Duration(seconds: 30);
  Timer? _retry;
  bool _unsaved = false;

  /// Tries again now, if a setting is not saved.
  void retryUnsaved() {
    if (_unsaved) _write();
  }

  @override
  void dispose() {
    _retry?.cancel();
    super.dispose();
  }

  File? _profileMarker;
  Directory? _profileData;
  Directory? _profileBinders;

  // Light for settings that aren't saved anywhere; a file's own default is
  // Follow system (see [_read]).
  ThemeSetting _theme = ThemeSetting.light;
  ToolbarStyle _toolbar = ToolbarStyle.tabs;
  ContextMenuStyle _contextMenu = ContextMenuStyle.list;

  /// Everything that was in the file, so unknown fields survive a rewrite.
  Map<String, Object?> _raw = {};

  ThemeSetting get theme => _theme;

  ThemeMode get themeMode => _theme.mode;

  /// Which built-in toolbar the canvas shows (`"toolbar"`): Tabs unless
  /// chosen otherwise.
  ToolbarStyle get toolbar => _toolbar;

  set toolbar(ToolbarStyle value) {
    if (value == _toolbar && _raw['toolbar'] == value.value) return;
    _toolbar = value;
    _raw = {..._raw, 'toolbar': value.value};
    notifyListeners();
    _write();
  }

  /// The width of the page tree: the optional `"sidebarWidth"` key, clamped
  /// to the sidebar's range; 264 when it is missing or not a number.
  double get sidebarWidth {
    final v = _raw['sidebarWidth'];
    return v is num && v.isFinite ? clampSidebarWidth(v.toDouble()) : DesignMetrics.sidebarWidth;
  }

  set sidebarWidth(double value) {
    final w = clampSidebarWidth(value);
    if (w == sidebarWidth && _raw['sidebarWidth'] == w) return;
    _raw = {..._raw, 'sidebarWidth': w};
    notifyListeners();
    _write();
  }

  /// How the canvas's context menus are drawn: the list unless Radial was
  /// chosen. Saved as the optional `"contextMenu"` key (`"list"` | `"radial"`);
  /// a missing or unknown value reads as the list.
  ContextMenuStyle get contextMenu => _contextMenu;

  set contextMenu(ContextMenuStyle value) {
    if (value == _contextMenu && _raw['contextMenu'] == _contextMenuValue(value)) return;
    _contextMenu = value;
    _raw = {..._raw, 'contextMenu': _contextMenuValue(value)};
    notifyListeners();
    _write();
  }

  // How the style is written in `settings.json`, whatever the enum's names.
  static String _contextMenuValue(ContextMenuStyle s) => switch (s) {
    ContextMenuStyle.list => 'list',
    ContextMenuStyle.radial => 'radial',
  };

  /// The units a new, empty box that measures starts with (`"newBoxUnits"`): the
  /// Plan box's now. Metric unless Imperial was chosen; a missing or unknown
  /// value reads as Metric. It never changes a box there is.
  UnitSystem get newBoxUnits => UnitSystem.parse(_raw['newBoxUnits']) ?? UnitSystem.metric;

  set newBoxUnits(UnitSystem value) {
    if (_raw['newBoxUnits'] == value.value) return;
    _raw = {..._raw, 'newBoxUnits': value.value};
    notifyListeners();
    _write();
  }

  /// Whether Noted looks for a newer version by itself (`"checkForUpdates"`):
  /// on unless switched off, and off while the settings couldn't be read, which
  /// may have it off. Throws a [SettingsSaveException], with the switch as it
  /// was, if it couldn't be saved.
  bool get checkForUpdates => !_readFailed && _raw['checkForUpdates'] != false;

  set checkForUpdates(bool value) {
    if (checkForUpdates == value) return;
    if (_keep({..._raw, 'checkForUpdates': value})) return;
    throw SettingsSaveException(
      "Noted couldn't save this, so it still ${value ? "doesn't check" : 'checks'} automatically. Try again.",
    );
  }

  /// The build of an update that didn't start here (`"notStartedUpdateBuild"`),
  /// which the automatic check no longer offers. Throws a
  /// [SettingsSaveException] if it is known only until Noted closes.
  int? get notStartedUpdateBuild {
    final v = _raw['notStartedUpdateBuild'];
    return v is int ? v : null;
  }

  set notStartedUpdateBuild(int? value) {
    if (value == null || value == notStartedUpdateBuild) return;
    _raw = {..._raw, 'notStartedUpdateBuild': value};
    notifyListeners();
    if (_readFailed || _writeFile() != null) throw const SettingsSaveException('Noted may offer it again.');
  }

  /// Whether the old copies of Noted were asked about (`"oldCopiesAsked"`):
  /// the band isn't shown again. Throws a [SettingsSaveException], with nothing
  /// changed, if it couldn't be saved.
  bool get oldCopiesAsked => _raw['oldCopiesAsked'] == true;

  set oldCopiesAsked(bool value) {
    if (oldCopiesAsked == value) return;
    if (_readFailed || !_keep({..._raw, 'oldCopiesAsked': value})) {
      throw const SettingsSaveException("Noted couldn't save your answer, so it may ask about the other copies again.");
    }
  }

  /// The folder new top-level pages are created in, as chosen on this device
  /// (`"defaultPageFolder"`), or null for the built-in default.
  String? get defaultPageFolder => _folder('defaultPageFolder');

  set defaultPageFolder(String? value) => _setFolder('defaultPageFolder', value);

  /// The folder new binders are created in (`"defaultBinderFolder"`), or null
  /// for the built-in default.
  String? get defaultBinderFolder => _folder('defaultBinderFolder');

  set defaultBinderFolder(String? value) => _setFolder('defaultBinderFolder', value);

  /// Whether the one-time note about pages that lost AI access (the "page"
  /// value of older versions) has been shown on this device
  /// (`"aiAccessNoteShown"`).
  bool get aiAccessNoteShown => _raw['aiAccessNoteShown'] == true;

  /// Whether the first-start offer of the sample binder is still waiting for an
  /// answer ("gettingStartedOffer"). Set on a new profile only.
  bool get gettingStartedOfferPending => _raw['gettingStartedOffer'] == true;

  /// The offer was answered: it is not made again. False, with the offer still
  /// waiting, if that couldn't be saved.
  bool answerGettingStartedOffer() =>
      !gettingStartedOfferPending || _keep({..._raw}..remove('gettingStartedOffer'));

  // Saves [next] as the settings and then tells the listeners; false, with
  // everything as it was, if it couldn't be written.
  bool _keep(Map<String, Object?> next) {
    final before = _raw;
    _raw = next;
    if (_writeFile() != null) {
      _raw = before;
      return false;
    }
    notifyListeners();
    return true;
  }

  /// The page last opened on this device (`"lastPage"`, its id), shown at the
  /// next start if it is still there; null when none was. Like the notes, never
  /// saved over a file that couldn't be read. Nothing on screen shows it, so
  /// listeners aren't told.
  String? get lastPage {
    final v = _raw['lastPage'];
    return v is String && v.isNotEmpty ? v : null;
  }

  set lastPage(String? value) {
    if (lastPage == value || _readFailed) return;
    _raw = {..._raw, 'lastPage': ?value};
    if (value == null) _raw.remove('lastPage');
    _write();
  }

  /// The file existed but couldn't be read, so what is in memory is only the
  /// defaults. Nothing the app does by itself may save over it; a setting the
  /// user changes is saved on top of what the file holds ([_readAgain]).
  bool _readFailed = false;

  /// Whether a note can be remembered here without replacing a file that
  /// couldn't be read.
  bool get canRememberNotes => !_readFailed;

  set aiAccessNoteShown(bool value) {
    if (aiAccessNoteShown == value || _readFailed) return;
    _raw = {..._raw, 'aiAccessNoteShown': value};
    notifyListeners();
    _writeFile();
  }

  /// How long encrypted boxes stay unlocked without use
  /// (`"encryptedAutoLockSeconds"`, default 5 minutes, at least 30 seconds).
  Duration get encryptedAutoLock => _seconds('encryptedAutoLockSeconds', defaultEncryptedAutoLock, min: 30);

  set encryptedAutoLock(Duration value) => _setSeconds('encryptedAutoLockSeconds', value);

  /// How long a secure copy from an encrypted box stays on the clipboard
  /// (`"secureClipboardClearSeconds"`, default 30 seconds, at least 5).
  Duration get secureClipboardClear => _seconds('secureClipboardClearSeconds', defaultSecureClipboardClear, min: 5);

  set secureClipboardClear(Duration value) => _setSeconds('secureClipboardClearSeconds', value);

  static const Duration defaultEncryptedAutoLock = Duration(minutes: 5);
  static const Duration defaultSecureClipboardClear = Duration(seconds: 30);

  Duration _seconds(String key, Duration fallback, {required int min}) {
    final v = _raw[key];
    return v is int && v >= min ? Duration(seconds: v) : fallback;
  }

  void _setSeconds(String key, Duration value) {
    if (_raw[key] == value.inSeconds) return;
    _raw = {..._raw, key: value.inSeconds};
    notifyListeners();
    _write();
  }

  /// Whether this install has deleted its own leftover keychain items (iOS keeps
  /// them when the app is deleted) (`"keychainCleaned"`). Absent in a file from
  /// an older version, which counts as not yet. Nothing sets it when the file
  /// couldn't be read.
  bool get keychainCleaned => _raw['keychainCleaned'] == true;

  /// Saves the flag and then sets it; false if it could not be saved (or the
  /// file was unreadable), in which case the flag stays unset, so a retry saves
  /// it again.
  bool markKeychainCleaned() {
    if (_readFailed) return false;
    if (keychainCleaned) return true;
    final before = _raw;
    _raw = {..._raw, 'keychainCleaned': true};
    if (_writeFile() == null) return true;
    _raw = before;
    return false;
  }

  // A stored folder, as a path of this container (see [resolveStoredPath]).
  String? _folder(String key) {
    final v = _raw[key];
    return v is String && v.isNotEmpty ? resolveStoredPath(v) : null;
  }

  void _setFolder(String key, String? value) {
    if (_folder(key) == value) return;
    _raw = {..._raw};
    if (value == null) {
      _raw.remove(key);
    } else {
      _raw[key] = storedPath(value);
    }
    notifyListeners();
    _write();
  }

  set theme(ThemeSetting value) {
    if (value == _theme && _raw['theme'] == value.value) return;
    _theme = value;
    _raw = {..._raw, 'theme': value.value};
    notifyListeners();
    _write();
  }

  /// Whether the default pages folder or the built-in binders folder already
  /// holds page or binder data: a page file, a link, or a direct subfolder
  /// with a binder file (a binder is a folder of any name). Each folder is
  /// listed once, one level, and only for a profile with neither file. A
  /// missing folder is no evidence; a folder that exists but can't be listed
  /// (or any error) counts as data, so nothing is chosen for someone who
  /// already has some.
  bool _profileHasData() =>
      _folderHasData(_profileData, pages: true) || _folderHasData(_profileBinders, pages: false);

  bool _folderHasData(Directory? dir, {required bool pages}) {
    if (dir == null) return false;
    try {
      if (!dir.existsSync()) return false;
      for (final e in dir.listSync(followLinks: false)) {
        // A link is not followed: what it points at is unknown, so it counts.
        if (e is Link) return true;
        if (pages && e is File && e.path.endsWith(PageStore.extension)) return true;
        if (e is Directory &&
            File('${e.path}${Platform.pathSeparator}$binderFileName').existsSync()) {
          return true;
        }
      }
      return false;
    } on Object {
      return true;
    }
  }

  void _read() {
    final f = file;
    if (f == null) return;
    try {
      if (!f.existsSync()) {
        // A new profile is Light, saved once so the next launch (which finds
        // binders.json by then) keeps it. Where binders.json exists already,
        // nobody chose a theme: Follow system, and nothing is written.
        final marker = _profileMarker;
        if (marker != null && !marker.existsSync() && !_profileHasData()) {
          _theme = ThemeSetting.light;
          _raw = {'gettingStartedOffer': true};
          _writeFile();
        } else {
          _theme = ThemeSetting.system;
        }
        return;
      }
      final json = jsonDecode(f.readAsStringSync());

      if (json is! Map<String, dynamic>) {
        _readFailed = true;
        _theme = ThemeSetting.system;
        return;
      }

      _take(Map<String, Object?>.of(json));
    } on Object {
      // Damaged: use the defaults; the file stays as it is.
      _readFailed = true;
      _raw = {};
      _theme = ThemeSetting.system;
      _toolbar = ToolbarStyle.tabs;
      _contextMenu = ContextMenuStyle.list;
    }
  }

  // Saves what the user changed; a failure is said once and tried again.
  void _write() {
    _retry?.cancel();
    _retry = null;
    final error = _writeFile();
    final said = _unsaved;
    _unsaved = error != null;
    if (error == null) return;
    _retry = Timer(retryAfter, _write);
    if (said) return;
    onUnsaved?.call(
      "Noted can't save its settings: ${describeError(error)}. What you changed is lost when Noted closes, unless it can be saved before that. Noted keeps trying.",
    );
  }

  void _take(Map<String, Object?> json) {
    _raw = json;
    _theme = ThemeSetting.parse(json['theme']) ?? ThemeSetting.system;
    _toolbar = ToolbarStyle.parse(json['toolbar']) ?? ToolbarStyle.tabs;
    _contextMenu = switch (json['contextMenu']) {
      'radial' => ContextMenuStyle.radial,
      _ => ContextMenuStyle.list,
    };
  }

  // What a file that couldn't be read holds now, to save the changes made since
  // on top of; throws if it still can't be read, and nothing may be saved over
  // it. A damaged or missing one has nothing to keep, but it may have had the
  // automatic check off, so that stays off until it is switched on.
  static Map<String, Object?> _readAgain(File f) {
    final List<int> bytes;
    try {
      bytes = f.readAsBytesSync();
    } on PathNotFoundException {
      return {'checkForUpdates': false};
    }
    try {
      if (jsonDecode(utf8.decode(bytes)) case final Map<String, dynamic> json) return json;
    } on FormatException {
      // Damaged.
    }
    return {'checkForUpdates': false};
  }

  // Returns why the file couldn't be written, or null. Fields this build doesn't
  // use are written back as they were read, except the old "aiConnections",
  // which nothing reads any more and which is dropped on a save.
  Object? _writeFile() {
    final f = file;
    if (f == null) return null;
    final unread = _readFailed;
    final Map<String, Object?> kept;
    try {
      kept = unread ? _readAgain(f) : const {};
    } on FileSystemException catch (e) {
      debugPrint('Noted: could not save settings: the file still cannot be read: $e');
      return e;
    }
    final next = {...kept, ..._raw};
    final format = next['format'];
    next['format'] = format is int ? format : settingsFormatVersion;
    if (!unread || next['theme'] == null) next['theme'] = _theme.value;
    next.remove('aiConnections');
    // The folders are saved in the stored form (an old absolute one is converted
    // here, at the first save after the change).
    for (final k in const ['defaultPageFolder', 'defaultBinderFolder']) {
      final v = next[k];
      if (v is String && v.isNotEmpty) next[k] = storedPath(resolveStoredPath(v));
    }
    try {
      f.parent.createSync(recursive: true);
      final tmp = File('${f.path}.tmp');
      tmp.writeAsStringSync(jsonEncode(next), flush: true);
      tmp.renameSync(f.path);
    } on Object catch (e) {
      debugPrint('Noted: could not save settings: $e');
      return e;
    }
    if (!unread) {
      _raw = next;
      return null;
    }
    _readFailed = false;
    _take(next);
    notifyListeners();
    return null;
  }
}

/// The settings file couldn't be written; [message] is fit to show the user.
class SettingsSaveException implements Exception {
  const SettingsSaveException(this.message);

  final String message;

  @override
  String toString() => message;
}
