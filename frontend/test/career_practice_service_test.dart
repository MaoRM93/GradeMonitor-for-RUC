import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/service/career_practice/career_practice_models.dart';
import 'package:grademonitor/backend/service/career_practice/career_practice_service.dart';
import 'package:grademonitor/backend/utils/http_session.dart';

/// 假的会话来源：不接触微人大，也不保存任何真实 Cookie。
class FakeCareerSessionProvider implements CareerSessionProvider {
  FakeCareerSessionProvider({this.error});

  final CareerPracticeFailure? error;
  int requireCalls = 0;
  int invalidateCalls = 0;
  final HttpSession session = HttpSession();

  @override
  Future<HttpSession> requireSession() async {
    requireCalls++;
    final failure = error;
    if (failure != null) throw failure;
    return session;
  }

  @override
  void invalidate() => invalidateCalls++;
}

/// 假的传输层：记录每一次调用，便于断言“绝不重试”。
class FakeTransport implements CareerPracticeTransport {
  FakeTransport({this.onGet, this.onPost});

  Future<HttpSessionResponse> Function(Uri uri)? onGet;
  Future<HttpSessionResponse> Function(Uri uri, Map<String, dynamic> body)?
  onPost;

  final List<Uri> gets = <Uri>[];
  final List<Map<String, dynamic>> posts = <Map<String, dynamic>>[];
  final List<Uri> postUris = <Uri>[];
  bool closed = false;

  int get calls => gets.length + posts.length;

  @override
  Future<HttpSessionResponse> get(
    HttpSession session,
    Uri uri, {
    required Duration timeout,
    required Map<String, String> headers,
  }) {
    gets.add(uri);
    final handler = onGet;
    if (handler == null) {
      return Future<HttpSessionResponse>.error(
        StateError('测试未提供 GET 响应'),
      );
    }
    return handler(uri);
  }

  @override
  Future<HttpSessionResponse> post(
    HttpSession session,
    Uri uri, {
    required Map<String, dynamic> jsonBody,
    required Duration timeout,
    required Map<String, String> headers,
  }) {
    posts.add(Map<String, dynamic>.from(jsonBody));
    postUris.add(uri);
    final handler = onPost;
    if (handler == null) {
      return Future<HttpSessionResponse>.error(
        StateError('测试未提供 POST 响应'),
      );
    }
    return handler(uri, jsonBody);
  }

  @override
  void close() => closed = true;
}

HttpSessionResponse careerJson(
  Object? value, {
  int status = 200,
  Map<String, List<String>> headers = const <String, List<String>>{},
}) => HttpSessionResponse(
  statusCode: status,
  url: 'https://career.ruc.edu.cn/',
  headers: headers,
  bodyBytes: Uint8List.fromList(
    utf8.encode(value is String ? value : jsonEncode(value)),
  ),
);

const String kActivityId = '2132745189015465985';

Map<String, dynamic> formField({
  required String question,
  required String type,
  Object? value,
  bool isNumber = false,
  bool required = true,
}) => <String, dynamic>{
  'question': question,
  'icon': '',
  'type': type,
  'formatType': '',
  'isNumber': isNumber,
  'value': value,
  'fieldType': '',
  'require': required,
  'point': '',
  'explain': '',
  'isExplain': false,
  'width': null,
  'error': '',
  'title': question,
  'customUnknown': '保留字段',
};

List<Map<String, dynamic>> fourFieldForm() => <Map<String, dynamic>>[
  formField(question: '姓名', type: 'text', value: '张三'),
  formField(question: '学号', type: 'text', value: '20230001'),
  formField(question: '联系电话', type: 'text', value: '13800000000'),
  formField(
    question: '参与人数',
    type: 'number',
    value: 2,
    isNumber: true,
  ),
];

Map<String, dynamic> detailData({
  Object? enroll = const <String, dynamic>{
    'processStatus': '',
    'rejectReason': '',
    'rejectTime': '',
  },
  String enrollState = 'opening',
  int enrollQuantity = 23,
  String enrollFlag = 'yes',
  String enrollStartTime = '2026-12-10 09:00:00',
  String enrollEndTime = '2026-12-30 23:59:00',
  List<Map<String, dynamic>>? form,
}) => <String, dynamic>{
  'id': kActivityId,
  'title': '职业指导活动',
  'startTime': '2026-12-20 14:00:00',
  'endTime': '2026-12-20 16:30:00',
  'location': '学生就业创业指导中心',
  'period': 3,
  'coverImage': '/static/images/202611/cover.jpg',
  'briefIntroduction': '活动简介',
  'description': '<p>活动正文</p>',
  'typeName': '职业指导',
  'enrollState': enrollState,
  'enrollStartTime': enrollStartTime,
  'enrollEndTime': enrollEndTime,
  'enrollQuantity': enrollQuantity,
  'enrollFlag': enrollFlag,
  'enrollLimitFlag': true,
  'hasEnrollAudit': false,
  'enroll': enroll,
  'formJson': form ?? fourFieldForm(),
};

HttpSessionResponse detailOk(Map<String, dynamic> data) =>
    careerJson(<String, dynamic>{'code': 0, 'data': data});

const CareerStudentProfile kProfile = CareerStudentProfile(
  userNumber: '20230001',
  userName: '张三',
  userDepartment: '信息学院',
  userClass: '2023 级 1 班',
  userEducation: '本科',
  userGender: '男',
);

void main() {
  tearDown(CareerActivityDetail.resetClock);

  group('详情解析与报名状态', () {
    Future<CareerActivityDetail> fetch(Map<String, dynamic> data) async {
      final transport = FakeTransport(
        onGet: (_) async => detailOk(data),
      );
      final service = CareerPracticeService(
        sessionProvider: FakeCareerSessionProvider(),
        transport: transport,
      );
      addTearDown(service.close);
      return service.fetchDetail(kActivityId);
    }

    test('enroll 为 null → notEnrolled', () async {
      final detail = await fetch(detailData(enroll: null));
      expect(detail.enroll, isNull);
      expect(detail.enrollStateKind, CareerEnrollState.notEnrolled);
    });

    test('enroll 存在但 processStatus 为空字符串 → notEnrolled', () async {
      final detail = await fetch(detailData());
      expect(detail.enroll, isNotNull);
      expect(detail.enrollStateKind, CareerEnrollState.notEnrolled);
    });

    test('processStatus=passed → passed，即使 enrollFlag 仍为 yes', () async {
      final detail = await fetch(
        detailData(
          enroll: <String, dynamic>{
            'processStatus': 'passed',
            'rejectReason': '',
            'rejectTime': '',
          },
          enrollQuantity: 24,
          enrollFlag: 'yes',
        ),
      );
      expect(detail.enrollFlag, 'yes');
      expect(detail.enrollStateKind, CareerEnrollState.passed);
      expect(detail.enrollQuantity, 24);
    });

    test('processStatus=rejected → rejected 且保留 rejectReason', () async {
      final detail = await fetch(
        detailData(
          enroll: <String, dynamic>{
            'processStatus': 'rejected',
            'rejectReason': '名额已满',
            'rejectTime': '2026-12-19 10:00:00',
          },
        ),
      );
      expect(detail.enrollStateKind, CareerEnrollState.rejected);
      expect(detail.enroll?.rejectReason, '名额已满');
      expect(detail.enroll?.rejectTime, '2026-12-19 10:00:00');
    });

    test('未实测的 processStatus → unknown，不编造状态', () async {
      final detail = await fetch(
        detailData(
          enroll: <String, dynamic>{
            'processStatus': 'waiting_audit',
            'rejectReason': '',
            'rejectTime': '',
          },
        ),
      );
      expect(detail.enrollStateKind, CareerEnrollState.unknown);
    });

    test('报名窗口按可注入时钟判断', () async {
      final detail = await fetch(detailData());
      CareerActivityDetail.clock = () => DateTime.parse(
        '2026-12-15T02:00:00Z',
      );
      expect(detail.enrollWindowOpen, isTrue);
      CareerActivityDetail.clock = () => DateTime.parse(
        '2026-12-01T02:00:00Z',
      );
      expect(detail.enrollWindowOpen, isFalse);
      CareerActivityDetail.clock = () => DateTime.parse(
        '2027-01-05T02:00:00Z',
      );
      expect(detail.enrollWindowOpen, isFalse);
    });

    test('详情地址固定为官方 https 源且带 id 参数', () async {
      final transport = FakeTransport(onGet: (_) async => detailOk(detailData()));
      final service = CareerPracticeService(
        sessionProvider: FakeCareerSessionProvider(),
        transport: transport,
      );
      addTearDown(service.close);
      await service.fetchDetail(kActivityId);
      final uri = transport.gets.single;
      expect(uri.scheme, 'https');
      expect(uri.host, 'career.ruc.edu.cn');
      expect(uri.path, '/open/api/activity/guiding/show');
      expect(uri.queryParameters['id'], kActivityId);
    });
  });

  group('formJson 解析', () {
    test('4 项、顺序保持、3 字符串 1 数字、类型不变、raw 保留未知字段', () async {
      final transport = FakeTransport(
        onGet: (_) async => detailOk(detailData()),
      );
      final service = CareerPracticeService(
        sessionProvider: FakeCareerSessionProvider(),
        transport: transport,
      );
      addTearDown(service.close);
      final detail = await service.fetchDetail(kActivityId);

      expect(detail.hasForm, isTrue);
      expect(detail.form.length, 4);
      expect(
        detail.form.map((f) => f.question).toList(),
        <String>['姓名', '学号', '联系电话', '参与人数'],
      );
      expect(detail.form[0].value, isA<String>());
      expect(detail.form[1].value, isA<String>());
      expect(detail.form[2].value, isA<String>());
      expect(detail.form[3].value, isA<int>());
      expect(detail.form[3].value, 2);
      expect(detail.form[3].isNumber, isTrue);
      expect(detail.form[0].raw['customUnknown'], '保留字段');
      expect(detail.form[0].raw.keys.toList(), fourFieldForm()[0].keys.toList());
      expect(detail.form[0].supported, isTrue);
    });

    test('必填校验与数字格式校验', () {
      final blank = CareerFormField.fromJson(
        formField(question: '姓名', type: 'text', value: '  '),
      );
      expect(blank.validate(), '请填写“姓名”');

      final optional = CareerFormField.fromJson(
        formField(
          question: '备注',
          type: 'text',
          value: '',
          required: false,
        ),
      );
      expect(optional.validate(), isNull);

      final badNumber = CareerFormField.fromJson(
        formField(
          question: '参与人数',
          type: 'number',
          value: '两人',
          isNumber: true,
        ),
      );
      expect(badNumber.validate(), '“参与人数”需要填写数字');

      final goodNumber = CareerFormField.fromJson(
        formField(
          question: '参与人数',
          type: 'number',
          value: '2',
          isNumber: true,
        ),
      );
      expect(goodNumber.validate(), isNull);
    });

    test('copyWithValue 同步更新 raw 且不动其它原始字段', () {
      final field = CareerFormField.fromJson(
        formField(question: '姓名', type: 'text', value: '张三'),
      );
      final next = field.copyWithValue('李四');
      expect(next.value, '李四');
      expect(next.raw['value'], '李四');
      expect(next.raw['customUnknown'], '保留字段');
      expect(field.value, '张三');
      expect(field.raw['value'], '张三');
    });

    test('未知控件类型 supported=false', () {
      final field = CareerFormField.fromJson(
        formField(question: '选择项', type: 'select', value: 'A'),
      );
      expect(field.supported, isFalse);
    });
  });

  group('个人报名记录', () {
    Future<Map<String, dynamic>?> record(HttpSessionResponse response) async {
      final transport = FakeTransport(onGet: (_) async => response);
      final service = CareerPracticeService(
        sessionProvider: FakeCareerSessionProvider(),
        transport: transport,
      );
      addTearDown(service.close);
      return service.fetchEnrollRecord(kActivityId);
    }

    test('code=500 且 msg 为“未找到报名记录” → null（未报名）', () async {
      final data = await record(
        careerJson(<String, dynamic>{
          'code': 500,
          'msg': '未找到报名记录',
          'data': null,
        }),
      );
      expect(data, isNull);
    });

    test('code=500 但 msg 是其它内容 → 服务异常，不当作未报名', () async {
      await expectLater(
        record(
          careerJson(<String, dynamic>{
            'code': 500,
            'msg': '服务器繁忙',
            'data': null,
          }),
        ),
        throwsA(
          isA<CareerPracticeFailure>()
              .having(
                (e) => e.kind,
                'kind',
                CareerPracticeFailureKind.unavailable,
              )
              .having((e) => e.serverMessage, 'serverMessage', '服务器繁忙'),
        ),
      );
    });

    test('code=0 且有记录 → 返回原始 Map', () async {
      final data = await record(
        careerJson(<String, dynamic>{
          'code': 0,
          'data': <String, dynamic>{'id': 'record-1', 'activityId': kActivityId},
        }),
      );
      expect(data?['id'], 'record-1');
    });

    test('401 判定为授权失效并通知上层清理', () async {
      final provider = FakeCareerSessionProvider();
      final transport = FakeTransport(
        onGet: (_) async => careerJson(<String, dynamic>{}, status: 401),
      );
      final service = CareerPracticeService(
        sessionProvider: provider,
        transport: transport,
      );
      addTearDown(service.close);
      await expectLater(
        service.fetchEnrollRecord(kActivityId),
        throwsA(
          isA<CareerPracticeFailure>().having(
            (e) => e.kind,
            'kind',
            CareerPracticeFailureKind.auth,
          ),
        ),
      );
      expect(provider.invalidateCalls, 1);
    });
  });

  group('提交报名', () {
    Future<CareerActivityDetail> detailFor(
      FakeTransport transport,
    ) async {
      final service = CareerPracticeService(
        sessionProvider: FakeCareerSessionProvider(),
        transport: transport,
      );
      addTearDown(service.close);
      return service.fetchDetail(kActivityId);
    }

    test('formJson 是字符串，jsonDecode 后为 List 且顺序一致；成功 → submitted', 
        () async {
      final transport = FakeTransport(
        onGet: (_) async => detailOk(detailData()),
        onPost: (_, _) async => careerJson(<String, dynamic>{
          'code': 0,
          'msg': 'success',
          'data': null,
        }),
      );
      final detail = await detailFor(transport);
      final service = CareerPracticeService(
        sessionProvider: FakeCareerSessionProvider(),
        transport: transport,
      );
      addTearDown(service.close);

      final outcome = await service.submitEnroll(
        detail: detail,
        profile: kProfile,
        form: detail.form,
      );

      expect(outcome.submitted, isTrue);
      expect(outcome.failure, isNull);
      expect(transport.posts.length, 1);
      expect(
        transport.postUris.single.path,
        '/api/activity/guiding/enroll',
      );

      final body = transport.posts.single;
      expect(body['userNumber'], '20230001');
      expect(body['userName'], '张三');
      expect(body['userDepartment'], '信息学院');
      expect(body['userClass'], '2023 级 1 班');
      expect(body['activityId'], kActivityId);
      expect(body['userEducation'], '本科');
      expect(body['userGender'], '男');
      expect(body['formJson'], isA<String>());

      final decoded = jsonDecode(body['formJson'] as String);
      expect(decoded, isA<List<dynamic>>());
      final list = decoded as List<dynamic>;
      expect(list.length, 4);
      expect(
        list.map((e) => (e as Map)['question']).toList(),
        <String>['姓名', '学号', '联系电话', '参与人数'],
      );
      expect((list[0] as Map)['value'], '张三');
      expect((list[3] as Map)['value'], 2);
      expect((list[3] as Map)['value'], isA<int>());
      expect((list[0] as Map)['customUnknown'], '保留字段');
    });

    test('不支持的字段类型 → unsupportedForm 且不发请求', () async {
      final transport = FakeTransport(
        onGet: (_) async => detailOk(detailData()),
      );
      final detail = await detailFor(transport);
      final service = CareerPracticeService(
        sessionProvider: FakeCareerSessionProvider(),
        transport: transport,
      );
      addTearDown(service.close);

      final form = <CareerFormField>[
        ...detail.form,
        CareerFormField.fromJson(
          formField(question: '选择项', type: 'select', value: 'A'),
        ),
      ];
      final outcome = await service.submitEnroll(
        detail: detail,
        profile: kProfile,
        form: form,
      );
      expect(outcome.submitted, isFalse);
      expect(
        outcome.failure?.kind,
        CareerPracticeFailureKind.unsupportedForm,
      );
      expect(transport.posts, isEmpty);
    });

    test('校验失败 → business 且不发请求', () async {
      final transport = FakeTransport(
        onGet: (_) async => detailOk(detailData()),
      );
      final detail = await detailFor(transport);
      final service = CareerPracticeService(
        sessionProvider: FakeCareerSessionProvider(),
        transport: transport,
      );
      addTearDown(service.close);

      final form = <CareerFormField>[
        detail.form.first.copyWithValue(''),
        ...detail.form.skip(1),
      ];
      final outcome = await service.submitEnroll(
        detail: detail,
        profile: kProfile,
        form: form,
      );
      expect(outcome.submitted, isFalse);
      expect(outcome.failure?.kind, CareerPracticeFailureKind.business);
      expect(outcome.message, '请填写“姓名”');
      expect(transport.posts, isEmpty);
    });

    test('业务拒绝 code=500 → business 且带服务端文案', () async {
      final transport = FakeTransport(
        onGet: (_) async => detailOk(detailData()),
        onPost: (_, _) async => careerJson(<String, dynamic>{
          'code': 500,
          'msg': '已报名，请勿重复提交',
          'data': null,
        }),
      );
      final detail = await detailFor(transport);
      final service = CareerPracticeService(
        sessionProvider: FakeCareerSessionProvider(),
        transport: transport,
      );
      addTearDown(service.close);
      final outcome = await service.submitEnroll(
        detail: detail,
        profile: kProfile,
        form: detail.form,
      );
      expect(outcome.submitted, isFalse);
      expect(outcome.failure?.kind, CareerPracticeFailureKind.business);
      expect(outcome.message, '已报名，请勿重复提交');
    });
  });

  group('取消报名', () {
    test('请求体精确为 {activityId, type: guiding}，成功 → submitted', () async {
      final transport = FakeTransport(
        onPost: (_, _) async => careerJson(<String, dynamic>{
          'code': 0,
          'msg': 'success',
          'data': null,
        }),
      );
      final service = CareerPracticeService(
        sessionProvider: FakeCareerSessionProvider(),
        transport: transport,
      );
      addTearDown(service.close);

      final outcome = await service.removeEnroll(kActivityId);

      expect(outcome.submitted, isTrue);
      expect(transport.posts.length, 1);
      expect(transport.postUris.single.path, '/api/activity/enroll/remove');
      expect(transport.posts.single, <String, dynamic>{
        'activityId': kActivityId,
        'type': 'guiding',
      });
    });
  });

  group('写操作不重试', () {
    test('提交报名超时：只调用一次，失败提示去详情确认', () async {
      final transport = FakeTransport(
        onGet: (_) async => detailOk(detailData()),
        onPost: (_, _) async => throw TimeoutException('超时'),
      );
      final service = CareerPracticeService(
        sessionProvider: FakeCareerSessionProvider(),
        transport: transport,
      );
      addTearDown(service.close);
      final detail = await service.fetchDetail(kActivityId);

      final outcome = await service.submitEnroll(
        detail: detail,
        profile: kProfile,
        form: detail.form,
      );

      expect(outcome.submitted, isFalse);
      expect(outcome.failure?.kind, CareerPracticeFailureKind.network);
      expect(outcome.failure?.timedOut, isTrue);
      expect(outcome.message, contains('请稍后在活动详情确认报名状态'));
      expect(transport.posts.length, 1);
      expect(transport.calls, 2); // 1 次详情 + 1 次提交，没有重试
    });

    test('取消报名超时：只调用一次', () async {
      final transport = FakeTransport(
        onPost: (_, _) async => throw TimeoutException('超时'),
      );
      final service = CareerPracticeService(
        sessionProvider: FakeCareerSessionProvider(),
        transport: transport,
      );
      addTearDown(service.close);

      final outcome = await service.removeEnroll(kActivityId);

      expect(outcome.submitted, isFalse);
      expect(outcome.failure?.timedOut, isTrue);
      expect(outcome.message, contains('请稍后在活动详情确认报名状态'));
      expect(transport.posts.length, 1);
      expect(transport.calls, 1);
    });

    test('网络异常 → network（未超时）', () async {
      final transport = FakeTransport(
        onPost: (_, _) async => throw const SocketException('断网'),
      );
      final service = CareerPracticeService(
        sessionProvider: FakeCareerSessionProvider(),
        transport: transport,
      );
      addTearDown(service.close);
      final outcome = await service.removeEnroll(kActivityId);
      expect(outcome.failure?.kind, CareerPracticeFailureKind.network);
      expect(outcome.failure?.timedOut, isFalse);
      expect(transport.posts.length, 1);
    });
  });

  group('会话与个人资料', () {
    test('会话提供者抛 auth → 直接上报 auth，不发请求', () async {
      final provider = FakeCareerSessionProvider(
        error: const CareerPracticeFailure(CareerPracticeFailureKind.auth),
      );
      final transport = FakeTransport();
      final service = CareerPracticeService(
        sessionProvider: provider,
        transport: transport,
      );
      addTearDown(service.close);
      await expectLater(
        service.fetchDetail(kActivityId),
        throwsA(
          isA<CareerPracticeFailure>().having(
            (e) => e.kind,
            'kind',
            CareerPracticeFailureKind.auth,
          ),
        ),
      );
      expect(transport.calls, 0);
    });

    test('个人资料宽松取值：字段改名也能取到学号与姓名', () async {
      final transport = FakeTransport(
        onGet: (_) async => careerJson(<String, dynamic>{
          'code': 0,
          'data': <String, dynamic>{
            'studentNumber': '20230001',
            'name': '张三',
            'college': '信息学院',
            'className': '2023 级 1 班',
            'education': '本科',
            'gender': '男',
            'extraSecret': '不应出现在日志里',
          },
        }),
      );
      final service = CareerPracticeService(
        sessionProvider: FakeCareerSessionProvider(),
        transport: transport,
      );
      addTearDown(service.close);
      final profile = await service.fetchProfile();
      expect(profile.userNumber, '20230001');
      expect(profile.userName, '张三');
      expect(profile.userDepartment, '信息学院');
      expect(profile.userClass, '2023 级 1 班');
      expect(profile.userEducation, '本科');
      expect(profile.userGender, '男');
      expect(transport.gets.single.path, '/api/student/odata/info');
    });

    test('缺少学号或姓名 → unavailable', () async {
      final transport = FakeTransport(
        onGet: (_) async => careerJson(<String, dynamic>{
          'code': 0,
          'data': <String, dynamic>{'name': '张三'},
        }),
      );
      final service = CareerPracticeService(
        sessionProvider: FakeCareerSessionProvider(),
        transport: transport,
      );
      addTearDown(service.close);
      await expectLater(
        service.fetchProfile(),
        throwsA(
          isA<CareerPracticeFailure>().having(
            (e) => e.kind,
            'kind',
            CareerPracticeFailureKind.unavailable,
          ),
        ),
      );
    });
  });
}
