// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
// Web spike stub of file_stamp_native.dart: no stat call in a browser, so no
// stamp (a null stamp only means "read it").

final class FileStamp {
  const FileStamp({
    required this.volume,
    required this.fileId,
    required this.size,
    required this.modifiedNs,
  });
  final int volume;
  final String fileId;
  final int size;
  final int modifiedNs;

  @override
  bool operator ==(Object other) =>
      other is FileStamp &&
      other.volume == volume &&
      other.fileId == fileId &&
      other.size == size &&
      other.modifiedNs == modifiedNs;

  @override
  int get hashCode => Object.hash(volume, fileId, size, modifiedNs);
}

bool noFileStampsForTest = false;
FileStamp? fileStamp(String path) => null;

final class RawFileInfo {
  const RawFileInfo({
    required this.stamp,
    required this.isDirectory,
    required this.isLink,
    required this.placeholder,
  });
  final FileStamp? stamp;
  final bool isDirectory;
  final bool isLink;
  final bool placeholder;
}

RawFileInfo? rawFileInfo(String path) => null;
