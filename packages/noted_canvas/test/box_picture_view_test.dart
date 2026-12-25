// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io' show ZLibCodec;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

// The picture snapshot of a box this device can't run (0035, Box API 0.35):
// shown under the label with the text as its description, or the text when
// there is none that can be shown.

/// A whole 1 x 1 PNG.
const _pixel = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';

class _Codec extends BoxCodec<String> {
  const _Codec(this.typeId, {this.picture = false});

  @override
  final String typeId;
  final bool picture;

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
  Uint8List? snapshotPicture(String data) => picture ? base64Decode(_pixel) : null;
  @override
  AiExposure aiExposure(String data) => AiText(data);
}

class _Module extends BoxModule<String> {
  const _Module(this.codec);

  @override
  final _Codec codec;

  @override
  Widget buildEditor(BuildContext context, BoxContext<String> box) => const Text('live');
  @override
  Widget buildView(BuildContext context, BoxContext<String> box) => const Text('live');
}

const _pictured = _Codec('test.pic', picture: true);

/// A whole PNG of [width] x [height] gray pixels: small to store, large decoded.
Uint8List _gray(int width, int height) {
  int crc(List<int> bytes) {
    var c = 0xFFFFFFFF;
    for (final b in bytes) {
      c ^= b;
      for (var k = 0; k < 8; k++) {
        c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
      }
    }
    return c ^ 0xFFFFFFFF;
  }

  List<int> word(int v) => (ByteData(4)..setUint32(0, v)).buffer.asUint8List();
  List<int> chunk(String type, List<int> data) {
    final body = [...ascii.encode(type), ...data];
    return [...word(data.length), ...body, ...word(crc(body))];
  }

  return Uint8List.fromList([
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
    ...chunk('IHDR', [...word(width), ...word(height), 8, 0, 0, 0, 0]),
    ...chunk('IDAT', ZLibCodec().encode(Uint8List((width + 1) * height))),
    ...chunk('IEND', const []),
  ]);
}

/// A box of [type] whose header holds [picture] as stored.
BoxRecord _stored(Object? picture, {String type = 'test.unknown'}) => BoxRecord.create(
  id: 'b',
  typeId: type,
  dataVersion: 1,
  bounds: const Bounds(50, 50, 300, 200),
  data: RawJson.encode('x'),
  snapshotText: 'the text',
  rev: 'r',
  picture: RawJson.encode(picture),
);

NotedPage _pageOf(BoxRecord b) => NotedPage.create(PageMeta.create(id: 'p', title: 'T', order: 0)).insertNode(b);

void main() {
  late ModuleRegistry modules;

  setUp(() {
    modules = ModuleRegistry()
      ..register(const _Module(_Codec('test.note')), alwaysOn: true, isDefault: true)
      ..register(const _Module(_pictured));
  });

  Future<CanvasController> pump(WidgetTester t, BoxRecord box, {Set<String> disallowed = const {}}) async {
    final c = CanvasController(_pageOf(box), modules)..disallowedTypes = disallowed;
    addTearDown(c.dispose);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PageCanvas(controller: c, disallowedTypes: disallowed),
        ),
      ),
    );
    await t.pump();
    return c;
  }

  Future<void> pumpView(WidgetTester t, String? picture, {String text = 'the text', String label = 'label'}) =>
      t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: UnsupportedBoxView(
              text: text,
              label: label,
              picture: picture == null ? null : RawJson.encode(picture),
            ),
          ),
        ),
      );

  Uint8List shown(WidgetTester t) {
    final image = t.widget<Image>(find.byType(Image)).image;
    return ((image is ResizeImage ? image.imageProvider : image) as MemoryImage).bytes;
  }

  /// The pixels held for the picture once it is decoded.
  Future<(int, int)> decoded(WidgetTester t) async {
    await t.runAsync(() => precacheImage(t.widget<Image>(find.byType(Image)).image, t.element(find.byType(Image))));
    await t.pump();
    final image = t.widget<RawImage>(find.byType(RawImage)).image!;
    return (image.width, image.height);
  }

  testWidgets('module off: the picture shows with the text as its description, and the node stays byte for byte', (
    t,
  ) async {
    final box = commitBox(createBox(_pictured, const Bounds(50, 50, 300, 200)), _pictured, 'a lid');
    final before = writePage(_pageOf(box));
    modules.setEnabled('test.pic', false);
    final c = await pump(t, box);
    expect(find.text('live'), findsNothing);
    expect(find.text('Editable on other devices'), findsOneWidget);
    expect(shown(t), base64Decode(_pixel));
    expect(find.text('a lid'), findsNothing);
    expect(find.bySemanticsLabel('a lid'), findsOneWidget);
    // Fitted into the box, under the label.
    expect(t.widget<Image>(find.byType(Image)).fit, BoxFit.contain);
    final image = t.getRect(find.byType(Image));
    expect(image.width, greaterThan(200));
    expect(image.top, greaterThanOrEqualTo(t.getRect(find.text('Editable on other devices')).bottom));
    expect(writePage(c.page), before);
  });

  testWidgets('a type the page does not allow shows it too', (t) async {
    final box = commitBox(createBox(_pictured, const Bounds(50, 50, 300, 200)), _pictured, 'a lid');
    await pump(t, box, disallowed: {'test.pic'});
    expect(find.text('Not allowed on this page'), findsOneWidget);
    expect(find.byType(Image), findsOneWidget);
  });

  testWidgets('a live box does not show it', (t) async {
    await pump(t, commitBox(createBox(_pictured, const Bounds(50, 50, 300, 200)), _pictured, 'a lid'));
    expect(find.text('live'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
  });

  testWidgets('without one that can be shown the text shows, and nothing throws', (t) async {
    final header = base64Decode(_pixel);
    ByteData.sublistView(header).setUint32(16, 1025);
    for (final value in <Object?>[
      null,
      7,
      {'png': _pixel},
      '',
      'not base64!',
      base64Encode(utf8.encode('<svg/>' * 20)),
      base64Encode(header),
      '$_pixel${'A' * 90000}',
    ]) {
      await pump(t, _stored(value));
      expect(find.byType(Image), findsNothing, reason: '$value');
      expect(find.text('the text'), findsOneWidget, reason: '$value');
      expect(t.takeException(), isNull);
    }
  });

  testWidgets('a picture with a good header that does not decode gives the text', (t) async {
    // The chunks pass; the image data is garbage.
    final bytes = base64Decode(_pixel)..fillRange(41, 54, 0xFF);
    final cut = base64Encode(bytes);
    expect(decodeBoxPicture(RawJson.encode(cut)), isNotNull);
    await t.runAsync(() async {
      await pumpView(t, cut);
      for (var i = 0; i < 200 && find.text('the text').evaluate().isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
        await t.pump();
      }
    });
    expect(find.text('the text'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('never for an encrypted box, by its type or its header', (t) async {
    await pump(t, _stored(_pixel, type: 'noted.encrypted'));
    expect(find.byType(Image), findsNothing);
    expect(find.text('the text'), findsOneWidget);

    final plain = _stored(_pixel);
    final fields = plain.fields.set('noted', plain.noted.set('cipher', RawJson.encode('x')).toRaw());
    await pump(t, BoxRecord.tryRead(fields, fields.toRaw())!);
    expect(find.byType(Image), findsNothing);
  });

  testWidgets('decoded once for each stored picture, not on every build', (t) async {
    await pumpView(t, _pixel);
    final first = shown(t);
    await pumpView(t, _pixel, label: 'another label');
    expect(shown(t), same(first));
    // The same picture read again from the file.
    await pumpView(t, String.fromCharCodes(_pixel.codeUnits));
    expect(shown(t), same(first));

    final other = base64Decode(_pixel);
    other[other.length - 1] ^= 1;
    await pumpView(t, base64Encode(other));
    expect(shown(t), other);
    await pumpView(t, null);
    expect(find.text('the text'), findsOneWidget);
  });

  testWidgets('moving the box does not decode it again', (t) async {
    final c = await pump(t, _stored(_pixel));
    final first = shown(t);
    final box = c.page.node('b')! as BoxRecord;
    await pump(t, box.withBounds(const Bounds(90, 70, 300, 200)));
    expect(shown(t), same(first));
  });

  testWidgets('decoded near the size it is drawn at, never larger than it is', (t) async {
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final large = base64Encode(_gray(1024, 512));
    expect(large.length, lessThan(4000));
    await pump(t, _stored(large));
    // The box is 300 wide, less its padding.
    expect(await decoded(t), (320, 160));

    final small = base64Encode(_gray(40, 20));
    await pumpView(t, small);
    expect(await decoded(t), (40, 20));
  });

  testWidgets('a zoom decodes it again only when it passes a power of two', (t) async {
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final large = _stored(base64Encode(_gray(1024, 512)));
    final c = CanvasController(_pageOf(large), modules);
    addTearDown(c.dispose);
    final key = GlobalKey<PageCanvasState>();
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PageCanvas(key: key, controller: c),
        ),
      ),
    );
    ImageProvider image() => t.widget<Image>(find.byType(Image)).image;
    Future<Object> at(double scale) async {
      key.currentState!.zoomTo(scale);
      await t.pump();
      expect(key.currentState!.scale, closeTo(scale, 0.001));
      return image();
    }

    final one = await at(1);
    final some = await at(1.2);
    expect(await at(1.9), some);
    expect(some, isNot(one));
    expect(await at(1), one);
    expect(await at(0.6), one);
    await at(1.5);
    expect(await decoded(t), (576, 288));
  });
}
