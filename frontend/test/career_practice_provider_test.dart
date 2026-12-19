import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/local_backend.dart';
import 'package:grademonitor/backend/service/career_practice/career_practice_models.dart';
import 'package:grademonitor/core/network/api_client.dart';
import 'package:grademonitor/providers/career_practice_provider.dart';

/// 记录请求并按预设应答的适配器；不经过本地后端，也不联网。
class _StubAdapter implements HttpClientAdapter {
  _StubAdapter(this.respond);

  final Future<ResponseBody> Function(RequestOptions options) respond;
  final List<RequestOptions> requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    requests.add(options);
    return respond(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _json(Object body, {int status = 200}) => ResponseBody.fromString(
  jsonEncode(body),
  status,
  headers: <String, List<String>>{
    Headers.contentTypeHeader: <String>['application/json; charset=utf-8'],
  },
);

Map<String, dynamic> _detail({
  String processStatus = '',
  int enrollQuantity = 23,
}) => <String, dynamic>{
  'id': '2132745189015465985',
  'title': '职业指导活动',
  'startTime': '2026-12-20 14:00:00',
  'endTime': '2026-12-20 16:30:00',
  'location': '学生就业创业指导中心',
  'enrollState': 'opening',
  'enrollStartTime': '2026-12-10 09:00:00',
  'enrollEndTime': '2026-12-30 23:59:00',
  'enrollQuantity': enrollQuantity,
  'enrollFlag': 'yes',
  'enroll': <String, dynamic>{
    'processStatus': processStatus,
    'rejectReason': '',
    'rejectTime': '',
  },
  'formJson': <Map<String, dynamic>>[
    <String, dynamic>{
      'question': '姓名',
      'type': 'text',
      'isNumber': false,
      'value': '张三',
      'require': true,
      'isExplain': false,
    },
  ],
};

Map<String, dynamic> _detailBody({
  String processStatus = '',
  String enrollStateName = 'notEnrolled',
  int enrollQuantity = 23,
  bool windowOpen = true,
}) => <String, dynamic>{
  'detail': _detail(
    processStatus: processStatus,
    enrollQuantity: enrollQuantity,
  ),
  'enroll_state': enrollStateName,
  'has_form': true,
  'enroll_window_open': windowOpen,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const String activityId = '2132745189015465985';
  late _StubAdapter adapter;

  setUp(() {
    adapter = _StubAdapter((RequestOptions options) async => _json(<String, dynamic>{}));
    ApiClient().dio.httpClientAdapter = adapter;
  });

  tearDown(() {
    ApiClient().dio.httpClientAdapter = LocalBackendHttpAdapter();
  });

  CareerPracticeDetailController controller() =>
      CareerPracticeDetailController(api: ApiClient(), activityId: activityId);

  group('读取详情', () {
    test('未报名时给出可报名状态', () async {
      adapter = _StubAdapter((_) async => _json(_detailBody()));
      ApiClient().dio.httpClientAdapter = adapter;
      final ctrl = controller();
      await ctrl.load();
      expect(ctrl.state.loading, isFalse);
      expect(ctrl.state.issue, isNull);
      expect(ctrl.state.data, isNotNull);
      expect(ctrl.state.data!.enrollState, CareerEnrollState.notEnrolled);
      expect(ctrl.state.data!.canEnroll, isTrue);
    });

    test('已报名时 canEnroll 为 false', () async {
      adapter = _StubAdapter(
        (_) async => _json(
          _detailBody(processStatus: 'passed', enrollStateName: 'passed'),
        ),
      );
      ApiClient().dio.httpClientAdapter = adapter;
      final ctrl = controller();
      await ctrl.load();
      expect(ctrl.state.data!.enrollState, CareerEnrollState.passed);
      expect(ctrl.state.data!.canEnroll, isFalse);
    });

    test('授权失效单独标记，不影响其它业务', () async {
      adapter = _StubAdapter(
        (_) async => _json(<String, dynamic>{'detail': '授权已失效'}, status: 401),
      );
      ApiClient().dio.httpClientAdapter = adapter;
      final ctrl = controller();
      await ctrl.load();
      expect(ctrl.state.issue!.kind, CareerPracticeIssueKind.auth);
      expect(ctrl.state.authExpired, isTrue);
      expect(ctrl.state.data, isNull);
    });

    test('服务端 5xx 判定为暂时不可用且允许重试', () async {
      adapter = _StubAdapter(
        (_) async => _json(<String, dynamic>{'detail': '服务异常'}, status: 503),
      );
      ApiClient().dio.httpClientAdapter = adapter;
      final ctrl = controller();
      await ctrl.load();
      expect(ctrl.state.issue!.kind, CareerPracticeIssueKind.unavailable);
      expect(ctrl.state.issue!.retryable, isTrue);
    });

    test('响应结构异常时提示解析失败而不是崩溃', () async {
      adapter = _StubAdapter((_) async => _json(<String, dynamic>{'code': 0}));
      ApiClient().dio.httpClientAdapter = adapter;
      final ctrl = controller();
      await ctrl.load();
      expect(ctrl.state.issue!.kind, CareerPracticeIssueKind.unknown);
      expect(ctrl.state.issue!.message, contains('解析失败'));
      expect(ctrl.state.loading, isFalse);
    });
  });

  group('提交报名', () {
    test('成功后回读最新状态并给出提示', () async {
      int calls = 0;
      adapter = _StubAdapter((RequestOptions options) async {
        calls++;
        if (options.path.contains('/enroll')) {
          return _json(<String, dynamic>{
            'message': '报名成功',
            'detail': _detail(processStatus: 'passed', enrollQuantity: 24),
            'enroll_state': 'passed',
            'has_form': true,
            'enroll_window_open': true,
          });
        }
        return _json(_detailBody());
      });
      ApiClient().dio.httpClientAdapter = adapter;
      final ctrl = controller();
      await ctrl.load();
      final fields = ctrl.state.data!.detail.form;
      expect(await ctrl.submit(fields), isTrue);
      expect(ctrl.state.submitting, isFalse);
      expect(ctrl.state.message, '报名成功');
      expect(ctrl.state.data!.enrollState, CareerEnrollState.passed);
      expect(calls, 2);
    });

    test('提交体只带非说明字段并保留原始数据类型', () async {
      Map<String, dynamic>? postBody;
      adapter = _StubAdapter((RequestOptions options) async {
        if (options.path.contains('/enroll')) {
          postBody = options.data as Map<String, dynamic>?;
          return _json(<String, dynamic>{'message': '报名成功'});
        }
        return _json(_detailBody());
      });
      ApiClient().dio.httpClientAdapter = adapter;
      final ctrl = controller();
      await ctrl.load();
      final List<CareerFormField> fields = <CareerFormField>[
        CareerFormField.fromJson(<String, dynamic>{
          'question': '姓名',
          'type': 'text',
          'value': '张三',
        }),
        CareerFormField.fromJson(<String, dynamic>{
          'question': '参与人数',
          'type': 'number',
          'isNumber': true,
          'value': 2,
        }),
        CareerFormField.fromJson(<String, dynamic>{
          'question': '说明',
          'type': 'text',
          'value': '请如实填写',
          'isExplain': true,
        }),
      ];
      await ctrl.submit(fields);
      final Map<String, dynamic> body = postBody!;
      expect(body['activity_id'], activityId);
      final answers = body['answers'] as List<dynamic>;
      expect(answers, hasLength(2));
      expect(answers[0]['question'], '姓名');
      expect(answers[0]['value'], '张三');
      expect(answers[1]['value'], isA<int>());
      expect(answers[1]['value'], 2);
    });

    test('提交进行中重复调用被拒绝，不会发出第二个请求', () async {
      final Completer<void> gate = Completer<void>();
      int postCount = 0;
      adapter = _StubAdapter((RequestOptions options) async {
        if (options.path.contains('/enroll')) {
          postCount++;
          await gate.future;
          return _json(<String, dynamic>{'message': '报名成功'});
        }
        return _json(_detailBody());
      });
      ApiClient().dio.httpClientAdapter = adapter;
      final ctrl = controller();
      await ctrl.load();
      final fields = ctrl.state.data!.detail.form;
      final Future<bool> first = ctrl.submit(fields);
      await Future<void>.delayed(Duration.zero);
      expect(await ctrl.submit(fields), isFalse);
      gate.complete();
      expect(await first, isTrue);
      expect(postCount, 1);
    });

    test('业务拒绝时透出后端文案且不误判为授权失效', () async {
      adapter = _StubAdapter((RequestOptions options) async {
        if (options.path.contains('/enroll')) {
          return _json(<String, dynamic>{
            'detail': '该活动已报名，请勿重复提交',
          }, status: 409);
        }
        return _json(_detailBody());
      });
      ApiClient().dio.httpClientAdapter = adapter;
      final ctrl = controller();
      await ctrl.load();
      expect(await ctrl.submit(ctrl.state.data!.detail.form), isFalse);
      expect(ctrl.state.issue!.kind, CareerPracticeIssueKind.business);
      expect(ctrl.state.issue!.message, '该活动已报名，请勿重复提交');
      expect(ctrl.state.authExpired, isFalse);
    });

    test('提交超时提示到详情确认状态，不自动重发', () async {
      adapter = _StubAdapter((RequestOptions options) async {
        if (options.path.contains('/enroll')) {
          throw DioException(
            requestOptions: options,
            type: DioExceptionType.sendTimeout,
          );
        }
        return _json(_detailBody());
      });
      ApiClient().dio.httpClientAdapter = adapter;
      final ctrl = controller();
      await ctrl.load();
      expect(await ctrl.submit(ctrl.state.data!.detail.form), isFalse);
      expect(ctrl.state.issue!.kind, CareerPracticeIssueKind.network);
      expect(ctrl.state.issue!.timedOut, isTrue);
      expect(ctrl.state.issue!.message, contains('确认报名状态'));
      expect(
        adapter.requests.where((RequestOptions r) => r.path.contains('/enroll')),
        hasLength(1),
      );
    });
  });

  group('取消报名', () {
    test('成功后回到未报名状态', () async {
      adapter = _StubAdapter((RequestOptions options) async {
        if (options.path.contains('/remove')) {
          return _json(<String, dynamic>{
            'message': '已取消报名',
            'detail': _detail(),
            'enroll_state': 'notEnrolled',
            'has_form': true,
            'enroll_window_open': true,
          });
        }
        return _json(
          _detailBody(processStatus: 'passed', enrollStateName: 'passed'),
        );
      });
      ApiClient().dio.httpClientAdapter = adapter;
      final ctrl = controller();
      await ctrl.load();
      expect(ctrl.state.data!.enrollState, CareerEnrollState.passed);
      expect(await ctrl.removeEnroll(), isTrue);
      expect(ctrl.state.removing, isFalse);
      expect(ctrl.state.message, '已取消报名');
      expect(ctrl.state.data!.enrollState, CareerEnrollState.notEnrolled);
      final RequestOptions post = adapter.requests.last;
      expect((post.data as Map<String, dynamic>)['activity_id'], activityId);
    });

    test('退报进行中重复调用被拒绝', () async {
      final Completer<void> gate = Completer<void>();
      int removeCount = 0;
      adapter = _StubAdapter((RequestOptions options) async {
        if (options.path.contains('/remove')) {
          removeCount++;
          await gate.future;
          return _json(<String, dynamic>{'message': '已取消报名'});
        }
        return _json(_detailBody());
      });
      ApiClient().dio.httpClientAdapter = adapter;
      final ctrl = controller();
      await ctrl.load();
      final Future<bool> first = ctrl.removeEnroll();
      await Future<void>.delayed(Duration.zero);
      expect(await ctrl.removeEnroll(), isFalse);
      gate.complete();
      expect(await first, isTrue);
      expect(removeCount, 1);
    });
  });

  group('重新授权', () {
    test('静默授权成功时恢复入口并重新加载详情', () async {
      adapter = _StubAdapter((RequestOptions options) async {
        if (options.path.contains('/status')) {
          return _json(<String, dynamic>{
            'authorized': true,
            'state': 'authenticated',
          });
        }
        return _json(_detailBody());
      });
      ApiClient().dio.httpClientAdapter = adapter;
      final ctrl = controller();
      await ctrl.load();
      expect(await ctrl.reauthorize(), isTrue);
      expect(ctrl.state.authExpired, isFalse);
      expect(ctrl.state.message, '授权已恢复');
    });

    test('仍需用户登录时给出设置页入口提示', () async {
      adapter = _StubAdapter((RequestOptions options) async {
        if (options.path.contains('/status')) {
          return _json(<String, dynamic>{
            'authorized': false,
            'state': 'signedOut',
          });
        }
        return _json(_detailBody());
      });
      ApiClient().dio.httpClientAdapter = adapter;
      final ctrl = controller();
      await ctrl.load();
      expect(await ctrl.reauthorize(), isFalse);
      expect(ctrl.state.authExpired, isTrue);
      expect(ctrl.state.issue!.kind, CareerPracticeIssueKind.auth);
      expect(ctrl.state.issue!.message, contains('设置'));
    });
  });

  group('失败分类', () {
    test('非网络异常归为未知，不暴露内部细节', () {
      final issue = careerPracticeIssueOf(StateError('boom'));
      expect(issue.kind, CareerPracticeIssueKind.unknown);
      expect(issue.message, isNot(contains('boom')));
    });

    test('后端 detail 的 kind 优先于状态码', () {
      final issue = careerPracticeIssueOf(
        DioException(
          requestOptions: RequestOptions(path: '/x'),
          type: DioExceptionType.badResponse,
          response: Response<dynamic>(
            requestOptions: RequestOptions(path: '/x'),
            statusCode: 400,
            data: <String, dynamic>{
              'detail': <String, dynamic>{
                'kind': 'unsupportedForm',
                'message': '表单包含暂不支持的字段',
              },
            },
          ),
        ),
      );
      expect(issue.kind, CareerPracticeIssueKind.unsupportedForm);
      expect(issue.retryable, isFalse);
      expect(issue.message, '表单包含暂不支持的字段');
    });

    test('连接失败归类为网络问题', () {
      final issue = careerPracticeIssueOf(
        DioException(
          requestOptions: RequestOptions(path: '/x'),
          type: DioExceptionType.connectionError,
        ),
      );
      expect(issue.kind, CareerPracticeIssueKind.network);
      expect(issue.retryable, isTrue);
      expect(issue.message, contains('校园网'));
    });
  });

  test('provider 覆盖后详情控制器使用注入的客户端', () async {
    adapter = _StubAdapter((_) async => _json(_detailBody()));
    ApiClient().dio.httpClientAdapter = adapter;
    final ProviderContainer container = ProviderContainer(
      overrides: <Override>[careerPracticeApiProvider.overrideWithValue(ApiClient())],
    );
    addTearDown(container.dispose);
    final sub = container.listen(
      careerPracticeDetailProvider(activityId),
      (_, _) {},
    );
    addTearDown(sub.close);
    final ctrl = container.read(careerPracticeDetailProvider(activityId).notifier);
    await ctrl.load();
    expect(ctrl.state.data, isNotNull);
  });
}
