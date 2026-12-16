// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/binder_folder_name.dart';

// The sanitizer table of task 6 (tests 9 and R-8).
void main() {
  String? f(String t, {int n = 1, int? max}) => binderFolderNameForTitle(t, number: n, maxUnits: max);

  group('binderFolderNameForTitle', () {
    test('short titles are fine, and a number is a suffix', () {
      expect(f('Work'), 'Work');
      expect(f('Home', n: 2), 'Home 2');
      expect(f('Home', n: 999), 'Home 999');
    });

    test('invalid characters, spaces and trailing dots', () {
      expect(f(r'a:b/c\d*e?f"g<h>i|j'), 'a_b_c_d_e_f_g_h_i_j');
      expect(f('a\u0001b'), 'a_b');
      expect(f('  Plans...  '), 'Plans');
      expect(f('   '), isNull);
      expect(f('...'), isNull);
      expect(f(''), isNull);
    });

    test('reserved stems get an underscore, whatever follows the first dot', () {
      for (final t in ['con', 'PRN', 'Aux', 'nul', 'COM0', 'com9', 'LPT0', 'lpt9', 'COM¹', 'LPT³', 'CONIN\$', 'conout\$']) {
        expect(f(t), '${t}_', reason: t);
      }
      expect(f('Lpt1.txt'), 'Lpt1_.txt');
      expect(f('Console'), 'Console');
      expect(f('.lock'), '_.lock_');
      expect(f('desktop.ini'), 'desktop.ini_');
    });

    test('names the app or sync use get a prefix', () {
      expect(f('~\$work'), '_~\$work');
      expect(f('.hidden'), '_.hidden');
      expect(f('a_vti_b'), '_a_vti_b');
      expect(f('Templates'), '_Templates');
      expect(f('recovery'), '_recovery');
      expect(f('Deleted-Attachments'), '_Deleted-Attachments');
      expect(f('templates 2'), 'templates 2');
    });

    test('a name ending in .assets has that dot replaced (R-8)', () {
      expect(f('Project.assets'), 'Project_assets');
      expect(f('Project.ASSETS'), 'Project_ASSETS');
      expect(f('x.assets', n: 3), 'x_assets 3');
    });

    test('the cut: 80 units with the suffix, never inside a pair, trimmed again', () {
      final long = 'a' * 100;
      expect(f(long)!.length, 80);
      expect(f(long, n: 12)!.length, 80);
      expect(f(long, n: 12)!.endsWith('aa 12'), isTrue);
      // A pair that would be cut in half is dropped whole.
      final pairs = '${'a' * 79}\u{1F600}';
      expect(f(pairs), 'a' * 79);
      // A cut that leaves a trailing space or dot is trimmed.
      expect(f('${'a' * 79} b'), 'a' * 79);
      expect(f('${'a' * 78}..b'), 'a' * 78);
      // A cut exactly at `.assets` never leaves the dot form.
      final atAssets = '${'a' * 73}.assets';
      expect(atAssets.length, 80);
      expect(f(atAssets), '${'a' * 73}_assets');
      expect(f('${'a' * 73}.assetsX'), '${'a' * 73}_assets');
    });

    test('the path budget cuts only as far as it must, and may leave no room', () {
      expect(f('Quarterly plan', max: 9), 'Quarterly');
      expect(f('Quarterly plan', n: 2, max: 8), 'Quarte 2');
      expect(f('Quarterly plan', n: 2, max: 2), isNull);
      expect(f('Quarterly plan', max: 0), isNull);
      expect(f('Quarterly plan', max: 500), 'Quarterly plan');
    });

    test('the result is stable: sanitizing it again changes nothing', () {
      for (final t in ['con', 'Lpt1.txt', '.lock', 'a.assets', 'x ' * 60, '~\$a', 'Templates']) {
        final once = f(t)!;
        expect(f(once), once, reason: t);
      }
    });
  });
}
