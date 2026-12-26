import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/service/timetable/holiday_calendar_service.dart';

import 'support/test_storage_isolation.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('holiday_calendar_test_');
    TestStorageIsolation.install(dataDir: tempDir.path);
    HolidayCalendarService.instance.resetForTest();
  });

  tearDown(() {
    HolidayCalendarService.instance.resetForTest();
    TestStorageIsolation.uninstall(clearDataDirOverride: true);
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('解析节假日配置，忽略非法日期条目并缓存到本地', () {
    const raw = '''
{
  "version": 1,
  "updated_at": "2026-12-01T00:00:00Z",
  "entries": [
    {"date": "2026-10-01", "name": "国庆节", "type": "holiday"},
    {"date": "2026-10-10", "name": "调休上课", "type": "workday"},
    {"date": "bad-date", "name": "非法", "type": "holiday"}
  ]
}
''';
    expect(
      HolidayCalendarService.instance.loadFromJsonString(raw, persist: true),
      isTrue,
    );
    final day = DateTime.utc(2026, 10, 1);
    expect(HolidayCalendarService.instance.entriesForDate(day).length, 1);
    expect(
      HolidayCalendarService.instance.primaryEntryForDate(day)?.effectiveBadge,
      '休',
    );
    expect(
      HolidayCalendarService.instance
          .primaryEntryForDate(DateTime.utc(2026, 10, 10))
          ?.effectiveBadge,
      '班',
    );
    expect(
      HolidayCalendarService.instance
          .entriesForDate(DateTime.utc(2026, 10, 2)),
      isEmpty,
    );
    final cacheFile = File('${tempDir.path}/holiday_calendar.json');
    expect(cacheFile.existsSync(), isTrue);
    expect(cacheFile.readAsStringSync(), contains('国庆节'));
  });

  test('脏 JSON 不覆盖现有配置', () {
    const good = '{"entries":[{"date":"2026-10-01","name":"国庆节","type":"holiday"}]}';
    expect(HolidayCalendarService.instance.loadFromJsonString(good), isTrue);
    expect(HolidayCalendarService.instance.loadFromJsonString('{bad'), isFalse);
    expect(
      HolidayCalendarService.instance.primaryEntryForDate(
        DateTime.utc(2026, 10, 1),
      )?.name,
      '国庆节',
    );
  });
}
