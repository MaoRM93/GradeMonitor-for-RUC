import 'package:flutter/material.dart';

import '../core/theme/app_theme.dart';

class SectionSwitch<T> extends StatelessWidget {
  const SectionSwitch({
    super.key,
    required this.sections,
    required this.selected,
    required this.onSelected,
    this.expand = true,
    this.scrollable = false,
  });

  final List<({T value, String label, IconData icon})> sections;
  final T selected;
  final bool expand;

  /// 分段过窄时横向滚动，不把入口文字截成省略号。
  final bool scrollable;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final dark = cs.brightness == Brightness.dark;
    final trackColor = Color.alphaBlend(
      (dark ? Colors.white : cs.primary).withValues(alpha: dark ? .07 : .055),
      cs.surface,
    );
    final row = Row(
      mainAxisSize: expand && !scrollable ? MainAxisSize.max : MainAxisSize.min,
      children: [
        for (final section in sections)
          if (expand && !scrollable)
            Expanded(
              child: _segment(
                context,
                section.value,
                section.label,
                section.icon,
                expanded: true,
              ),
            )
          else
            _segment(
              context,
              section.value,
              section.label,
              section.icon,
              dense: scrollable,
            ),
      ],
    );
    final bar = Container(
      width: expand && !scrollable ? double.infinity : null,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: trackColor,
        borderRadius: BorderRadius.circular(999),
      ),
      child: row,
    );
    if (!scrollable) return bar;
    return SingleChildScrollView(scrollDirection: Axis.horizontal, child: bar);
  }

  Widget _segment(
    BuildContext context,
    T tab,
    String label,
    IconData icon, {
    bool expanded = false,
    bool dense = false,
  }) {
    final cs = Theme.of(context).colorScheme;
    final active = tab == selected;
    final horizontal = expanded ? 6.0 : (dense ? 6.0 : 18.0);
    final gap = dense ? 3.0 : (expanded ? 5.0 : 6.0);
    final fontSize = dense ? 13.0 : 14.0;
    final labelRow = Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(
          icon,
          size: dense ? 14 : 16,
          color: active ? cs.primary : cs.onSurface.withValues(alpha: .6),
        ),
        SizedBox(width: gap),
        Text(
          label,
          maxLines: 1,
          softWrap: false,
          style: TextStyle(
            fontFamily: AppTheme.sansFontFamily,
            fontSize: fontSize,
            fontWeight: active ? FontWeight.w600 : FontWeight.w500,
            color: active
                ? cs.primary
                : cs.onSurface.withValues(alpha: .7),
          ),
        ),
      ],
    );
    return Material(
      color: active ? cs.primary.withValues(alpha: .12) : Colors.transparent,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        onTap: active ? null : () => onSelected(tab),
        borderRadius: BorderRadius.circular(999),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: horizontal, vertical: 9),
          child: expanded
              ? Center(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: labelRow,
                  ),
                )
              : labelRow,
        ),
      ),
    );
  }
}
