// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Two devices on one page with a text box and a flow box: random typing,
// deletes, undos, seals and syncs, most of them in one frame. What was typed is
// on a device or in the file until its author deletes or undoes it, and a box
// deleted here stays deleted.
//
// `--dart-define=TWO_DEVICE_SEEDS=200` runs seeds 0 to 199 too, and
// `--dart-define=TWO_DEVICE_SEED=17` that one alone. A failure prints its steps.

import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

const int _seeds = int.fromEnvironment('TWO_DEVICE_SEEDS', defaultValue: 40);
const int _onlySeed = int.fromEnvironment('TWO_DEVICE_SEED', defaultValue: -1);

// A box deleted here, brought back by a sync and typed into, all in one frame.
const int _deletedAndBack = 220;

const _noteId = 'a000000000000001', _flowId = 'a000000000000002';

class _TextCodec extends BoxCodec<String> {
  const _TextCodec();
  @override
  String get typeId => 'test.note';
  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  String create() => '';
  @override
  String decode(Object? json, int storedVersion) => json! as String;
  @override
  Object? encode(String data) => data;
  @override
  String snapshotText(String data) => data;
  @override
  AiExposure aiExposure(String data) => AiText(data);
}

/// Keeps what the last build gave the box, which is what a user types into.
class _Module<D> extends BoxModule<D> {
  _Module(this.codec);

  @override
  final BoxCodec<D> codec;
  BuildContext? context;
  BoxContext<D>? box;
  D? data;

  @override
  Widget buildEditor(BuildContext context, BoxContext<D> box) {
    this.context = context;
    this.box = box;
    data = box.data;
    return const SizedBox();
  }

  @override
  Widget buildView(BuildContext context, BoxContext<D> box) => buildEditor(context, box);
}

class _Device {
  _Device(String name, NotedPage file) : base = file {
    c = CanvasController(
      file,
      ModuleRegistry()
        ..register(note, alwaysOn: true, isDefault: true)
        ..register(flow, alwaysOn: true),
      onChanged: (_) {},
      deviceName: name,
    );
    framed();
  }

  final note = _Module<String>(const _TextCodec());
  final flow = _Module<FlowData>(const FlowCodec());
  late final CanvasController c;

  /// The page as this device last synced it.
  NotedPage base;

  /// The boxes on screen, and those of them shown sealed.
  Set<String> shown = {}, sealed = {};

  /// Deleted here and not synced yet; and in this frame.
  final Set<String> deleted = {}, deletedInFrame = {};

  void framed() {
    deletedInFrame.clear();
    shown = {
      for (final n in c.page.nodes)
        if (n is BoxRecord) n.id,
    };
    sealed = {
      for (final n in c.page.nodes)
        if (n is BoxRecord && n.isSealed) n.id,
    };
  }
}

String _dump(NotedPage page) => [
  for (final n in page.nodes)
    if (n is BoxRecord) n.toRaw().text,
].join('\n');

class _Run {
  _Run(this.seed) : random = Random(seed) {
    final note = commitBox(createBox(const _TextCodec(), const Bounds(50, 50, 200, 60)), const _TextCodec(), 'start');
    file = NotedPage.create(PageMeta.create(id: 'p', title: 'T', order: 0))
        .insertNode(note.withId(_noteId))
        .insertNode(createBox(const FlowCodec(), const Bounds(50, 200, 400, 300)).withId(_flowId));
    devices = [_Device('A', file), _Device('B', file)];
  }

  final int seed;
  final Random random;
  late NotedPage file;
  late final List<_Device> devices;

  /// Every token typed, and those their author deleted or undid.
  final Set<String> typed = {}, dropped = {};
  final List<String> steps = [];

  Set<String> _in(String text) => {
    for (final k in typed)
      if (text.contains(k)) k,
  };

  void sync(_Device d) {
    final merged = mergePage(
      d.base,
      d.c.page,
      file,
      d.c.modules.codecs,
      theirsTime: DateTime.now().millisecondsSinceEpoch,
    ).page;
    if (_dump(merged) != _dump(d.c.page)) d.c.applyExternal(merged);
    file = d.base = merged;
    d.deleted.clear();
  }

  void typeNote(_Device d, String token) {
    // Neither a box shown sealed nor one the user just deleted takes typing.
    if (!d.shown.contains(_noteId) || d.sealed.contains(_noteId) || d.deletedInFrame.contains(_noteId)) return;
    final next = '${d.note.data} $token';
    d.note.box!.commit(next);
    d.note.data = next;
    typed.add(token);
  }

  void typeFlow(_Device d, String token) {
    final data = d.flow.data;
    if (data == null || !d.shown.contains(_flowId) || !d.flow.context!.mounted) return;
    final item = data.items.isNotEmpty && random.nextBool() ? data.items[random.nextInt(data.items.length)] : null;
    final result = commitFlowOps(d.flow.context!, d.flow.box!, data, [
      item == null
          ? FlowWireOp.addItem({'id': newId(), 'title': token})
          : FlowWireOp.updateItem(item.id, {'title': '${item.title} $token'}),
    ]);
    // A refusal is told to the user, whose editor keeps the text.
    if (result is! FlowOpsApplied) return;
    d.flow.data = result.data;
    typed.add(token);
  }

  void delete(_Device d, String id) {
    if (!d.c.canDelete(id)) return;
    dropped.addAll(_in(d.c.page.node(id)!.toRaw().text));
    d.c.delete(id);
    d.deleted.add(id);
    d.deletedInFrame.add(id);
  }

  void undo(_Device d) {
    final before = _in(_dump(d.c.page));
    d.c.undo();
    dropped.addAll(before.difference(_in(_dump(d.c.page))));
    d.deleted.removeWhere((id) => d.c.page.node(id) != null);
  }

  void seal(String id) {
    final box = file.node(id);
    if (box is! BoxRecord || box.isSealed) return;
    file = file.replaceNode(box.withSeal(BoxSeal(rev: box.rev, at: 5, by: 'steward')));
  }

  /// One random action; whether a frame must follow it.
  bool step(int n) {
    final d = devices[random.nextInt(2)];
    final token = 'k${seed}x${n}z';
    String either() => random.nextBool() ? _noteId : _flowId;
    final (what, run) = switch (random.nextInt(100)) {
      < 25 => ('types in the note', () => typeNote(d, token)),
      < 50 => ('types in the flow', () => typeFlow(d, token)),
      < 58 => ('deletes a box', () => delete(d, either())),
      < 68 => ('undoes', () => undo(d)),
      < 72 => ('finds a box of the file sealed', () => seal(either())),
      _ => ('syncs', () => sync(d)),
    };
    run();
    steps.add('$n ${d == devices.first ? 'A' : 'B'} $what${typed.contains(token) ? ': $token' : ''}');
    return what == 'undoes';
  }

  void check() {
    for (final d in devices) {
      for (final id in d.deleted) {
        expect(d.c.page.node(id), isNull, reason: 'seed $seed: a box deleted here came back\n${steps.join('\n')}');
      }
    }
    final kept = {for (final d in devices) ..._in(_dump(d.c.page)), ..._in(_dump(file))};
    expect(
      typed.difference(dropped).difference(kept),
      isEmpty,
      reason: 'seed $seed: typed text is gone\n${steps.join('\n')}',
    );
  }
}

void main() {
  testWidgets('typed text is kept, and a box deleted here stays deleted', (t) async {
    t.view.physicalSize = const Size(1400, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    var typed = 0;
    for (final seed in _onlySeed >= 0 ? [_onlySeed] : [_deletedAndBack, for (var i = 0; i < _seeds; i++) i]) {
      final run = _Run(seed);
      await t.pumpWidget(
        MaterialApp(
          key: ValueKey(seed),
          home: Scaffold(
            body: Row(
              children: [for (final d in run.devices) SizedBox(width: 700, child: PageCanvas(controller: d.c))],
            ),
          ),
        ),
      );
      Future<void> frame() async {
        await t.pumpAndSettle();
        for (final d in run.devices) {
          d.framed();
        }
        run.steps.add('-- frame');
      }

      await frame();
      for (var n = 0; n < 30; n++) {
        final needsFrame = run.step(n);
        run.check();
        if (run.random.nextInt(100) < 35 || needsFrame) await frame();
      }
      for (final d in [...run.devices, run.devices.first]) {
        run.sync(d);
      }
      await frame();
      run.check();
      expect(t.takeException(), isNull, reason: 'seed $seed');
      typed += run.typed.length;
    }
    expect(typed, greaterThan(0));
  });
}
