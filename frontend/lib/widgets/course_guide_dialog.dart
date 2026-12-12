import 'package:flutter/material.dart';

import '../core/service/platform_info.dart';
import '../core/theme/app_theme.dart';
import 'toast_host.dart';

/// 选课指南外部链接常量。
class CourseGuideLinks {
  CourseGuideLinks._();

  static const String sharedDocumentUrl =
      'https://mrm593-my.sharepoint.com/:x:/g/personal/admin_mrm593_onmicrosoft_com/cQqd1ERrnZVtT61jjehz7EQYEgUDY5DAO4yAESchzNpMzVZ9Kw';
  static const String campusUrl = 'https://rucommunity.cn';
  static const String offCampusUrl = 'https://out.rucommunity.cn';
}

typedef CourseGuideUrlLauncher = Future<bool> Function(String url);

/// 选课指南轻量触发按钮。
///
/// 桌面/移动端与首页/进度页共用同一组件：
/// - `dense: true` 用于仪表板标题行右侧，保持单行高度不撑高首屏；
/// - `dense: false` 用于修读进度页顶部，与「查看培养方案」按钮保持一致视觉重量。
class CourseGuideButton extends StatelessWidget {
  const CourseGuideButton({super.key, this.dense = false, this.urlLauncher});

  final bool dense;
  final CourseGuideUrlLauncher? urlLauncher;

  @override
  Widget build(BuildContext context) {
    final style = dense
        ? OutlinedButton.styleFrom(
            visualDensity: VisualDensity.compact,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            minimumSize: const Size(0, 32),
            textStyle: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w500,
            ),
          )
        : null;

    return OutlinedButton.icon(
      style: style,
      onPressed: () => showCourseGuideDialog(context, urlLauncher: urlLauncher),
      icon: Icon(Icons.explore_outlined, size: dense ? 16 : 18),
      label: const Text('选课指南'),
    );
  }
}

/// 打开「查看选课指南」弹窗。
Future<void> showCourseGuideDialog(
  BuildContext context, {
  CourseGuideUrlLauncher? urlLauncher,
}) {
  final launcher = urlLauncher ?? openExternalUrl;
  return showDialog<void>(
    context: context,
    builder: (ctx) => _CourseGuideDialog(urlLauncher: launcher),
  );
}

class _CourseGuideDialog extends StatelessWidget {
  const _CourseGuideDialog({required this.urlLauncher});

  final CourseGuideUrlLauncher urlLauncher;

  Future<void> _open(String url) async {
    final ok = await urlLauncher(url);
    if (!ok) {
      ToastHost().show('无法打开链接');
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(22, 22, 22, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '查看选课指南',
                style: TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w700,
                  color: cs.onSurface,
                ),
              ),
              const SizedBox(height: 16),
              _GuideLinkTile(
                title: '共享文档副本',
                borderRadius: AppShape.segmented(first: true, last: false),
                onTap: () => _open(CourseGuideLinks.sharedDocumentUrl),
              ),
              const SizedBox(height: AppShape.gapInner),
              _GuideLinkTile(
                title: 'RUCourse 内网',
                borderRadius: AppShape.segmented(first: false, last: false),
                onTap: () => _open(CourseGuideLinks.campusUrl),
              ),
              const SizedBox(height: AppShape.gapInner),
              _GuideLinkTile(
                title: 'RUCourse 校外',
                borderRadius: AppShape.segmented(first: false, last: true),
                onTap: () => _open(CourseGuideLinks.offCampusUrl),
              ),
              const SizedBox(height: 14),
              Text(
                '选课指南由其建立者独立运营，与本程序、本程序开发者无关。开发者不对这些内容作出任何质量承诺与责任承担。',
                style: TextStyle(
                  fontSize: 12,
                  height: 1.5,
                  color: dark ? Colors.grey.shade400 : Colors.grey.shade700,
                ),
              ),
              const SizedBox(height: 16),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('好'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _GuideLinkTile extends StatelessWidget {
  const _GuideLinkTile({
    required this.title,
    required this.borderRadius,
    required this.onTap,
  });

  final String title;
  final BorderRadius borderRadius;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final fill = AppShape.groupFill(cs);

    return Material(
      color: fill,
      borderRadius: borderRadius,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        borderRadius: borderRadius,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: cs.onSurface,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Icon(
                Icons.open_in_new_rounded,
                size: 16,
                color: cs.onSurface.withValues(alpha: .45),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
