import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/theme/app_theme.dart';
import '../actions/oobe_test_actions.dart';
import '../models/oobe_models.dart';

/// 声明式交互模板：白名单控件只读写测试会话内存状态。
/// 支持开关、单选、多选、分段、主题色、时间、分钟输入、权限预览。
class InteractiveTemplate extends StatefulWidget {
  const InteractiveTemplate({
    super.key,
    required this.config,
    required this.adapter,
    required this.themeState,
  });

  final OobeFeature config;
  final OobeMockBusinessAdapter adapter;
  final OobePreviewThemeState themeState;

  @override
  State<InteractiveTemplate> createState() => _InteractiveTemplateState();
}

class _InteractiveTemplateState extends State<InteractiveTemplate> {
  final Map<String, TextEditingController> _minuteControllers = {};
  final Map<String, FocusNode> _minuteFocus = {};

  @override
  void dispose() {
    for (final c in _minuteControllers.values) {
      c.dispose();
    }
    for (final f in _minuteFocus.values) {
      f.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final config = widget.config;
    final controls = config.controls;
    final hasAppearanceControls = controls.any((c) => c.type == 'color');
    final showInlineAppearance =
        config.preview.type == OobePreviewType.appearance ||
        hasAppearanceControls;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (config.heading.isNotEmpty)
          Text(
            config.heading,
            style: TextStyle(
              fontSize: 26,
              fontWeight: FontWeight.w500,
              height: 1.26,
              color: scheme.onSurface,
            ),
          ),
        if (config.subheading.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            config.subheading,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w500,
              height: 1.45,
              color: scheme.onSurface.withValues(alpha: .82),
            ),
          ),
        ],
        if (config.body.isNotEmpty) ...[
          if (config.heading.isNotEmpty || config.subheading.isNotEmpty)
            const SizedBox(height: 8),
          Text(
            config.body,
            style: TextStyle(
              fontSize: 14.5,
              height: 1.65,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
        if (showInlineAppearance) ...[
          const SizedBox(height: 18),
          _AppearanceChooser(state: this, scheme: scheme),
        ],
        if (controls.isNotEmpty) ...[
          const SizedBox(height: 18),
          for (var i = 0; i < controls.length; i++) ...[
            _buildControl(context, controls[i]),
            if (i != controls.length - 1) const SizedBox(height: 8),
          ],
        ],
      ],
    );
  }

  Widget _buildControl(BuildContext context, OobeControlSpec c) {
    final adapter = widget.adapter;
    final scheme = Theme.of(context).colorScheme;
    switch (c.type) {
      case 'switch':
        final value = adapter.switchValue(c);
        return _ControlCard(
          child: Row(
            children: [
              Expanded(
                child: Text(
                  c.label,
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w500,
                    color: scheme.onSurface,
                  ),
                ),
              ),
              Switch.adaptive(
                value: value,
                activeTrackColor: scheme.primary,
                activeThumbColor: scheme.onPrimary,
                onChanged: (v) => adapter.setSwitch(c, v),
              ),
            ],
          ),
        );
      case 'segmented':
        return _ControlCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                c.label,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w500,
                  color: scheme.onSurface,
                ),
              ),
              if (c.options.isNotEmpty) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final option in c.options)
                      Semantics(
                        selected: adapter.stringValue(c) == option.value,
                        button: true,
                        child: InkWell(
                          borderRadius: BorderRadius.circular(14),
                          onTap: () => adapter.setString(c, option.value),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 180),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 9,
                            ),
                            decoration: BoxDecoration(
                              color: adapter.stringValue(c) == option.value
                                  ? scheme.primary
                                  : scheme.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: Text(
                              option.label,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w500,
                                color: adapter.stringValue(c) == option.value
                                    ? scheme.onPrimary
                                    : scheme.onSurface,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ],
          ),
        );
      case 'radio':
        return _ControlCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                c.label,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w500,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(height: 6),
              for (final option in c.options)
                InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () => adapter.setString(c, option.value),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 7),
                    child: Row(
                      children: [
                        Icon(
                          adapter.stringValue(c) == option.value
                              ? Icons.radio_button_checked_rounded
                              : Icons.radio_button_unchecked_rounded,
                          size: 20,
                          color: adapter.stringValue(c) == option.value
                              ? scheme.primary
                              : scheme.onSurface.withValues(alpha: .4),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            option.label,
                            style: TextStyle(
                              fontSize: 14,
                              color: scheme.onSurface,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        );
      case 'multi':
        return _ControlCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                c.label,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w500,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(height: 6),
              for (final option in c.options)
                InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () => adapter.toggleMulti(c, option.value),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 7),
                    child: Row(
                      children: [
                        Checkbox(
                          value: adapter.multiValue(c).contains(option.value),
                          onChanged: (_) =>
                              adapter.toggleMulti(c, option.value),
                        ),
                        Expanded(
                          child: Text(
                            option.label,
                            style: TextStyle(
                              fontSize: 14,
                              color: scheme.onSurface,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        );
      case 'minutes_input':
        return _MinutesControl(
          spec: c,
          adapter: adapter,
          controllers: _minuteControllers,
          focusNodes: _minuteFocus,
          onChanged: () {
            if (mounted) setState(() {});
          },
        );
      case 'permission':
        final status = adapter.permissionStatus(c);
        return _ControlCard(
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      c.label,
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w500,
                        color: scheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _permissionLabel(status),
                      style: TextStyle(
                        fontSize: 12,
                        color: status == 'granted'
                            ? scheme.primary
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              if (status == 'granted')
                Icon(
                  Icons.check_circle_rounded,
                  size: 22,
                  color: scheme.primary,
                )
              else
                TextButton(
                  onPressed: () => adapter.mockGrant(c),
                  child: Text(c.grantLabel ?? '允许'),
                ),
            ],
          ),
        );
      case 'color':
        return const SizedBox.shrink();
      case 'business_control':
        return SwitchListTile(
          title: Text(c.label),
          value: adapter.stringValue(c) == 'true',
          onChanged: (value) => adapter.setSwitch(c, value),
        );
      case 'time':
        final parts = adapter.stringValue(c).split(':');
        final time = TimeOfDay(
          hour: (int.tryParse(parts.first) ?? 8).clamp(0, 23),
          minute: (int.tryParse(parts.last) ?? 0).clamp(0, 59),
        );
        return ListTile(
          title: Text(c.label),
          trailing: Text(
            MaterialLocalizations.of(
              context,
            ).formatTimeOfDay(time, alwaysUse24HourFormat: true),
          ),
          onTap: () async {
            final picked = await showTimePicker(
              context: context,
              initialTime: time,
            );
            if (context.mounted && picked != null)
              adapter.setString(
                c,
                '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}',
              );
          },
        );
      default:
        return const SizedBox.shrink();
    }
  }

  String _permissionLabel(String status) => switch (status) {
    'granted' => '已模拟允许',
    'denied' => '已模拟拒绝',
    _ => '尚未模拟授权',
  };
}

class _ControlCard extends StatelessWidget {
  const _ControlCard({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: child,
      ),
    );
  }
}

/// 分钟数输入：预设快捷项 + 自定义输入，范围 0 至 1440。
class _MinutesControl extends StatelessWidget {
  const _MinutesControl({
    required this.spec,
    required this.adapter,
    required this.controllers,
    required this.focusNodes,
    required this.onChanged,
  });
  final OobeControlSpec spec;
  final OobeMockBusinessAdapter adapter;
  final Map<String, TextEditingController> controllers;
  final Map<String, FocusNode> focusNodes;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final value = adapter.minutesValue(spec);
    final controller = controllers.putIfAbsent(
      spec.key,
      () => TextEditingController(text: '$value'),
    );
    final focus = focusNodes.putIfAbsent(spec.key, () => FocusNode());
    // 外部预设变化时同步输入框；输入中不覆盖焦点内容。
    if (!focus.hasFocus && controller.text != '$value') {
      controller.text = '$value';
    }
    final input = int.tryParse(controller.text);
    final invalid =
        input == null || input < (spec.min ?? 0) || input > (spec.max ?? 1440);
    final preset = spec.presets.where((p) => p.value == '$value').toList();
    final isPresetValue = preset.isNotEmpty;
    return _ControlCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  spec.label,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w500,
                    color: scheme.onSurface,
                  ),
                ),
              ),
              Text(
                _formatMinutes(value),
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: scheme.primary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final option in spec.presets)
                ChoiceChip(
                  label: Text(
                    option.label,
                    style: const TextStyle(fontSize: 12),
                  ),
                  selected: value.toString() == option.value,
                  onSelected: (_) {
                    final parsed = int.tryParse(option.value);
                    if (parsed == null || !adapter.setMinutes(spec, parsed))
                      return;
                    controller.text = '$parsed';
                    onChanged();
                  },
                ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              SizedBox(
                width: 110,
                child: TextField(
                  controller: controller,
                  focusNode: focus,
                  keyboardType: TextInputType.number,
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(4),
                  ],
                  decoration: InputDecoration(
                    isDense: true,
                    labelText: '自定义分钟',
                    helperText: '${spec.min} 至 ${spec.max}',
                    errorText: invalid ? '请输入有效分钟数' : null,
                    suffixText: '分钟',
                    border: const OutlineInputBorder(),
                  ),
                  onChanged: (raw) {
                    final parsed = int.tryParse(raw);
                    if (parsed != null) adapter.setMinutes(spec, parsed);
                    onChanged();
                  },
                ),
              ),
              const SizedBox(width: 10),
              if (!isPresetValue)
                Text(
                  '自定义',
                  style: TextStyle(
                    fontSize: 12,
                    color: scheme.primary,
                    fontWeight: FontWeight.w500,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  static String _formatMinutes(int minutes) {
    if (minutes == 0) return '开始时';
    if (minutes < 60) return '提前 $minutes 分钟';
    final h = minutes ~/ 60;
    final m = minutes % 60;
    return m == 0 ? '提前 $h 小时' : '提前 $h 小时 $m 分钟';
  }
}

/// 测试会话内的主题色与深浅模式选择。只改预览局部，不写真实偏好。
class _AppearanceChooser extends StatelessWidget {
  const _AppearanceChooser({required this.state, required this.scheme});
  final _InteractiveTemplateState state;
  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) {
    final themeState = state.widget.themeState;
    final mode = themeState.mode ?? ThemeMode.system;
    final presets = AppTheme.availablePresets.take(6).toList();
    Widget modeChip(String label, ThemeMode value) {
      final selected = mode == value;
      return Semantics(
        selected: selected,
        button: true,
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => themeState.selectMode(value),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
            decoration: BoxDecoration(
              color: selected ? scheme.primary : scheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: selected ? scheme.onPrimary : scheme.onSurface,
              ),
            ),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final p in presets)
              _presetDot(
                p,
                themeState.preset == p,
                () => themeState.selectPreset(p),
              ),
          ],
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            modeChip('浅色', ThemeMode.light),
            modeChip('深色', ThemeMode.dark),
            modeChip('跟随系统', ThemeMode.system),
          ],
        ),
      ],
    );
  }

  Widget _presetDot(ThemePreset preset, bool selected, VoidCallback onTap) {
    final color = AppTheme.previewColor(preset).withValues(alpha: 1);
    return Semantics(
      label: '主题色 ${preset.label}',
      selected: selected,
      button: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(3),
          child: Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
              border: selected
                  ? Border.all(color: scheme.onSurface, width: 2.5)
                  : null,
            ),
            child: selected
                ? Icon(Icons.check_rounded, size: 16, color: scheme.onPrimary)
                : null,
          ),
        ),
      ),
    );
  }
}
