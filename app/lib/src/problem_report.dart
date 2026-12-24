// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'problem_log.dart';

/// A box module of this build.
typedef ReportModule = ({String typeId, int dataVersion, bool enabled});

/// The settings a report states.
typedef ReportSettings = ({
  String theme,
  String toolbar,
  String contextMenu,
  double sidebarWidth,
  int autoLockSeconds,
  int clipboardSeconds,
  bool pageFolderChanged,
  bool binderFolderChanged,
});

/// Everything a problem report says. Nothing here holds note text, a title, a
/// name, a path, a code or an address.
class ProblemReportFacts {
  const ProblemReportFacts({
    required this.version,
    required this.buildMode,
    required this.operatingSystem,
    required this.operatingSystemVersion,
    required this.flutterVersion,
    required this.displayScale,
    required this.windowWidth,
    required this.windowHeight,
    required this.brightness,
    required this.settings,
    required this.microsoftSignIn,
    required this.modules,
    required this.binders,
    required this.bindersUnavailable,
    required this.problems,
  });

  /// As About shows it (version, build and commit).
  final String? version;
  final String buildMode;

  /// `Platform.operatingSystem` and `.operatingSystemVersion`; only the fixed
  /// name and the numbers reach the report (see [describeSystem]).
  final String operatingSystem;
  final String operatingSystemVersion;
  final String? flutterVersion;
  final double displayScale;
  final double windowWidth;
  final double windowHeight;
  final String brightness;
  final ReportSettings? settings;
  final bool microsoftSignIn;
  final List<ReportModule> modules;
  final int binders;
  final int bindersUnavailable;
  final List<Problem> problems;
}

/// A fixed system name and the version and build numbers of [version]. The
/// rest of the string is left out: it can hold a custom kernel or build name.
String describeSystem(String operatingSystem, String version) {
  final name = const {
    'android': 'Android',
    'ios': 'iOS',
    'linux': 'Linux',
    'macos': 'macOS',
    'windows': 'Windows',
  }[operatingSystem];
  if (name == null) return 'other';
  final number = RegExp(r'\d+(?:\.\d+){1,3}').firstMatch(version)?[0];
  // Windows "(Build 19045)"; Apple "(Build 23C64)".
  final build = RegExp(r'\(Build (\d+(?:[A-Z]\d+[a-z]?)?)\)')
      .firstMatch(version)?[1];
  return [name, ?number, if (build != null) 'build $build'].join(' ');
}

/// The report as plain text.
String buildProblemReport(ProblemReportFacts f) {
  String size(double v) => v.toStringAsFixed(v == v.roundToDouble() ? 0 : 2);
  String folder(bool changed) => changed ? 'changed' : 'default';
  final s = f.settings;
  final out = StringBuffer()
    ..writeln('Noted problem report')
    ..writeln()
    ..writeln('Noted: ${f.version ?? 'unknown version'}')
    ..writeln('Build: ${f.buildMode}')
    ..writeln(
      'System: ${describeSystem(f.operatingSystem, f.operatingSystemVersion)}',
    )
    ..writeln('Flutter: ${f.flutterVersion ?? 'unknown'}')
    ..writeln('Display scale: ${size(f.displayScale)}')
    ..writeln('Window: ${size(f.windowWidth)} x ${size(f.windowHeight)}')
    ..writeln('Brightness: ${f.brightness}')
    ..writeln(
      'Microsoft sign-in in this build: ${f.microsoftSignIn ? 'yes' : 'no'}',
    )
    ..writeln()
    ..writeln('Settings');
  if (s == null) {
    out.writeln('  none');
  } else {
    out
      ..writeln('  Theme: ${s.theme}')
      ..writeln('  Toolbar: ${s.toolbar}')
      ..writeln('  Context menu: ${s.contextMenu}')
      ..writeln('  Sidebar width: ${size(s.sidebarWidth)}')
      ..writeln('  Auto-lock seconds: ${s.autoLockSeconds}')
      ..writeln('  Clipboard seconds: ${s.clipboardSeconds}')
      ..writeln('  Default page folder: ${folder(s.pageFolderChanged)}')
      ..writeln('  Default binder folder: ${folder(s.binderFolderChanged)}');
  }
  out
    ..writeln()
    ..writeln('Modules');
  for (final m in f.modules) {
    out.writeln('  ${m.typeId} ${m.dataVersion} ${m.enabled ? 'on' : 'off'}');
  }
  out
    ..writeln()
    ..writeln('Binders: ${f.binders}, unavailable: ${f.bindersUnavailable}')
    ..writeln()
    ..writeln('Recent problems, oldest first');
  if (f.problems.isEmpty) out.writeln('  none');
  for (final p in f.problems) {
    final time = p.at.toIso8601String().replaceFirst('.000Z', 'Z');
    out.writeln(
      '  $time ${p.what}${p.osError == null ? '' : ', errno = ${p.osError}'}',
    );
    for (final frame in p.frames) {
      out.writeln('      $frame');
    }
  }
  return out.toString();
}
