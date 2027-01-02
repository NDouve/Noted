// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A scratch installed copy, a local stand-in for GitHub and fakes for what the
// operating system and the notebook do. Nothing here touches the real profile
// or starts a program.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:flutter/foundation.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/app_version.dart';
import 'package:noted/src/update/old_copies_run.dart';
import 'package:noted/src/update/app_update.dart';
import 'package:noted/src/update/update_document.dart';
import 'package:noted/src/update/update_feed.dart';
import 'package:noted/src/update/update_file.dart';
import 'package:noted/src/update/update_run.dart';

/// What a setup does when started: by default it says `ok`.
typedef Setup = void Function(String folder, FakeProcess process);

class FakeProcess implements StartedProcess {
  @override
  bool ended = false;

  /// How often it was let go.
  int releases = 0;

  @override
  void release() => releases++;
}

class FakeHeld implements HeldFile {
  FakeHeld(this.bytes);

  final List<int> bytes;
  int _at = 0;

  /// How often it was let go.
  int releases = 0;
  bool get released => releases > 0;

  @override
  List<int> read(int max) {
    final end = _at + max < bytes.length ? _at + max : bytes.length;
    final chunk = bytes.sublist(_at, end);
    _at = end;
    return chunk;
  }

  @override
  void release() => releases++;
}

class FakeSystem implements UpdateSystem {
  FakeSystem(this.local);

  /// Stands for the local application data folder.
  final String local;

  @override
  late String runningExe = joinPath(programDirectory!, 'noted.exe');

  @override
  String? get programDirectory => joinPath(joinPath(local, 'Programs'), 'Noted');

  @override
  String? get updateDirectory => joinPath(joinPath(local, 'Noted'), 'update');

  @override
  int get processId => 4242;

  Setup? setup = (folder, _) => writeWhole(joinPath(folder, 'ready'), 'ok\n');
  bool refuseStart = false;

  /// Runs just before the setup is opened for reading.
  void Function(String path)? beforeHold;

  final held = <FakeHeld>[];
  final starts = <({String program, String line, String folder})>[];
  final processes = <FakeProcess>[];

  @override
  HeldFile holdForReading(String path) {
    beforeHold?.call(path);
    final file = FakeHeld(File(path).readAsBytesSync());
    held.add(file);
    return file;
  }

  @override
  StartedProcess start(String program, String commandLine, String currentDirectory) {
    if (refuseStart) throw const ProcessException('setup.exe', []);
    starts.add((program: program, line: commandLine, folder: currentDirectory));
    final process = FakeProcess();
    processes.add(process);
    setup?.call(currentDirectory, process);
    return process;
  }
}

class FakeDocument extends ChangeNotifier implements UpdateDocument {
  @override
  Listenable get changes => this;

  @override
  String? pageId = 'page-1';
  @override
  String? coverPath;
  @override
  Object? loadError;

  final Completer<void> loaded = Completer<void>()..complete();

  @override
  Future<void> get loadSucceeded => loaded.future;

  bool saved = true;
  Object? flushError;
  final calls = <String>[];

  @override
  Future<void> show({String? page, String? cover}) async => calls.add('show page=$page cover=$cover');

  @override
  Future<void> commitAndFlush() async {
    calls.add('commitAndFlush');
    if (flushError case final error?) throw error;
  }

  @override
  Future<bool> allSaved() async {
    calls.add('allSaved');
    return saved;
  }
}

/// GitHub's release list and downloads on 127.0.0.1.
class FakeGitHub {
  FakeGitHub._(this._server, this._key, this.publicKey);

  final HttpServer _server;
  final SimpleKeyPair _key;
  final SimplePublicKey publicKey;

  final setup = utf8.encode('a setup, not a program: ${'x' * 5000}');

  /// The releases, newest first or not: what the list holds.
  final releases = <Map<String, Object?>>[];

  /// The files by path; a request for another path is not found.
  final files = <String, List<int>>{};

  /// Answers [path] with a byte now and then, never ending.
  void trickle(String path) => handlers[path] = (request) {
    final response = request.response..bufferOutput = false;
    final timer = Timer.periodic(const Duration(milliseconds: 10), (_) => response.add([32]));
    response.done.whenComplete(timer.cancel).ignore();
    _trickles.add(timer);
  };
  final _trickles = <Timer>[];

  /// Answers a path itself, for a fault.
  final handlers = <String, FutureOr<void> Function(HttpRequest)>{};
  final requests = <HttpRequest>[];

  Uri get base => Uri.parse('http://127.0.0.1:${_server.port}');

  static Future<FakeGitHub> start() async {
    final key = await Ed25519().newKeyPair();
    final github = FakeGitHub._(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      key,
      await key.extractPublicKey(),
    );
    github._server.listen(github._serve);
    return github;
  }

  Future<void> stop() {
    for (final timer in _trickles) {
      timer.cancel();
    }
    return _server.close(force: true);
  }

  Future<void> _serve(HttpRequest request) async {
    requests.add(request);
    final path = request.uri.path;
    final handler = handlers[path];
    if (handler != null) return handler(request);
    final response = request.response;
    if (path == '/repos/NDouve/noted/releases') {
      response.add(utf8.encode(jsonEncode(releases)));
    } else if (files[path] case final bytes?) {
      response.add(bytes);
    } else {
      response.statusCode = 404;
    }
    await response.close();
  }

  /// Publishes a release with its signed update file and setup.
  Future<void> publish(int build, {String version = '0.1.0', bool draft = false, bool signed = true}) async {
    final v = UpdateVersion(version, build);
    final file = encodeUpdateFile(
      version: v,
      commit: 'a' * 40,
      made: DateTime.utc(2026, 12, 31),
      size: setup.length,
      sha256: hexOf((await Sha256().hash(setup)).bytes),
    );
    final signature = await Ed25519().sign(updateSignedBytes(file), keyPair: _key);
    final at = '/d/${v.tag}';
    files['$at/$updateFileName'] = file;
    files['$at/$updateSignatureName'] = ascii.encode('${base64.encode(signature.bytes)}\n');
    files['$at/${v.setupName}'] = setup;
    releases.add({
      'tag_name': v.tag,
      'draft': draft,
      'assets': [
        for (final name in [updateFileName, if (signed) updateSignatureName, v.setupName])
          {'name': name, 'browser_download_url': '$base$at/$name'},
      ],
    });
  }
}

/// A scratch installed copy of 0.1.0 build 1, with an [AppUpdate] over fakes.
class UpdateWorld {
  UpdateWorld._(this.dir, this.github, this.system);

  final Directory dir;
  final FakeGitHub github;
  final FakeSystem system;
  final document = FakeDocument();
  late final AppSettings settings = AppSettings(File(joinPath(dir.path, 'settings.json')));
  late final AppUpdate update;

  int closes = 0;

  /// What the close request leads to.
  Future<void> Function()? onClose;

  String get a => system.programDirectory!;
  String get r => system.updateDirectory!;
  File inA(String name) => File(joinPath(a, name));
  File inR(String name) => File(joinPath(r, name));

  /// The folder of the last attempt's setup.
  String get u => system.starts.last.folder;
  String? inU(String name) => readSmall(joinPath(u, name));

  static Future<UpdateWorld> create({
    UpdateTimes times = const UpdateTimes(firstCheck: Duration(days: 1), readyPoll: Duration(milliseconds: 1)),
    bool installed = true,
    Duration deadline = const Duration(seconds: 60),
    Duration setupDeadline = const Duration(minutes: 30),
    OldCopiesScript? script,
  }) async {
    final dir = await Directory.systemTemp.createTemp('noted_update');
    final github = await FakeGitHub.start();
    final system = FakeSystem(dir.path);
    final world = UpdateWorld._(dir, github, system);
    Directory(world.a).createSync(recursive: true);
    Directory(world.r).createSync(recursive: true);
    world.inA('noted.exe').writeAsStringSync('');
    if (installed) world.inA('.setup-complete').writeAsStringSync('');
    world.update = AppUpdate(
      document: world.document,
      settings: world.settings,
      system: system,
      feed: UpdateFeed(
        keys: [github.publicKey],
        api: github.base,
        loopback: true,
        deadline: deadline,
        setupDeadline: setupDeadline,
      ),
      close: () async {
        world.closes++;
        await world.onClose?.call();
      },
      times: times,
      oldCopiesScript: script,
      version: () async => const AppVersion('0.1.0', '1'),
      firstFrame: () async {},
    );
    return world;
  }

  /// Publishes build 2, starts and checks, so the button is offered.
  Future<void> offer() async {
    await github.publish(2);
    await update.start(afterUpdate: false);
    await update.checkNow();
  }

  Future<void> dispose() async {
    update.dispose();
    await github.stop();
    await dir.delete(recursive: true);
  }
}

/// A feed with no network, for widget tests: build 2 is there to find.
class FakeFeed implements UpdateFeed {
  List<int> setup = utf8.encode('a setup, not a program');

  bool nothing = false;
  Object? error;

  /// Holds the download at 40 percent until completed.
  Completer<void>? hold;

  @override
  List<SimplePublicKey> keys = [SimplePublicKey(List.filled(32, 7), type: KeyPairType.ed25519)];

  @override
  Uri get api => Uri.parse('http://127.0.0.1:1');

  @override
  bool get loopback => true;

  @override
  Duration get idle => Duration.zero;

  @override
  Duration get deadline => Duration.zero;

  @override
  Duration get setupDeadline => Duration.zero;

  @override
  bool allows(Uri u) => false;

  Future<UpdateFile> _file() async {
    const v = UpdateVersion('0.1.0', 2);
    final bytes = encodeUpdateFile(
      version: v,
      commit: 'a' * 40,
      made: DateTime.utc(2026, 12, 31),
      size: setup.length,
      sha256: hexOf(const DartSha256().hashSync(setup).bytes),
    );
    final pair = await DartEd25519().newKeyPair();
    final signature = await DartEd25519().sign(updateSignedBytes(bytes), keyPair: pair);
    return checkUpdate(
      file: bytes,
      signature: ascii.encode(base64.encode(signature.bytes)),
      tag: v.tag,
      installed: const UpdateVersion('0.1.0', 1),
      keys: [await pair.extractPublicKey()],
    );
  }

  @override
  Future<UpdateOffer?> find(UpdateVersion installed) async {
    if (error case final e?) throw e;
    if (nothing) return null;
    final at = Uri.parse('http://127.0.0.1:1/x');
    return UpdateOffer(
      UpdateRelease(tag: 'v0.1.0-build2', version: const UpdateVersion('0.1.0', 2), file: at, signature: at, setup: at),
      await _file(),
    );
  }

  @override
  Future<UpdateFile> check(UpdateRelease release, UpdateVersion installed) async {
    if (error case final e?) throw e;
    return _file();
  }

  @override
  Future<void> download(UpdateRelease release, UpdateFile file, File part, void Function(int) progress) async {
    progress(40);
    await hold?.future;
    part.writeAsBytesSync(setup);
    progress(100);
  }
}

/// old-copies.ps1 without PowerShell: each mode's answer, and what was asked.
class FakeScript implements OldCopiesScript {
  Object? list = oldList();
  Object? move = oldMove();
  Object? server = {'result': 'none'};

  /// Holds a mode's answer until completed.
  final holds = <String, Completer<void>>{};
  final calls = <List<String>>[];

  /// What was there at the call of `-RefreshServer`.
  void Function()? onRefresh;

  List<String> get modes => [for (final c in calls) c.first];

  @override
  Future<List<int>?> run(List<String> arguments, Duration limit) async {
    calls.add(arguments);
    final mode = arguments.first;
    if (mode == '-RefreshServer') onRefresh?.call();
    await holds[mode]?.future;
    final answer = switch (mode) {
      '-List' => list,
      '-Move' => move,
      _ => server,
    };
    return answer == null ? null : utf8.encode(jsonEncode(answer));
  }
}

const String oldToken = 'abababababababababababababababababababababababababababababababab';
const String oldCopy = r'C:\Users\someone\AppData\Local\Noted-app\Noted';
const String thisCopy = r'C:\Users\someone\AppData\Local\Programs\Noted\noted.exe';

Map<String, Object?> oldShortcut([String where = 'desktop']) =>
    {'kind': 'shortcut', 'name': 'Noted', 'where': where, 'target': '$oldCopy\\noted.exe'};

Map<String, Object?> oldList({bool empty = false}) => {
  'copies': [
    if (!empty) {'path': oldCopy},
  ],
  'opens': [
    if (!empty) oldShortcut(),
    if (!empty) {'kind': 'association', 'name': '.canvas pages', 'where': '', 'target': '$oldCopy\\noted.exe'},
  ],
  'token': oldToken,
};

Map<String, Object?> oldMove({String result = 'done', List<Map<String, Object?>>? left}) => {
  'result': result,
  'moved': [if (result == 'done') oldShortcut()],
  'removed': [if (result == 'done' && left == null) oldCopy],
  'left': left ?? [],
};
