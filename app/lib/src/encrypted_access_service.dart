// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_auth/local_auth.dart';
import 'package:noted_box_encrypted/noted_box_encrypted.dart';

import 'app_settings.dart';
import 'search_scope.dart';
import 'secure_clipboard.dart';
import 'window_channel.dart';

/// The prefix of every remembered encrypted-box KEK in secure storage.
const String rememberedKekPrefix = 'noted.enc.kek.';

/// The app's side of the encrypted box ([EncryptedBoxAccess]): scopes from the
/// notebook, remembered KEKs in the OS's secure storage behind biometrics or
/// the device PIN, the secure clipboard, screen-capture protection while a box
/// is unlocked, and the relock triggers (0009):
///
/// - [AppSettings.encryptedAutoLock] without a pointer or key event;
/// - the app hidden or paused, and inactive on iOS and Android;
/// - quit ([quit]);
/// - the `noted.encrypted.lockAll` command ([lockAllNow]).
///
/// It never sees plaintext or a data key.
class EncryptedAccessService with WidgetsBindingObserver implements EncryptedBoxAccess {
  EncryptedAccessService({
    required this.currentPageId,
    required this.binderIdOfPage,
    required this.binderTitle,
    required this.searchScope,
    required this.disallowedBoxTypes,
    this.settings,
    FlutterSecureStorage? storage,
    Future<bool> Function(String reason)? authenticate,
    SecureClipboard? clipboard,
    Future<void> Function(bool excluded)? setCaptureExcluded,
    TargetPlatform? platform,
    bool? web,
    this.androidSdk,
  }) : _storage = storage ?? _defaultStorage,
       _authenticate = authenticate ?? _localAuth,
       _setCaptureExcluded = setCaptureExcluded ?? setWindowCaptureExcluded,
       platform = platform ?? defaultTargetPlatform,
       web = web ?? kIsWeb {
    this.clipboard =
        clipboard ??
        SecureClipboard(
          platform: clipboardPlatformOf(this.platform, web: this.web),
          timeout: () => settings?.secureClipboardClear ?? AppSettings.defaultSecureClipboardClear,
        );
  }

  // The same keychain options as the Microsoft refresh token
  // (SecureTokenStore): this-device-only on iOS, kept out of Android backups.
  static const FlutterSecureStorage _defaultStorage = FlutterSecureStorage(
    aOptions: AndroidOptions(resetOnError: true),
    iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock_this_device),
    mOptions: MacOsOptions(usesDataProtectionKeychain: false),
  );

  static Future<bool> _localAuth(String reason) =>
      LocalAuthentication().authenticate(localizedReason: reason, persistAcrossBackgrounding: false);

  /// The open page's id, or null.
  final String? Function() currentPageId;

  /// The id of the binder holding a page, or null for a standalone page.
  final String? Function(String pageId) binderIdOfPage;

  /// A binder's title by its id, or null when it isn't open.
  final String? Function(String binderId) binderTitle;

  /// What the notebook can read now (the pages of a scope come from it).
  final SearchScope Function() searchScope;

  /// The box types page [pageId] doesn't allow (its own choice and the ones
  /// it inherits, 0111, 0166). A page that disallows the encrypted box is
  /// unsupported data to it: scope discovery never reads it.
  final Set<String> Function(String pageId) disallowedBoxTypes;

  /// The auto-lock and clipboard-clear settings; the defaults when null.
  final AppSettings? settings;
  final FlutterSecureStorage _storage;
  final Future<bool> Function(String reason) _authenticate;
  final Future<void> Function(bool excluded) _setCaptureExcluded;

  final TargetPlatform platform;
  final bool web;

  /// The secure clipboard (its countdown is shown by the app).
  late final SecureClipboard clipboard;

  /// Returns the window's context for the module's dialogs; set by the app.
  BuildContext? Function()? dialogContextOf;

  /// The Android API level, once known (null elsewhere and until read at
  /// [start]).
  int? androidSdk;

  final LockPulse _lockAll = LockPulse();
  Timer? _autoLock;
  bool _anyUnlocked = false;
  bool _keysHeld = false;
  bool _captureExcluded = false;
  bool _started = false;
  AppLifecycleState _lifecycle = AppLifecycleState.resumed;

  bool get _mobile => !web && (platform == TargetPlatform.android || platform == TargetPlatform.iOS);

  /// Whether a box is unlocked, as the module last reported.
  bool get anyUnlocked => _anyUnlocked;

  /// Whether screen capture protection is on (tests).
  @visibleForTesting
  bool get captureExcluded => _captureExcluded;

  /// Starts watching the app's lifecycle and the user's activity, and on
  /// Android reads the API level ([canRemember]).
  void start() {
    if (_started) return;
    _started = true;
    if (!web && platform == TargetPlatform.android && androidSdk == null) {
      unawaited(_readAndroidSdk());
    }
    WidgetsBinding.instance.addObserver(this);
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  void dispose() {
    _autoLock?.cancel();
    if (_started) {
      WidgetsBinding.instance.removeObserver(this);
      GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
      HardwareKeyboard.instance.removeHandler(_onKey);
    }
    clipboard.dispose();
  }

  // Scopes -----------------------------------------------------------------

  String _scopeOfPage(String pageId) {
    final binder = binderIdOfPage(pageId);
    return binder == null ? appScope : binderScope(binder);
  }

  @override
  String scopeOfOpenPage() {
    final id = currentPageId();
    return id == null ? appScope : _scopeOfPage(id);
  }

  @override
  String scopeLabel(String scope) {
    if (scope == appScope) return 'All standalone pages';
    final id = scope.startsWith('binder:') ? scope.substring('binder:'.length) : scope;
    return binderTitle(id) ?? 'A binder that isn’t open';
  }

  @override
  bool pageAllowsEncrypted(String pageId) => !disallowedBoxTypes(pageId).contains(encryptedBoxTypeId);

  @override
  ScopePages pagesOfScope(String scope) {
    final s = searchScope();
    return ScopePages([
      for (final p in s.pages)
        if (_scopeOfPage(p.id) == scope && pageAllowsEncrypted(p.id)) p.load,
    ], skipped: s.skipped.isNotEmpty);
  }

  // Remembered KEKs ----------------------------------------------------------

  /// Not on Linux (0009: the passphrase every time) or the web, and on Android
  /// only from Android 9 (API 28): below it the biometric prompt needs an
  /// AppCompat theme Noted doesn't have, so the passphrase is always asked.
  /// Unknown Android versions count as below.
  @override
  bool get canRemember {
    if (web || platform == TargetPlatform.linux || platform == TargetPlatform.fuchsia) return false;
    if (platform == TargetPlatform.android) return (androidSdk ?? 0) >= 28;
    return true;
  }

  Future<void> _readAndroidSdk() async {
    try {
      androidSdk = await const MethodChannel('noted/window').invokeMethod<int>('androidSdk');
    } on Object {
      // Unknown: nothing is remembered.
    }
  }

  /// Not on the web, and not on Linux: no runner side there keeps the copy out
  /// of clipboard history (Klipper and others save it), so copy is off (0010,
  /// review B2).
  @override
  bool get canCopy => !web && platform != TargetPlatform.linux && platform != TargetPlatform.fuchsia;

  /// Not on the web until its Argon2id is checked in CI (review B3).
  @override
  bool get canOpen => !web;

  @override
  Future<List<int>?> readKek(String name) async {
    if (!canRemember) return null;
    try {
      final v = await _storage.read(key: name);
      return v == null ? null : base64Url.decode(base64Url.normalize(v));
    } on Object {
      return null;
    }
  }

  @override
  Future<void> writeKek(String name, List<int> kek) async {
    if (!canRemember || !name.startsWith(rememberedKekPrefix)) return;
    try {
      await _storage.write(key: name, value: base64Url.encode(kek));
    } on Object {
      // Not remembered: the passphrase is asked next time.
    }
  }

  @override
  Future<void> forgetKeks() async {
    try {
      final all = await _storage.readAll();
      for (final k in all.keys) {
        if (k.startsWith(rememberedKekPrefix)) await _storage.delete(key: k);
      }
    } on Object {
      // Nothing to forget, or the store can't be read.
    }
  }

  /// Biometric or device-credential prompts in progress. The system's prompt
  /// makes the app inactive; that must not lock every box (review N2).
  int _authenticating = 0;

  @override
  Future<bool> authenticate(String reason) async {
    if (!canRemember) return false;
    _authenticating++;
    try {
      return await _authenticate(reason);
    } on Object {
      return false;
    } finally {
      _authenticating--;
    }
  }

  // Copy -------------------------------------------------------------------

  @override
  // Not async, and the wait is static: a frame that waits holding [text] keeps
  // it reachable after a lock (invariant 3), whatever the clipboard queue does.
  Future<bool> secureCopy(String text, {required Object origin, required String boxId, required String pageId}) {
    if (!canCopy) return Future.value(false);
    try {
      return _copied(clipboard.copy(text, origin: origin, boxId: boxId, pageId: pageId));
    } on Object {
      return Future.value(false);
    }
  }

  // False for a copy that wasn't made (no runner side), even while an older
  // copy is still live.
  static Future<bool> _copied(Future<bool> copying) async {
    try {
      return await copying;
    } on Object {
      return false;
    }
  }

  @override
  void cancelCopies({Object? origin}) => clipboard.cancelPendingCopies(origin: origin);

  // A box's own Lock (R5): that box's waiting copies are cancelled and its live
  // copy cleared, whichever editor generation made them; another box's are left.
  @override
  void clearBoxCopy({required String boxId, required String pageId}) {
    clipboard.cancelPendingCopies(boxId: boxId, pageId: pageId);
    unawaited(clipboard.clearIfOurs(boxId: boxId, pageId: pageId));
  }

  // Every waiting copy cancelled and the live copy cleared, whichever box made it.
  @override
  void clearSecureCopy() {
    clipboard.cancelPendingCopies();
    unawaited(clipboard.clearIfOurs());
  }

  // Locking ----------------------------------------------------------------

  @override
  Listenable get lockAll => _lockAll;

  @override
  void lockAllNow() {
    _autoLock?.cancel();
    _autoLock = null;
    _lockAll.fire();
    clipboard.cancelPendingCopies();
    unawaited(clipboard.clearIfOurs());
  }

  /// At quit: locks every box and clears the secure copy. Nothing is written.
  /// The clear has a time limit, like the save at quit (a clipboard that never
  /// answers must not hold the window open); the boxes are locked first, and
  /// on a timeout quitting carries on.
  Future<void> quit({Duration limit = const Duration(seconds: 5)}) async {
    _autoLock?.cancel();
    _lockAll.fire();
    clipboard.cancelPendingCopies();
    await clipboard.clearIfOurs().timeout(limit, onTimeout: () {});
  }

  @override
  BuildContext? get dialogContext => dialogContextOf?.call();

  @override
  void setAnyUnlocked(bool any) {
    _anyUnlocked = any;
    if (any) {
      _armAutoLock();
      if (!_captureExcluded) {
        _captureExcluded = true;
        unawaited(_exclude(true));
      }
      return;
    }
    if (!_keysHeld) {
      _autoLock?.cancel();
      _autoLock = null;
    }
    _maybeEndCaptureExclusion();
  }

  @override
  void setKeysHeld(bool held) {
    _keysHeld = held;
    if (held) {
      // Armed once: keys put during use don't restart the countdown.
      if (_autoLock == null) _armAutoLock();
      return;
    }
    if (!_anyUnlocked) {
      _autoLock?.cancel();
      _autoLock = null;
    }
  }

  // Protection ends only while the app is in front, after a frame with no
  // unlocked box was drawn: a lock that the lifecycle caused never ends it, so
  // the task-switcher snapshot is taken with it on (design B2).
  void _maybeEndCaptureExclusion() {
    if (!_captureExcluded || _anyUnlocked || _lifecycle != AppLifecycleState.resumed) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_captureExcluded || _anyUnlocked || _lifecycle != AppLifecycleState.resumed) return;
      _captureExcluded = false;
      unawaited(_exclude(false));
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  Future<void> _exclude(bool excluded) async {
    try {
      await _setCaptureExcluded(excluded);
    } on Object {
      // No runner side.
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _lifecycle = state;
    switch (state) {
      case AppLifecycleState.hidden || AppLifecycleState.paused:
        lockAllNow();
      case AppLifecycleState.inactive:
        // On a phone or tablet the app is about to leave the screen; on a
        // desktop it only lost the focus. The system's own biometric prompt
        // makes the app inactive too: that isn't leaving (the iOS cover still
        // shows; paused and hidden still lock).
        if (_mobile && _authenticating == 0) lockAllNow();
      case AppLifecycleState.resumed:
        _maybeEndCaptureExclusion();
        // A clear that couldn't be checked in the background (R-2).
        unawaited(clipboard.retryPending());
      case AppLifecycleState.detached:
        lockAllNow();
    }
  }

  // Auto-lock --------------------------------------------------------------

  void _armAutoLock() {
    _autoLock?.cancel();
    if (!_anyUnlocked && !_keysHeld) return;
    final after = settings?.encryptedAutoLock ?? AppSettings.defaultEncryptedAutoLock;
    _autoLock = Timer(after, lockAllNow);
  }

  /// Any use of the app restarts the auto-lock countdown.
  @visibleForTesting
  void noteActivity() {
    if (_anyUnlocked || _keysHeld) _armAutoLock();
  }

  void _onPointer(PointerEvent event) {
    if (event is PointerDownEvent || event is PointerSignalEvent) noteActivity();
  }

  bool _onKey(KeyEvent event) {
    noteActivity();
    return false;
  }
}

/// The encrypted-box access of this build, for the app widget (dialogs, the
/// countdown, quit); null in tests that build no app.
EncryptedAccessService? appEncryptedAccess;
