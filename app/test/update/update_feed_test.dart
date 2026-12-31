// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/update/update_feed.dart';
import 'package:noted/src/update/update_file.dart';
import 'package:noted/src/update/update_run.dart';

import 'update_world.dart';

void main() {
  const installed = UpdateVersion('0.1.0', 1);
  late FakeGitHub github;
  late UpdateFeed feed;
  late Directory dir;

  setUp(() async {
    github = await FakeGitHub.start();
    feed = UpdateFeed(keys: [github.publicKey], api: github.base, loopback: true);
    dir = await Directory.systemTemp.createTemp('noted_update_feed');
  });
  tearDown(() async {
    await github.stop();
    await dir.delete(recursive: true);
  });

  final failed = throwsA(isA<UpdateFeedException>());
  File part() => File(joinPath(dir.path, 'setup.part'));
  const listPath = '/repos/NDouve/noted/releases';

  test('the newest published release above this build with both files is offered', () async {
    await github.publish(1);
    await github.publish(3);
    await github.publish(2);
    await github.publish(4, draft: true);
    await github.publish(5, signed: false);
    github.releases.add({'tag_name': 'nightly', 'draft': false, 'assets': <Object>[]});
    expect((await feed.find(installed))!.file.version.build, 3);
    expect(await feed.find(const UpdateVersion('0.1.0', 3)), isNull);
  });

  test('the request names Noted and nothing else', () async {
    await feed.find(installed);
    final request = github.requests.single;
    expect(request.headers.value('user-agent'), 'Noted');
    expect(request.uri.toString(), '$listPath?per_page=20');
    expect(request.headers.value('cookie'), isNull);
    expect(request.headers.value('authorization'), isNull);
  });

  test('only https to GitHub is accepted, loopback only when asked for', () {
    final real = UpdateFeed(keys: const []);
    bool ok(String u) => real.allows(Uri.parse(u));
    expect(ok('https://github.com/x'), isTrue);
    expect(ok('https://api.github.com/x'), isTrue);
    expect(ok('https://objects.githubusercontent.com/x'), isTrue);
    for (final bad in [
      'http://github.com/x',
      'https://github.com.example.org/x',
      'https://evilgithubusercontent.com/x',
      'https://example.org/x',
      'https://github.com:8443/x',
      'https://user@github.com/x',
      'http://127.0.0.1:1/x',
      'file:///x',
    ]) {
      expect(ok(bad), isFalse, reason: bad);
    }
    expect(feed.allows(Uri.parse('http://127.0.0.1:1/x')), isTrue);
    expect(feed.allows(Uri.parse('http://localhost:1/x')), isFalse);
  });

  test('a redirect to another host or to http is not followed', () async {
    for (final to in ['https://example.org/x', 'http://github.com/x']) {
      github.handlers[listPath] = (r) => r.response.redirect(Uri.parse(to));
      await expectLater(feed.find(installed), failed, reason: to);
    }
  });

  test('five redirects are followed, a sixth is not', () async {
    await github.publish(2);
    var hops = 5;
    github.handlers[listPath] = (r) {
      if (hops-- > 0) return r.response.redirect(github.base.resolve(listPath));
      r.response.write('[]');
      return r.response.close();
    };
    expect(await feed.find(installed), isNull);
    hops = 6;
    await expectLater(feed.find(installed), failed);
  });

  test('offline, a server error and an oversized list each fail', () async {
    await expectLater(
      UpdateFeed(keys: const [], api: Uri.parse('http://127.0.0.1:1'), loopback: true).find(installed),
      throwsA(isA<SocketException>()),
    );
    github.handlers[listPath] = (r) {
      r.response.statusCode = 500;
      r.response.write('[]');
      return r.response.close();
    };
    await expectLater(feed.find(installed), failed);
    github.handlers[listPath] = (r) {
      r.response.add([91, ...List.filled(maxReleaseListBytes, 32), 93]); // a valid, empty, too big list
      return r.response.close();
    };
    await expectLater(feed.find(installed), failed);
  });

  test('an oversized update file or signature fails', () async {
    await github.publish(2);
    final name = '/d/v0.1.0-build2/$updateSignatureName';
    github.files[name] = List.filled(maxUpdateSignatureBytes + 1, 65);
    await expectLater(feed.find(installed), failed);
  });

  test('a signature that does not hold is refused', () async {
    await github.publish(2);
    github.files['/d/v0.1.0-build2/$updateFileName'] = [...github.files['/d/v0.1.0-build2/$updateFileName']!, 32];
    await expectLater(feed.find(installed), throwsA(isA<UpdateRefused>()));
  });

  test('a request with no data for the idle time ends', () async {
    github.handlers[listPath] = (_) {};
    final quick = UpdateFeed(keys: const [], api: github.base, loopback: true, idle: const Duration(milliseconds: 200));
    await expectLater(quick.find(installed), throwsA(isA<Exception>()));
  });

  test('data that keeps trickling in ends at the deadline for the whole request', () async {
    await github.publish(2);
    final offer = (await feed.find(installed))!;
    UpdateFeed quick({Duration deadline = const Duration(seconds: 60), Duration setup = const Duration(minutes: 30)}) =>
        UpdateFeed(
          keys: [github.publicKey],
          api: github.base,
          loopback: true,
          deadline: deadline,
          setupDeadline: setup,
        );
    const limit = Duration(milliseconds: 200);
    github.trickle(listPath);
    await expectLater(quick(deadline: limit).find(installed), failed);
    github.trickle('/d/v0.1.0-build2/$updateSignatureName');
    await expectLater(quick(deadline: limit).check(offer.release, installed), failed);
    github.trickle('/d/v0.1.0-build2/Noted-setup-0.1.0-build2.exe');
    await expectLater(quick(setup: limit).download(offer.release, offer.file, part(), (_) {}), failed);
  });

  test('the setup is downloaded with its exact size and hash', () async {
    await github.publish(2);
    final offer = (await feed.find(installed))!;
    final shown = <int>[];
    await feed.download(offer.release, offer.file, part(), shown.add);
    expect(part().readAsBytesSync(), github.setup);
    expect(shown.last, 100);
  });

  test('a setup that is longer, shorter or other bytes of the same size fails', () async {
    await github.publish(2);
    final offer = (await feed.find(installed))!;
    final path = '/d/v0.1.0-build2/Noted-setup-0.1.0-build2.exe';
    for (final bytes in [
      [...github.setup, 1],
      github.setup.sublist(1),
      [...github.setup.sublist(1), 0],
    ]) {
      github.files[path] = bytes;
      await expectLater(feed.download(offer.release, offer.file, part(), (_) {}), failed);
    }
  });
}
