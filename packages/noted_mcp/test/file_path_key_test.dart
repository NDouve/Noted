// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_mcp/noted_mcp.dart';

// When two paths of files in listed folders are one file, by the rules of each
// system: a folder's listing, the writer's aside and the load may spell it
// differently.
void main() {
  for (final (windows, one, other, what) in [
    (true, r'C:\Notes\Trips/a.canvas', r'C:\Notes\Trips\a.canvas', 'a separator at the folder\'s end, as listed and as the parent\'s child'),
    (true, r'C:\Notes\Trips/\a.canvas', r'C:\Notes\Trips\a.canvas', 'two separators at the end'),
    (true, r'C:\Notes\Trips\a.canvas', 'C:/Notes/Trips/a.canvas', 'the other separator'),
    (true, r'C:\Notes\Trips\a.canvas', r'c:\Notes\Trips\a.canvas', 'the drive letter\'s case'),
    (true, r'C:\Notes\Trips\a.canvas', r'C:\NOTES\trips\a.canvas', 'the folder\'s case'),
    (true, r'C:\\a.canvas', r'C:\a.canvas', 'the top of a drive'),
    (true, r'\\server\share\Trips\a.canvas', '//server/share/Trips//a.canvas', 'a network folder'),
    (false, '/home/Trips//a.canvas', '/home/Trips/a.canvas', 'two separators at the end'),
    (false, '//a.canvas', '/a.canvas', 'the top folder'),
  ]) {
    test('${windows ? 'Windows' : 'POSIX'}, one file: $what', () {
      expect(filePathKey(one, windows: windows), filePathKey(other, windows: windows));
    });
  }

  for (final (windows, one, other, what) in [
    (true, r'C:\Notes\Trips\a.canvas', r'C:\Notes\Trips\A.canvas', 'names that differ in case, as a folder can hold both'),
    (true, r'C:\Notes\Trips\a.canvas', r'C:\Notes\Trip\a.canvas', 'another folder'),
    (true, r'C:\Notes\Trips\a.canvas', r'D:\Notes\Trips\a.canvas', 'another drive'),
    (true, r'\\server\share\a.canvas', r'\server\share\a.canvas', 'a network folder and one on this drive'),
    (false, '/home/Trips/a.canvas', '/home/trips/a.canvas', 'folders that differ in case'),
    (false, '/home/Trips/a.canvas', '/home/Trips/A.canvas', 'names that differ in case'),
    (false, r'/home/Trips\a.canvas', '/home/Trips/a.canvas', r'a name with a `\` in it'),
  ]) {
    test('${windows ? 'Windows' : 'POSIX'}, two files: $what', () {
      expect(filePathKey(one, windows: windows), isNot(filePathKey(other, windows: windows)));
    });
  }
}
