// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

// Run with: dart .github/scripts/test/ci_base_test.dart
// Checks the workflow text: a run/* push is tested merged with one revision
// of main, resolved once per workflow run by the `base` job. If every shard
// fetched the moving main itself, a commit landing on main between shards
// would move the sorted test files and some would run twice, some never.
// Also checks that every workflow pins the same Flutter version.

import 'dart:io';

int failures = 0;

void check(bool ok, String what) {
  if (!ok) {
    stderr.writeln('FAILED: $what');
    failures++;
  }
}

void main() {
  final text = File('.github/workflows/ci.yml').readAsStringSync();
  final lines = text.split(RegExp(r'\r?\n'));

  // No job fetches or merges the moving main on its own.
  final moving = RegExp(r'git fetch\b.*\bmain\b|git merge\b.*\borigin/main\b');
  for (var i = 0; i < lines.length; i++) {
    final l = lines[i];
    if (l.trimLeft().startsWith('#')) continue;
    check(!moving.hasMatch(l),
        'line ${i + 1} fetches or merges the moving main: ${l.trim()}');
  }

  // The base job resolves main's revision once and exports it.
  final base = RegExp(r'^  base:\s*$', multiLine: true).hasMatch(text);
  check(base, 'there is a base job');
  check(RegExp(r'^\s+sha: \$\{\{ steps\.\w+\.outputs\.sha \}\}', multiLine: true)
          .hasMatch(text),
      'the base job has a sha output');

  // Every shard job needs it and merges exactly that revision.
  check(RegExp(r'^\s+needs: \[?base\]?\s*$', multiLine: true).hasMatch(text),
      'the checks job needs base');
  check(text.contains(r'needs.base.outputs.sha'),
      'the merge step reads needs.base.outputs.sha');
  check(RegExp(r'git merge\b.*"\$BASE_SHA"').hasMatch(text),
      'the merge step merges "\$BASE_SHA"');

  checkFlutterVersions();
  checkManualRunBuildsApple(text);

  if (failures > 0) exit(1);
  stdout.writeln('ci_base_test: ok');
}

/// Every `FLUTTER_VERSION` is ci.yml's, and every `flutter-version` is that
/// version or an expression; `env.FLUTTER_VERSION` needs one in the same file.
void checkFlutterVersions() {
  final pin = RegExp(r'^\s*(FLUTTER_VERSION|flutter-version):\s*(.*?)\s*$',
      multiLine: true);
  final files = <String, String>{
    for (final f in Directory('.github/workflows').listSync().whereType<File>())
      if (f.path.endsWith('.yml') || f.path.endsWith('.yaml'))
        f.uri.pathSegments.last: f.readAsStringSync(),
  };
  String unquoted(String v) => v.replaceAll(RegExp('["\']'), '');
  final expected = [
    for (final m in pin.allMatches(files['ci.yml'] ?? ''))
      if (m[1] == 'FLUTTER_VERSION') unquoted(m[2]!),
  ];
  check(expected.length == 1, 'ci.yml has one FLUTTER_VERSION');
  if (expected.length != 1) return;
  for (final MapEntry(key: name, value: text) in files.entries) {
    final pins = pin.allMatches(text).toList();
    final defines = pins.any((m) => m[1] == 'FLUTTER_VERSION');
    // Without flutter-version the action installs the newest stable.
    final installs = RegExp(r'^[\s-]*uses:\s*subosito/flutter-action@', multiLine: true)
        .allMatches(text)
        .length;
    check(pins.where((m) => m[1] == 'flutter-version').length == installs,
        '$name gives every flutter-action a flutter-version');
    for (final m in pins) {
      final value = unquoted(m[2]!);
      if (value.startsWith(r'${{')) {
        check(!value.contains('env.FLUTTER_VERSION') || defines,
            '$name uses env.FLUTTER_VERSION without setting it');
      } else {
        check(value == expected.single,
            '$name pins Flutter $value, ci.yml pins ${expected.single}');
      }
    }
  }
}

/// A run of CI by hand makes the macOS and iOS builds too (decisions 0093 and
/// 0129): one job, only for such a run, calls mac-builds.yml.
void checkManualRunBuildsApple(String ci) {
  final mac = File('.github/workflows/mac-builds.yml')
      .readAsStringSync()
      .replaceAll('\r\n', '\n');
  final jobs = ci.replaceAll('\r\n', '\n').split(RegExp(r'^jobs:\n', multiLine: true)).last;
  final calls = [
    for (final job in jobs.split(RegExp(r'^(?=  [\w-]+:\n)', multiLine: true)))
      if (RegExp(r'^    uses: \./\.github/workflows/mac-builds\.yml$', multiLine: true)
          .hasMatch(job))
        job,
  ];
  check(calls.length == 1, 'one job of ci.yml calls mac-builds.yml');
  check(
      calls.every((job) => RegExp(
              r"^    if: github\.event_name == 'workflow_dispatch'$",
              multiLine: true)
          .hasMatch(job)),
      'the call of mac-builds.yml is for manual runs only');
  check(RegExp(r'^on:\n(  .*\n)*?  workflow_call:', multiLine: true).hasMatch(mac),
      'mac-builds.yml can be called');
  // In a called workflow `github` is the caller's, so only the prefix keeps
  // the two concurrency groups apart.
  String? group(String text) =>
      RegExp(r'^concurrency:\n(?:  #.*\n)*  group: (.*)$', multiLine: true)
          .firstMatch(text.replaceAll('\r\n', '\n'))
          ?[1];
  check(group(ci) != null && group(mac) != null && group(ci) != group(mac),
      'mac-builds.yml has its own concurrency group');
}
