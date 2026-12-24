// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_core/noted_core.dart';

/// A page the link pickers offer.
@immutable
final class LinkablePage {
  const LinkablePage(this.id, this.path);

  final String id;

  /// Binder (or `Pages`), parent pages and the page's own title.
  final List<String> path;

  String get title => path.last;
}

/// A box the link picker offers on a page.
@immutable
final class LinkableBox {
  const LinkableBox(this.id, this.label);

  final String id;

  /// Its first line, or its type when it has no text (an encrypted box is
  /// always labelled by its type).
  final String label;
}

/// What opening a page or box link did.
enum NotedLinkResult {
  opened,
  pageGone,
  pageUnavailable,
  boxGone,

  /// The user chose to stay on the page they were on: nothing is said.
  cancelled,
}

/// What the app offers for links that open in Noted (Box API 0.22, additive:
/// a host hook, [notedLinkHost], not a member of `BoxContext`). The app sets
/// it while its notebook is on screen; a module that finds none leaves page
/// and box links to the question that other `noted:` links get.
abstract interface class NotedLinkHost {
  /// Opens the page [link] names, or the box's page with the box selected and
  /// in view. A page or box that isn't there (or is in no loaded binder or
  /// folder) opens nothing and answers `pageGone` or `boxGone`; a page the host has but can't read now (a binder that is away) answers `pageUnavailable`.
  /// `cancelled` when the user, asked about unsaved changes, stayed. Other
  /// failures the host tells the user itself.
  Future<NotedLinkResult> open(NotedLink link);

  /// Every page that can be linked, in sidebar order.
  Future<List<LinkablePage>> pages();

  /// The boxes of page [pageId] that can be linked, in reading order.
  Future<List<LinkableBox>> boxesOn(String pageId);
}

/// The host of page and box links; null where none is set.
NotedLinkHost? notedLinkHost;

/// What a link to a missing page says.
const String pageGoneNotice = "That page isn't there.";

/// What a link to a page that exists but can't be read now says.
const String pageUnavailableNotice = "That page isn't available right now.";

/// What a link to a missing box says.
const String boxGoneNotice = "That box isn't there.";

/// Opens [href] in Noted when it is a page or box link ([parseNotedLink]) and
/// a [notedLinkHost] is set, without a question; a page or box that is gone
/// shows its notice on [messenger]. False when [href] is not for Noted to open
/// (any other `noted:` form, and every other link, keep their usual way).
Future<bool> openNotedLink(String href, {ScaffoldMessengerState? messenger}) async {
  final link = parseNotedLink(href);
  final host = notedLinkHost;
  if (link == null || host == null) return false;
  final NotedLinkResult result;
  try {
    result = await host.open(link);
  } on Object catch (e) {
    debugPrint('Noted: opening a Noted link failed: ${e.runtimeType}');
    messenger?.showSnackBar(const SnackBar(content: Text("This link can't be opened.")));
    return true;
  }
  final notice = switch (result) {
    NotedLinkResult.opened || NotedLinkResult.cancelled => null,
    NotedLinkResult.pageGone => pageGoneNotice,
    NotedLinkResult.pageUnavailable => pageUnavailableNotice,
    NotedLinkResult.boxGone => boxGoneNotice,
  };
  if (notice != null && messenger != null && messenger.mounted) {
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(content: Text(notice)));
  }
  return true;
}

/// Asks the open page's canvas to select box [boxId] and bring it into view
/// (a box link was opened). Host only: set on `PageCanvas.revealRequests`.
@immutable
final class BoxRevealRequest {
  const BoxRevealRequest({required this.pageId, required this.boxId});

  final String pageId;
  final String boxId;
}
