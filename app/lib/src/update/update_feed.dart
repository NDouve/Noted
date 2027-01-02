// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The network side of an update: GitHub's release list, the signed update file
// and the setup. Nothing about the user, the notes or this version is sent.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'update_file.dart';

/// Where a person gets the installer by hand.
const String releasesPage = 'https://github.com/NDouve/noted/releases';

const int maxReleaseListBytes = 2 * 1024 * 1024;
const int _maxRedirects = 5;

/// The request or the download didn't work; [message] is for tests.
class UpdateFeedException implements Exception {
  const UpdateFeedException(this.message);

  final String message;

  @override
  String toString() => 'UpdateFeedException: $message';
}

/// A published release with this app's update files.
class UpdateRelease {
  const UpdateRelease({
    required this.tag,
    required this.version,
    required this.file,
    required this.signature,
    this.setup,
  });

  final String tag;
  final UpdateVersion version;
  final Uri file;
  final Uri signature;

  /// The setup named after [version], if the release has it.
  final Uri? setup;
}

/// A release whose update file was checked.
class UpdateOffer {
  const UpdateOffer(this.release, this.file);

  final UpdateRelease release;
  final UpdateFile file;
}

class UpdateFeed {
  UpdateFeed({
    required this.keys,
    Uri? api,
    this.loopback = false,
    this.idle = const Duration(seconds: 30),
    this.deadline = const Duration(seconds: 60),
    this.setupDeadline = const Duration(minutes: 30),
  }) : api = api ?? Uri.parse('https://api.github.com');

  final List<SimplePublicKey> keys;
  final Uri api;

  /// Whether `http://127.0.0.1` is accepted: the test build and tests only.
  final bool loopback;

  /// How long a request may go without data.
  final Duration idle;

  /// How long the list and each small file may take in all, and the setup.
  final Duration deadline;
  final Duration setupDeadline;

  /// Whether a request may go to [u].
  bool allows(Uri u) {
    if (u.userInfo.isNotEmpty) return false;
    if (loopback && u.scheme == 'http' && u.host == '127.0.0.1') return true;
    return u.scheme == 'https' &&
        u.port == 443 &&
        (u.host == 'github.com' || u.host == 'api.github.com' || u.host.endsWith('.githubusercontent.com'));
  }

  /// The newest release above [installed] that has both update files, checked;
  /// null when there is none. Throws when it can't be told.
  Future<UpdateOffer?> find(UpdateVersion installed) async {
    final list = await _fetch(api.resolve('/repos/NDouve/noted/releases?per_page=20'), maxReleaseListBytes);
    final Object? json;
    try {
      json = jsonDecode(utf8.decode(list));
    } on FormatException {
      throw const UpdateFeedException('the release list is unreadable');
    }
    if (json is! List) throw const UpdateFeedException('the release list is unreadable');
    final releases = [for (final r in json) ?_release(r)]..sort((a, b) => b.version.build.compareTo(a.version.build));
    for (final r in releases) {
      if (r.version.replaces(installed)) return UpdateOffer(r, await check(r, installed));
    }
    return null;
  }

  /// Fetches [release]'s update file and signature and checks them.
  Future<UpdateFile> check(UpdateRelease release, UpdateVersion installed) async => checkUpdate(
    file: await _fetch(release.file, maxUpdateFileBytes),
    signature: await _fetch(release.signature, maxUpdateSignatureBytes),
    tag: release.tag,
    installed: installed,
    keys: keys,
  );

  static UpdateRelease? _release(Object? r) {
    if (r is! Map || r['draft'] != false) return null;
    final tag = r['tag_name'];
    final assets = r['assets'];
    if (tag is! String || assets is! List) return null;
    final version = UpdateVersion.fromTag(tag);
    if (version == null) return null;
    Uri? url(String name) {
      for (final a in assets) {
        if (a is Map && a['name'] == name && a['browser_download_url'] is String) {
          return Uri.tryParse(a['browser_download_url'] as String);
        }
      }
      return null;
    }

    final file = url(updateFileName);
    final signature = url(updateSignatureName);
    if (file == null || signature == null) return null;
    return UpdateRelease(tag: tag, version: version, file: file, signature: signature, setup: url(version.setupName));
  }

  Future<Uint8List> _fetch(Uri url, int cap) async {
    final out = BytesBuilder(copy: false);
    await _get(url, deadline, (chunk) {
      if (out.length + chunk.length > cap) throw const UpdateFeedException('too big');
      out.add(chunk);
    });
    return out.takeBytes();
  }

  /// Downloads the setup of [file] into [part], which must end up with exactly
  /// its size and SHA-256. [progress] gets 0 to 100.
  Future<void> download(UpdateRelease release, UpdateFile file, File part, void Function(int) progress) async {
    final url = release.setup;
    if (url == null) throw const UpdateFeedException('the release has no setup');
    final hash = Sha256().newHashSink();
    var got = 0;
    var shown = -1;
    final out = part.openSync(mode: FileMode.write);
    try {
      await _get(url, setupDeadline, (chunk) {
        got += chunk.length;
        if (got > file.size) throw const UpdateFeedException('too big');
        hash.add(chunk);
        out.writeFromSync(chunk);
        final percent = got * 100 ~/ file.size;
        if (percent != shown) progress(shown = percent);
      });
    } finally {
      out.closeSync();
    }
    hash.close();
    if (got != file.size) throw const UpdateFeedException('cut short');
    if (hexOf((await hash.hash()).bytes) != file.sha256) throw const UpdateFeedException('wrong bytes');
  }

  // Redirects are followed by hand, so that each host is checked.
  Future<void> _get(Uri url, Duration limit, void Function(List<int>) chunk) async {
    final client = HttpClient()
      ..userAgent = 'Noted'
      ..connectionTimeout = idle
      ..findProxy = (u) => u.host == '127.0.0.1' ? 'DIRECT' : HttpClient.findProxyFromEnvironment(u);
    // Data that keeps trickling in never trips the idle limit.
    var late = false;
    final over = Timer(limit, () {
      late = true;
      client.close(force: true);
    });
    try {
      var at = url;
      for (var hop = 0; hop <= _maxRedirects; hop++) {
        if (!allows(at)) throw UpdateFeedException('not an accepted address: ${at.scheme}://${at.host}');
        final request = await client.getUrl(at).timeout(idle);
        request.followRedirects = false;
        final response = await request.close().timeout(idle);
        final location = response.headers.value(HttpHeaders.locationHeader);
        if (const [301, 302, 303, 307, 308].contains(response.statusCode) && location != null) {
          await response.drain<void>().timeout(idle);
          at = at.resolve(location);
          continue;
        }
        if (response.statusCode != 200) throw UpdateFeedException('status ${response.statusCode}');
        await for (final data in response.timeout(idle)) {
          chunk(data);
        }
        if (late) throw const UpdateFeedException('too slow');
        return;
      }
      throw const UpdateFeedException('too many redirects');
    } on Object {
      if (late) throw const UpdateFeedException('too slow');
      rethrow;
    } finally {
      over.cancel();
      client.close(force: true);
    }
  }
}

String hexOf(List<int> bytes) => [for (final b in bytes) b.toRadixString(16).padLeft(2, '0')].join();
