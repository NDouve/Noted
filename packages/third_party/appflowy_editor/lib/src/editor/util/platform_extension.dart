import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:universal_html/html.dart' show window;
import 'package:universal_platform/universal_platform.dart';

extension PlatformExtension on Platform {
  /// Noted patch: stands in for the platform the test runs on.
  @visibleForTesting
  static TargetPlatform? debugPlatform;

  static bool? _is(TargetPlatform platform) =>
      debugPlatform == null ? null : debugPlatform == platform;

  static String get _webPlatform =>
      window.navigator.platform?.toLowerCase() ?? '';

  /// Returns true if the operating system is macOS and not running on Web platform.
  static bool get isMacOS =>
      _is(TargetPlatform.macOS) ?? UniversalPlatform.isMacOS;

  /// Returns true if the operating system is Windows and not running on Web platform.
  static bool get isWindows =>
      _is(TargetPlatform.windows) ?? UniversalPlatform.isWindows;

  /// Returns true if the operating system is Linux and not running on Web platform.
  static bool get isLinux =>
      _is(TargetPlatform.linux) ?? UniversalPlatform.isLinux;

  /// Returns true if the operating system is iOS and not running on Web platform.
  static bool get isIOS =>
      _is(TargetPlatform.iOS) ?? UniversalPlatform.isIOS;

  /// Returns true if the operating system is Android and not running on Web platform.
  static bool get isAndroid =>
      _is(TargetPlatform.android) ?? UniversalPlatform.isAndroid;

  /// Returns true if the operating system is macOS and running on Web platform.
  static bool get isWebOnMacOS {
    if (!kIsWeb) {
      return false;
    }

    return _webPlatform.contains('mac') == true;
  }

  /// Returns true if the operating system is Windows and running on Web platform.
  static bool get isWebOnWindows {
    if (!kIsWeb) {
      return false;
    }

    return _webPlatform.contains('windows') == true;
  }

  /// Returns true if the operating system is Linux and running on Web platform.
  static bool get isWebOnLinux {
    if (!kIsWeb) {
      return false;
    }

    return _webPlatform.contains('linux') == true;
  }

  static bool get isDesktopOrWeb => UniversalPlatform.isWeb || isDesktop;

  static bool get isDesktop => debugPlatform == null
      ? UniversalPlatform.isDesktop
      : isMacOS || isWindows || isLinux;

  static bool get isMobile =>
      debugPlatform == null ? UniversalPlatform.isMobile : isAndroid || isIOS;

  static bool get isNotMobile => !isMobile;
}
