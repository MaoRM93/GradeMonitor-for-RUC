import 'dart:ui';

import 'package:flutter/material.dart';

class SecondaryAppBar extends StatelessWidget implements PreferredSizeWidget {
  const SecondaryAppBar({super.key, this.title, this.actions});

  final String? title;
  final List<Widget>? actions;

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ClipRect(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
        child: ColoredBox(
          color: theme.scaffoldBackgroundColor.withValues(alpha: .78),
          child: AppBar(
            centerTitle: false,
            title: title == null ? null : Text(title!),
            titleSpacing: 4,
            actions: actions,
            forceMaterialTransparency: true,
            leadingWidth: 60,
            leading: Padding(
              padding: const EdgeInsetsDirectional.only(start: 12),
              child: Center(
                child: BackButton(
                  style: secondaryBackButtonStyle(
                    theme.colorScheme.surfaceContainerHighest,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

ButtonStyle secondaryBackButtonStyle(Color backgroundColor) {
  return IconButton.styleFrom(
    backgroundColor: backgroundColor,
    shape: const CircleBorder(),
    fixedSize: const Size.square(36),
    minimumSize: const Size.square(36),
    padding: EdgeInsets.zero,
    iconSize: 20,
    visualDensity: VisualDensity.standard,
    tapTargetSize: MaterialTapTargetSize.padded,
  );
}
