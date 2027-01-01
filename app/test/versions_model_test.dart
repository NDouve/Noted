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
//   VERSIONS_PROFILE   `copies` (a real drive makes conflict copies),
//                      `overwrites` (the last upload wins) or `alone` (one
//                      person, who waits for the drive before changing device:
//                      nothing may be asked) (copies)
//   VERSIONS_SHORT     how many broken runs to make shorter, one per group (3)
//
// Prints a line for each run that isn't clean, the counts of each kind, and the
// groups the losses fall into, then how many of the planned steps of each kind did
// something. Fails when a run breaks the rule, can't be judged
// (an operation threw, or the devices never came to rest) or asks for nothing.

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
    final acts = <StepKind, (int, int)>{};
    var contested = 0, listed = 0, overwritten = 0;
    void say(String s) => stdout.writeln('VERSIONS $s');
    for (var seed = _from; seed < _from + _seeds; seed++) {
      final plan = Plan.ofSeed(seed, devices: _devices, overwrites: _profile == 'overwrites', isAlone: _profile == 'alone');
      final r = await run(plan);
      for (final k in r.kinds) {
        runs[k] = (runs[k] ?? 0) + 1;
        words[k] = (words[k] ?? 0) + r.findings.where((f) => f.finding.kind == k).length;
      }
      r.did.forEach((k, n) => did[k] = (did[k] ?? 0) + n);
      r.acts.forEach((k, n) {
        final (done, planned) = acts[k] ?? (0, 0);
        acts[k] = (done + n.$1, planned + n.$2);
      });
      if (r.kinds.isEmpty) continue;
      if (r.findings.any((f) => f.finding.note == byOverwriting)) overwritten++;
      final first = r.firstFault;
      say('seed $seed: ${r.kinds.map((k) => k.name).join(' ')}${first == null ? '' : ' :: ${first.group}${r.isContested ? ' (contested)' : ''}'}');
      for (final f in r.findings.where((f) => const {Kind.refused, Kind.asked}.contains(f.finding.kind))) {
        say('  ${f.finding.kind.name} ${f.finding.note.split('\n').take(3).join(' / ')}');
      }
      if (first == null) continue;
      if (r.isContested) contested++;
      if (r.findings.any((f) => f.finding.note == onlyInListed)) listed++;
      (groups[first.group] ??= []).add(seed);
      if (groups[first.group]!.length > 1 || groups.length > _short) continue;
      final short = await shrink(plan, (p) async {
        final x = await run(p);
        return x.fails && x.firstFault!.finding.kind == first.finding.kind;
      });
      say('  short: $short\n${(await run(short)).describe()}');
    }
    say('done: $_seeds seeds from $_from');
    for (final k in Kind.values) {
      say('kind ${k.name}: ${runs[k] ?? 0} runs, ${words[k] ?? 0} findings');
    }
    say('lost only what one chose while another took it away: $contested runs');
    say('lost what only a listed second file has: $listed runs');
    say('lost what an overwriting drive took unseen: $overwritten runs');
    for (final e in groups.entries.toList()..sort((a, b) => b.value.length - a.value.length)) {
      say('group ${e.value.length} | ${e.key} | seeds ${e.value.take(12).join(' ')}');
    }
    acts.forEach((k, n) => say('act ${k.name}: ${n.$1} of ${n.$2}'));
    did.forEach((k, n) => say('did $k: $n'));
    expect(groups.values.expand((s) => s), isEmpty, reason: 'runs that broke the rule, or could not be judged');
  }, skip: _seeds == 0 ? 'asked for with --dart-define=VERSIONS_SEEDS' : false, timeout: Timeout.none);
}
