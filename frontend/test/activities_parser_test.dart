import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/service/activities/activity_demo_data.dart';
import 'package:grademonitor/backend/service/activities/activity_models.dart';
import 'package:grademonitor/backend/service/activities/activity_parser.dart';

void main() {
  group('parseActivityCounts', () {
    test('accepts full-width and half-width comma after HTML stripping', () {
      expect(parseActivityCounts('已有 56 人报名，剩余 44 个报名名额'), (registered: 56, remainder: 44));
      expect(parseActivityCounts('<p>已有56人报名,剩余44个报名名额</p>'), (registered: 56, remainder: 44));
    });

    test('returns null on non-matching text and never derives from allowednum', () {
      expect(parseActivityCounts('已有56人报名'), isNull);
      expect(parseActivityCounts('剩余44个名额'), isNull);
      expect(parseActivityCounts(''), isNull);
      expect(parseActivityCounts(null), isNull);
      final raw = <String, dynamic>{'aid': 1, 'aname': '样例', 'allowednum': '100', 'progress': '没有人数信息'};
      final a = parseListActivity(raw);
      expect(a.allowedNum, 100);
      expect(a.registerCount, isNull);
      expect(a.remainder, isNull);
      expect(a.hasReliableRemainder, isFalse);
      expect(a.remainder, isNot(100));
    });

    test('strips script even when text matches inside script', () {
      expect(parseActivityCounts('<div>暂无</div><script>已有 10 人报名，剩余 5 个报名名额</script>'), isNull);
    });
  });

  group('sanitizeActivityHtml', () {
    test('drops script, event handlers, javascript urls and unsafe images', () {
      const raw = '<p onclick="x()">Hello</p><script>alert(1)</script><img src="javascript:alert(1)"><a href="javascript:alert(1)" onmouseover="y">link</a><img src="https://xwzx.ruc.edu.cn/a.png" onerror="z">';
      final clean = sanitizeActivityHtml(raw);
      expect(clean, isNot(contains('script')));
      expect(clean, isNot(contains('alert')));
      expect(clean, isNot(contains('onclick')));
      expect(clean, isNot(contains('onerror')));
      expect(clean, isNot(contains('javascript:')));
      expect(clean, contains('Hello'));
      expect(clean, contains('https://xwzx.ruc.edu.cn/a.png'));
    });

    test('upgrades protocol-relative official poster and rejects foreign hosts', () {
      expect(sanitizeImageUrl('//xwzx.ruc.edu.cn/p.jpg'), 'https://xwzx.ruc.edu.cn/p.jpg');
      expect(sanitizeImageUrl('http://xwzx.ruc.edu.cn/p.jpg'), 'https://xwzx.ruc.edu.cn/p.jpg');
      expect(sanitizeImageUrl('https://evil.example/p.jpg'), isNull);
      expect(sanitizeImageUrl('https://xwzx.ruc.edu.cn.evil.example/p.jpg'), isNull);
      expect(sanitizeImageUrl('//evil.example/p.jpg'), isNull);
      expect(sanitizeImageUrl('ftp://xwzx.ruc.edu.cn/p.jpg'), isNull);
    });
  });

  group('inferRegistrationState', () {
    final start = DateTime.utc(2026, 5, 8);
    final end = DateTime.utc(2026, 5, 16);
    final within = DateTime.utc(2026, 5, 12);

    test('numeric code mapping preserves all documented states', () {
      expect(inferRegistrationState(code: 1, now: within), RegistrationState.full);
      expect(inferRegistrationState(code: 2, now: within), RegistrationState.available);
      expect(inferRegistrationState(code: 3, now: within), RegistrationState.registered);
      expect(inferRegistrationState(code: 0, msg: '报名尚未开始', now: within), RegistrationState.notOpen);
      expect(inferRegistrationState(code: 0, msg: '报名已截止', now: within), RegistrationState.closed);
      expect(inferRegistrationState(code: 0, msg: '暂不符合报名条件', now: within), RegistrationState.restricted);
      expect(inferRegistrationState(code: 0, msg: '已进入候补名单', now: within), RegistrationState.waitlisted);
      expect(inferRegistrationState(code: 0, msg: '请稍后再试', now: within), RegistrationState.unknown);
    });

    test('regist flag and time window override unknown code', () {
      expect(inferRegistrationState(regist: '1', now: within), RegistrationState.registered);
      expect(inferRegistrationState(regist: true, now: within), RegistrationState.registered);
      expect(inferRegistrationState(code: 2, registrationStart: start, registrationEnd: end, now: start.subtract(const Duration(days: 1))), RegistrationState.notOpen);
      expect(inferRegistrationState(code: 2, registrationStart: start, registrationEnd: end, now: end.add(const Duration(minutes: 1))), RegistrationState.closed);
      expect(inferRegistrationState(code: 2, registrationStart: start, registrationEnd: end, now: within), RegistrationState.available);
    });

    test('registration beats full when user already registered', () {
      expect(inferRegistrationState(code: 3, msg: '人数已满', now: within), RegistrationState.registered);
      expect(inferRegistrationState(alreadyRegistered: true, now: within), RegistrationState.registered);
    });
  });

  group('inferActivityStatus', () {
    final start = DateTime.utc(2026, 5, 14);
    final end = DateTime.utc(2026, 5, 14, 2);
    test('upcoming ongoing ended unknown', () {
      expect(inferActivityStatus(start, end, start.subtract(const Duration(minutes: 1))), ActivityStatus.upcoming);
      expect(inferActivityStatus(start, end, start.add(const Duration(minutes: 1))), ActivityStatus.ongoing);
      expect(inferActivityStatus(start, end, end.add(const Duration(minutes: 1))), ActivityStatus.ended);
      expect(inferActivityStatus(null, null, start), ActivityStatus.unknown);
    });
  });

  group('parseActivityList', () {
    test('reads data.count and data.data and keeps only valid unique rows', () {
      final decoded = {
        'code': 1,
        'data': {
          'count': 4,
          'data': [
            {'aid': '49924', 'aname': 'A', 'progress': '<span>已有 56 人报名，剩余 44 个报名名额</span>'},
            {'aid': '49924', 'aname': 'duplicate'},
            {'aid': '../bad', 'aname': 'bad id'},
            {'aid': '49917', 'aname': 'B', 'progress': '无人数'},{'aid': '49925', 'aname': 'C'},
          ],
        },
      };
      final page = parseActivityList(decoded);
      expect(page.items.map((e) => e.aid), ['49924', '49917', '49925']);
      expect(page.count, 4);
      expect(page.items.first.registerCount, 56);
      expect(page.items.first.remainder, 44);
      expect(page.items[1].hasReliableRemainder, isFalse);
    });

    test('invalid payload returns empty page', () {
      expect(parseActivityList(null).items, isEmpty);
      expect(parseActivityList({'data': 'oops'}).items, isEmpty);
    });
  });

  group('parseActivityDetail', () {
    test('maps documented detail fields and sanitizes description', () {
      final decoded = {
        'code': 1,
        'data': {
          'aid': '49924',
          'aname': '形势与政策专题讲座',
          'poster': 'https://xwzx.ruc.edu.cn/poster.png',
          'begintime': '2026-05-14 14:00:00',
          'endtime': '2026-05-14 16:00:00',
          'registbegintime': '2026-05-08 09:00:00',
          'registendtime': '2026-05-16 18:00:00',
          'progress': '<div>已有 56 人报名，剩余 44 个报名名额</div>',
          'partakescore': '5',
          'organizescore': '1',
          'prizescore': '0.5',
          'allowednum': '100',
          'typelevel2str': '形势与政策',
          'sponsors': '学工部',
          'location': '报告厅',
          'campus': '中关村校区',
          'scorestatusname': '已发布',
          'abstract': '<p>摘要</p>',
          'description': '<p onclick="evil()">正文</p><script>alert(1)</script><img src="/rel.jpg">',
        },
      };
      final a = parseActivityDetail(decoded, now: DateTime.utc(2026, 5, 12));
      expect(a.aid, '49924');
      expect(a.name, '形势与政策专题讲座');
      expect(a.posterUrl, 'https://xwzx.ruc.edu.cn/poster.png');
      expect(a.startTime, DateTime.utc(2026, 5, 14, 6));
      expect(a.endTime, DateTime.utc(2026, 5, 14, 8));
      expect(a.registrationStart, DateTime.utc(2026, 5, 8, 1));
      expect(a.registrationEnd, DateTime.utc(2026, 5, 16, 10));
      expect(a.registerCount, 56);
      expect(a.remainder, 44);
      expect(a.allowedNum, 100);
      expect(a.partakeScore, 5);
      expect(a.organizeScore, 1);
      expect(a.prizeScore, 0.5);
      expect(a.category, '形势与政策');
      expect(a.sponsors, '学工部');
      expect(a.location, '报告厅');
      expect(a.campus, '中关村校区');
      expect(a.scoreStatusName, '已发布');
      expect(a.abstractText, '摘要');
      expect(a.description, isNot(contains('script')));
      expect(a.description, isNot(contains('evil')));
      expect(a.description, contains('正文'));
      expect(a.hasDetail, isTrue);
      expect(a.registrationState, RegistrationState.unknown);
      expect(a.status, ActivityStatus.upcoming);
    });

    test('invalid detail payload throws FormatException', () {
      expect(() => parseActivityDetail(null), throwsA(isA<FormatException>()));
      expect(() => parseActivityDetail({'code': 0, 'msg': 'error'}), throwsA(isA<FormatException>()));
    });
  });

  group('parseRegistrationInfo', () {
    test('maps code, data, msg and regist', () {
      final info = parseRegistrationInfo({'code': 3, 'msg': '您已报名', 'data': true, 'regist': '1'}, aid: '49924', now: DateTime.utc(2026, 5, 12));
      expect(info.aid, '49924');
      expect(info.code, 3);
      expect(info.msg, '您已报名');
      expect(info.data, true);
      expect(info.state, RegistrationState.registered);
      expect(info.registered, isTrue);
      expect(info.hasReliableRemainder, isFalse);
    });

    test('extracts reliable counts from data info only when regex matches', () {
      final info = parseRegistrationInfo({
        'code': 1,
        'msg': '名额已满',
        'data': {'info': '已有 80 人报名，剩余 0 个报名名额', 'favorite': true},
      }, aid: '49917');
      expect(info.state, RegistrationState.full);
      expect(info.registerCount, 80);
      expect(info.remainder, 0);

      final noCounts = parseRegistrationInfo({'code': 2, 'msg': '可报名', 'data': {'info': '请前往报名', 'allowednum': 100}}, aid: '49924');
      expect(noCounts.registerCount, isNull);
      expect(noCounts.remainder, isNull);
      expect(noCounts.hasReliableRemainder, isFalse);
    });
  });

  group('parseMyActivities and scores', () {
    test('my list drops invalid and duplicate aid', () {
      final list = parseMyActivityList({
        'data': [
          {'aid': '49927', 'aname': '已报名活动', 'statusname': '已报名', 'signedin': false},
          {'aid': '49927', 'aname': '重复'},
          {'aid': '', 'aname': '无效'},
          {'aid': '49926', 'aname': '已参加活动', 'statusname': '已参加', 'signedin': true},
        ],
      });
      expect(list.map((e) => e.aid), ['49927', '49926']);
      expect(list.last.signedIn, isTrue);
    });

    test('scores parse list, pending and total', () {
      final summary = parseActivityScores({
        'data': {
          'total': '8',
          'data': [
            {'aid': '49926', 'aname': '校史报告', 'class_name': '校史文化', 'score': '2', 'scorestatusname': '已发放'},
            {'aid': '49927', 'aname': '职业工作坊', 'typelevel2str': '职业发展', 'partakescore': '3', 'scorestatusname': '待发放'},
          ],
        },
      });
      expect(summary.loaded, isTrue);
      expect(summary.entries.length, 2);
      expect(summary.entries.first.awardedScore, 2);
      expect(summary.entries.first.pending, isFalse);
      expect(summary.entries.last.pending, isTrue);
      expect(summary.entries.last.configuredScore, 3);
    });
  });

  group('demo fixtures', () {
    test('49924 available with score 5 and 56/44; registered has no counts; 49917 full', () {
      final acts = ActivityDemoData.activities();
      final a = acts.firstWhere((x) => x.aid == '49924');
      expect(a.partakeScore, 5);
      expect(a.registerCount, 56);
      expect(a.remainder, 44);
      expect(a.effectiveRegistrationState, RegistrationState.available);
      const registeredWithoutCounts = SchoolActivity(aid: 'x-reg', name: '已报名无人数', registrationState: RegistrationState.registered, registered: true, allowedNum: 30);
      expect(registeredWithoutCounts.effectiveRegistrationState, RegistrationState.registered);
      expect(registeredWithoutCounts.hasReliableRemainder, isFalse);
      expect(registeredWithoutCounts.remainder, isNull);
      final b = acts.firstWhere((x) => x.aid == '49927');
      expect(b.effectiveRegistrationState, RegistrationState.registered);
      expect(b.hasReliableRemainder, isTrue);
      final c = acts.firstWhere((x) => x.aid == '49917');
      expect(c.effectiveRegistrationState, RegistrationState.full);
      expect(c.remainder, 0);
      final d = acts.firstWhere((x) => x.aid == '49929');
      expect(d.effectiveRegistrationState, RegistrationState.unknown);
      expect(acts.firstWhere((x) => x.aid == '49928').registrationState, RegistrationState.restricted);
    });

    test('model json roundtrip keeps remainder null when unknown', () {
      const a = SchoolActivity(aid: '1', name: '样例', allowedNum: 40, partakeScore: 2.5);
      final again = SchoolActivity.fromCacheJson(jsonDecode(jsonEncode(a.toJson())) as Map<String, dynamic>);
      expect(again.allowedNum, 40);
      expect(again.registerCount, isNull);
      expect(again.remainder, isNull);
      expect(again.partakeScore, 2.5);
      expect(anotherSeparatorCheck(), '形势与政策  可报名');
      expect(activityMetaSeparator, '  ');
      expect(activityMetaSeparator.contains('\u00b7'), isFalse);
    });
  });
}

String anotherSeparatorCheck() => joinActivityMeta(['形势与政策', '', '  ', null, '可报名']);
