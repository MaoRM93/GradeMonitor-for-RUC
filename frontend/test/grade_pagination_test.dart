import 'dart:convert';
import 'dart:typed_data';
import 'dart:io';
import 'package:cryptography/cryptography.dart';
import 'package:grademonitor/backend/service/rank_service.dart';
import 'package:grademonitor/backend/storage/cache_storage.dart';
import 'support/test_storage_isolation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/service/grade_service.dart';
import 'package:grademonitor/backend/utils/http_session.dart';
import 'package:grademonitor/providers/grades_provider.dart';

class _Pages extends Fake implements HttpSession {
  _Pages(this.pages);
  final List<Map<String, dynamic>> pages;
  int calls = 0;
  @override
  final defaultHeaders = <String, String>{};
  @override
  Map<String, String> getCookieDict({String? domain}) => {'token': 'fake'};
  @override
  Future<HttpSessionResponse> post(
    String url, {
    Object? body,
    Map<String, String>? formData,
    Map<String, dynamic>? jsonBody,
    Map<String, String>? headers,
    Duration timeout = Duration.zero,
    bool allowRedirects = true,
    int maxRedirects = 15,
  }) async {
    expect(jsonBody!['page']['pageIndex'], calls + 1);
    return HttpSessionResponse(
      statusCode: 200,
      url: url,
      headers: const {},
      bodyBytes: Uint8List.fromList(utf8.encode(jsonEncode(pages[calls++]))),
    );
  }
}

void main() {
  group('成绩占位行过滤与旧版迁移', () {
    final valid = List.generate(
      52,
      (i) => <String, dynamic>{
        'kth': 'k$i',
        'kcname': '测试课$i',
        'jczy010id': 'id$i',
        'xf': '2',
      },
    );
    final placeholders = List.generate(
      5,
      (i) => <String, dynamic>{
        'cjlrxq': 'term$i',
        'kcname': null,
        'kth': '  ',
        'jczy010id': null,
      },
    );
    test('57 条含 5 条占位，分页完成后保留 52 门，不误报出分', () async {
      final response = await GradeService.fetchAllGrades(
        _Pages([
          {
            'totalCount': 57,
            'data': [...valid, ...placeholders],
          },
        ]),
      );
      expect(response['data'], valid);
      final current = GradeService.indexByKth([...valid, ...placeholders]);
      final (added, changed) = CacheStorage.diffGrades(
        GradeService.indexByKth(valid),
        current,
      );
      expect(added, isEmpty);
      expect(changed, isEmpty);
    });

    test('161 加密缓存清理后可生成核心排名排除名单，重读不重复写入', () {
      final tmp = Directory.systemTemp.createTempSync('gm_grade_cleanup_');
      TestStorageIsolation.install(dataDir: tmp.path);
      CacheStorage.testAcademicCacheKey = SecretKeyData(List.filled(32, 7));
      CacheStorage.setActiveAccount('mock');
      addTearDown(() {
        CacheStorage.setActiveAccount(null);
        CacheStorage.testAcademicCacheKey = null;
        TestStorageIsolation.uninstall(clearDataDirOverride: true);
        tmp.deleteSync(recursive: true);
      });
      final history = {'kcname': '历史课程', 'jczy010id': '0001', 'xf': '2'};
      CacheStorage.saveLocalGrades({
        ...GradeService.indexByKth(valid),
        'legacy:history': history,
        for (var i = 0; i < 5; i++) 'legacy:$i': placeholders[i],
      });
      final file = File(CacheStorage.localGradesFile);
      final before = file.readAsStringSync();
      final cleaned = CacheStorage.loadLocalGrades();
      expect(cleaned.length, 53);
      expect(cleaned['legacy:history'], history);
      final after = file.readAsStringSync();
      expect(after, isNot(before));
      expect(after, startsWith('GM-CACHE-1:'));
      expect(CacheStorage.loadLocalGrades(), cleaned);
      expect(file.readAsStringSync(), after);
      final exclusion = RankService.buildCoreExclusionList(
        cleaned.values.cast<Map<String, dynamic>>(),
        isIncluded: (row) => row['kth'] != null,
      );
      expect(exclusion.canQuery, isTrue);
    });

    test('缺课堂号但有名称的真实成绩保留，缺官方标识仍阻止排名', () {
      final indexed = GradeService.indexByKth([
        {'kcname': '历史课', 'xf': '3'},
      ]);
      expect(indexed.length, 1);
      expect(
        RankService.buildCoreExclusionList(
          indexed.values.cast<Map<String, dynamic>>(),
          isIncluded: (_) => false,
        ).canQuery,
        isFalse,
      );
    });

    test('仅含占位行的异常响应不能覆盖有效缓存', () async {
      await expectLater(
        GradeService.fetchAllGrades(
          _Pages([
            {'totalPages': 1, 'data': placeholders},
          ]),
        ),
        throwsFormatException,
      );
    });
  });

  test('无总页数时短页继续读取至空页', () async {
    final session = _Pages([
      {
        'data': [
          {'kth': 'A'},
        ],
      },
      {
        'data': [
          {'kth': 'B'},
        ],
      },
      {'data': []},
    ]);
    final result = await GradeService.fetchAllGrades(session);
    expect(session.calls, 3);
    expect(GradeService.indexByKth(result['data']).keys, ['A', 'B']);
  });

  test('160 回归：无分页总数时第二页重复首页，保留全部 57 条且只计一次', () async {
    final page = {
      'errorCode': 'success',
      'data': List.generate(57, (i) => {'kth': 'course-$i'}),
    };
    final session = _Pages([page, page]);
    final result = await GradeService.fetchAllGrades(session);
    expect(result['errorCode'], 'success');
    expect(result['data'], page['data']);
    expect(GradeService.indexByKth(result['data']).length, 57);
    expect(session.calls, 2);
  });

  test('没有分页总数时重复末页，保留之前所有不同页', () async {
    final first = {
      'data': [
        {'kth': 'A'},
      ],
    };
    final last = {
      'data': [
        {'kth': 'B'},
      ],
    };
    final session = _Pages([first, last, last]);
    final result = await GradeService.fetchAllGrades(session);
    expect(GradeService.indexByKth(result['data']).keys, ['A', 'B']);
    expect(session.calls, 3);
  });

  test('明确总条数尚未满足时，重复页仍视为不完整', () async {
    final page = {
      'totalCount': 80,
      'data': [
        {'kth': 'A'},
      ],
    };
    final session = _Pages([page, page]);
    await expectLater(
      GradeService.fetchAllGrades(session),
      throwsFormatException,
    );
    expect(session.calls, 2);
  });

  for (final metadata in [
    {'totalPages': '2'},
    {
      'page': {'totalPages': 2},
    },
    {'totalCount': 6},
  ]) {
    test('短页仍读取全部六学期 $metadata', () async {
      final session = _Pages([
        for (var p = 0; p < 2; p++)
          {
            ...metadata,
            'data': [
              for (var i = 0; i < 3; i++)
                {
                  'kth': i == 2 ? '' : 'k$i',
                  'kcname': '课程$i',
                  'cjlrxq': '202${p * 3 + i}-202${p * 3 + i + 1}-1',
                },
            ],
          },
      ]);
      final result = await GradeService.fetchAllGrades(session);
      final cache = GradeService.indexByKth(result['data']);
      expect(cache.length, 6);
      expect(
        cache.values
            .map((row) => GradeCourse.fromJson(row).xnxq)
            .toSet()
            .length,
        6,
      );
      expect(session.calls, 2);
    });
  }
  for (final next in [
    [],
    null,
    [
      {'kth': '1'},
    ],
  ]) {
    test('拒绝不完整或重复分页 $next', () async {
      final session = _Pages([
        {
          'totalPages': 2,
          'data': [
            {'kth': '1'},
          ],
        },
        {'data': next},
      ]);
      await expectLater(
        GradeService.fetchAllGrades(session),
        throwsFormatException,
      );
    });
  }
}
