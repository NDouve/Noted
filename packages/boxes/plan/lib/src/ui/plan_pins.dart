// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/widgets.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart' show NotedLinkKind, parseNotedLink;

import '../../plan_model.dart';
import '../model/plan_snapshot.dart' show controlCharacters;
import 'active_plan.dart';
import 'plan_detail_controls.dart';

/// The keys of what the panel has for a pin.
const Key planPinPageKey = ValueKey('plan-pin-page');
const Key planOpenLinkKey = ValueKey('plan-open-link');
const Key planChangePageKey = ValueKey('plan-change-page');

/// What stands for the title of a page the host doesn't give, whatever the
/// reason.
const String noPageTitle = 'Page not available';

// All of a title on one line, half a character as a mark: a text with one can't
// be drawn.
String _oneLine(String title) => String.fromCharCodes([
  for (final rune in title.runes) rune >= 0xd800 && rune < 0xe000 ? 0xfffd : rune,
]).replaceAll(controlCharacters, ' ').trim();

/// The titles of the pages that pins link to, as the host gives them while they
/// show. They go with the widget: the plan, its text and its notices never hold
/// one, since who reads those may not be allowed to read the page (0253).
mixin PinPageTitles<T extends StatefulWidget> on State<T> {
  Map<String, String>? _titles;
  int _asked = 0;

  /// Asks the host again.
  Future<void> readTitles() async {
    final asked = ++_asked;
    var pages = const <LinkablePage>[];
    try {
      pages = await notedLinkHost?.pages() ?? pages;
    } on Object catch (e) {
      debugPrint('Noted: reading the pages for pins failed: ${e.runtimeType}');
    }
    if (mounted && asked == _asked) setState(() => _titles = {for (final page in pages) page.id: page.title});
  }

  /// Empty until the host has answered.
  String titleOf(PlanPin pin) {
    final titles = _titles, link = parseNotedLink(pin.href);
    if (titles == null) return '';
    final title = link?.kind == NotedLinkKind.page ? titles[link!.id] : null;
    return title == null ? noPageTitle : _oneLine(title);
  }
}

/// The page of a selected pin, and what can be done with it.
class PlanPinDetails extends StatefulWidget {
  const PlanPinDetails({super.key, required this.plan, required this.pin});

  final ActivePlan plan;
  final PlanPin pin;

  @override
  State<PlanPinDetails> createState() => _PlanPinDetailsState();
}

class _PlanPinDetailsState extends State<PlanPinDetails> with PinPageTitles {
  final FocusNode _open = FocusNode(debugLabel: 'Plan open link');

  @override
  void initState() {
    super.initState();
    readTitles();
    _answer();
  }

  @override
  void didUpdateWidget(PlanPinDetails oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.pin, widget.pin)) readTitles();
    _answer();
  }

  @override
  void dispose() {
    _open.dispose();
    super.dispose();
  }

  void _answer() {
    if (!widget.plan.takePinRequest()) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _open.requestFocus();
    });
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      PlanDetailValue('Page', titleOf(widget.pin), key: planPinPageKey, maxLines: 3),
      PlanDetailButton(key: planOpenLinkKey, text: 'Open link', onPressed: widget.plan.openLink, focusNode: _open),
      if (widget.plan.canChoosePage)
        PlanDetailButton(key: planChangePageKey, text: 'Change page', onPressed: widget.plan.changePage),
    ],
  );
}
