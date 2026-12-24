import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pica_comic/utils/show_blurred_dialog.dart';

import 'suwayomi_input_config.dart';
import 'xbox_gamepad_service.dart';

class SuwayomiInputSettingsPage extends StatefulWidget {
  const SuwayomiInputSettingsPage({super.key, this.embedded = false});

  final bool embedded;

  @override
  State<SuwayomiInputSettingsPage> createState() =>
      _SuwayomiInputSettingsPageState();
}

class _SuwayomiInputSettingsPageState extends State<SuwayomiInputSettingsPage> {
  final _config = InputControlConfig.instance;
  final _gamepad = XboxGamepadService.instance;

  @override
  void initState() {
    super.initState();
    _config.addListener(_onChanged);
    _gamepad.connected.addListener(_onChanged);
    _gamepad.connectedCount.addListener(_onChanged);
    if (Platform.isWindows) {
      _gamepad.start();
    }
  }

  @override
  void dispose() {
    _config.removeListener(_onChanged);
    _gamepad.connected.removeListener(_onChanged);
    _gamepad.connectedCount.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  void _showNotice(String message) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final scaffold = Scaffold.maybeOf(context);
    if (messenger != null &&
        scaffold != null &&
        ScaffoldMessenger.maybeOf(scaffold.context) == messenger) {
      messenger.showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _openKeyCaptureDialog(InputAction action) async {
    final result = await showBlurredDialog<_KeyCaptureResult>(
      context: context,
      builder: (context) => _KeyCaptureDialog(action: action),
    );
    if (result == null || !mounted) return;
    if (result.clear) {
      _config.setPrimaryKey(action, null);
      _showNotice('已清除「${action.label}」的键盘快捷键');
      return;
    }
    final binding = result.binding;
    if (binding == null) return;
    final conflict = _config.findKeyConflict(action, binding);
    if (conflict != null) {
      final remaining = (_config.keyBindings[conflict] ?? const <KeyBinding>[])
          .where((b) => b != binding)
          .toList();
      _config.setKeyBindings(conflict, remaining);
    }
    _config.setPrimaryKey(action, binding);
    _showNotice('已绑定「${action.label}」为 ${binding.displayLabel}');
  }

  Future<void> _openGamepadBindDialog(InputAction action) async {
    final result = await showBlurredDialog<_GamepadBindResult>(
      context: context,
      builder: (context) => _GamepadBindDialog(action: action),
    );
    if (result == null || !mounted) return;
    if (result.clear) {
      _config.setGamepadButton(action, null);
      _showNotice('已清除「${action.label}」的手柄按键');
      return;
    }
    final button = result.button;
    if (button == null) return;
    final conflict = _config.findGamepadConflict(action, button);
    if (conflict != null) {
      _config.setGamepadButton(conflict, null);
    }
    _config.setGamepadButton(action, button);
    _showNotice('已绑定「${action.label}」为 ${button.displayLabel}');
  }

  Future<void> _confirmResetDefaults() async {
    final confirmed = await showBlurredDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('恢复默认设置'),
        content: const Text('将所有键盘快捷键、Xbox 手柄映射和摇杆参数恢复为默认配置，确定继续吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('恢复默认'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      _config.resetDefaults();
      _showNotice('已恢复默认键位与手柄设置');
    }
  }

  Widget _buildStatusBadge(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final supported = Platform.isWindows;
    final connected = supported && _gamepad.connected.value;
    final count = _gamepad.connectedCount.value;

    final Color dotColor;
    final String statusText;
    if (!supported) {
      dotColor = colors.outline;
      statusText = '当前平台不支持 XInput';
    } else if (!_config.gamepadEnabled) {
      dotColor = colors.outline;
      statusText = '手柄控制已关闭';
    } else if (connected) {
      dotColor = Colors.green;
      statusText = '已连接 · $count 个手柄';
    } else {
      dotColor = colors.outline;
      statusText = '未检测到手柄';
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: connected
            ? Colors.green.withValues(alpha: .10)
            : colors.surfaceContainerHighest.withValues(alpha: .42),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: connected
              ? Colors.green.withValues(alpha: .35)
              : colors.outlineVariant.withValues(alpha: .35),
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 9,
            height: 9,
            decoration: BoxDecoration(
              color: dotColor,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Xbox 手柄状态',
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          Text(
            statusText,
            style: theme.textTheme.bodySmall?.copyWith(
              color: connected ? Colors.green : colors.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSliderTile({
    required BuildContext context,
    required String title,
    required String valueLabel,
    required double value,
    required double min,
    required double max,
    required int divisions,
    required ValueChanged<double> onChanged,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(title, style: theme.textTheme.bodyMedium),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: colors.primary.withValues(alpha: .12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  valueLabel,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: colors.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          Slider(
            value: value,
            min: min,
            max: max,
            divisions: divisions,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }

  Widget _buildGroupHeader(BuildContext context, String title) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 6, left: 4),
      child: Text(
        title,
        style: theme.textTheme.labelLarge?.copyWith(
          color: theme.colorScheme.primary,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _buildKeyRow(BuildContext context, InputAction action) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final bindings = _config.keyBindings[action] ?? const <KeyBinding>[];

    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: () => _openKeyCaptureDialog(action),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
        child: Row(
          children: [
            Expanded(
              child: Text(
                action.label,
                style: theme.textTheme.bodyMedium,
              ),
            ),
            const SizedBox(width: 12),
            if (bindings.isEmpty)
              _KeycapChip(
                label: '未绑定',
                muted: true,
                colors: colors,
              )
            else
              Flexible(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  alignment: WrapAlignment.end,
                  children: [
                    for (final b in bindings)
                      _KeycapChip(
                        label: b.displayLabel,
                        muted: false,
                        colors: colors,
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildGamepadRow(BuildContext context, InputAction action) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final button = _config.gamepadBindings[action];

    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: () => _openGamepadBindDialog(action),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
        child: Row(
          children: [
            Expanded(
              child: Text(
                action.label,
                style: theme.textTheme.bodyMedium,
              ),
            ),
            const SizedBox(width: 12),
            _GamepadPill(
              label: button?.displayLabel ?? '未绑定',
              muted: button == null,
              colors: colors,
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final readerActions =
        InputAction.values.where((a) => a.isReaderAction).toList();
    final globalActions =
        InputAction.values.where((a) => !a.isReaderAction).toList();

    final sections = <Widget>[
      _InputSectionCard(
        title: '设备状态与参数',
        icon: Icons.sports_esports_rounded,
        children: [
          _buildStatusBadge(context),
          const SizedBox(height: 8),
          SwitchListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 4),
            title: const Text('启用键盘控制'),
            value: _config.keyboardEnabled,
            onChanged: (v) => _config.keyboardEnabled = v,
          ),
          SwitchListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 4),
            title: const Text('启用 Xbox 手柄'),
            value: _config.gamepadEnabled,
            onChanged: (v) => _config.gamepadEnabled = v,
          ),
          _buildSliderTile(
            context: context,
            title: '摇杆死区',
            valueLabel: '${(_config.stickDeadzone * 100).round()}%',
            value: _config.stickDeadzone,
            min: InputControlConfig.minDeadzone,
            max: InputControlConfig.maxDeadzone,
            divisions: 50,
            onChanged: (v) => _config.stickDeadzone = v,
          ),
          _buildSliderTile(
            context: context,
            title: '摇杆滚动速度',
            valueLabel: '${_config.stickScrollSpeed.toStringAsFixed(1)}x',
            value: _config.stickScrollSpeed,
            min: InputControlConfig.minScrollSpeed,
            max: InputControlConfig.maxScrollSpeed,
            divisions: 21,
            onChanged: (v) => _config.stickScrollSpeed = v,
          ),
        ],
      ),
      const SizedBox(height: 14),
      _InputSectionCard(
        title: '键盘快捷键',
        icon: Icons.keyboard_rounded,
        children: [
          _buildGroupHeader(context, '阅读器'),
          for (final action in readerActions) _buildKeyRow(context, action),
          const SizedBox(height: 6),
          _buildGroupHeader(context, '全局导航'),
          for (final action in globalActions) _buildKeyRow(context, action),
        ],
      ),
      const SizedBox(height: 14),
      _InputSectionCard(
        title: 'Xbox 手柄按键',
        icon: Icons.gamepad_rounded,
        children: [
          _buildGroupHeader(context, '阅读器'),
          for (final action in readerActions) _buildGamepadRow(context, action),
          const SizedBox(height: 6),
          _buildGroupHeader(context, '全局导航'),
          for (final action in globalActions) _buildGamepadRow(context, action),
        ],
      ),
      const SizedBox(height: 16),
      Align(
        alignment: Alignment.centerRight,
        child: OutlinedButton.icon(
          onPressed: _confirmResetDefaults,
          icon: const Icon(Icons.restore_rounded, size: 18),
          label: const Text('恢复默认设置'),
        ),
      ),
    ];

    if (widget.embedded) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: sections,
      );
    }

    return Scaffold(
      appBar: AppBar(title: const Text('快捷键与手柄')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
            children: sections,
          ),
        ),
      ),
    );
  }
}

class _InputSectionCard extends StatelessWidget {
  const _InputSectionCard({
    required this.title,
    required this.children,
    this.icon,
  });

  final String title;
  final IconData? icon;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isAmoled = colors.surface == Colors.black;
    final isDark = colors.brightness == Brightness.dark;
    return Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      color: isAmoled ? const Color(0xFF0B0B0E) : colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: colors.outlineVariant.withValues(alpha: isAmoled ? .62 : .42),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                if (icon != null) ...[
                  Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(
                      color:
                          colors.primary.withValues(alpha: isDark ? .18 : .10),
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: Icon(icon, size: 17, color: colors.primary),
                  ),
                  const SizedBox(width: 10),
                ],
                Expanded(
                  child: Text(
                    title,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Divider(
              height: 1,
              color: colors.outlineVariant.withValues(alpha: .35),
            ),
            const SizedBox(height: 10),
            ...children,
          ],
        ),
      ),
    );
  }
}

class _KeycapChip extends StatelessWidget {
  const _KeycapChip({
    required this.label,
    required this.muted,
    required this.colors,
  });

  final String label;
  final bool muted;
  final ColorScheme colors;

  @override
  Widget build(BuildContext context) {
    final isAmoled = colors.surface == Colors.black;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: muted
            ? colors.surfaceContainerHighest.withValues(alpha: .35)
            : (isAmoled
                ? const Color(0xFF16161C)
                : colors.surfaceContainerHighest.withValues(alpha: .78)),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: muted
              ? colors.outlineVariant.withValues(alpha: .30)
              : colors.outlineVariant.withValues(alpha: .72),
        ),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelMedium?.copyWith(
              color: muted ? colors.onSurfaceVariant : colors.onSurface,
              fontWeight: muted ? FontWeight.w400 : FontWeight.w600,
            ),
      ),
    );
  }
}

class _GamepadPill extends StatelessWidget {
  const _GamepadPill({
    required this.label,
    required this.muted,
    required this.colors,
  });

  final String label;
  final bool muted;
  final ColorScheme colors;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 4),
      decoration: BoxDecoration(
        color: muted
            ? colors.surfaceContainerHighest.withValues(alpha: .35)
            : colors.primary.withValues(alpha: .14),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: muted
              ? colors.outlineVariant.withValues(alpha: .30)
              : colors.primary.withValues(alpha: .38),
        ),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelMedium?.copyWith(
              color: muted ? colors.onSurfaceVariant : colors.primary,
              fontWeight: muted ? FontWeight.w400 : FontWeight.w600,
            ),
      ),
    );
  }
}

class _KeyCaptureResult {
  const _KeyCaptureResult({this.binding, this.clear = false});

  final KeyBinding? binding;
  final bool clear;
}

class _KeyCaptureDialog extends StatefulWidget {
  const _KeyCaptureDialog({required this.action});

  final InputAction action;

  @override
  State<_KeyCaptureDialog> createState() => _KeyCaptureDialogState();
}

class _KeyCaptureDialogState extends State<_KeyCaptureDialog> {
  final FocusNode _focusNode = FocusNode();
  KeyBinding? _captured;

  @override
  void initState() {
    super.initState();
    final existing = InputControlConfig.instance.keyBindings[widget.action];
    if (existing != null && existing.isNotEmpty) {
      _captured = existing.first;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.handled;
    final key = event.logicalKey;
    final hw = HardwareKeyboard.instance;

    if (key == LogicalKeyboardKey.escape &&
        !hw.isControlPressed &&
        !hw.isAltPressed &&
        !hw.isShiftPressed) {
      Navigator.pop(context);
      return KeyEventResult.handled;
    }

    if (KeyBinding.isModifierKey(key)) {
      return KeyEventResult.handled;
    }

    setState(() {
      _captured = KeyBinding.fromLogicalKey(
        key,
        ctrl: hw.isControlPressed,
        alt: hw.isAltPressed,
        shift: hw.isShiftPressed,
      );
    });
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final captured = _captured;
    final conflict = captured == null
        ? null
        : InputControlConfig.instance.findKeyConflict(widget.action, captured);

    return Focus(
      autofocus: true,
      focusNode: _focusNode,
      onKeyEvent: _handleKeyEvent,
      child: AlertDialog(
        title: Text('设置「${widget.action.label}」快捷键'),
        content: SizedBox(
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '请按下目标按键或组合键，按 Esc 取消',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.symmetric(vertical: 20),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: colors.surfaceContainerHighest.withValues(alpha: .42),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: colors.primary.withValues(alpha: .45),
                  ),
                ),
                child: Text(
                  captured?.displayLabel ?? '等待按键输入...',
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: captured == null
                        ? colors.onSurfaceVariant
                        : colors.primary,
                  ),
                ),
              ),
              if (conflict != null) ...[
                const SizedBox(height: 12),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  decoration: BoxDecoration(
                    color: colors.errorContainer.withValues(alpha: .55),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.warning_amber_rounded,
                        size: 18,
                        color: colors.error,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '与「${conflict.label}」冲突，保存后将替换原有绑定',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onErrorContainer,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () =>
                Navigator.pop(context, const _KeyCaptureResult(clear: true)),
            child: const Text('清除'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: captured == null
                ? null
                : () => Navigator.pop(
                      context,
                      _KeyCaptureResult(binding: captured),
                    ),
            child: const Text('保存'),
          ),
        ],
      ),
    );
  }
}

class _GamepadBindResult {
  const _GamepadBindResult({this.button, this.clear = false});

  final GamepadButton? button;
  final bool clear;
}

class _GamepadBindDialog extends StatefulWidget {
  const _GamepadBindDialog({required this.action});

  final InputAction action;

  @override
  State<_GamepadBindDialog> createState() => _GamepadBindDialogState();
}

class _GamepadBindDialogState extends State<_GamepadBindDialog> {
  GamepadButton? _selected;

  @override
  void initState() {
    super.initState();
    _selected = InputControlConfig.instance.gamepadBindings[widget.action];
    XboxGamepadService.instance.captureCallback = _onGamepadCaptured;
  }

  @override
  void dispose() {
    if (XboxGamepadService.instance.captureCallback == _onGamepadCaptured) {
      XboxGamepadService.instance.captureCallback = null;
    }
    super.dispose();
  }

  void _onGamepadCaptured(GamepadButton button) {
    if (!mounted) return;
    setState(() => _selected = button);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final selected = _selected;
    final conflict = selected == null
        ? null
        : InputControlConfig.instance
            .findGamepadConflict(widget.action, selected);

    return AlertDialog(
      title: Text('设置「${widget.action.label}」手柄按键'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: colors.primary.withValues(alpha: .10),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: colors.primary.withValues(alpha: .32),
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.sports_esports_rounded,
                      size: 18,
                      color: colors.primary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        selected == null
                            ? '直接按下 Xbox 手柄按键，或在下方选择'
                            : '当前已选：${selected.displayLabel}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (conflict != null) ...[
                const SizedBox(height: 10),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  decoration: BoxDecoration(
                    color: colors.errorContainer.withValues(alpha: .55),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.warning_amber_rounded,
                        size: 18,
                        color: colors.error,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '与「${conflict.label}」冲突，保存后将替换原有绑定',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onErrorContainer,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final btn in GamepadButton.values)
                    ChoiceChip(
                      label: Text(btn.displayLabel),
                      selected: selected == btn,
                      onSelected: (_) => setState(() => _selected = btn),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () =>
              Navigator.pop(context, const _GamepadBindResult(clear: true)),
          child: const Text('清除'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: selected == null
              ? null
              : () => Navigator.pop(
                    context,
                    _GamepadBindResult(button: selected),
                  ),
          child: const Text('保存'),
        ),
      ],
    );
  }
}
