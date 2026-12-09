// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

/// What a picker chose: the link's address (by id, so it survives a move or a
/// rename) and the text to show when the link is inserted at a bare caret.
typedef PickedLink = ({String href, String text});

/// Asks for a page from [host]'s list, searchable by title and path. Null if
/// cancelled.
Future<LinkablePage?> pickPage(
  BuildContext context,
  NotedLinkHost host, {
  String title = 'Link to page',
}) => showDialog<LinkablePage>(
  context: context,
  useRootNavigator: true,
  builder: (_) => _PickList<LinkablePage>(
    title: title,
    load: host.pages,
    searchText: (p) => p.path.join(' / '),
    itemKey: (p) => p.id,
    titleOf: (p) => p.title,
    subtitleOf: (p) => p.path.length > 1
        ? p.path.sublist(0, p.path.length - 1).join(' / ')
        : null,
    searchable: true,
  ),
);

/// Asks for a page, then a box on it. Null if cancelled at either step.
Future<LinkableBox?> pickBox(BuildContext context, NotedLinkHost host) async {
  final page = await pickPage(
    context,
    host,
    title: 'Link to box: choose its page',
  );
  if (page == null || !context.mounted) return null;
  return showDialog<LinkableBox>(
    context: context,
    useRootNavigator: true,
    builder: (_) => _PickList<LinkableBox>(
      title: 'Link to box on ${page.title}',
      load: () => host.boxesOn(page.id),
      searchText: (b) => b.label,
      itemKey: (b) => b.id,
      titleOf: (b) => b.label,
      subtitleOf: (_) => null,
      searchable: false,
      emptyText: 'No boxes on this page.',
    ),
  );
}

/// The address and inserted text for a picked page.
PickedLink pageLinkFor(LinkablePage p) =>
    (href: notedPageLink(p.id), text: p.title);

/// The address and inserted text for a picked box.
PickedLink boxLinkFor(LinkableBox b) =>
    (href: notedBoxLink(b.id), text: b.label);

class _PickList<T> extends StatefulWidget {
  const _PickList({
    required this.title,
    required this.load,
    required this.searchText,
    required this.itemKey,
    required this.titleOf,
    required this.subtitleOf,
    required this.searchable,
    this.emptyText = 'No pages.',
  });

  final String title;
  final Future<List<T>> Function() load;
  final String Function(T) searchText;
  final String Function(T) itemKey;
  final String Function(T) titleOf;
  final String? Function(T) subtitleOf;
  final bool searchable;
  final String emptyText;

  @override
  State<_PickList<T>> createState() => _PickListState<T>();
}

class _PickListState<T> extends State<_PickList<T>> {
  List<T>? _items;
  String _query = '';

  @override
  void initState() {
    super.initState();
    widget.load().then(
      (items) {
        if (mounted) setState(() => _items = items);
      },
      onError: (Object _) {
        if (mounted) setState(() => _items = const []);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final items = _items;
    final words = _query
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .toList();
    final List<T> shown = items == null
        ? <T>[]
        : [
            for (final i in items)
              if (words.every(widget.searchText(i).toLowerCase().contains)) i,
          ];
    return AlertDialog(
      title: Text(widget.title, maxLines: 2, overflow: TextOverflow.ellipsis),
      content: SizedBox(
        width: 420,
        height: 360,
        child: Column(
          children: [
            if (widget.searchable)
              TextField(
                key: const ValueKey('link-picker-search'),
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'Search',
                  prefixIcon: Icon(Icons.search),
                ),
                onChanged: (v) => setState(() => _query = v),
              ),
            Expanded(
              child: items == null
                  ? const Center(child: CircularProgressIndicator())
                  : shown.isEmpty
                  ? Center(
                      child: Text(
                        items.isEmpty ? widget.emptyText : 'No matches.',
                      ),
                    )
                  : ListView.builder(
                      itemCount: shown.length,
                      itemBuilder: (context, i) {
                        final item = shown[i];
                        final sub = widget.subtitleOf(item);
                        return ListTile(
                          key: ValueKey(
                            'link-picker-item-${widget.itemKey(item)}',
                          ),
                          dense: true,
                          title: Text(
                            widget.titleOf(item),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: sub == null
                              ? null
                              : Text(
                                  sub,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                          onTap: () => Navigator.of(context).pop(item),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
      ],
    );
  }
}
