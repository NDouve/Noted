// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Random runs of the versions model on real notebooks (support/versions_world.dart).
// Not part of an ordinary run until the versions lane is built: ask for it with
//
//   flutter test test/versions_model_test.dart --dart-define=VERSIONS_SEEDS=100
//
//   VERSIONS_FROM      the first seed (1)
//   VERSIONS_DEVICES   2 or 3 (2)
//   VERSIONS_PROFILE   `copies` (a real drive makes conflict copies) or
//                      `overwrites` (the last upload wins) (copies)
//   VERSIONS_SHORT     how many broken runs to make shorter, one per group (3)
//
// Prints a line for each run that isn't clean, the counts of each kind, and the
// groups the losses fall into. Fails when a run breaks the rule.

import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint, debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';

import 'support/versions_judge.dart';
import 'support/versions_notebook.dart';
import 'support/versions_steps.dart';
import 'support/versions_world.dart';

const _seeds = int.fromEnvironment('VERSIONS_SEEDS');
const _from = int.fromEnvironment('VERSIONS_FROM', defaultValue: 1);
const _devices = int.fromEnvironment('VERSIONS_DEVICES', defaultValue: 2);
const _profile = String.fromEnvironment('VERSIONS_PROFILE', defaultValue: 'copies');
const _short = int.fromEnvironment('VERSIONS_SHORT', defaultValue: 3);

void main() {
  debugPrint = debugPrintSynchronously;

  test('no version is lost', () async {
    final keys = await VersionsKeys.make();
    final devices = NotebookDevices(keys);
    Future<RunResult> run(Plan p) => runPlan(p, devices.make, open: keys.open);

    final runs = <Kind, int>{}, words = <Kind, int>{}, groups = <String, List<int>>{}, did = <String, int>{};
    var contested = 0;
    void say(String s) => stdout.writeln('VERSIONS $s');
    for (var seed = _from; seed < _from + _seeds; seed++) {
      final plan = Plan.ofSeed(seed, devices: _devices, overwrites: _profile == 'overwrites');
      final r = await run(plan);
      for (final k in r.kinds) {
        runs[k] = (runs[k] ?? 0) + 1;
        words[k] = (words[k] ?? 0) + r.findings.where((f) => f.finding.kind == k).length;
      }
      r.did.forEach((k, n) => did[k] = (did[k] ?? 0) + n);
      if (r.kinds.isEmpty) continue;
      final first = r.firstLoss;
      say('seed $seed: ${r.kinds.map((k) => k.name).join(' ')}${first == null ? '' : ' :: ${first.group}${r.isContested ? ' (contested)' : ''}'}');
      for (final f in r.findings.where((f) => f.finding.kind == Kind.refused)) {
        say('  refused ${f.finding.note.split('\n').take(3).join(' / ')}');
      }
      if (first == null) continue;
      if (r.isContested) contested++;
      (groups[first.group] ??= []).add(seed);
      if (groups[first.group]!.length > 1 || groups.length > _short) continue;
      final short = await shrink(plan, (p) async {
        final x = await run(p);
        return x.breaksRule && x.firstLoss!.finding.kind == first.finding.kind;
      });
      say('  short: $short\n${(await run(short)).describe()}');
    }
    say('done: $_seeds seeds from $_from');
    for (final k in Kind.values) {
      say('kind ${k.name}: ${runs[k] ?? 0} runs, ${words[k] ?? 0} findings');
    }
    say('lost only what one chose while another took it away: $contested runs');
    for (final e in groups.entries.toList()..sort((a, b) => b.value.length - a.value.length)) {
      say('group ${e.value.length} | ${e.key} | seeds ${e.value.take(12).join(' ')}');
    }
    did.forEach((k, n) => say('did $k: $n'));
    expect(groups.values.expand((s) => s), isEmpty, reason: 'runs that broke the rule');
  }, skip: _seeds == 0 ? 'asked for with --dart-define=VERSIONS_SEEDS' : false, timeout: Timeout.none);
}
