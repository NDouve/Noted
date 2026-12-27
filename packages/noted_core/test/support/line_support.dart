// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Pages, boxes and devices for the tests of PageLine.

import 'package:noted_core/noted_core.dart';

/// A minute, in the time the boxes are stamped with.
const minute = 60 * 1000;

/// A box of paragraphs. [type] `x.none` has no codec: two changes conflict.
BoxRecord para(
  List<String> text, {
  String id = 'b',
  String type = 'x.none',
  required String rev,
  int? at,
  Bounds place = const Bounds(0, 0, 10, 10),
}) => BoxRecord.create(
  id: id,
  typeId: type,
  dataVersion: 1,
  bounds: place,
  data: RawJson.encode(text),
  snapshotText: text.join('\n'),
  rev: rev,
  at: at,
);

/// [b] edited to [text]: made from its revision.
BoxRecord edited(BoxRecord b, List<String> text, {required String rev, int? at, String? type}) {
  final next = b.withContent(
    data: RawJson.encode(text),
    dataVersion: 1,
    snapshotText: text.join('\n'),
    newRev: rev,
    at: at,
  );
  if (type == null) return next;
  final noted = next.noted.set('type', RawJson.encode(type));
  final fields = next.fields.set('noted', noted.toRaw());
  return BoxRecord.tryRead(fields, fields.toRaw())!;
}

NotedPage pageOf(List<CanvasNode> nodes, {String title = ''}) => reread(
  NotedPage.fromParts(
    NotedPage.create(PageMeta.create(id: 'p', title: title, order: 0)).top,
    PageMeta.create(id: 'p', title: title, order: 0),
    nodes,
  ),
);

/// [p] as the file it is saved to reads.
NotedPage reread(NotedPage p) => readPage(writePage(p));

BoxRecord boxOf(NotedPage p, [String id = 'b']) => p.node(id)! as BoxRecord;

List<String> linesOf(BoxRecord b) => (b.data!.decode()! as List).cast<String>();

/// The paragraphs shown in box [id], then those of each recorded version.
List<List<String>> texts(NotedPage p, [String id = 'b']) => [
  linesOf(boxOf(p, id)),
  for (final c in boxOf(p, id).conflicts)
    if (c.node case final node?) linesOf(readNode(node, fallbackId: '') as BoxRecord) else const ['(deleted)'],
];

/// One device with the page open: the file it knows, the screen and the line.
class Device {
  Device(NotedPage file, {this.name = 'A'}) : file = file, page = file;

  final String name;
  NotedPage file;
  NotedPage page;
  PageLine line = PageLine();
  int clock = 0;
  var _count = 0;
  final codecs = CodecRegistry()..register(const ParagraphCodec());

  BoxRecord box([String id = 'b']) => boxOf(page, id);

  void put(BoxRecord b) => page = page.replaceNode(b);

  /// Types a paragraph [text] at the end of box [id].
  void type(String text, {String id = 'b'}) {
    final b = box(id);
    put(edited(b, [...linesOf(b), text], rev: '$name${_count++}', at: clock += minute));
  }

  /// Saves the page: the file. The bytes forgotten are in [forgot].
  NotedPage save() {
    forgot = line.saved(file, page, at: clock);
    return file = page = reread(page);
  }

  bool forgot = false;

  /// Types and saves.
  NotedPage saved(String text, {String id = 'b'}) {
    type(text, id: id);
    return save();
  }

  /// [arrived] is the page file now: merged into the screen.
  LineMerge take(NotedPage arrived) {
    final m = line.merge(file, page, arrived, codecs, theirsTime: 7);
    if (m.lost case final why?) throw StateError(why);
    forgot = line.took(m, at: clock);
    file = arrived;
    page = m.page;
    return m;
  }
}

/// [b] with [lines] written into its file by another program: every stamp stays.
BoxRecord unstamped(BoxRecord b, List<String> lines) {
  final fields = b.fields
      .set('text', RawJson.encode(lines.join('\n')))
      .set('noted', b.noted.set('data', RawJson.encode(lines)).toRaw());
  return BoxRecord.tryRead(fields, fields.toRaw())!;
}

/// Paragraphs: both sides' additions stay, and so do their removals.
class ParagraphCodec extends BoxCodec<List<String>> {
  const ParagraphCodec();
  @override
  String get typeId => 'x.para';
  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  List<String> create() => const [];
  @override
  List<String> decode(Object? json, int storedVersion) => (json! as List).cast<String>();
  @override
  Object? encode(List<String> data) => data;
  @override
  String snapshotText(List<String> data) => data.join('\n');
  @override
  AiExposure aiExposure(List<String> data) => const AiHidden();
  @override
  MergeResult<List<String>> merge(List<String> base, List<String> mine, List<String> theirs) {
    List<String> less(List<String> from, List<String> what) {
      final out = [...from];
      what.forEach(out.remove);
      return out;
    }

    return Merged([...less(mine, less(base, theirs)), ...less(theirs, base)]);
  }
}
