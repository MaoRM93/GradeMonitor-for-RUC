import 'package:grademonitor/providers/grades_provider.dart';
import 'package:grademonitor/views/scheme/scheme_core.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/service/rank_service.dart';
import 'package:grademonitor/backend/storage/cache_storage.dart';
import 'package:grademonitor/backend/utils/http_session.dart';

class _FakeHttpSession extends HttpSession {
  final List<({String url, Map<String, dynamic>? jsonBody})> postCalls = [];
  Future<HttpSessionResponse> Function(
    String url,
    Map<String, dynamic>? jsonBody,
  )?
  onPost;

  _FakeHttpSession() {
    setCookie('token', 'fake-jwt-token', domain: 'jw.ruc.edu.cn');
  }

  @override
  Future<HttpSessionResponse> post(
    String url, {
    Object? body,
    Map<String, String>? formData,
    Map<String, dynamic>? jsonBody,
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 20),
    bool allowRedirects = true,
    int maxRedirects = 15,
  }) async {
    postCalls.add((url: url, jsonBody: jsonBody));
    if (onPost != null) {
      return onPost!(url, jsonBody);
    }
    return HttpSessionResponse(
      statusCode: 404,
      url: url,
      headers: const {},
      bodyBytes: Uint8List.fromList(utf8.encode('{}')),
    );
  }
}

HttpSessionResponse _jsonResp(
  String url,
  Map<String, dynamic> body, {
  int statusCode = 200,
}) {
  return HttpSessionResponse(
    statusCode: statusCode,
    url: url,
    headers: const {
      'content-type': ['application/json'],
    },
    bodyBytes: Uint8List.fromList(utf8.encode(jsonEncode(body))),
  );
}

void main() {
  group('核心排名排除课程逻辑与核对', () {
    test('核心排除名单：历史外语/信息平台计入、PF思政排除、普通思政计入、非核心排除、前导零与去重', () {
      final rawGrades = <Map<String, dynamic>>[
        // 历史公共外语 -> 计入
        {
          'kth': 'K1',
          'kcname': '大学英语综合A',
          'kclbname': '公共外语',
          'zcjname1': '88',
          'xf': '2',
          'jd': '7.4',
          'jczy010id': '00101',
        },
        // 历史公共外语（拓展类课程） -> 计入
        {
          'kth': 'K2',
          'kcname': '高级英语写作',
          'kclbname': '公共外语（拓展类课程）',
          'zcjname1': '87',
          'xf': '2',
          'jd': '7.4',
          'jczy010id': '00102',
        },
        // 数据与信息技术平台课 -> 计入
        {
          'kth': 'K3',
          'kcname': '数据与信息技术基础',
          'kclbname': '数据与信息技术平台课',
          'zcjname1': '90',
          'xf': '2',
          'jd': '8.0',
          'jczy010id': '00103',
        },
        // 普通计分思想政治理论课 -> 计入
        {
          'kth': 'K4',
          'kcname': '马克思主义基本原理',
          'kclbname': '思想政治理论课',
          'zcjname1': '91',
          'xf': '3',
          'jd': '12.0',
          'jczy010id': '00104',
        },
        // PF 制思政实践课 -> 排除
        {
          'kth': 'K5',
          'kcname': '思政实践课',
          'kclbname': '思想政治理论课',
          'zcjname1': 'P',
          'xf': '2',
          'jd': '2.0',
          'jczy010id': '00201',
        },
        // 非核心课程（两次修读同 jczy010id） -> 排除且去重
        {
          'kth': 'K6',
          'kcname': '通识选修A',
          'kclbname': '个性化选修',
          'zcjname1': '89',
          'xf': '2',
          'jd': '7.4',
          'jczy010id': '00202',
        },
        {
          'kth': 'K7',
          'kcname': '通识选修A重修',
          'kclbname': '个性化选修',
          'zcjname1': '92',
          'xf': '2',
          'jd': '8.0',
          'jczy010id': '00202',
        },
      ];

      final res = RankService.buildCoreExclusionList(
        rawGrades,
        isIncluded: (row) =>
            CoreGpaUtil.isValidForCalc(GradeCourse.fromJson(row)),
      );
      expect(res.canQuery, isTrue);
      expect(res.includedRecordCount, 4);
      expect(res.excludedRecordCount, 3);
      expect(res.missingIdCount, 0);
      expect(res.conflictingIds, isEmpty);
      expect(res.excludedCourseIds, ['00201', '00202']);
    });

    test('缺少 jczy010id 或存在计入/排除冲突时禁止查询', () {
      final missing = RankService.buildCoreExclusionList(
        const [
          {
            'kth': 'K1',
            'kcname': '微积分',
            'kclbname': '公共数学',
            'zcjname1': '90',
            'xf': '4',
            'jd': '16',
          },
        ],
        isIncluded: (row) =>
            CoreGpaUtil.isValidForCalc(GradeCourse.fromJson(row)),
      );
      expect(missing.canQuery, isFalse);
      expect(missing.missingIdCount, 1);

      final conflict = RankService.buildCoreExclusionList(
        const [
          {
            'kth': 'K1',
            'kcname': '思政A',
            'kclbname': '思想政治理论课',
            'zcjname1': '90',
            'xf': '2',
            'jd': '8',
            'jczy010id': '999',
          },
          {
            'kth': 'K2',
            'kcname': '思政B',
            'kclbname': '思想政治理论课',
            'zcjname1': 'P',
            'xf': '2',
            'jd': '2',
            'jczy010id': '999',
          },
        ],
        isIncluded: (row) =>
            CoreGpaUtil.isValidForCalc(GradeCourse.fromJson(row)),
      );
      expect(conflict.canQuery, isFalse);
      expect(conflict.conflictingIds, ['999']);
    });

    test('核心排名使用 jczy010id 排除参数且不影响随后全课请求，并在学期失效重试时保留排除参数', () async {
      final session = _FakeHttpSession();
      var rankCalls = 0;
      session.onPost = (url, body) async {
        if (url == RankService.semesterApiUrl) {
          return _jsonResp(url, {
            'errorCode': 'success',
            'data': [
              {'id': '2025-2026-1'},
            ],
          });
        }
        rankCalls++;
        final excluded = body!['jczy010id'] as List;
        expect(body['kclbcode'], '');
        if (rankCalls == 1) {
          expect(excluded, ['00201', '00202']);
          return _jsonResp(url, {
            'errorCode': 'eywxt.public.query.error',
            'errorMessage': 'jczy013 参数无效',
          });
        }
        return _jsonResp(url, {
          'errorCode': 'success',
          'data': [
            {
              'pm': excluded.isEmpty ? '18' : '16',
              'bjpm': excluded.isEmpty ? '18' : '16',
              'countnum': excluded.isEmpty ? 52 : 30,
              'sdxf': excluded.isEmpty ? 100 : 62,
              'zjd': excluded.isEmpty ? 360 : 231.4,
              'pjxfjd': excluded.isEmpty ? '3.60' : '3.73',
            },
          ],
        });
      };

      final core = await RankService.fetchRankWithSession(
        session,
        account: '2024000001',
        excludedCourseIds: const ['00201', '00202', '00202'],
      );
      expect(core!['pm'], '16');
      expect(core['bjpm'], '16');
      expect(core['sdxf'], 62);
      expect(core['zjd'], 231.4);
      final rankPosts = session.postCalls
          .where((c) => c.url == RankService.apiUrl)
          .toList();
      expect(rankPosts.length, 2);
      expect(rankPosts[0].jsonBody!['jczy010id'], ['00201', '00202']);
      expect(rankPosts[1].jsonBody!['jczy010id'], ['00201', '00202']);

      final all = await RankService.fetchRank(session, semesters: ['20241']);
      expect(all!['pm'], '18');
      expect(session.postCalls.last.jsonBody!['jczy010id'], isEmpty);
      expect(session.postCalls.last.jsonBody!['kclbcode'], '');
    });

    test('分页课程完整获取', () async {
      final rows = await RankService.fetchAllPaginatedPages(
        pageSize: 2,
        fetchPage: (pageIndex, pageSize) async {
          if (pageIndex == 1) {
            return {
              'totalPages': 2,
              'data': [
                {'jczy010id': '01'},
                {'jczy010id': '02'},
              ],
            };
          }
          return {
            'totalPages': 2,
            'data': [
              {'jczy010id': '03'},
            ],
          };
        },
      );
      expect(rows.map((e) => e['jczy010id']).toList(), ['01', '02', '03']);
    });

    test('官方返回统计口径核对：一致通过，不一致或缺失拒绝', () {
      final ok = RankService.verifyCoreRankStats(
        {'countnum': 30, 'sdxf': 62, 'zjd': 231.4, 'pjxfjd': '3.73'},
        expectedCount: 30,
        expectedSumXf: 62.0,
        expectedSumJd: 231.4,
        expectedGpa: 231.4 / 62.0,
      );
      expect(ok.verified, isTrue);

      final mismatch = RankService.verifyCoreRankStats(
        {'countnum': 26, 'sdxf': 54, 'zjd': 196, 'pjxfjd': '3.73'},
        expectedCount: 30,
        expectedSumXf: 62.0,
        expectedSumJd: 231.4,
        expectedGpa: 3.73,
      );
      expect(mismatch.verified, isFalse);

      final missingFields = RankService.verifyCoreRankStats(
        {'countnum': 'N/A', 'sdxf': 'N/A', 'zjd': 'N/A', 'pjxfjd': 'N/A'},
        expectedCount: 30,
        expectedSumXf: 62.0,
        expectedSumJd: 231.4,
        expectedGpa: 3.73,
      );
      expect(missingFields.verified, isFalse);
    });

    test('GradeCourse 与 RankData 正确保留 jczy010id、sdxf 和 zjd', () {
      final course = GradeCourse.fromJson({
        'kth': 'K1',
        'kcname': '高等数学',
        'jczy010id': '00042',
      });
      expect(course.jczy010id, '00042');

      final rank = RankData.fromJson({
        'pm': '16',
        'bjpm': '16',
        'countnum': '30',
        'sdxf': '62',
        'zjd': '231.4',
        'pjxfjd': '3.73',
      });
      expect(rank.sdxf, '62');
      expect(rank.zjd, '231.4');
    });

    test('getStudentExistsCourse 分页按 kcbh 映射 jczy010id 并忽略零学分课程', () async {
      final session = _FakeHttpSession();
      var existsCalls = 0;
      session.onPost = (url, body) async {
        if (url == RankService.semesterApiUrl) {
          return _jsonResp(url, {
            'errorCode': 'success',
            'data': [
              {'id': '2025-2026-1'},
            ],
          });
        }
        if (url == RankService.existsCourseApiUrl) {
          existsCalls++;
          final page = (body!['page'] as Map)['pageIndex'];
          if (page == 1) {
            return _jsonResp(url, {
              'errorCode': 'success',
              'data': {
                'rowCount': 3,
                'items': [
                  {'kcbh': 'B001', 'jczy010id': '00101'},
                  {'kcbh': 'B002', 'jczy010id': 'c134b3100000WH'},
                ],
              },
            });
          }
          return _jsonResp(url, {
            'errorCode': 'success',
            'data': {
              'rowCount': 3,
              'items': [
                {'kcbh': 'B003', 'jczy010id': '00202'},
              ],
            },
          });
        }
        expect(url, RankService.apiUrl);
        expect(body!['jczy010id'], ['00202', 'c134b3100000WH']);
        return _jsonResp(url, {
          'errorCode': 'success',
          'data': [
            {
              'pm': '16',
              'bjpm': '16',
              'countnum': 1,
              'sdxf': 2,
              'zjd': 7.4,
              'pjxfjd': '3.70',
            },
          ],
        });
      };

      final res = await RankService.fetchCoreRankWithSession(
        session,
        account: '2024000001',
        rawGrades: const [
          {
            'kth': 'K1',
            'kcbh': 'B001',
            'kcname': '大学英语综合A',
            'kclbname': '公共外语',
            'zcjname1': '88',
            'xf': 2,
            'jd': 7.4,
          },
          {
            'kth': 'K2',
            'kcbh': 'B002',
            'kcname': '思政实践课',
            'kclbname': '思想政治理论课',
            'zcjname1': 'P',
            'xf': 2,
            'jd': 2,
          },
          {
            'kth': 'K3',
            'kcbh': 'B003',
            'kcname': '通识选修',
            'kclbname': '个性化选修',
            'zcjname1': '90',
            'xf': 2,
            'jd': 8,
          },
          {
            'kth': 'K0',
            'kcbh': 'B000',
            'kcname': '零学分活动',
            'kclbname': '个性化选修',
            'zcjname1': 'P',
            'xf': 0,
            'jd': 0,
          },
        ],
        isIncluded: (row) =>
            CoreGpaUtil.isValidForCalc(GradeCourse.fromJson(row)),
      );
      expect(existsCalls, 2);
      expect(res.exclusion.canQuery, isTrue);
      expect(res.exclusion.excludedCourseIds, ['00202', 'c134b3100000WH']);
      expect(res.rank?['pm'], '16');
    });
  });
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('rank_service_test_');
    CacheStorage.testDataDirOverride = tempDir.path;
    CacheStorage.testAcademicCacheKey = SecretKeyData(List<int>.filled(32, 7));
    CacheStorage.setActiveAccount('2024000001');
  });

  tearDown(() {
    CacheStorage.setActiveAccount(null);
    CacheStorage.testDataDirOverride = null;
    CacheStorage.testAcademicCacheKey = null;
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('官方排名学期列表解析与参数构造', () {
    test('1. 官方学期列表成功解析，保留顺序并去重', () async {
      final session = _FakeHttpSession()
        ..onPost = (url, body) async {
          expect(url, RankService.semesterApiUrl);
          final uri = Uri.parse(url);
          expect(uri.queryParameters['resourceCode'], 'XSMH0527');
          expect(
            uri.queryParameters['apiCode'],
            'jw.xsd.xsdInfo.controller.CjglKccjckController.getStudentJczy013',
          );
          expect(body, isEmpty);
          return _jsonResp(url, {
            'errorCode': 'success',
            'errorMessage': 'success',
            'data': [
              {'name': '2025-2026学年国际小学期', 'id': '2025-2026-4'},
              {'name': '2025-2026学年春季学期', 'id': '2025-2026-2'},
              {'name': '2025-2026学年春季学期重复', 'id': '2025-2026-2'},
              {'name': '2025-2026学年秋季学期', 'id': '2025-2026-1'},
              {'name': '2024-2025学年国际小学期', 'id': '2024-2025-4'},
            ],
          });
        };

      final semesters = await RankService.fetchRankSemesters(session);
      expect(semesters, [
        '2025-2026-4',
        '2025-2026-2',
        '2025-2026-1',
        '2024-2025-4',
      ]);
    });

    test(
      '2 & 3 & 6 & 7 & 8. 无成绩缓存或未参加国际小学期时，仍使用完整官方学期列表且 jczy013idList 为空数组',
      () async {
        // 本地没有任何成绩缓存，或仅参加一个秋季学期
        CacheStorage.saveLocalGrades({
          'C1': {'kcmc': '微积分', 'cjlrxq': '2024-2025-1'},
        });

        final session = _FakeHttpSession()
          ..onPost = (url, body) async {
            if (url == RankService.semesterApiUrl) {
              return _jsonResp(url, {
                'errorCode': 'success',
                'data': [
                  {'name': '2025-2026学年国际小学期', 'id': '2025-2026-4'},
                  {'name': '2025-2026学年春季学期', 'id': '2025-2026-2'},
                  {'name': '2025-2026学年秋季学期', 'id': '2025-2026-1'},
                  {'name': '2024-2025学年国际小学期', 'id': '2024-2025-4'},
                  {'name': '2024-2025学年春季学期', 'id': '2024-2025-2'},
                  {'name': '2024-2025学年秋季学期', 'id': '2024-2025-1'},
                ],
              });
            }
            expect(url, RankService.apiUrl);
            expect(body, {
              'jczy013id':
                  '2025-2026-4,2025-2026-2,2025-2026-1,2024-2025-4,2024-2025-2,2024-2025-1',
              'kclbcode': '',
              'jczy010id': <dynamic>[],
              'jczy013idList': <dynamic>[],
            });
            return _jsonResp(url, {
              'errorCode': 'success',
              'data': [
                {
                  'pm': 12,
                  'bjpm': 3,
                  'countnum': 28,
                  'bjgms': 35,
                  'pjxfjd': '3.82',
                },
              ],
            });
          };

        final rank = await RankService.fetchRankWithSession(
          session,
          account: '2024000001',
        );
        expect(rank, isNotNull);
        expect(rank!['pm'], 12);
        expect(rank['countnum'], 28);
        expect(rank['semesters'], [
          '2025-2026-4',
          '2025-2026-2',
          '2025-2026-1',
          '2024-2025-4',
          '2024-2025-2',
          '2024-2025-1',
        ]);

        // 清除所有成绩缓存后同样可直接查询排名
        CacheStorage.clearGradesCache();
        CacheStorage.clearRankSemestersCache(account: '2024000001');
        final rankNoGrades = await RankService.fetchRankWithSession(
          session,
          account: '2024000001',
        );
        expect(rankNoGrades?['pm'], 12);
      },
    );

    test('4 & 5. 不同年级返回不同学期数量，官方新增学期后强制刷新可更新', () async {
      final session = _FakeHttpSession()
        ..onPost = (url, body) async {
          if (url == RankService.semesterApiUrl) {
            return _jsonResp(url, {
              'errorCode': 'success',
              'data': [
                {'id': '2025-2026-2'},
                {'id': '2025-2026-1'},
              ],
            });
          }
          return _jsonResp(url, {
            'errorCode': 'success',
            'data': [
              {'pm': 5, 'bjpm': 1, 'countnum': 10, 'bjgms': 30},
            ],
          });
        };

      final r1 = await RankService.fetchRankWithSession(
        session,
        account: '2025000001',
      );
      expect(r1?['semesters'], ['2025-2026-2', '2025-2026-1']);

      // 官方新增了 2025-2026-4
      session.onPost = (url, body) async {
        if (url == RankService.semesterApiUrl) {
          return _jsonResp(url, {
            'errorCode': 'success',
            'data': [
              {'id': '2025-2026-4'},
              {'id': '2025-2026-2'},
              {'id': '2025-2026-1'},
            ],
          });
        }
        return _jsonResp(url, {
          'errorCode': 'success',
          'data': [
            {'pm': 5, 'bjpm': 1, 'countnum': 10, 'bjgms': 30},
          ],
        });
      };

      final r2 = await RankService.fetchRankWithSession(
        session,
        account: '2025000001',
        forceRefreshSemesters: true,
      );
      expect(r2?['semesters'], ['2025-2026-4', '2025-2026-2', '2025-2026-1']);
    });

    test('9. 官方学期列表为空或格式异常时抛出异常，不回退成绩或固定列表', () async {
      final sessionEmpty = _FakeHttpSession()
        ..onPost = (url, _) async =>
            _jsonResp(url, {'errorCode': 'success', 'data': <dynamic>[]});
      await expectLater(
        () => RankService.fetchRankWithSession(
          sessionEmpty,
          account: '2024000001',
        ),
        throwsException,
      );

      final sessionBadFormat = _FakeHttpSession()
        ..onPost = (url, _) async =>
            _jsonResp(url, {'errorCode': 'success', 'data': 'not-a-list'});
      await expectLater(
        () => RankService.fetchRankWithSession(
          sessionBadFormat,
          account: '2024000001',
        ),
        throwsException,
      );
    });
  });

  group('缓存机制、账号隔离、并发合并与失败回退', () {
    test('10 & 12. 24小时缓存复用（后台不重复拉取），网络异常时使用有效缓存回退，无缓存则失败', () async {
      var semesterCalls = 0;
      var t = DateTime.utc(2026, 12, 18, 10, 0);
      final session = _FakeHttpSession()
        ..onPost = (url, body) async {
          if (url == RankService.semesterApiUrl) {
            semesterCalls++;
            return _jsonResp(url, {
              'errorCode': 'success',
              'data': [
                {'id': '2025-2026-4'},
                {'id': '2025-2026-2'},
              ],
            });
          }
          return _jsonResp(url, {
            'errorCode': 'success',
            'data': [
              {'pm': 10, 'bjpm': 2, 'countnum': 20, 'bjgms': 30},
            ],
          });
        };

      // 首次查询：拉取官方学期列表
      final first = await RankService.fetchRankWithSession(
        session,
        account: '2024000001',
        forceRefreshSemesters: false,
        clock: () => t,
      );
      expect(semesterCalls, 1);
      expect(first?['semesters'], ['2025-2026-4', '2025-2026-2']);

      // 2 小时后后台查询：复用缓存，不调用 getStudentJczy013
      t = t.add(const Duration(hours: 2));
      final bg = await RankService.fetchRankWithSession(
        session,
        account: '2024000001',
        forceRefreshSemesters: false,
        clock: () => t,
      );
      expect(semesterCalls, 1);
      expect(bg?['semesters'], first?['semesters']);

      // 25 小时后（缓存过期）主动/后台查询，但官方学期接口临时网络故障 -> 回退至最近有效官方缓存
      t = t.add(const Duration(hours: 23));
      session.onPost = (url, body) async {
        if (url == RankService.semesterApiUrl) {
          semesterCalls++;
          throw const SocketException('network timeout');
        }
        return _jsonResp(url, {
          'errorCode': 'success',
          'data': [
            {'pm': 10, 'bjpm': 2, 'countnum': 20, 'bjgms': 30},
          ],
        });
      };
      final fallback = await RankService.fetchRankWithSession(
        session,
        account: '2024000001',
        forceRefreshSemesters: true,
        clock: () => t,
      );
      expect(semesterCalls, 2);
      expect(fallback?['semesters'], ['2025-2026-4', '2025-2026-2']);
      expect(fallback?['semesters_from_fallback_cache'], isTrue);

      // 无任何有效缓存的账号遇到网络异常 -> 明确抛出异常
      await expectLater(
        () => RankService.fetchRankWithSession(
          session,
          account: '2024999999',
          clock: () => t,
        ),
        throwsA(isA<SocketException>()),
      );
    });

    test('11. 不同账号的学期缓存严格隔离，同账号并发共享一次请求', () async {
      var semesterCalls = 0;
      final session = _FakeHttpSession()
        ..onPost = (url, body) async {
          if (url == RankService.semesterApiUrl) {
            semesterCalls++;
            await Future<void>.delayed(const Duration(milliseconds: 20));
            return _jsonResp(url, {
              'errorCode': 'success',
              'data': [
                {'id': '2025-2026-2'},
              ],
            });
          }
          return _jsonResp(url, {
            'errorCode': 'success',
            'data': [
              {'pm': 1, 'bjpm': 1, 'countnum': 5, 'bjgms': 20},
            ],
          });
        };

      // 同账号并发
      await Future.wait([
        RankService.resolveRankSemesters(
          session,
          account: '2024000001',
          forceRefresh: true,
        ),
        RankService.resolveRankSemesters(
          session,
          account: '2024000001',
          forceRefresh: true,
        ),
      ]);
      expect(semesterCalls, 1);

      // 另一账号不可复用 2024000001 的缓存
      expect(CacheStorage.loadRankSemesters(account: '2024000002'), isNull);
    });

    test('排名接口报学期参数失效时清缓存并重拉重查一次，不无限重试', () async {
      CacheStorage.saveRankSemesters(['2024-2025-1'], account: '2024000001');
      var semesterCalls = 0;
      var rankCalls = 0;
      final session = _FakeHttpSession()
        ..onPost = (url, body) async {
          if (url == RankService.semesterApiUrl) {
            semesterCalls++;
            return _jsonResp(url, {
              'errorCode': 'success',
              'data': [
                {'id': '2025-2026-1'},
                {'id': '2024-2025-1'},
              ],
            });
          }
          rankCalls++;
          if (rankCalls == 1) {
            return _jsonResp(url, {
              'errorCode': 'eywxt.public.query.error',
              'errorMessage': 'jczy013 参数无效',
            });
          }
          return _jsonResp(url, {
            'errorCode': 'success',
            'data': [
              {'pm': 4, 'bjpm': 1, 'countnum': 12, 'bjgms': 30},
            ],
          });
        };

      final res = await RankService.fetchRankWithSession(
        session,
        account: '2024000001',
        forceRefreshSemesters: false,
      );
      expect(semesterCalls, 1);
      expect(rankCalls, 2);
      expect(res?['pm'], 4);
      expect(res?['semesters'], ['2025-2026-1', '2024-2025-1']);
    });
  });

  group('监控基线与 countnum 字段修正', () {
    test(
      '13 & 14 & 15 & 16. 升级无学期基线/学期集合变化不误报；顺序变化不重置；同范围变动正常通知且不含 countnum',
      () {
        // 13. 旧版缓存无 semesters 字段：不误报排名变化
        final legacyOld = <String, dynamic>{
          'pm': '15',
          'bjpm': '4',
          'countnum': '20',
          'bjgms': '35',
        };
        final upgradedNew = <String, dynamic>{
          'pm': '18',
          'bjpm': '5',
          'countnum': '22',
          'bjgms': '35',
          'semesters': ['2025-2026-4', '2025-2026-2'],
        };
        expect(
          RankService.hasSameSemesterScope(legacyOld, upgradedNew),
          isFalse,
        );
        expect(RankService.diffRank(legacyOld, upgradedNew), isEmpty);

        // 14. 仅学期顺序不同：统计范围一致，正常监控变化
        final reorderedNew = <String, dynamic>{
          'pm': '12',
          'bjpm': '3',
          'countnum': '22',
          'bjgms': '35',
          'semesters': ['2025-2026-2', '2025-2026-4'],
        };
        expect(
          RankService.hasSameSemesterScope(upgradedNew, reorderedNew),
          isTrue,
        );
        final changes = RankService.diffRank(upgradedNew, reorderedNew);
        expect(changes, ['专业排名: 18 → 12', '班级排名: 5/35 → 3/35']);
        // 确保 countnum 未被拼接为专业总人数
        expect(changes.first, isNot(contains('22')));

        // 15. 官方新增学期导致集合变化：重置基线，不发送虚假排名变动通知
        final expandedScope = <String, dynamic>{
          'pm': '16',
          'bjpm': '4',
          'countnum': '25',
          'bjgms': '35',
          'semesters': ['2025-2026-4', '2025-2026-2', '2025-2026-1'],
        };
        expect(
          RankService.hasSameSemesterScope(reorderedNew, expandedScope),
          isFalse,
        );
        expect(RankService.diffRank(reorderedNew, expandedScope), isEmpty);
      },
    );
  });
}
