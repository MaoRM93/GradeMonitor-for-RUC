import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'cache_storage.dart';

/// 学务和职业讲座共用的磁盘额度。读取不更新时间，按首次写入顺序淘汰。
class PosterCache {
  const PosterCache({this.baseDir});
  final String? baseDir;
  static const maxBytes = 100 * 1024 * 1024;
  static Future<void> _writes = Future.value();

  Directory get _directory => Directory(
    p.join(baseDir ?? CacheStorage.getDataDir(), 'lecture_posters'),
  );
  String _name(String key) => '${sha256.convert(utf8.encode(key))}.poster';

  Future<Uint8List?> read(String key, int limit) async {
    try {
      final file = File(p.join(_directory.path, _name(key)));
      final stat = await file.stat();
      if (stat.type != FileSystemEntityType.file ||
          stat.size <= 0 ||
          stat.size > limit) {
        return null;
      }
      final bytes = await file.readAsBytes();
      return bytes.length == stat.size ? bytes : null;
    } on IOException {
      return null;
    }
  }

  // 只串行化磁盘写入，网络下载和磁盘命中仍可并行。
  Future<void> write(String key, Uint8List bytes) {
    if (bytes.isEmpty || bytes.length > maxBytes) return Future.value();
    return _writes = _writes.then((_) async {
      try {
        final dir = await _directory.create(recursive: true);
        final target = File(p.join(dir.path, _name(key)));
        final entries = <({File file, FileStat stat})>[];
        var total = bytes.length;
        await for (final file in dir.list(followLinks: false)) {
          if (file is! File) continue;
          if (file.path.endsWith('.part')) {
            await file.delete();
            continue;
          }
          if (!file.path.endsWith('.poster')) continue;
          final stat = await file.stat();
          if (file.path == target.path) {
            if (stat.size == bytes.length) return;
            await file.delete();
            continue;
          }
          total += stat.size;
          entries.add((file: file, stat: stat));
        }
        if (total > maxBytes) {
          entries.sort((a, b) => a.stat.modified.compareTo(b.stat.modified));
          for (final entry in entries) {
            await entry.file.delete();
            total -= entry.stat.size;
            if (total <= maxBytes) break;
          }
        }
        final temp = File('${target.path}.part');
        await temp.writeAsBytes(bytes);
        await temp.rename(target.path);
      } on IOException {
        // 缓存不可写时仍然展示已下载的图片。
      }
    });
  }
}
