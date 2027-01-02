// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// On Windows one file has several spellings: the app joins a path with '\', and
// a folder listing does, while a test that builds '$folder/name' uses '/'. A test
// never compares two paths as text; it goes through one of these.

/// [path] in the one form all its spellings share: '/' between the names and, on
/// Windows, lower case. Only to compare, to look for a part of it, or as the key of
/// a map. [windows] is for tests.
String pathKey(String path, {bool? windows}) {
  final p = path.replaceAll(RegExp(r'[/\\]+'), '/');
  return (windows ?? Platform.isWindows) ? p.toLowerCase() : p;
}

/// Whether [a] and [b] are one path.
bool samePath(String a, String b) => pathKey(a) == pathKey(b);

/// Accepts [path], however it is spelled: for a hook that waits for one file.
bool Function(String path) isAt(String path) => (p) => samePath(p, path);

/// Matches [path], however it is spelled; also as an element of a list.
Matcher isPath(String path) => predicate<String>((p) => samePath(p, path), 'the path $path');
