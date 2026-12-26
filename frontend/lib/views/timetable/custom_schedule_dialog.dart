/// 自定义日程添加/编辑/删除对话框。
library;

import 'package:flutter/material.dart';
import '../../widgets/toast_host.dart';

import '../../backend/service/timetable/timetable_time.dart';
import '../../backend/storage/timetable_storage.dart';
import '../../core/service/feature_gate_service.dart';

/// 返回：null 取消；[CustomScheduleItem] 保存；[CustomScheduleDelete] 删除。
Future<Object?> showCustomScheduleDialog(
  BuildContext context, {
  CustomScheduleItem? existing,
  DateTime? initialDate,
  TimeOfDay? initialStart,
  TimeOfDay? initialEnd,
  String account = '',
}) {
  return showDialog<Object?>(
    context: context,
    builder: (ctx) => CustomScheduleDialog(
      existing: existing,
      initialDate: initialDate ?? beijingWallClock(DateTime.now()),
      initialStart: initialStart,
      initialEnd: initialEnd,
    ),
  );
}

class CustomScheduleDelete {
  final String id;
  const CustomScheduleDelete(this.id);
}

class CustomScheduleDialog extends StatefulWidget {
  final CustomScheduleItem? existing;
  final DateTime initialDate;
  final TimeOfDay? initialStart;
  final TimeOfDay? initialEnd;

  const CustomScheduleDialog({
    super.key,
    this.existing,
    required this.initialDate,
    this.initialStart,
    this.initialEnd,
  });

  @override
  State<CustomScheduleDialog> createState() => _CustomScheduleDialogState();
}

class _CustomScheduleDialogState extends State<CustomScheduleDialog> {
  final _formKey = GlobalKey<FormState>();
  late TextEditingController _title;
  late TextEditingController _location;
  late TextEditingController _note;
  late DateTime _date;
  late TimeOfDay _start;
  late TimeOfDay _end;
  late Set<int> _weeks;

  static const int _maxWeeks = 16;
  static final Set<int> _allWeeks = <int>{for (var w = 1; w <= _maxWeeks; w++) w};
  static final Set<int> _oddWeeks = <int>{for (var w = 1; w <= _maxWeeks; w += 2) w};
  static final Set<int> _evenWeeks = <int>{for (var w = 2; w <= _maxWeeks; w += 2) w};

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _title = TextEditingController(text: e?.title ?? '');
    _location = TextEditingController(text: e?.location ?? '');
    _note = TextEditingController(text: e?.note ?? '');
    _date = e != null ? wallDate(e.start) : wallDate(widget.initialDate);
    _start = e != null
        ? TimeOfDay(hour: e.start.hour, minute: e.start.minute)
        : (widget.initialStart ?? const TimeOfDay(hour: 9, minute: 0));
    _end = e != null
        ? TimeOfDay(hour: e.end.hour, minute: e.end.minute)
        : (widget.initialEnd ?? const TimeOfDay(hour: 10, minute: 0));
    _weeks = e == null ? <int>{} : e.weeks.where((w) => w >= 1 && w <= _maxWeeks).toSet();
  }

  @override
  void dispose() {
    _title.dispose();
    _location.dispose();
    _note.dispose();
    super.dispose();
  }

  DateTime _compose(DateTime date, TimeOfDay t) =>
      wallDateTime(date.year, date.month, date.day, t.hour, t.minute);

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: DateTime(_date.year, _date.month, _date.day),
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (picked != null) {
      setState(() => _date = wallDate(picked));
    }
  }

  Future<void> _pickTime({required bool start}) async {
    final picked = await showTimePicker(
      context: context,
      initialTime: start ? _start : _end,
    );
    if (picked != null) {
      setState(() {
        if (start) {
          _start = picked;
        } else {
          _end = picked;
        }
      });
    }
  }

  void _save() {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final start = _compose(_date, _start);
    final end = _compose(_date, _end);
    if (!end.isAfter(start)) {
      ToastHost().show('结束时间需晚于开始时间');
      return;
    }
    final e = widget.existing;
    final sortedWeeks = _weeks.toList()..sort();
    final item = CustomScheduleItem(
      id: e?.id ?? 'custom-${DateTime.now().microsecondsSinceEpoch}',
      title: _title.text.trim(),
      start: start,
      end: end,
      location: _location.text.trim(),
      note: _note.text.trim(),
      recurrence: e?.recurrence,
      weeks: sortedWeeks,
    );
    Navigator.of(context).pop(item);
  }

  bool _sameSet(Set<int> a, Set<int> b) => a.length == b.length && a.containsAll(b);

  void _togglePreset(Set<int> preset) {
    setState(() {
      if (_sameSet(_weeks, preset)) {
        _weeks = <int>{};
      } else {
        _weeks = <int>{...preset};
      }
    });
  }

  String _weekdayLabel(int weekday) {
    const labels = <String>['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
    return weekday >= 1 && weekday <= 7 ? labels[weekday - 1] : '';
  }

  String _weeksSummary() {
    if (_weeks.isEmpty) return '仅当天';
    if (_sameSet(_weeks, _allWeeks)) return '1–16 周（全选）';
    if (_sameSet(_weeks, _oddWeeks)) return '单周（1–15 周）';
    if (_sameSet(_weeks, _evenWeeks)) return '双周（2–16 周）';
    final sorted = _weeks.toList()..sort();
    return '第 ${sorted.join('、')} 周';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final existing = widget.existing;
    final hm = (TimeOfDay t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    final isAll = _sameSet(_weeks, _allWeeks);
    final isOdd = _sameSet(_weeks, _oddWeeks);
    final isEven = _sameSet(_weeks, _evenWeeks);
    return AlertDialog(
      title: Text(existing == null ? '添加日程' : '编辑日程'),
      content: SizedBox(
        width: 360,
        child: SingleChildScrollView(
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextFormField(
                  controller: _title,
                  autofocus: true,
                  decoration: const InputDecoration(labelText: '标题'),
                  validator: (v) => (v == null || v.trim().isEmpty) ? '请输入标题' : null,
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    key: const ValueKey('custom-schedule-date-button'),
                    onPressed: _pickDate,
                    icon: const Icon(Icons.calendar_today_rounded, size: 17),
                    label: Text('${formatYmdDash(_date)} (${_weekdayLabel(_date.weekday)})'),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        key: const ValueKey('custom-schedule-start-button'),
                        onPressed: () => _pickTime(start: true),
                        icon: const Icon(Icons.schedule_rounded, size: 17),
                        label: Text(hm(_start)),
                      ),
                    ),
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 8),
                      child: Text('–'),
                    ),
                    Expanded(
                      child: OutlinedButton.icon(
                        key: const ValueKey('custom-schedule-end-button'),
                        onPressed: () => _pickTime(start: false),
                        icon: const Icon(Icons.schedule_rounded, size: 17),
                        label: Text(hm(_end)),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                if (FeatureGateService.instance.isEnabled(FeatureGateService.flag1115CustomScheduleWeeks)) ...[
                  Row(
                  children: [
                    Text('周次', style: theme.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w500)),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _weeksSummary(),
                        textAlign: TextAlign.right,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    FilterChip(
                      key: const ValueKey('custom-schedule-weeks-odd'),
                      label: const Text('单周'),
                      selected: isOdd,
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) => _togglePreset(_oddWeeks),
                    ),
                    FilterChip(
                      key: const ValueKey('custom-schedule-weeks-even'),
                      label: const Text('双周'),
                      selected: isEven,
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) => _togglePreset(_evenWeeks),
                    ),
                    FilterChip(
                      key: const ValueKey('custom-schedule-weeks-all'),
                      label: const Text('全选'),
                      selected: isAll,
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) => _togglePreset(_allWeeks),
                    ),
                    if (_weeks.isNotEmpty)
                      ActionChip(
                        key: const ValueKey('custom-schedule-weeks-clear'),
                        label: const Text('仅当天'),
                        visualDensity: VisualDensity.compact,
                        onPressed: () => setState(() => _weeks = <int>{}),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (var w = 1; w <= _maxWeeks; w++)
                      SizedBox(
                        width: 36,
                        height: 32,
                        child: Material(
                          key: ValueKey('custom-schedule-week-$w'),
                          color: _weeks.contains(w) ? scheme.primary : scheme.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(8),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            onTap: () => setState(() {
                              if (!_weeks.remove(w)) _weeks.add(w);
                            }),
                            child: Center(
                              child: Text(
                                '$w',
                                style: theme.textTheme.labelMedium?.copyWith(
                                  color: _weeks.contains(w) ? scheme.onPrimary : scheme.onSurface,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                ],
                const SizedBox(height: 10),
                TextFormField(
                  controller: _location,
                  decoration: const InputDecoration(labelText: '地点'),
                ),
                const SizedBox(height: 10),
                TextFormField(
                  controller: _note,
                  maxLines: 2,
                  decoration: const InputDecoration(labelText: '备注'),
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        if (existing != null)
          TextButton.icon(
            onPressed: () => Navigator.of(context).pop(CustomScheduleDelete(existing.id)),
            icon: Icon(Icons.delete_outline_rounded, size: 18, color: scheme.error),
            label: Text('删除', style: TextStyle(color: scheme.error)),
          ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _save, child: const Text('保存')),
      ],
    );
  }
}
