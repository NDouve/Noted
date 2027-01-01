// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:pasteboard/pasteboard.dart';
import 'package:url_launcher/url_launcher.dart';

import 'device_storage.dart';
import 'notebook.dart' show defaultPagesDirectory;

/// The image formats offered by Insert → Image.
const List<String> pickableImageExtensions = ['png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp'];

/// Asks for files with the system's file dialog (only images when
/// [imagesOnly]).
Future<List<IncomingFile>> pickAttachments({required bool imagesOnly}) async {
  final files = await openFiles(
    acceptedTypeGroups: [
      if (imagesOnly) const XTypeGroup(label: 'Images', extensions: pickableImageExtensions),
    ],
  );
  return [for (final f in files) IncomingFile(f.name, await f.readAsBytes())];
}

/// A picked or dropped file with its size, not read. Throws a
/// `FileSystemException` for a folder and for a file whose size can't be read.
Future<OfferedFile> offeredFile(XFile f) async => OfferedFile(
  f.name.split(RegExp(r'[\\/]')).last,
  length: await f.length(),
  read: f.readAsBytes,
);

/// Asks for files with one of [extensions] (without a dot) with the system's
/// file dialog; empty if the user cancels. Throws a `FileSystemException` when
/// the size of one can't be read.
///
/// Nothing is read here, except on Android: `file_selector_android` reads every
/// picked file whole before it returns, so there a size check comes too late to
/// save the memory.
///
/// Only Windows and Linux filter by extension. iOS wants uniform type
/// identifiers, and macOS and Android turn an extension into a type or MIME
/// type that many files don't have, which would leave them unpickable: all files are
/// offered there, so the caller checks the names. [platform]
/// (`Platform.operatingSystem`) is a seam for tests.
Future<List<OfferedFile>> pickOfferedFiles({
  required List<String> extensions,
  @visibleForTesting String? platform,
}) async {
  final system = platform ?? Platform.operatingSystem;
  final files = await openFiles(
    acceptedTypeGroups: [
      if (system == 'windows' || system == 'linux')
        XTypeGroup(
          label: 'Supported files',
          // The Linux dialog matches case, and many files come in capitals.
          extensions: [...extensions, if (system == 'linux') ...extensions.map((e) => e.toUpperCase())],
        ),
    ],
  );
  return [for (final f in files) await offeredFile(f)];
}

/// Opens [file] with the system's default app. Throws when the system could not
/// open it.
Future<void> openWithDefaultApp(File file) async {
  if (!await launchUrl(Uri.file(file.path))) throw FileSystemException('No app opened the file', file.path);
}

/// The folder for the working copies other apps open: `Noted/open` in this
/// device's own app data (never the roaming one), so never synced. Null when
/// the system names no such folder, and on iOS and Android: files then can't
/// be opened. [platform] (`Platform.operatingSystem`) and [environment] are
/// seams for tests.
Directory? defaultWorkingCopiesDirectory({String? platform, Map<String, String>? environment}) {
  final sep = Platform.pathSeparator;
  final system = platform ?? Platform.operatingSystem;
  // Nothing hands a file to another app there yet, so no copy is made. The
  // native hand-off must bring with it that this folder is left out of the
  // device's backups (iCloud and iTunes, Android's Auto Backup).
  if (isMobilePlatform || system == 'ios' || system == 'android') return null;
  final env = environment ?? Platform.environment;
  final home = env['HOME'];
  // Set to a full path, or not used.
  String? full(String? path) => path != null && Directory(path).isAbsolute ? path : null;
  final base = switch (system) {
    'windows' => full(env['LOCALAPPDATA']),
    'macos' => home == null ? null : full('$home${sep}Library${sep}Application Support'),
    _ => full(env['XDG_DATA_HOME']) ?? (home == null ? null : full('$home$sep.local${sep}share')),
  };
  return base == null ? null : Directory('$base${sep}Noted${sep}open');
}

/// The folder for derived files such as image display copies: in the local
/// (not roaming) app data on Windows, never in a page folder, so never
/// synced.
Directory defaultCacheDirectory() {
  final device = deviceCacheDirectory();
  if (device != null) return device;
  final sep = Platform.pathSeparator;
  final local = Platform.environment['LOCALAPPDATA'];
  if (Platform.isWindows && local != null) return Directory('$local${sep}Noted${sep}cache');
  return Directory('${defaultPagesDirectory().absolute.parent.path}${sep}cache');
}

/// The extension an image's bytes say it has (PNG, JPEG, GIF, WebP, BMP), or
/// png.
String sniffImageExtension(Uint8List b) {
  bool at(int i, List<int> sig) {
    if (b.length < i + sig.length) return false;
    for (var k = 0; k < sig.length; k++) {
      if (b[i + k] != sig[k]) return false;
    }
    return true;
  }

  if (at(0, const [0xFF, 0xD8, 0xFF])) return 'jpg';
  if (at(0, 'GIF8'.codeUnits)) return 'gif';
  if (at(0, 'RIFF'.codeUnits) && at(8, 'WEBP'.codeUnits)) return 'webp';
  if (at(0, 'BM'.codeUnits)) return 'bmp';
  return 'png';
}

/// The files on the clipboard: an image (copied from a browser or an image
/// app), or files copied in the file manager.
///
/// On Android the pasteboard returns `content://` URIs, not paths; those are
/// read through [readContentUri]. The three readers can be replaced (tests).
Future<List<IncomingFile>> readClipboardFiles({
  Future<Uint8List?> Function()? imageReader,
  Future<List<String>> Function()? filesReader,
  Future<IncomingFile?> Function(String uri)? contentReader,
}) async {
  try {
    final image = await (imageReader ?? () => Pasteboard.image)();
    if (image != null && image.isNotEmpty) {
      return [IncomingFile('Pasted image.${sniffImageExtension(image)}', image)];
    }
    final paths = await (filesReader ?? Pasteboard.files)();
    final out = <IncomingFile>[];
    for (final p in paths) {
      try {
        if (isMobilePlatform && p.startsWith('content://')) {
          final file = await (contentReader ?? readContentUri)(p);
          if (file != null) out.add(file);
          continue;
        }
        final f = File(p);
        if (!await f.exists()) continue;
        out.add(IncomingFile(p.split(RegExp(r'[\\/]')).last, await f.readAsBytes()));
      } on Object catch (e) {
        debugPrint('Reading a pasted file failed: $e');
      }
    }
    return out;
  } on Object catch (e) {
    debugPrint('Reading the clipboard failed: $e');
    return const [];
  }
}

/// The clipboard's HTML, for a paste into a note; null if there is none or it
/// can't be read. The plugin reads it on Windows and Android only; elsewhere it
/// is always null and a note gets the plain text.
Future<String?> readClipboardHtml({Future<String?> Function()? reader}) async {
  try {
    return await (reader ?? () => Pasteboard.html)();
  } on Object catch (e) {
    // The type only: a decoding error's message holds the clipboard's text.
    debugPrint('Reading the clipboard as HTML failed: ${e.runtimeType}');
    return null;
  }
}

/// [clipboardChangeCount], or null where the platform has no such number (a
/// browser, Linux).
Future<int?> Function()? get clipboardChangeCounter =>
    kIsWeb || defaultTargetPlatform == TargetPlatform.linux ? null : clipboardChangeCount;

/// The number of the clipboard's last change, which every copy by any program
/// changes; null if it can't be read, and on Windows while what is on the
/// clipboard is another program's.
Future<int?> clipboardChangeCount() async {
  try {
    return await const MethodChannel('noted/secure_clipboard').invokeMethod<int>('changeCount');
  } on Object {
    return null;
  }
}

const MethodChannel _contentChannel = MethodChannel('noted/content');

/// Reads a `content://` URI through the Android content resolver. Null when
/// the platform refuses it (unreadable, or over the size limit).
Future<IncomingFile?> readContentUri(String uri) async {
  final r = await _contentChannel.invokeMapMethod<String, Object?>('read', {'uri': uri});
  final bytes = r?['bytes'];
  if (bytes is! Uint8List) return null;
  return IncomingFile(safeAttachmentName(r?['name'] as String?), bytes);
}

/// A file name that is safe to store: no folders, no `..`, no control
/// characters; a generic name when nothing usable is left.
String safeAttachmentName(String? raw) {
  var name = (raw ?? '').split(RegExp(r'[\\/]')).last;
  name = name
      .replaceAll(RegExp(r'[\x00-\x1f\x7f\u200b-\u200f\u202a-\u202e\u2066-\u2069<>:"|?*]'), '_')
      .trim();
  name = name.replaceAll(RegExp(r'[. ]+$'), '');
  final lead = RegExp(r'^\.+').firstMatch(name);
  if (lead != null) {
    // ".pdf" keeps its extension; ".." leaves nothing.
    final rest = name.substring(lead.end);
    name = rest.isEmpty ? '' : 'Pasted file.$rest';
  }
  if (name.length > 255) {
    final dot = name.lastIndexOf('.');
    final ext = dot > 0 && name.length - dot <= 20 ? name.substring(dot) : '';
    name = name.substring(0, 255 - ext.length) + ext;
  }
  return name.isEmpty ? 'Pasted file' : name;
}
