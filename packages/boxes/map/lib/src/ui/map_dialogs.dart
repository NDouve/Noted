// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// What a map asks.
library;

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../map_model.dart';
import 'imagery_text.dart';

/// Whether the user turns imagery on: what it sends, and where.
Future<bool> askImagery(BuildContext context) async {
  final size = NotedMetrics.of(context).controlSize;
  final style = ButtonStyle(minimumSize: WidgetStatePropertyAll(Size(size, size)));
  final answer = await showDialog<bool>(
    context: context,
    useRootNavigator: true,
    builder: (context) => AlertDialog(
      title: const Text('Turn on imagery?'),
      content: const SingleChildScrollView(child: Text(imageryConsentText)),
      actions: [
        TextButton(style: style, onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(style: style, onPressed: () => Navigator.pop(context, true), child: const Text('Turn on')),
      ],
    ),
  );
  return answer ?? false;
}

/// Asks for a coordinate system of the list; null when canceled.
Future<MapCrsEntry?> askMapSystem(BuildContext context, {String? current}) => showDialog<MapCrsEntry>(
  context: context,
  useRootNavigator: true,
  builder: (context) => _SystemDialog(current: current),
);

class _SystemDialog extends StatefulWidget {
  const _SystemDialog({this.current});

  final String? current;

  @override
  State<_SystemDialog> createState() => _SystemDialogState();
}

class _SystemDialogState extends State<_SystemDialog> {
  List<MapCrsEntry> _found = mapCrsList;

  @override
  Widget build(BuildContext context) {
    final size = NotedMetrics.of(context).controlSize;
    return AlertDialog(
      title: const Text('Coordinate system'),
      content: SizedBox(
        width: 360,
        height: 360,
        child: Column(
          children: [
            TextField(
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Search by name or EPSG code'),
              onChanged: (text) => setState(() => _found = searchMapCrs(text)),
            ),
            Expanded(
              child: _found.isEmpty
                  ? const Center(child: Text('No system matches.'))
                  : ListView.builder(
                      itemCount: _found.length,
                      itemBuilder: (context, i) {
                        final entry = _found[i];
                        return ListTile(
                          selected: entry.id == widget.current,
                          title: Text(entry.name),
                          subtitle: Text(entry.id),
                          onTap: () => Navigator.pop(context, entry),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          style: ButtonStyle(minimumSize: WidgetStatePropertyAll(Size(size, size))),
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
      ],
    );
  }
}
