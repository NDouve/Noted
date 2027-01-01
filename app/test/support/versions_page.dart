// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// What a page file shows a person, read from its stored text alone: the words
// on the page, and those of each version it offers, at any depth. Used by the
// versions model (versions_world.dart).

import 'dart:convert';

final _word = RegExp(r'\bw[A-C]\d+x\b');

/// The words in [text], in order, with repeats.
List<String> wordsIn(String text) => [for (final m in _word.allMatches(text)) m[0]!];

/// The words in every text of [json], a decoded JSON value, in order.
List<String> wordsInside(Object? json) => switch (json) {
  final String s => wordsIn(s),
  final List<Object?> l => [for (final x in l) ...wordsInside(x)],
  final Map<Object?, Object?> m => [for (final x in m.values) ...wordsInside(x)],
  _ => const [],
};

/// The clear text of an encrypted box's stored [data], or null when no key fits.
typedef OpenSealed = String? Function(Map<String, Object?> data);

/// A version offered in a conflict.
final class VersionView {
  VersionView(this.own, this.inside, {this.words = const [], this.isDeletion = false, this.time, this.rev});

  /// Its own words, without those of the versions recorded inside it.
  final Set<String> own;
  final List<VersionView> inside;

  /// Its words in order, with repeats.
  final List<String> words;
  final bool isDeletion;

  /// When its text was written, and its revision, as [BoxView.time] and [BoxView.rev].
  final DateTime? time;
  final String? rev;

  late final Set<String> all = {...own, for (final v in inside) ...v.all};
}

final class BoxView {
  BoxView(this.id, this.type, this.words, this.versions, {required this.isSealed, this.time, this.rev, this.ancestorRev});

  final String id;
  final String type;

  /// The words the box shows, with repeats.
  final List<String> words;
  final List<VersionView> versions;
  final bool isSealed;

  /// When its text was written, by the clock of the device that did.
  final DateTime? time;

  /// Its revision, and that of the version it was made from, where the file says so.
  final String? rev, ancestorRev;

  /// Every word the box shows or offers.
  late final Set<String> all = {...words, for (final v in versions) ...v.all};
}

/// What stands for the page's title where a box is meant.
const titleBox = 'title';

/// One page as its text shows it.
final class PageView {
  PageView(this.boxes, {this.title = const {}});

  final List<BoxView> boxes;

  /// The words of the page's title.
  final Set<String> title;

  /// What each box shows or offers, and the title under [titleBox].
  late final Map<String, Set<String>> byBox = {for (final b in boxes) b.id: b.all, titleBox: title};

  static final empty = PageView(const []);

  factory PageView.read(String text, {OpenSealed? open}) {
    final page = jsonDecode(text);
    final nodes = page is Map ? page['nodes'] : null;
    return PageView([
      if (nodes is List)
        for (final (i, n) in nodes.indexed)
          if (n is Map) _box(n, '#$i', open),
    ], title: wordsInside(page is Map && page['noted'] is Map ? (page['noted'] as Map)['title'] : null).toSet());
  }

  static BoxView _box(Map<dynamic, dynamic> node, String place, OpenSealed? open) {
    final noted = node['noted'];
    final head = noted is Map ? noted : const <String, Object?>{};
    final id = node['id'] is String ? node['id']! as String : place;
    final seal = head['seal'];
    return BoxView(
      id,
      '${head['type'] ?? 'foreign'}',
      _wordsOf(node, head, open),
      [
        if (head['conflicts'] case final List<Object?> all)
          for (final c in all)
            if (c is Map) _version(c, open),
      ],
      isSealed: seal is Map && (seal['box'] ?? id) == id,
      time: head['at'] is int ? DateTime.fromMillisecondsSinceEpoch(head['at'] as int) : null,
      rev: head['rev'] is String ? head['rev'] as String : null,
      ancestorRev: head['baseRev'] is String && head['baseRev'] != head['rev'] ? head['baseRev'] as String : null,
    );
  }

  static VersionView _version(Map<dynamic, dynamic> record, OpenSealed? open) {
    final node = record['node'];
    if (node is! Map) return VersionView(const {}, const [], isDeletion: true);
    final box = _box(node, '', open);
    return VersionView(box.words.toSet(), box.versions, words: box.words, time: box.time, rev: box.rev);
  }

  static List<String> _wordsOf(Map<dynamic, dynamic> node, Map<dynamic, dynamic> head, OpenSealed? open) {
    final data = head['data'];
    if (data is Map && data['kid'] is String) {
      return wordsIn(open?.call(data.cast<String, Object?>()) ?? '');
    }
    if (data != null) return wordsInside(data);
    return wordsIn('${node['text'] ?? ''} ${node['url'] ?? ''}');
  }

  /// How often each word stands on the page.
  late final Map<String, int> live = () {
    final out = <String, int>{};
    for (final b in boxes) {
      for (final w in b.words) {
        out[w] = (out[w] ?? 0) + 1;
      }
    }
    for (final w in title) {
      out[w] = (out[w] ?? 0) + 1;
    }
    return out;
  }();

  late final Set<String> offered = {
    for (final b in boxes)
      for (final v in b.versions) ...v.all,
  };

  late final Set<String> all = {for (final b in boxes) ...b.all, ...title};

  /// Every offered version, at any depth.
  Iterable<VersionView> get versions sync* {
    Iterable<VersionView> walk(List<VersionView> list) sync* {
      for (final v in list) {
        yield v;
        yield* walk(v.inside);
      }
    }

    for (final b in boxes) {
      yield* walk(b.versions);
    }
  }

  BoxView? box(String id) => boxes.where((b) => b.id == id).firstOrNull;

  /// The box that shows [word], else the one that offers it.
  BoxView? boxOf(String word) =>
      boxes.where((b) => b.words.contains(word)).firstOrNull ?? boxes.where((b) => b.all.contains(word)).firstOrNull;
}
