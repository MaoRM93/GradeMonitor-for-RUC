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
    final trackColor = cs.surfaceContainer;

    if (expand && !scrollable && sections.isNotEmpty) {
      final rawIndex = sections.indexWhere((s) => s.value == selected);
      final selectedIndex = rawIndex < 0 ? 0 : rawIndex;
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(
          color: trackColor,
          borderRadius: BorderRadius.circular(999),
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final segmentWidth = constraints.maxWidth / sections.length;
            return Stack(
              children: [
                AnimatedPositioned(
                  duration: const Duration(milliseconds: 260),
                  curve: Curves.easeOutCubic,
                  left: selectedIndex * segmentWidth,
                  top: 0,
                  bottom: 0,
                  width: segmentWidth,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: cs.secondaryContainer,
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),
                Row(
                  mainAxisSize: MainAxisSize.max,
                  children: [
                    for (final section in sections)
                      Expanded(
                        child: _segment(
                          context,
                          section.value,
                          section.label,
                          section.icon,
                          expanded: true,
                          useSlidingPill: true,
                        ),
                      ),
                  ],
                ),
              ],
            );
          },
        ),
      );
    }

    final row = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final section in sections)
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
    bool useSlidingPill = false,
  }) {
    final cs = Theme.of(context).colorScheme;
    final active = tab == selected;
    final horizontal = expanded ? 6.0 : (dense ? 6.0 : 18.0);
    final gap = dense ? 3.0 : (expanded ? 5.0 : 6.0);
    final fontSize = dense ? 13.0 : 14.0;
    final fgColor = active ? cs.primary : cs.onSurface.withValues(alpha: .7);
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
        AnimatedDefaultTextStyle(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          style: TextStyle(
            fontFamily: AppTheme.sansFontFamily,
            fontSize: fontSize,
            fontWeight: active ? FontWeight.w500 : FontWeight.w400,
            color: fgColor,
          ),
          child: Text(label, maxLines: 1, softWrap: false),
        ),
      ],
    );
    final ink = InkWell(
      onTap: active ? null : () => onSelected(tab),
      borderRadius: BorderRadius.circular(999),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: horizontal, vertical: 9),
        child: expanded
            ? Center(
                child: FittedBox(fit: BoxFit.scaleDown, child: labelRow),
              )
            : labelRow,
      ),
    );
    if (useSlidingPill) {
      return Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(999),
        child: ink,
      );
    }
    return AnimatedContainer(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      decoration: BoxDecoration(
        color: active ? cs.secondaryContainer : Colors.transparent,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(999),
        child: ink,
      ),
    );
  }
}
