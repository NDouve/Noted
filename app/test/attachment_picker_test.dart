// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:typed_data';

// ignore: depend_on_referenced_packages
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/attachment_platform.dart';

/// Refuses what the iOS plugin refuses: a group that filters without
/// identifiers.
final class _IosPicker extends FileSelectorPlatform {
  _IosPicker(this.files);

  final List<XFile> files;
  List<XTypeGroup> asked = const [];

  @override
  Future<List<XFile>> openFiles({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async {
    asked = acceptedTypeGroups ?? const [];
    for (final group in asked) {
      if (!group.allowsAny && (group.uniformTypeIdentifiers?.isEmpty ?? true)) {
        throw ArgumentError('uniformTypeIdentifiers is needed on iOS');
      }
    }
    return files;
  }
}

void main() {
  _IosPicker picker() {
    final before = FileSelectorPlatform.instance;
    addTearDown(() => FileSelectorPlatform.instance = before);
    final picker = _IosPicker([
      XFile.fromData(Uint8List.fromList([1, 2]), name: 'a.png', path: 'a.png'),
    ]);
    FileSelectorPlatform.instance = picker;
    return picker;
  }

  test('on iOS, images can be picked: every kind has its identifier', () async {
    final ios = picker();
    expect(await pickAttachments(imagesOnly: true), hasLength(1));
    expect(ios.asked.single.extensions, pickableImageExtensions);
    expect(ios.asked.single.uniformTypeIdentifiers, [
      'public.png',
      'public.jpeg',
      'com.compuserve.gif',
      'org.webmproject.webp',
      'com.microsoft.bmp',
    ]);
  });

  test('on iOS, any file can be picked', () async {
    picker();
    expect(await pickAttachments(imagesOnly: false), hasLength(1));
  });
}
