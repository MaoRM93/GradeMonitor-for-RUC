import 'package:flutter/material.dart';

import '../core/theme/app_theme.dart';

enum CurriculumChoice { general, top }

Future<CurriculumChoice?> showCurriculumChoice(BuildContext context) =>
    showDialog<CurriculumChoice>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('请选择您要查看的方案'),
        scrollable: true,
        contentPadding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _choiceTile(context, CurriculumChoice.general, '大类培养方案'),
            const SizedBox(height: AppShape.gapInner),
            _choiceTile(context, CurriculumChoice.top, '拔尖创新人才培养方案（双学位）'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('好'),
          ),
        ],
      ),
    );

Widget _choiceTile(
  BuildContext context,
  CurriculumChoice choice,
  String title,
) {
  final scheme = Theme.of(context).colorScheme;
  final radius = AppShape.segmented(
    first: choice == CurriculumChoice.general,
    last: choice == CurriculumChoice.top,
  );
  return Material(
    color: scheme.brightness == Brightness.light
        ? Colors.white
        : AppShape.groupFill(scheme),
    borderRadius: radius,
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      borderRadius: radius,
      onTap: () => Navigator.pop(context, choice),
      child: Container(
        alignment: Alignment.centerLeft,
        constraints: const BoxConstraints(minHeight: 48),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
        child: Text(
          title,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w500,
            color: scheme.onSurface,
          ),
        ),
      ),
    ),
  );
}
