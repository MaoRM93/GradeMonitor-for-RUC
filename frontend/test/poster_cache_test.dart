import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/storage/poster_cache.dart';

void main() {
  test('两处写入共用 100 MiB，命中不改变先进先出顺序', () async {
    final dir = await Directory.systemTemp.createTemp('gm-poster');
    addTearDown(() => dir.delete(recursive: true));
    final a = PosterCache(baseDir: dir.path);
    final b = PosterCache(baseDir: dir.path);
    expect(PosterCache.maxBytes, 100 * 1024 * 1024);
    await a.write('old', Uint8List(4));
    final oldest = dir.listSync(recursive: true).whereType<File>().single;
    await oldest.setLastModified(DateTime(2020));
    await b.write('second', Uint8List(4));
    final second = dir
        .listSync(recursive: true)
        .whereType<File>()
        .singleWhere((f) => f.path != oldest.path);
    final handle = await second.open(mode: FileMode.append);
    await handle.truncate(PosterCache.maxBytes - 4);
    await handle.close();
    expect(await a.read('old', 4), hasLength(4));
    await Future.wait([a.write('a', Uint8List(2)), b.write('b', Uint8List(2))]);
    expect(await b.read('old', 4), isNull);
    expect(await a.read('a', 2), hasLength(2));
    expect(await b.read('b', 2), hasLength(2));
    expect(
      dir
          .listSync(recursive: true)
          .whereType<File>()
          .fold<int>(0, (n, f) => n + f.lengthSync()),
      PosterCache.maxBytes,
    );
  });
}
