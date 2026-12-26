import 'package:flutter/material.dart';

class IosPreviewNotice extends StatelessWidget {
  const IosPreviewNotice({super.key, required this.onAcknowledged});

  final VoidCallback onAcknowledged;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: AlertDialog(
            scrollable: true,
            title: const Text('iOS 版仅供体验'),
            content: const Text(
              '请勿将 iOS 版作为主力版本。\n\n'
              '目前我们没有用于正式分发的 Apple 开发者证书。安装签名失效后，应用可能无法打开，需要重新签名或安装。\n\n'
              'iOS 的后台运行限制也可能导致成绩和考试通知延迟或遗漏。请使用其他平台版本作为主力，重要信息请及时到教务系统核对。',
            ),
            actions: [
              FilledButton(
                onPressed: onAcknowledged,
                child: const Text('我已了解，继续体验'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
