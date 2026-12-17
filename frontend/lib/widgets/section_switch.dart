import 'package:flutter/material.dart';

import '../core/theme/app_theme.dart';

class SectionSwitch<T> extends StatelessWidget {
  const SectionSwitch({
    super.key,
    required this.sections,
    required this.selected,
    required this.onSelected,
    this.expand = false,
  });

  final List<({T value, String label, IconData icon})> sections;
  final T selected;
  final bool expand;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: AppShape.insetFill(cs),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final section in sections)
            if (expand)
              Expanded(
                child: _segment(
                  context,
                  section.value,
                  section.label,
                  section.icon,
                ),
              )
            else
              _segment(context, section.value, section.label, section.icon),
        ],
      ),
    );
  }

  Widget _segment(BuildContext context, T tab, String label, IconData icon) {
    final cs = Theme.of(context).colorScheme;
    final active = tab == selected;
    return Material(
      color: active ? cs.primary.withValues(alpha: .12) : Colors.transparent,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        onTap: active ? null : () => onSelected(tab),
        borderRadius: BorderRadius.circular(999),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: expand ? 4 : 18,
            vertical: 9,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 16,
                color: active ? cs.primary : cs.onSurface.withValues(alpha: .6),
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: AppTheme.sansFontFamily,
                    fontSize: 14,
                    fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                    color: active
                        ? cs.primary
                        : cs.onSurface.withValues(alpha: .7),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
