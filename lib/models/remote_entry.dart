enum RemoteEntryType { file, directory, link, other }

class RemoteStat {
  const RemoteStat({
    required this.path,
    required this.type,
    this.size,
    this.mode,
    this.modified,
  });

  final String path;
  final RemoteEntryType type;
  final int? size;

  /// Full Unix mode including file-type bits, when reported by the server.
  final int? mode;
  final DateTime? modified;

  bool get isDirectory => type == RemoteEntryType.directory;
  bool get isFile => type == RemoteEntryType.file;
  bool get isLink => type == RemoteEntryType.link;

  /// Permission bits only (e.g. 0644 == 420).
  int? get permissions => mode == null ? null : mode! & 0x1ff;
}

class RemoteEntry {
  const RemoteEntry({
    required this.name,
    required this.path,
    required this.type,
    this.size,
    this.mode,
    this.modified,
  });

  final String name;
  final String path;
  final RemoteEntryType type;
  final int? size;
  final int? mode;
  final DateTime? modified;

  bool get isDirectory => type == RemoteEntryType.directory;
  bool get isFile => type == RemoteEntryType.file;
  int? get permissions => mode == null ? null : mode! & 0x1ff;
}
