/// 教务成绩列表可能夹带仅有学期信息的占位行。
/// 课堂号缺失并不代表无效，历史课程仍可通过名称或课程标识识别。
bool isGradePlaceholder(Map<dynamic, dynamic> row) {
  const fields = ['kth', 'jczy010id', 'kcbh', 'kcname', 'kcmc', 'id'];
  return fields.every((field) {
    final value = row[field]?.toString().trim() ?? '';
    return value.isEmpty || value == '未知课程';
  });
}
