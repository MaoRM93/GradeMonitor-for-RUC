import 'package:flutter/material.dart';

const careerWarning = '由于目标平台维护不善，有可能连带影响其他本程序功能的使用，当前极不稳定，不推荐选择。';

class CareerChoice extends StatelessWidget {
  const CareerChoice({super.key, required this.value, required this.onChanged});
  final bool value;
  final ValueChanged<bool> onChanged;
  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text('您是否希望使用职业规划讲座功能', style: Theme.of(context).textTheme.headlineSmall),
      const SizedBox(height: 20),
      RadioGroup<bool>(
        groupValue: value,
        onChanged: (v) => onChanged(v ?? false),
        child: Column(
          children: [
            for (final yes in [false, true])
              Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: Material(
                  color: value == yes
                      ? Theme.of(context).colorScheme.secondaryContainer
                      : Theme.of(context).colorScheme.surface,
                  borderRadius: BorderRadius.circular(8),
                  clipBehavior: Clip.antiAlias,
                  child: RadioListTile<bool>(
                    value: yes,
                    title: Text(yes ? '是' : '否'),
                    subtitle: yes ? const Text(careerWarning) : null,
                  ),
                ),
              ),
          ],
        ),
      ),
    ],
  );
}

Future<void> showCareerRollback(BuildContext context, String reason) =>
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        content: Text('认证失败，原因是：$reason，已为您回退到功能关闭状态，敬请关注后续修复。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('确定'),
          ),
        ],
      ),
    );
