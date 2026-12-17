import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/auth/session_store.dart';
import 'package:grademonitor/backend/service/activities/activity_transport.dart';
import 'package:grademonitor/backend/service/timetable/timetable.dart';
import 'package:grademonitor/backend/utils/http_session.dart';

class _Portal extends HttpSession {
  int hops = 0, reads = 0, writes = 0;
  bool loginRequired = false;
  _Portal() {
    setCookie('CASTGC', 'fixture', domain: 'cas.ruc.edu.cn');
  }
  @override
  Future<HttpSessionResponse> get(
    String url, {
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 1),
    bool allowRedirects = true,
    int maxRedirects = 15,
  }) async {
    expect(allowRedirects, isFalse);
    final uri = Uri.parse(url);
    expect(uri.scheme, 'https');
    String? next;
    if (uri.path.endsWith('getlist')) {
      reads++;
      expect(hops, greaterThan(8));
    } else {
      hops++;
      setCookie('anonymous', 'fixture', domain: activityOfficialHost);
      if (hops <= 10) {
        next = hops == 10 && !loginRequired
            ? 'http://xwzx.ruc.edu.cn/campus'
            : 'https://cas.ruc.edu.cn/cas/login';
      }
    }
    return HttpSessionResponse(
      statusCode: next == null ? 200 : 302,
      url: url,
      headers: {
        if (next != null) 'location': [next],
      },
      bodyBytes: Uint8List.fromList(utf8.encode('{}')),
    );
  }

  @override
  Future<HttpSessionResponse> post(
    String url, {
    Object? body,
    Map<String, String>? formData,
    Map<String, dynamic>? jsonBody,
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 1),
    bool allowRedirects = true,
    int maxRedirects = 15,
  }) async {
    writes++;
    return HttpSessionResponse(
      statusCode: 401,
      url: url,
      headers: {},
      bodyBytes: Uint8List(0),
    );
  }
}

void main() {
  setUp(() {
    SessionStore.memoryOnly = true;
    SessionStore.save({}, username: 'fixture');
    XwzxSessionCache.clear();
  });
  test('school semester dictionary nested response', () {
    final items = parseSemesterList({
      'data': {
        'JwPublicXnxq': [
          {'id': '2026-2027-2', 'name': '春季'},
          {'id': '2026-2027-1', 'name': '秋季'},
        ],
      },
    });
    expect(items.map((s) => s.name), ['春季', '秋季']);
  });
  test('official timetable gateway and compact weekday encoding', () {
    for (final p in [
      pathFindSemesterList,
      pathSearchPlanList,
      pathFindWeekCalendar,
      pathSearchOneXskbList,
      pathFindXsdTtkMx,
    ]) {
      final u = timetableEndpoint(timetableBaseUrl, p);
      expect(
        u.queryParameters['resourceCode'],
        p == pathFindSemesterList ? 'ZYGL08' : 'XSMH0701',
      );
      expect(u.queryParameters['apiCode'], endsWith('.${p.split('/').last}'));
    }
    final c = parseCourse({
      'id': '123',
      'pksjmx': '403,404',
      'xq_name': '中关村校区',
      'djkssj': '10:00',
      'djjssj': '11:30',
      'pkzcmx': '1,2,3',
    }, weekStartDate: DateTime.utc(2026, 9, 7));
    expect(c.weekday, 4);
    expect(c.sections, [3, 4]);
    expect(c.pkgl004id, '123');
    expect(c.startTime.hour, 10);
  });
  test('long SSO chain shared by reads, never replay enrollment', () async {
    final s = _Portal();
    final t = XwzxLiveTransport(account: 'fixture', session: s);
    addTearDown(t.close);
    await Future.wait([t.get('/v2/getlist'), t.get('/v2/getlist')]);
    expect(s.reads, 2);
    expect(s.hops, 11);
    await t.postForm('/Regist/regist', {'aid': 'fixture'});
    expect(s.writes, 1);
  });
  test('anonymous cookie on CAS login screen is not authentication', () async {
    final s = _Portal()..loginRequired = true;
    final t = XwzxLiveTransport(account: 'fixture', session: s);
    addTearDown(t.close);
    expect((await t.get('/v2/getlist')).statusCode, 401);
    expect(s.reads, 0);
  });
}
