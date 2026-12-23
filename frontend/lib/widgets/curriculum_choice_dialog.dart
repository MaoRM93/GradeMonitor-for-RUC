import 'package:flutter/material.dart';

enum CurriculumChoice { general, top }

Future<CurriculumChoice?> showCurriculumChoice(BuildContext context) =>
    showDialog<CurriculumChoice>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('请选择您要查看的方案'),
        contentPadding: const EdgeInsets.fromLTRB(8, 12, 8, 0),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: const Text('大类培养方案'),
              onTap: () => Navigator.pop(context, CurriculumChoice.general),
            ),
            ListTile(
              title: const Text('拔尖创新人才培养方案（双学位）'),
              onTap: () => Navigator.pop(context, CurriculumChoice.top),
            ),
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
