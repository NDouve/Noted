// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

/// The page that `pageLink` is of.
const LinkablePage quotes = LinkablePage('0123456789abcdef', ['Pages', 'Kitchen quotes']);
const LinkablePage garden = LinkablePage('00000000000000aa', ['Pages', 'Garden']);

/// The app's pages, and its page picker, which waits for [pick].
final class PlanPages implements NotedLinkHost {
  /// It is the app's until the test ends.
  PlanPages() {
    notedLinkHost = this;
    addTearDown(() => notedLinkHost = null);
  }

  List<LinkablePage> all = [quotes, garden];
  Error? failure;

  /// How often the pages were asked for.
  int reads = 0;

  /// The links that were opened, and what comes of the next one.
  final List<String> opened = [];
  Future<NotedLinkResult> Function() answer = () async => NotedLinkResult.opened;

  /// The pickers that wait for the user, the last one last.
  final List<Completer<LinkablePage?>> pickers = [];

  Future<LinkablePage?> choose() {
    final picker = Completer<LinkablePage?>();
    pickers.add(picker);
    return picker.future;
  }

  /// Ends the picker that shows, with a page or without one.
  Future<void> pick(LinkablePage? page) async {
    pickers.removeLast().complete(page);
    await Future<void>.value();
    await Future<void>.value();
  }

  @override
  Future<NotedLinkResult> open(NotedLink link) {
    opened.add(link.href);
    return answer();
  }

  @override
  Future<List<LinkablePage>> pages() async {
    reads++;
    if (failure case final failure?) throw failure;
    return all;
  }

  @override
  Future<List<LinkableBox>> boxesOn(String pageId) async => const [];
}
