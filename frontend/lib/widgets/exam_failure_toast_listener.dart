import 'package:flutter/material.dart';

import '../backend/service/timetable/exam_schedule_service.dart';
import '../core/service/feature_gate_service.dart';
import 'toast_host.dart';

/// 应用级考试日程失败提示监听。
///
/// 独立于课表页面生命周期：用户停留在任意页面（即便从未打开课表）时，
/// 前台检测失败也能通过全局 Toast 提示一次具体原因。
class ExamFailureToastListener extends StatefulWidget {
  final Widget child;

  const ExamFailureToastListener({super.key, required this.child});

  @override
  State<ExamFailureToastListener> createState() =>
      _ExamFailureToastListenerState();
}

class _ExamFailureToastListenerState extends State<ExamFailureToastListener> {
  int _lastSeq = 0;

  @override
  void initState() {
    super.initState();
    ExamScheduleService.instance.failureNotice.addListener(_onNotice);
    WidgetsBinding.instance.addPostFrameCallback((_) => _consume());
  }

  @override
  void dispose() {
    ExamScheduleService.instance.failureNotice.removeListener(_onNotice);
    super.dispose();
  }

  void _onNotice() => _consume();

  void _consume() {
    final notice = ExamScheduleService.instance.failureNotice.value;
    if (notice == null || notice.seq == _lastSeq) return;
    _lastSeq = notice.seq;
    if (!FeatureGateService.instance.isEnabled(
      FeatureGateService.flag1119ExamScheduleDetect,
    )) {
      return;
    }
    ToastHost().show(notice.message);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
