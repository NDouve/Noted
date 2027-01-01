// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

const _mark = [0xEF, 0xBB, 0xBF];

/// Rewrites [file] with a UTF-8 byte order mark in front of what it holds, as
/// another editor may.
void addByteOrderMark(File file) => file.writeAsBytesSync([..._mark, ...file.readAsBytesSync()]);

/// The page [file] holds: exactly one byte order mark, then the page as Noted
/// writes it.
NotedPage readMarkedPage(File file) {
  final bytes = file.readAsBytesSync();
  expect(bytes.take(3), _mark, reason: 'the mark is kept');
  final body = bytes.sublist(3);
  expect(body.take(3), isNot(_mark), reason: 'only one mark');
  final page = readPage(utf8.decode(body));
  expect(utf8.decode(body), writePage(page));
  return page;
}
