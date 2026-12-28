import 'dart:io';
import 'dart:isolate';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/storage/cache_storage.dart';

import 'support/test_storage_isolation.dart';

List<int?> _incrementBatch(String root) {
  CacheStorage.testDataDirOverride = root;
  return [
    for (var n = 0; n < 100; n++)
      CacheStorage.incrementQueryCount(account: 'shared'),
  ];
}

void main() {
  late Directory dir;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('gm_read_');
    TestStorageIsolation.install(dataDir: dir.path);
    CacheStorage.testAcademicCacheKey = SecretKeyData(List.filled(32, 4));
  });
  tearDown(() {
    CacheStorage.testAcademicCacheKey = null;
    TestStorageIsolation.uninstall(clearDataDirOverride: true);
    dir.deleteSync(recursive: true);
  });

  test('正常读取不清理备份，主文件损坏时恢复加密成绩', () {
    final grades = {
      'x': {'kth': 'x', 'kcname': '测试课程'},
    };
    CacheStorage.saveLocalGrades(grades);
    final file = File(CacheStorage.localGradesFile);
    final backup = file.copySync('${file.path}.bak.1.2.3');
    expect(CacheStorage.loadLocalGradesOrNull(), grades);
    expect(backup.existsSync(), isTrue);
    file.writeAsStringSync('{broken');
    expect(CacheStorage.loadLocalGradesOrNull(), grades);
    expect(file.readAsStringSync(), startsWith('GM-CACHE-1:'));
    expect(backup.existsSync(), isFalse);
  });

  test('查询计数按账号递增并从旧格式备份恢复', () {
    final file = File(CacheStorage.statsFileFor('a'));
    File('${file.path}.bak.1.2.3').writeAsStringSync('{"total_queries":"41"}');
    file.writeAsStringSync('[]');
    expect(CacheStorage.incrementQueryCount(account: 'a'), 42);
    expect(CacheStorage.incrementQueryCount(account: 'b'), 1);
    expect(CacheStorage.incrementQueryCount(account: 'a'), 43);
    expect(CacheStorage.loadTotalQueryCount(account: 'a'), 43);
  });

  test('同进程四个 isolate 并发递增不覆盖，重置后从 1 开始', () async {
    final root = dir.path;
    final batches = await Future.wait([
      for (var i = 0; i < 4; i++) Isolate.run(() => _incrementBatch(root)),
    ]);
    expect(
      batches.expand((b) => b),
      unorderedEquals(List.generate(400, (i) => i + 1)),
    );
    expect(CacheStorage.loadTotalQueryCount(account: 'shared'), 400);
    CacheStorage.resetQueryCount(account: 'shared');
    expect(CacheStorage.incrementQueryCount(account: 'shared'), 1);
  });

  test('统计文件损坏时不覆盖原文件，也不误判为首次查询', () {
    final stats = File(CacheStorage.statsFileFor('a'))
      ..writeAsStringSync('broken');
    expect(CacheStorage.incrementQueryCount(account: 'a'), isNull);
    expect(stats.readAsStringSync(), 'broken');
    expect(CacheStorage.incrementQueryCount(account: 'b'), 1);
  });

  test('统计目录无法创建时返回失败而不抛出异常', () {
    File('${dir.path}/accounts').writeAsStringSync('blocked');
    expect(CacheStorage.incrementQueryCount(account: 'a'), isNull);
    expect(CacheStorage.loadTotalQueryCount(account: 'a'), 0);
  });
}
