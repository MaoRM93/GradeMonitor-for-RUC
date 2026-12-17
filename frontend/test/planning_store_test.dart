import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/service/planning/planning_snapshot.dart';
import 'package:grademonitor/backend/service/planning/planning_store.dart';

InProgressCourse _course({
  String kth = 'k1',
  String name = '课程甲',
  double credit = 3,
  String? manualRequirementId,
  String? matchedRequirementId,
  bool expectedCount = true,
  String simulatedGrade = '',
}) => InProgressCourse(
  kth: kth,
  name: name,
  credit: credit,
  semester: '2024-2025-1',
  manualRequirementId: manualRequirementId,
  matchedRequirementId: matchedRequirementId,
  expectedCount: expectedCount,
  simulatedGrade: simulatedGrade,
);

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('gm_planning_store_test');
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  test('缺失文件与损坏 JSON 都返回空覆盖，不抛异常', () {
    final store = PlanningOverlayStore(directory: tmp.path, account: '2024200000');
    expect(store.load().isEmpty, isTrue);
    File(store.filePath).writeAsStringSync('{not json');
    expect(store.load().isEmpty, isTrue);
    File(store.filePath).writeAsStringSync('{"version":1,"courses":"oops"}');
    expect(store.load().isEmpty, isTrue);
  });

  test('保存后重新读取保留全部字段，写入为原子替换且无临时文件残留', () async {
    final store = PlanningOverlayStore(directory: tmp.path, account: '2024200000');
    final overlay = PlanningOverlay(courses: [
      _course(
        kth: 'k1',
        name: '高等数学',
        credit: 4,
        matchedRequirementId: '通识模块/数学',
        manualRequirementId: '通识模块/数学',
        simulatedGrade: '88',
      ),
      _course(kth: 'k2', name: '大学英语', credit: 2, expectedCount: false),
    ]);
    await store.save(overlay);
    final raw = jsonDecode(File(store.filePath).readAsStringSync()) as Map;
    expect(raw['version'], 1);
    expect((raw['courses'] as List).length, 2);
    final loaded = store.load();
    expect(loaded.courses, overlay.courses);
    expect(loaded.byKth('k1')!.manualRequirementId, '通识模块/数学');
    expect(loaded.byKth('k2')!.expectedCount, isFalse);
    expect(loaded.byKth('k1')!.simulatedGrade, '88');
    final leftovers = tmp.listSync().whereType<File>().where((f) => f.path.endsWith('.tmp'));
    expect(leftovers, isEmpty);
  });

  test('保存不会触碰目录中的正式成绩缓存与其他文件', () async {
    final grades = File('${tmp.path}/local_grades.json');
    grades.writeAsStringSync('{"formal":"data"}');
    final before = grades.readAsStringSync();
    final store = PlanningOverlayStore(directory: tmp.path, account: '2024200000');
    await store.save(PlanningOverlay(courses: [_course()]));
    expect(grades.readAsStringSync(), before);
    expect(tmp.listSync().length, 2);
  });

  test('按账号隔离：不同账号文件不同、内容互不可见，空白账号归为 guest', () async {
    final a = PlanningOverlayStore.forAccount('2024200000', directory: tmp.path);
    final b = PlanningOverlayStore.forAccount('2024200001', directory: tmp.path);
    final guest1 = PlanningOverlayStore.forAccount('', directory: tmp.path);
    final guest2 = PlanningOverlayStore.forAccount('   ', directory: tmp.path);
    expect(a.filePath, isNot(b.filePath));
    expect(a.filePath, isNot(contains('2024200000')));
    expect(guest1.filePath, guest2.filePath);
    await a.save(PlanningOverlay(courses: [_course(kth: 'a1', name: '甲的课')]));
    await b.save(PlanningOverlay(courses: [_course(kth: 'b1', name: '乙的课')]));
    expect(a.load().byKth('a1'), isNotNull);
    expect(a.load().byKth('b1'), isNull);
    expect(b.load().byKth('b1'), isNotNull);
    expect(guest1.load().isEmpty, isTrue);
  });

  test('overlay 更新、移除与清空手动关联', () {
    var o = PlanningOverlay(courses: [_course(kth: 'k1', manualRequirementId: 'm/i')]);
    o = o.update('k1', (c) => c.copyWith(expectedCount: false));
    expect(o.byKth('k1')!.expectedCount, isFalse);
    expect(o.byKth('k1')!.manualRequirementId, 'm/i');
    o = o.clearManualLink('k1');
    expect(o.byKth('k1')!.manuallyLinked, isFalse);
    o = o.upsert(_course(kth: 'k2'));
    expect(o.length, 2);
    o = o.remove('k1');
    expect(o.byKth('k1'), isNull);
    expect(o.length, 1);
    expect(() => o.courses.add(_course(kth: 'k3')), throwsUnsupportedError);
  });

  test('模拟成绩与在修判定暴露面', () {
    final raw = jsonDecode(jsonEncode(_course(manualRequirementId: 'm/i', matchedRequirementId: 'm/j', simulatedGrade: 'B+').toJson()));
    final c = InProgressCourse.fromJson(raw)!;
    expect(c.requirementId, 'm/i');
    expect(c.manuallyLinked, isTrue);
    expect(c.needsManualLink, isFalse);
    expect(c.simulatedGpa, 3.3);
    final auto = _course(matchedRequirementId: 'm/i').requirementId;
    expect(auto, 'm/i');
  });
}