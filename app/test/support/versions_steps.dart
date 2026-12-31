// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The steps of a run of the versions model: plain data, made from a seed, so a
// run is the same each time and can be made shorter by leaving steps out.

import 'dart:math';

/// How a file reaches a device.
enum Delivery { current, late, twice, older }

enum StepKind {
  type,
  typeOver,
  insert,
  delete,
  move,
  settle,
  undo,
  redo,
  encrypt,
  seal,
  open,
  leave,
  movePage,
  save,
  wait,
  block,
  restart,
  crash,
  deliver,
}

final class Step {
  const Step(this.device, this.kind, {this.a = 0, this.b = 0, this.c = 0, this.delivery, this.isQuiet = true});

  /// The device, by number.
  final int device;
  final StepKind kind;

  /// Which box, which answer and so on: taken modulo what there is then.
  final int a, b, c;

  /// How the file comes: for a delivery, and for one while the device is off
  /// (a restart or a crash; null: none comes).
  final Delivery? delivery;

  /// Whether the device then finishes all it has to do (its saves included).
  final bool isQuiet;

  Step quietly() => Step(device, kind, a: a, b: b, c: c, delivery: delivery);

  @override
  String toString() {
    final d = delivery == null ? '' : ', delivery: Delivery.${delivery!.name}';
    final n = [if (a != 0) ', a: $a', if (b != 0) ', b: $b', if (c != 0) ', c: $c'].join();
    return 'Step($device, StepKind.${kind.name}$n$d${isQuiet ? '' : ', isQuiet: false'})';
  }
}

/// What a run starts with, and its steps.
final class Plan {
  const Plan({
    this.devices = 2,
    this.hasSecondPage = false,
    this.hasBinder = false,
    this.overwrites = false,
    this.boxes = 0,
    required this.steps,
  });

  final int devices;
  final bool hasSecondPage;
  final bool hasBinder;

  /// The drive overwrites silently: the last upload wins, and no conflict copy
  /// is made.
  final bool overwrites;

  /// Bit 0: an encrypted box from the start; bit 1: a sealed one.
  final int boxes;
  final List<Step> steps;

  Plan withSteps(List<Step> steps) => Plan(
    devices: devices,
    hasSecondPage: hasSecondPage,
    hasBinder: hasBinder,
    overwrites: overwrites,
    boxes: boxes,
    steps: steps,
  );

  /// The plan of [seed].
  factory Plan.ofSeed(int seed, {int devices = 2, bool overwrites = false}) {
    final r = Random(seed * 1000003 + devices * 31 + (overwrites ? 7 : 0));
    final hasBinder = r.nextInt(10) < 4;
    // An older file put back drowns what else goes wrong, so half the runs have
    // none; and in half the people quarrel: they keep to two boxes, type over
    // what is there and settle a lot.
    final hasOlder = r.nextBool();
    final isQuarrel = r.nextBool();
    final boxes = isQuarrel ? 2 : 64;
    final weights = <StepKind, int>{
      StepKind.type: 14,
      StepKind.typeOver: isQuarrel ? 24 : 9,
      StepKind.insert: isQuarrel ? 1 : 4,
      StepKind.delete: 3,
      StepKind.move: 4,
      StepKind.settle: isQuarrel ? 22 : 15,
      StepKind.undo: 6,
      StepKind.redo: 3,
      StepKind.encrypt: 1,
      StepKind.seal: 2,
      StepKind.open: 4,
      StepKind.leave: 4,
      if (hasBinder) StepKind.movePage: 3,
      StepKind.save: 3,
      StepKind.wait: 3,
      StepKind.block: 1,
      StepKind.restart: 5,
      StepKind.crash: 4,
      StepKind.deliver: isQuarrel ? 34 : 26,
    };
    final total = weights.values.reduce((x, y) => x + y);
    StepKind kind() {
      var n = r.nextInt(total);
      for (final e in weights.entries) {
        if ((n -= e.value) < 0) return e.key;
      }
      throw StateError('unreachable');
    }

    Delivery delivery() => switch (r.nextInt(10)) {
      < 6 => Delivery.current,
      6 => Delivery.late,
      7 => Delivery.twice,
      _ => hasOlder ? Delivery.older : Delivery.current,
    };

    return Plan(
      devices: devices,
      hasSecondPage: r.nextInt(10) < 3,
      hasBinder: hasBinder,
      overwrites: overwrites,
      boxes: r.nextInt(4),
      steps: [
        for (var i = 0, n = 12 + r.nextInt(24); i < n; i++)
          () {
            final k = kind();
            return Step(
              r.nextInt(devices),
              k,
              a: k == StepKind.settle || k.index >= StepKind.open.index ? r.nextInt(64) : r.nextInt(boxes),
              b: r.nextInt(64),
              c: r.nextInt(64),
              delivery: switch (k) {
                StepKind.deliver => delivery(),
                StepKind.restart || StepKind.crash when r.nextInt(3) == 0 => delivery(),
                _ => null,
              },
              isQuiet: r.nextInt(5) != 0,
            );
          }(),
      ],
    );
  }

  @override
  String toString() => [
    'Plan(devices: $devices, hasSecondPage: $hasSecondPage, hasBinder: $hasBinder, overwrites: $overwrites, boxes: $boxes, steps: const [',
    for (final s in steps) '  $s,',
    '])',
  ].join('\n');
}

/// [plan] with every step left out that isn't needed for [fails], in at most
/// [tries] runs.
Future<Plan> shrink(Plan plan, Future<bool> Function(Plan) fails, {int tries = 200}) async {
  var left = tries;
  Future<bool> still(Plan p) async => left-- > 0 && await fails(p);
  var best = plan;
  for (var size = max(1, plan.steps.length ~/ 2); size >= 1 && left > 0;) {
    var shorter = false;
    for (var at = 0; at < best.steps.length;) {
      final steps = [...best.steps]..removeRange(at, min(at + size, best.steps.length));
      if (await still(best.withSteps(steps))) {
        best = best.withSteps(steps);
        shorter = true;
      } else {
        at += size;
      }
    }
    if (size > 1) {
      size ~/= 2;
    } else if (!shorter) {
      break;
    }
  }
  // Fewer things in the world, and no step cut short, where that still fails.
  for (final p in [
    Plan(devices: best.devices, overwrites: best.overwrites, hasBinder: best.hasBinder, boxes: 0, steps: best.steps),
    Plan(devices: best.devices, overwrites: best.overwrites, boxes: 0, steps: best.steps),
    best.withSteps([for (final s in best.steps) s.quietly()]),
  ]) {
    if (await still(p)) best = p;
  }
  return best;
}
