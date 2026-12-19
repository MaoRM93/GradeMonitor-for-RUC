import 'dart:async';

import 'package:flutter/material.dart';

import '../../backend/service/career_lectures/career_lecture_models.dart';
import '../../core/service/platform_info.dart';
import '../../providers/career_lectures_provider.dart';
import '../career_lectures/career_lectures_page.dart';
import 'career_practice_detail_page.dart';

/// “职业实践”标签页：直接展示统一的职业实践活动列表。
///
/// 点击任一活动进入统一详情页，支持原生报名与取消报名，
/// 并在详情页保留“前往官网”作为备用入口。
class CareerPracticeTab extends StatelessWidget {
  const CareerPracticeTab({
    super.key,
    required this.lectureController,
    this.onOpenOfficial,
    this.onLogin,
  });

  /// 一级标签共享的职业实践活动控制器（由学务中心持有）。
  final CareerLectureController lectureController;
  final ValueChanged<String>? onOpenOfficial;
  final VoidCallback? onLogin;

  @override
  Widget build(BuildContext context) {
    return CareerLecturesTab(
      controller: lectureController,
      onOpenOfficial: onOpenOfficial,
      onLogin: onLogin,
      onOpenDetail: (lecture) => _openDetail(context, lecture),
    );
  }

  void _openDetail(BuildContext context, CareerLecture lecture) {
    unawaited(
      Navigator.of(context, rootNavigator: isCompactLayout(context))
          .push<bool>(
            MaterialPageRoute<bool>(
              builder: (_) => CareerPracticeDetailPage(
                activityId: lecture.id,
                fallbackLecture: lecture,
                fallbackTitle: lecture.title,
                fallbackPosterUrl: lecture.posterUrl,
                service: lectureController.service,
                onOpenOfficial: onOpenOfficial,
              ),
            ),
          )
          .then((changed) {
            // 详情里改过报名状态时静默刷新列表。
            if (changed == true) unawaited(lectureController.refresh());
          }),
    );
  }
}
