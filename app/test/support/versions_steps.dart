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
  rename,
  outside,
  save,
  wait,

  /// Some seconds, and nothing waited for.
  pause,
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

  /// Which box, which answer, how much and so on: taken modulo what there is then.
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
    this.isAlone = false,
    this.hasQuestion = false,
    this.boxes = 0,
    this.clocks = const [],
    required this.steps,
  });

  final int devices;
  final bool hasSecondPage;
  final bool hasBinder;

  /// The drive overwrites silently: the last upload wins, and no conflict copy
  /// is made.
  final bool overwrites;

  /// One person who uses one device after the other and waits for the drive
  /// before changing: nothing may be asked.
  final bool isAlone;

  /// The code box starts with a question from before.
  final bool hasQuestion;

  /// How many seconds each device's clock is ahead; none: all are right.
  final List<int> clocks;

  /// Bit 0: an encrypted box from the start; bit 1: a sealed one.
  final int boxes;
  final List<Step> steps;

  Plan withSteps(List<Step> steps) => Plan(
    devices: devices,
    hasSecondPage: hasSecondPage,
    hasBinder: hasBinder,
    overwrites: overwrites,
    isAlone: isAlone,
    hasQuestion: hasQuestion,
    boxes: boxes,
    clocks: clocks,
    steps: steps,
  );

  /// The plan of [seed].
  factory Plan.ofSeed(int seed, {int devices = 2, bool overwrites = false, bool isAlone = false}) {
    final r = Random(seed * 1000003 + devices * 31 + (overwrites ? 7 : 0) + (isAlone ? 13 : 0));
    // Behind or ahead by seconds, minutes or an hour; in half the runs all right.
    const off = [0, -7, 20, -240, 600, -3600, 3600];
    final clocks = isAlone || r.nextBool() ? [for (var d = 0; d < devices; d++) off[r.nextInt(off.length)]] : const <int>[];
    if (isAlone) {
      return Plan(
        devices: devices,
        isAlone: true,
        hasSecondPage: r.nextInt(10) < 3,
        hasQuestion: r.nextBool(),
        boxes: r.nextInt(2),
        clocks: clocks,
        steps: _alone(r, devices),
      );
    }
    final hasBinder = r.nextInt(10) < 4;
    // An older file put back drowns what else goes wrong, so half the runs have
    // none. In a third people quarrel: they keep to two boxes, type over what is
    // there and settle a lot. In another third they fight: both type over one box
    // and each settles it their own way, in every order of delivery; little else
    // happens in those.
    final hasOlder = r.nextBool();
    final style = r.nextInt(3);
    return Plan(
      devices: devices,
      hasSecondPage: r.nextInt(10) < 3,
      hasBinder: hasBinder,
      overwrites: overwrites,
      boxes: r.nextInt(4),
      clocks: clocks,
      steps: _apart(r, devices, hasBinder: hasBinder, hasOlder: hasOlder, isQuarrel: style == 1, isFight: style == 2),
    );
  }

  static StepKind _pick(Random r, Map<StepKind, int> weights) {
    var n = r.nextInt(weights.values.reduce((x, y) => x + y));
    for (final e in weights.entries) {
      if ((n -= e.value) < 0) return e.key;
    }
    throw StateError('unreachable');
  }

  static List<Step> _apart(
    Random r,
    int devices, {
    required bool hasBinder,
    required bool hasOlder,
    required bool isQuarrel,
    required bool isFight,
  }) {
    final boxes = isQuarrel ? 2 : 64;
    // Between fights little happens, or it would settle them again.
    final weights = isFight
        ? const <StepKind, int>{
            StepKind.insert: 4,
            StepKind.open: 2,
            StepKind.leave: 3,
            StepKind.save: 1,
            StepKind.wait: 2,
            StepKind.restart: 3,
            StepKind.undo: 1,
            StepKind.deliver: 6,
          }
        : <StepKind, int>{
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
            StepKind.rename: 2,
            StepKind.outside: 1,
            StepKind.save: 3,
            StepKind.wait: 3,
            StepKind.block: 1,
            StepKind.restart: 5,
            StepKind.crash: 4,
            StepKind.deliver: isQuarrel ? 34 : 26,
          };
    Delivery delivery() => switch (r.nextInt(10)) {
      < 6 => Delivery.current,
      6 => Delivery.late,
      7 => Delivery.twice,
      _ => hasOlder ? Delivery.older : Delivery.current,
    };
    Step one() {
      final k = _pick(r, weights);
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
    }

    if (isFight) {
      final first = r.nextInt(2);
      return [
        for (var i = 0, n = 1 + r.nextInt(2); i < n; i++) ...[
          for (var k = r.nextInt(3); k > 0; k--) one(),
          ..._fight(r, devices, (first + i) % 2),
        ],
        for (var k = r.nextInt(4); k > 0; k--) one(),
      ];
    }
    final steps = <Step>[];
    for (final most = 12 + r.nextInt(24); steps.length < most;) {
      final n = r.nextInt(100);
      if (n < 8) {
        steps.addAll(_burst(r, r.nextInt(devices)));
      } else if (hasOlder && n < 18) {
        steps.addAll(_older(r, r.nextInt(devices), hasBinder: hasBinder));
      } else {
        steps.add(one());
      }
    }
    return steps;
  }

  // Several saves of one box before the drive comes.
  static List<Step> _burst(Random r, int d) {
    final box = r.nextInt(3);
    return [
      for (var i = 0, n = 2 + r.nextInt(3); i < n; i++)
        Step(d, r.nextInt(3) == 0 ? StepKind.typeOver : StepKind.type, a: box, b: r.nextInt(64)),
      Step(d, StepKind.deliver, delivery: Delivery.current),
    ];
  }

  // Everybody types over [box] (the note or the code), and once they are asked,
  // each gives an answer of their own before hearing of another's: mostly the two
  // texts are each kept by one, and most often by the one who didn't type it.
  static List<Step> _fight(Random r, int devices, int box) {
    List<int> all() => [for (var d = 0; d < devices; d++) d]..shuffle(r);
    bool mostly() => r.nextInt(8) != 0;
    Step deliver(int d) => Step(d, StepKind.deliver, delivery: Delivery.current);
    final up = all(), asked = all(), last = all();
    // Everybody has the first uploaded text on the page and is asked about the
    // others: 0 is Keep this version, 2 Keep the other version.
    final style = r.nextInt(6);
    int answer(int d) => switch (style) {
      0 => r.nextInt(64),
      1 => d == up.first ? 0 : 2,
      _ => d == up.first ? 2 : 0,
    };
    // The first uploader has no other text to be asked about before it syncs.
    bool syncs(int d) => d == up.first || d != asked.first ? mostly() : !mostly();
    if (mostly()) {
      last
        ..remove(up.last)
        ..insert(0, up.last);
    }
    return [
      for (final d in all()) Step(d, StepKind.typeOver, a: box, b: r.nextInt(4) == 0 ? r.nextInt(64) : 0),
      for (final d in up) deliver(d),
      if (!mostly())
        for (final d in all()) deliver(d),
      for (final d in asked) ...[
        if (syncs(d)) deliver(d),
        Step(d, StepKind.settle, a: r.nextInt(64), b: answer(d), isQuiet: r.nextInt(5) != 0),
        if (r.nextInt(6) == 0) Step(d, StepKind.leave),
      ],
      for (final (i, d) in last.indexed) ...[
        if (i == 0 || r.nextInt(3) != 0) deliver(d),
        // The other's answer often comes only after this one's session.
        if (i == 0 && r.nextInt(3) != 0) Step(d, StepKind.restart, a: 1),
      ],
    ];
  }

  // An older file comes while Noted is closed; or to a page that isn't open, and
  // before Noted has dealt with it something else happens to the page.
  static List<Step> _older(Random r, int d, {required bool hasBinder}) {
    if (r.nextInt(4) == 0) {
      return [Step(d, StepKind.restart, a: r.nextInt(64), b: r.nextInt(64), c: r.nextInt(64), delivery: Delivery.older)];
    }
    final next = [
      StepKind.rename, StepKind.outside, StepKind.open, StepKind.deliver, if (hasBinder) StepKind.movePage, //
    ];
    return [
      Step(d, StepKind.leave),
      Step(d, StepKind.deliver, a: r.nextInt(64), b: r.nextInt(64), delivery: Delivery.older, isQuiet: false),
      for (var i = 0, n = 1 + r.nextInt(2); i < n; i++) ...[
        if (r.nextInt(3) == 0) Step(d, StepKind.pause, a: r.nextInt(6)),
        if (next[r.nextInt(next.length)] case final k)
          Step(d, k, a: r.nextInt(64), delivery: k == StepKind.deliver ? Delivery.current : null, isQuiet: false),
      ],
    ];
  }

  // A few things on one device, then on another. The world waits for the drive in
  // between ([Plan.isAlone]).
  static List<Step> _alone(Random r, int devices) {
    const weights = <StepKind, int>{
      StepKind.type: 14,
      StepKind.typeOver: 10,
      StepKind.insert: 4,
      StepKind.delete: 5,
      StepKind.move: 3,
      StepKind.settle: 6,
      StepKind.undo: 10,
      StepKind.redo: 4,
      StepKind.encrypt: 3,
      StepKind.open: 3,
      StepKind.leave: 3,
      StepKind.save: 2,
      StepKind.wait: 3,
      StepKind.restart: 3,
    };
    final steps = <Step>[];
    var d = r.nextInt(devices);
    Step one(StepKind k) => Step(d, k, a: r.nextInt(64), b: r.nextInt(64), c: r.nextInt(64), isQuiet: r.nextInt(5) != 0);
    for (final most = 12 + r.nextInt(24); steps.length < most;) {
      for (var i = 0, n = 1 + r.nextInt(5); i < n; i++) {
        final k = _pick(r, weights);
        steps.add(one(k));
        if ((k == StepKind.settle || k == StepKind.delete) && r.nextBool()) {
          steps.add(one(StepKind.undo));
          if (r.nextInt(3) == 0) steps.add(one(StepKind.redo));
        }
      }
      d = (d + 1 + (devices > 2 ? r.nextInt(devices - 1) : 0)) % devices;
    }
    return steps;
  }

  @override
  String toString() => [
    'Plan(devices: $devices, hasSecondPage: $hasSecondPage, hasBinder: $hasBinder, overwrites: $overwrites, ${isAlone ? 'isAlone: true, ' : ''}${hasQuestion ? 'hasQuestion: true, ' : ''}boxes: $boxes, clocks: $clocks, steps: const [',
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
  Plan bare({bool hasBinder = false, List<int> clocks = const []}) => Plan(
    devices: best.devices,
    overwrites: best.overwrites,
    isAlone: best.isAlone,
    hasQuestion: best.hasQuestion,
    hasBinder: hasBinder,
    clocks: clocks,
    steps: best.steps,
  );
  for (final p in [
    () => bare(hasBinder: best.hasBinder, clocks: best.clocks),
    () => bare(clocks: best.clocks),
    () => bare(),
    () => best.withSteps([for (final s in best.steps) s.quietly()]),
  ]) {
    final next = p();
    if (await still(next)) best = next;
  }
  return best;
}
