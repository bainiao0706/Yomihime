import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/main.dart';
import 'package:pica_comic/pages/main_page.dart';
import 'package:pica_comic/suwayomi/suwayomi_service.dart';
import 'package:pica_comic/utils/android_first_use_manager.dart';

class WelcomePage extends StatefulWidget {
  const WelcomePage({super.key});

  @override
  State<WelcomePage> createState() => _WelcomePageState();
}

class _WelcomePageState extends State<WelcomePage> {
  static const List<String> _stepLabels = [
    '欢迎',
    '外观',
    '连接',
    '阅读',
    '开始',
  ];

  static const List<(String name, int value)> _accentLabels = [
    ('动态', 0),
    ('绯红', 1),
    ('樱粉', 2),
    ('紫罗兰', 3),
    ('靛蓝', 4),
    ('晴空蓝', 5),
    ('青碧', 6),
    ('青绿', 7),
    ('翠绿', 8),
    ('青柠', 9),
    ('柠檬黄', 10),
    ('琥珀', 11),
    ('暖橙', 12),
  ];

  final _service = SuwayomiService.instance;

  int _step = 0;
  bool _forward = true;

  // Step 3: backend / storage state
  bool _startingServer = false;
  bool _testingConnection = false;
  bool _updatingFolder = false;
  String? _connectionMessage;
  bool _connectionMessageIsError = false;

  // Step 5: backup restore state
  bool _restoringBackup = false;
  String? _backupMessage;
  bool _backupMessageIsError = false;

  @override
  void initState() {
    super.initState();
    _service.addListener(_onServiceChanged);
  }

  @override
  void dispose() {
    _service.removeListener(_onServiceChanged);
    super.dispose();
  }

  void _onServiceChanged() {
    if (mounted) setState(() {});
  }

  String _readSetting(int index, String fallback) {
    if (appdata.settings.length <= index) return fallback;
    return appdata.settings[index];
  }

  void _writeSetting(int index, String value) {
    while (appdata.settings.length <= index) {
      appdata.settings.add("0");
    }
    appdata.settings[index] = value;
  }

  bool get _isPureBlack => _readSetting(84, "0") == "1";

  bool get _isFluent => _readSetting(91, "0") == "1";

  int get _accentIndex {
    final parsed = int.tryParse(_readSetting(27, "0")) ?? 0;
    if (parsed < 0 || parsed > colors.length) return 0;
    return parsed;
  }

  String get _readingMode => _readSetting(9, "1");

  void _goToStep(int target) {
    final clamped = target.clamp(0, _stepLabels.length - 1);
    if (clamped == _step) return;
    setState(() {
      _forward = clamped > _step;
      _step = clamped;
    });
  }

  void _next() => _goToStep(_step + 1);

  void _back() => _goToStep(_step - 1);

  void _finish() {
    while (appdata.firstUse.length <= 3) {
      appdata.firstUse.add("0");
    }
    appdata.firstUse[3] = "1";
    appdata.writeData();
    if (App.isAndroid) {
      AndroidFirstUseManager.instance.setFirstUse3("1");
    }
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    } else {
      App.offAll(() => const MainPage());
    }
  }

  void _showSnack(String message, {bool isError = false}) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    final scheme = Theme.of(context).colorScheme;
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
        backgroundColor: isError ? scheme.error : null,
      ),
    );
  }

  void _updateThemeMode(int mode) {
    appdata.appSettings.darkMode = mode;
    appdata.updateSettings();
    MyApp.updater?.call();
    setState(() {});
  }

  void _updatePureBlack(bool enabled) {
    _writeSetting(84, enabled ? "1" : "0");
    appdata.updateSettings();
    MyApp.updater?.call();
    setState(() {});
  }

  void _updateAccent(int index) {
    _writeSetting(27, index.toString());
    appdata.updateSettings();
    MyApp.updater?.call();
    setState(() {});
  }

  void _updateUiStyle({required bool fluent}) {
    _writeSetting(91, fluent ? "1" : "0");
    _writeSetting(103, "0");
    appdata.updateSettings();
    MyApp.updater?.call();
    setState(() {});
  }

  void _updateReadingMode(String value) {
    _writeSetting(9, value);
    appdata.updateSettings();
    setState(() {});
  }

  Future<void> _startLocalBackend() async {
    if (_startingServer) return;
    setState(() {
      _startingServer = true;
      _connectionMessage = '正在启动本地 Suwayomi-Server…';
      _connectionMessageIsError = false;
    });
    try {
      await _service.startManagedServer(_service.jarPath);
      if (!mounted) return;
      if (_service.status.connected) {
        setState(() {
          _connectionMessage = '已连接 Suwayomi ${_service.status.version}';
          _connectionMessageIsError = false;
        });
      } else {
        setState(() {
          _connectionMessage = _service.managedNotice ?? '本地后端未就绪，请稍后重试';
          _connectionMessageIsError = true;
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _connectionMessage = '启动失败：$e';
        _connectionMessageIsError = true;
      });
    } finally {
      if (mounted) setState(() => _startingServer = false);
    }
  }

  Future<void> _testConnection() async {
    if (_testingConnection) return;
    setState(() {
      _testingConnection = true;
      _connectionMessage = null;
    });
    try {
      final ok = await _service.checkConnection();
      if (!mounted) return;
      setState(() {
        if (ok) {
          _connectionMessage = '连接成功：Suwayomi ${_service.status.version}';
          _connectionMessageIsError = false;
        } else {
          _connectionMessage = _service.lastError ?? '无法连接到后端服务';
          _connectionMessageIsError = true;
        }
      });
    } finally {
      if (mounted) setState(() => _testingConnection = false);
    }
  }

  Future<void> _openDownloadsDirectory() async {
    final path = _service.effectiveDownloadsPath;
    if (path.isEmpty) {
      _showSnack('当前没有可用的下载目录路径', isError: true);
      return;
    }
    try {
      final dir = await Directory(path).create(recursive: true);
      final command = Platform.isWindows
          ? 'explorer.exe'
          : Platform.isMacOS
              ? 'open'
              : 'xdg-open';
      final result = await Process.run(command, [dir.absolute.path]);
      if (result.exitCode != 0 &&
          !(Platform.isWindows && result.exitCode == 1)) {
        throw ProcessException(
          command,
          [dir.path],
          '${result.stderr}',
          result.exitCode,
        );
      }
    } catch (e) {
      _showSnack('打开目录失败：$e', isError: true);
    }
  }

  Future<void> _pickDownloadsDirectory() async {
    if (!_service.status.connected || _updatingFolder) return;
    final client = _service.client;
    setState(() => _updatingFolder = true);
    try {
      final path =
          await FilePicker.platform.getDirectoryPath(dialogTitle: '选择后端下载目录');
      if (path == null || path.isEmpty) return;
      if (client != _service.client) {
        throw StateError('后端连接已变更，请重新选择目录');
      }
      await _service.updateDownloadSettings(downloadsPath: path);
      if (!mounted) return;
      setState(() {
        _connectionMessage = '下载目录已更新';
        _connectionMessageIsError = false;
      });
      _showSnack('已将下载目录设为：$path');
    } catch (e) {
      _showSnack('修改目录失败：$e', isError: true);
    } finally {
      if (mounted) setState(() => _updatingFolder = false);
    }
  }

  Future<void> _restoreBackup() async {
    if (_restoringBackup) return;
    if (!_service.status.connected) {
      setState(() {
        _backupMessage = '请先连接 Suwayomi 后端后再导入备份';
        _backupMessageIsError = true;
      });
      return;
    }
    try {
      final result = await FilePicker.platform.pickFiles(
        dialogTitle: '选择 .tachibk 备份文件',
        type: FileType.custom,
        allowedExtensions: const ['tachibk', 'gz'],
      );
      final path = result?.files.single.path;
      if (path == null || path.isEmpty || !mounted) return;

      setState(() {
        _restoringBackup = true;
        _backupMessage = '正在导入并恢复备份数据…';
        _backupMessageIsError = false;
      });

      final msg = await _service.client.restoreBackupFile(path);
      await Future.wait([
        _service.refreshLibrary(),
        _service.refreshHistory(),
        _service.refreshUpdates(),
        _service.refreshBrowse(),
      ]);
      if (!mounted) return;
      setState(() {
        _backupMessage = msg.isEmpty ? '备份导入完成' : msg;
        _backupMessageIsError = false;
      });
      _showSnack('备份导入完成');
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _backupMessage = '导入失败：$e';
        _backupMessageIsError = true;
      });
      _showSnack('导入失败：$e', isError: true);
    } finally {
      if (mounted) setState(() => _restoringBackup = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final pureBlack = isDark && _isPureBlack;

    final cardColor = pureBlack
        ? const Color(0xFF0A0A0D)
        : isDark
            ? scheme.surfaceContainerLow
            : Colors.white.withValues(alpha: 0.96);

    final borderColor = pureBlack
        ? scheme.outlineVariant.withValues(alpha: 0.38)
        : scheme.outlineVariant.withValues(alpha: isDark ? 0.42 : 0.55);

    return Scaffold(
      backgroundColor: pureBlack ? Colors.black : scheme.surface,
      body: Stack(
        fit: StackFit.expand,
        children: [
          _AmbientBackdrop(
            scheme: scheme,
            isDark: isDark,
            pureBlack: pureBlack,
          ),
          SafeArea(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final horizontalPad = constraints.maxWidth > 680 ? 28.0 : 12.0;
                final verticalPad = constraints.maxHeight > 640 ? 24.0 : 12.0;
                final compact = constraints.maxWidth < 680;
                final cardHeight = (constraints.maxHeight - verticalPad * 2)
                    .clamp(380.0, 600.0);

                return Center(
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: horizontalPad,
                      vertical: verticalPad,
                    ),
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: 880,
                        maxHeight: cardHeight,
                      ),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: cardColor,
                          borderRadius: BorderRadius.circular(24),
                          border: Border.all(color: borderColor, width: 1),
                          boxShadow: pureBlack
                              ? null
                              : [
                                  BoxShadow(
                                    color: scheme.primary.withValues(
                                      alpha: isDark ? 0.14 : 0.08,
                                    ),
                                    blurRadius: 48,
                                    offset: const Offset(0, 20),
                                    spreadRadius: -12,
                                  ),
                                  BoxShadow(
                                    color: Colors.black.withValues(
                                      alpha: isDark ? 0.45 : 0.06,
                                    ),
                                    blurRadius: 24,
                                    offset: const Offset(0, 8),
                                  ),
                                ],
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(24),
                          child: Column(
                            children: [
                              _buildTopBar(context, compact: compact),
                              Divider(height: 1, color: borderColor),
                              Expanded(
                                child: AnimatedSwitcher(
                                  duration: const Duration(milliseconds: 260),
                                  switchInCurve: Curves.easeOutCubic,
                                  switchOutCurve: Curves.easeInCubic,
                                  transitionBuilder: (child, animation) {
                                    final isIncoming =
                                        child.key == ValueKey<int>(_step);
                                    final offsetBegin = isIncoming
                                        ? Offset(_forward ? 0.035 : -0.035, 0)
                                        : Offset(_forward ? -0.035 : 0.035, 0);
                                    return FadeTransition(
                                      opacity: animation,
                                      child: SlideTransition(
                                        position: Tween<Offset>(
                                          begin: offsetBegin,
                                          end: Offset.zero,
                                        ).animate(animation),
                                        child: child,
                                      ),
                                    );
                                  },
                                  child: KeyedSubtree(
                                    key: ValueKey<int>(_step),
                                    child: SingleChildScrollView(
                                      padding: EdgeInsets.symmetric(
                                        horizontal: compact ? 20 : 36,
                                        vertical: compact ? 20 : 24,
                                      ),
                                      child: _buildStepContent(
                                        context,
                                        compact: compact,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              Divider(height: 1, color: borderColor),
                              _buildFooter(context, compact: compact),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTopBar(BuildContext context, {required bool compact}) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 16 : 24,
        vertical: 14,
      ),
      child: Row(
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _BrandIcon(size: 28, radius: 8, scheme: scheme),
              const SizedBox(width: 10),
              Text(
                'Yomihime',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.2,
                  color: scheme.onSurface,
                ),
              ),
            ],
          ),
          const Spacer(),
          _StepPillIndicator(
            labels: _stepLabels,
            current: _step,
            compact: compact,
            onTap: _goToStep,
          ),
          const Spacer(),
          TextButton(
            onPressed: _finish,
            style: TextButton.styleFrom(
              foregroundColor: scheme.onSurfaceVariant,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              minimumSize: const Size(0, 32),
            ),
            child: const Text('跳过', style: TextStyle(fontSize: 13)),
          ),
        ],
      ),
    );
  }

  Widget _buildFooter(BuildContext context, {required bool compact}) {
    final scheme = Theme.of(context).colorScheme;
    final isLast = _step == _stepLabels.length - 1;
    final isFirst = _step == 0;

    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 16 : 28,
        vertical: 14,
      ),
      child: Row(
        children: [
          if (!isFirst)
            TextButton.icon(
              onPressed: _back,
              icon: const Icon(Icons.arrow_back_rounded, size: 18),
              label: const Text('上一步'),
              style: TextButton.styleFrom(
                foregroundColor: scheme.onSurfaceVariant,
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              ),
            )
          else
            const SizedBox(width: 8),
          const Spacer(),
          if (compact)
            Text(
              '${_step + 1} / ${_stepLabels.length}',
              style: TextStyle(
                fontSize: 12,
                color: scheme.onSurfaceVariant,
                fontWeight: FontWeight.w500,
              ),
            ),
          if (compact) const Spacer(),
          FilledButton.icon(
            onPressed: isLast ? _finish : _next,
            iconAlignment:
                isLast ? IconAlignment.start : IconAlignment.end,
            icon: Icon(
              isLast ? Icons.check_rounded : Icons.arrow_forward_rounded,
              size: 18,
            ),
            label: Text(
              isLast ? '开始使用 Yomihime' : '下一步',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            style: FilledButton.styleFrom(
              padding: EdgeInsets.symmetric(
                horizontal: isLast ? 22 : 20,
                vertical: 12,
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStepContent(BuildContext context, {required bool compact}) {
    switch (_step) {
      case 0:
        return _buildWelcomeStep(context, compact: compact);
      case 1:
        return _buildAppearanceStep(context, compact: compact);
      case 2:
        return _buildConnectionStep(context, compact: compact);
      case 3:
        return _buildReadingStep(context, compact: compact);
      case 4:
      default:
        return _buildBackupStartStep(context, compact: compact);
    }
  }

  Widget _buildStepHeader(
    BuildContext context, {
    required String title,
    required String subtitle,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.3,
            color: scheme.onSurface,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          subtitle,
          style: TextStyle(
            fontSize: 13.5,
            color: scheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // Step 1: 欢迎使用 Yomihime
  // ---------------------------------------------------------------------------
  Widget _buildWelcomeStep(BuildContext context, {required bool compact}) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = themeIsDark(context);

    const pillars = [
      (
        Icons.dns_outlined,
        '本地托管',
        '内置 Suwayomi 服务驱动，书架与记录由你掌控',
      ),
      (
        Icons.auto_stories_outlined,
        '原生阅读',
        '日漫、条漫、双页排版与桌面快捷键开箱即用',
      ),
      (
        Icons.extension_outlined,
        '自由扩展',
        '兼容扩展源与 .tachibk 备份无缝迁移',
      ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        SizedBox(height: compact ? 8 : 20),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(28),
            gradient: RadialGradient(
              colors: [
                scheme.primary.withValues(alpha: isDark ? 0.28 : 0.16),
                scheme.primary.withValues(alpha: 0.0),
              ],
              radius: 0.9,
            ),
          ),
          child: _BrandIcon(size: 84, radius: 22, scheme: scheme),
        ),
        const SizedBox(height: 16),
        Text(
          '欢迎使用 Yomihime',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: compact ? 26 : 32,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.6,
            color: scheme.onSurface,
          ),
        ),
        const SizedBox(height: 28),
        if (compact)
          Column(
            children: [
              for (var i = 0; i < pillars.length; i++) ...[
                _PillarCard(
                  icon: pillars[i].$1,
                  title: pillars[i].$2,
                  description: pillars[i].$3,
                ),
                if (i < pillars.length - 1) const SizedBox(height: 10),
              ],
            ],
          )
        else
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < pillars.length; i++) ...[
                  Expanded(
                    child: _PillarCard(
                      icon: pillars[i].$1,
                      title: pillars[i].$2,
                      description: pillars[i].$3,
                    ),
                  ),
                  if (i < pillars.length - 1) const SizedBox(width: 14),
                ],
              ],
            ),
          ),
        const SizedBox(height: 24),
        TextButton.icon(
          onPressed: () => _goToStep(4),
          icon: const Icon(Icons.restore_rounded, size: 17),
          label: const Text('已有备份？直接导入'),
          style: TextButton.styleFrom(
            foregroundColor: scheme.primary,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // Step 2: 外观与主题
  // ---------------------------------------------------------------------------
  Widget _buildAppearanceStep(BuildContext context, {required bool compact}) {
    final scheme = Theme.of(context).colorScheme;
    final darkMode = appdata.appSettings.darkMode;
    final pureBlack = _isPureBlack;
    final accentIdx = _accentIndex;
    final isFluent = _isFluent;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildStepHeader(
          context,
          title: '外观与主题',
          subtitle: '选择符合偏好的明暗模式、强调色与界面风格',
        ),
        const SizedBox(height: 20),
        const _SectionLabel('明暗模式'),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: _SelectableOptionCard(
                selected: darkMode == 0,
                icon: Icons.brightness_auto_rounded,
                title: '跟随系统',
                onTap: () => _updateThemeMode(0),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _SelectableOptionCard(
                selected: darkMode == 1,
                icon: Icons.light_mode_rounded,
                title: '浅色',
                onTap: () => _updateThemeMode(1),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _SelectableOptionCard(
                selected: darkMode == 2,
                icon: Icons.dark_mode_rounded,
                title: '深色',
                onTap: () => _updateThemeMode(2),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        _SurfaceTile(
          child: Row(
            children: [
              Icon(
                Icons.contrast_rounded,
                size: 20,
                color: pureBlack ? scheme.primary : scheme.onSurfaceVariant,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'AMOLED 纯黑模式',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurface,
                      ),
                    ),
                    Text(
                      '深色模式下使用纯黑背景',
                      style: TextStyle(
                        fontSize: 12,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              Switch(
                value: pureBlack,
                onChanged: _updatePureBlack,
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        const _SectionLabel('主题强调色'),
        const SizedBox(height: 10),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            for (final item in _accentLabels)
              _AccentSwatch(
                label: item.$1,
                color: item.$2 == 0 ? scheme.primary : colors[item.$2 - 1],
                isDynamic: item.$2 == 0,
                selected: accentIdx == item.$2,
                onTap: () => _updateAccent(item.$2),
              ),
          ],
        ),
        const SizedBox(height: 18),
        const _SectionLabel('界面风格'),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: _SelectableOptionCard(
                selected: !isFluent,
                icon: Icons.layers_outlined,
                title: 'Material 3',
                subtitle: '柔和圆角与分层色调',
                onTap: () => _updateUiStyle(fluent: false),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _SelectableOptionCard(
                selected: isFluent,
                icon: Icons.window_outlined,
                title: 'Fluent',
                subtitle: 'Windows 原生简洁质感',
                onTap: () => _updateUiStyle(fluent: true),
              ),
            ),
          ],
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // Step 3: 后端与存储
  // ---------------------------------------------------------------------------
  Widget _buildConnectionStep(BuildContext context, {required bool compact}) {
    final scheme = Theme.of(context).colorScheme;
    final connected = _service.status.connected;
    final downloadsPath = _service.effectiveDownloadsPath;
    final busy = _startingServer || _testingConnection;
    final statusColor =
        connected ? const Color(0xFF22C55E) : scheme.outline;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildStepHeader(
          context,
          title: '后端与存储',
          subtitle: '管理本地 Suwayomi-Server 连接状态与默认下载目录',
        ),
        const SizedBox(height: 20),
        _SurfaceTile(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: statusColor.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      connected
                          ? Icons.cloud_done_rounded
                          : Icons.cloud_off_rounded,
                      color: statusColor,
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text(
                              connected ? '后端已连接' : '后端未连接',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                                color: scheme.onSurface,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: statusColor.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                connected
                                    ? (_service.status.version.isNotEmpty
                                        ? _service.status.version
                                        : '在线')
                                    : '离线',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: statusColor,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          _service.serverUrl,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              if (_connectionMessage != null || _service.managedNotice != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: _InlineBanner(
                    text: _connectionMessage ?? _service.managedNotice!,
                    isError: _connectionMessage != null &&
                        _connectionMessageIsError,
                  ),
                ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  FilledButton.icon(
                    onPressed: busy ? null : _startLocalBackend,
                    icon: _startingServer
                        ? const _TinySpinner()
                        : const Icon(Icons.play_arrow_rounded, size: 18),
                    label: Text(_startingServer ? '启动中…' : '启动本地后端'),
                  ),
                  OutlinedButton.icon(
                    onPressed: busy ? null : _testConnection,
                    icon: _testingConnection
                        ? const _TinySpinner()
                        : const Icon(Icons.wifi_tethering_rounded, size: 18),
                    label: Text(_testingConnection ? '检测中…' : '测试连接'),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        const _SectionLabel('下载目录'),
        const SizedBox(height: 8),
        _SurfaceTile(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.folder_outlined,
                    size: 20,
                    color: scheme.primary,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: SelectableText(
                      downloadsPath.isEmpty ? '尚未检测到下载目录' : downloadsPath,
                      style: TextStyle(
                        fontSize: 13,
                        color: downloadsPath.isEmpty
                            ? scheme.onSurfaceVariant
                            : scheme.onSurface,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  OutlinedButton.icon(
                    onPressed:
                        downloadsPath.isEmpty ? null : _openDownloadsDirectory,
                    icon: const Icon(Icons.folder_open_rounded, size: 18),
                    label: const Text('打开目录'),
                  ),
                  OutlinedButton.icon(
                    onPressed: (!connected || _updatingFolder)
                        ? null
                        : _pickDownloadsDirectory,
                    icon: _updatingFolder
                        ? const _TinySpinner()
                        : const Icon(Icons.edit_location_alt_outlined,
                            size: 18),
                    label: Text(_updatingFolder ? '保存中…' : '修改目录'),
                  ),
                ],
              ),
              if (!connected)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(
                    '连接后端后可修改默认下载目录',
                    style: TextStyle(
                      fontSize: 12,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // Step 4: 阅读偏好
  // ---------------------------------------------------------------------------
  Widget _buildReadingStep(BuildContext context, {required bool compact}) {
    final scheme = Theme.of(context).colorScheme;
    final current = _readingMode;

    const modes = [
      ('1', '从左至右', '适合国漫与美漫翻页', _ReadingPreviewType.ltr),
      ('2', '从右至左', '经典日漫阅读顺序', _ReadingPreviewType.rtl),
      ('4', '连续条漫', '纵向平滑滚动阅读', _ReadingPreviewType.webtoon),
      ('5', '双页', '桌面宽屏跨页浏览', _ReadingPreviewType.dual),
    ];

    const shortcuts = [
      ('← →', '翻页'),
      ('Ctrl+K', '快捷搜索'),
      ('F12', '全屏'),
      ('Tab', '工具栏'),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildStepHeader(
          context,
          title: '阅读偏好',
          subtitle: '设定默认翻页方向，之后也可在阅读器内随时切换',
        ),
        const SizedBox(height: 20),
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: modes.length,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: compact ? 2 : 4,
            mainAxisSpacing: 12,
            crossAxisSpacing: 12,
            childAspectRatio: compact ? 1.1 : 0.92,
          ),
          itemBuilder: (context, index) {
            final item = modes[index];
            final selected = current == item.$1;
            return _ReadingModeCard(
              title: item.$2,
              subtitle: item.$3,
              type: item.$4,
              selected: selected,
              onTap: () => _updateReadingMode(item.$1),
            );
          },
        ),
        const SizedBox(height: 22),
        const _SectionLabel('桌面快捷键'),
        const SizedBox(height: 8),
        _SurfaceTile(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Wrap(
            spacing: 18,
            runSpacing: 10,
            alignment: WrapAlignment.spaceBetween,
            children: [
              for (final s in shortcuts)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: scheme.outlineVariant.withValues(alpha: 0.6),
                        ),
                      ),
                      child: Text(
                        s.$1,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: scheme.onSurface,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      s.$2,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
            ],
          ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // Step 5: 备份与开始
  // ---------------------------------------------------------------------------
  Widget _buildBackupStartStep(BuildContext context, {required bool compact}) {
    final scheme = Theme.of(context).colorScheme;
    final connected = _service.status.connected;

    final themeSummary = switch (appdata.appSettings.darkMode) {
      1 => '浅色',
      2 => _isPureBlack ? 'AMOLED 纯黑' : '深色',
      _ => _isPureBlack ? '跟随系统 · 纯黑' : '跟随系统',
    };

    final styleSummary = _isFluent ? 'Fluent' : 'Material 3';

    final readSummary = switch (_readingMode) {
      '2' => '从右至左',
      '4' => '连续条漫',
      '5' => '双页',
      _ => '从左至右',
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildStepHeader(
          context,
          title: '备份与开始',
          subtitle: '可选导入已有备份，或立即进入 Yomihime',
        ),
        const SizedBox(height: 20),
        _SurfaceTile(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: scheme.primaryContainer,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      Icons.upload_file_rounded,
                      color: scheme.onPrimaryContainer,
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '导入 .tachibk 备份',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: scheme.onSurface,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '恢复书架分类、收藏与阅读进度',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              if (_backupMessage != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: _InlineBanner(
                    text: _backupMessage!,
                    isError: _backupMessageIsError,
                  ),
                ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  FilledButton.tonalIcon(
                    onPressed:
                        (_restoringBackup || !connected) ? null : _restoreBackup,
                    icon: _restoringBackup
                        ? const _TinySpinner()
                        : const Icon(Icons.file_open_outlined, size: 18),
                    label: Text(_restoringBackup ? '导入中…' : '选择备份文件'),
                  ),
                  if (!connected)
                    TextButton.icon(
                      onPressed: () => _goToStep(2),
                      icon: const Icon(Icons.link_rounded, size: 16),
                      label: const Text('前往连接后端'),
                    ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        const _SectionLabel('配置摘要'),
        const SizedBox(height: 8),
        _SurfaceTile(
          padding: const EdgeInsets.all(16),
          child: Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              _SummaryChip(
                icon: Icons.palette_outlined,
                label: '外观',
                value: '$themeSummary · $styleSummary',
              ),
              _SummaryChip(
                icon: Icons.cloud_outlined,
                label: '后端',
                value: connected ? '已连接' : '稍后连接',
              ),
              _SummaryChip(
                icon: Icons.chrome_reader_mode_outlined,
                label: '阅读',
                value: readSummary,
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
          decoration: BoxDecoration(
            color: scheme.primary.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: scheme.primary.withValues(alpha: 0.22),
            ),
          ),
          child: Row(
            children: [
              Icon(
                Icons.check_circle_outline_rounded,
                color: scheme.primary,
                size: 22,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  '一切已准备就绪，随时可在设置中再次打开本引导。',
                  style: TextStyle(
                    fontSize: 13,
                    color: scheme.onSurface,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  bool themeIsDark(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark;
}

class _AmbientBackdrop extends StatelessWidget {
  const _AmbientBackdrop({
    required this.scheme,
    required this.isDark,
    required this.pureBlack,
  });

  final ColorScheme scheme;
  final bool isDark;
  final bool pureBlack;

  @override
  Widget build(BuildContext context) {
    if (pureBlack) {
      return IgnorePointer(
        child: Stack(
          fit: StackFit.expand,
          children: [
            const ColoredBox(color: Colors.black),
            Align(
              alignment: const Alignment(-0.9, -0.9),
              child: Container(
                width: 460,
                height: 460,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      scheme.primary.withValues(alpha: 0.14),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }

    return IgnorePointer(
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: isDark
                ? [
                    scheme.surfaceContainerLowest,
                    scheme.surface,
                    scheme.surfaceContainerLow,
                  ]
                : [
                    scheme.surfaceContainerLow,
                    scheme.surface,
                    scheme.primaryContainer.withValues(alpha: 0.25),
                  ],
          ),
        ),
        child: Stack(
          fit: StackFit.expand,
          children: [
            Align(
              alignment: const Alignment(-0.95, -0.95),
              child: Container(
                width: 520,
                height: 520,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      scheme.primary.withValues(alpha: isDark ? 0.16 : 0.12),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
            Align(
              alignment: const Alignment(0.95, 0.9),
              child: Container(
                width: 440,
                height: 440,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      scheme.tertiary.withValues(alpha: isDark ? 0.12 : 0.10),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BrandIcon extends StatelessWidget {
  const _BrandIcon({
    required this.size,
    required this.radius,
    required this.scheme,
  });

  final double size;
  final double radius;
  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: Image.asset(
        'images/app_icon_no_bg.png',
        width: size,
        height: size,
        fit: BoxFit.contain,
        filterQuality: FilterQuality.medium,
        errorBuilder: (_, __, ___) => Container(
          width: size,
          height: size,
          color: scheme.primaryContainer,
          alignment: Alignment.center,
          child: Icon(
            Icons.menu_book_rounded,
            size: size * 0.56,
            color: scheme.onPrimaryContainer,
          ),
        ),
      ),
    );
  }
}

class _StepPillIndicator extends StatelessWidget {
  const _StepPillIndicator({
    required this.labels,
    required this.current,
    required this.compact,
    required this.onTap,
  });

  final List<String> labels;
  final int current;
  final bool compact;
  final ValueChanged<int> onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < labels.length; i++) ...[
          InkWell(
            borderRadius: BorderRadius.circular(999),
            onTap: () => onTap(i),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              padding: compact
                  ? const EdgeInsets.all(0)
                  : EdgeInsets.symmetric(
                      horizontal: i == current ? 12 : 8,
                      vertical: 5,
                    ),
              width: compact ? (i == current ? 24 : 8) : null,
              height: compact ? 8 : null,
              decoration: BoxDecoration(
                color: i == current
                    ? scheme.primary
                    : i < current
                        ? scheme.primary.withValues(alpha: 0.16)
                        : scheme.surfaceContainerHighest.withValues(alpha: 0.7),
                borderRadius: BorderRadius.circular(999),
              ),
              child: compact
                  ? null
                  : Text(
                      labels[i],
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight:
                            i == current ? FontWeight.w700 : FontWeight.w500,
                        color: i == current
                            ? scheme.onPrimary
                            : i < current
                                ? scheme.primary
                                : scheme.onSurfaceVariant,
                      ),
                    ),
            ),
          ),
          if (i < labels.length - 1) SizedBox(width: compact ? 6 : 4),
        ],
      ],
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: TextStyle(
        fontSize: 12.5,
        fontWeight: FontWeight.w700,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
        letterSpacing: 0.2,
      ),
    );
  }
}

class _SurfaceTile extends StatelessWidget {
  const _SurfaceTile({
    required this.child,
    this.padding = const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
  });

  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      width: double.infinity,
      padding: padding,
      decoration: BoxDecoration(
        color: isDark
            ? scheme.surfaceContainer.withValues(alpha: 0.65)
            : scheme.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: isDark ? 0.36 : 0.55),
        ),
      ),
      child: child,
    );
  }
}

class _PillarCard extends StatelessWidget {
  const _PillarCard({
    required this.icon,
    required this.title,
    required this.description,
  });

  final IconData icon;
  final String title;
  final String description;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: isDark
            ? scheme.surfaceContainer.withValues(alpha: 0.65)
            : scheme.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: isDark ? 0.35 : 0.55),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: scheme.primaryContainer,
              borderRadius: BorderRadius.circular(11),
            ),
            child: Icon(
              icon,
              size: 20,
              color: scheme.onPrimaryContainer,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            title,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: scheme.onSurface,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            description,
            style: TextStyle(
              fontSize: 12.5,
              height: 1.45,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _SelectableOptionCard extends StatelessWidget {
  const _SelectableOptionCard({
    required this.selected,
    required this.icon,
    required this.title,
    this.subtitle,
    required this.onTap,
  });

  final bool selected;
  final IconData icon;
  final String title;
  final String? subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: selected
                ? scheme.primaryContainer.withValues(alpha: isDark ? 0.45 : 0.7)
                : isDark
                    ? scheme.surfaceContainer.withValues(alpha: 0.6)
                    : scheme.surfaceContainerLowest,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected
                  ? scheme.primary
                  : scheme.outlineVariant
                      .withValues(alpha: isDark ? 0.36 : 0.55),
              width: selected ? 1.5 : 1,
            ),
          ),
          child: Row(
            children: [
              Icon(
                icon,
                size: 20,
                color: selected ? scheme.primary : scheme.onSurfaceVariant,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight:
                            selected ? FontWeight.w700 : FontWeight.w500,
                        color: selected ? scheme.primary : scheme.onSurface,
                      ),
                    ),
                    if (subtitle != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle!,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (selected)
                Icon(
                  Icons.check_circle_rounded,
                  size: 18,
                  color: scheme.primary,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AccentSwatch extends StatelessWidget {
  const _AccentSwatch({
    required this.label,
    required this.color,
    required this.isDynamic,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final Color color;
  final bool isDynamic;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Tooltip(
      message: label,
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          width: 34,
          height: 34,
          padding: const EdgeInsets.all(2.5),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: selected
                  ? scheme.onSurface
                  : scheme.outlineVariant.withValues(alpha: 0.5),
              width: selected ? 2 : 1,
            ),
          ),
          child: DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: isDynamic ? null : color,
              gradient: isDynamic
                  ? const SweepGradient(
                      colors: [
                        Color(0xFFEF4444),
                        Color(0xFFF59E0B),
                        Color(0xFF10B981),
                        Color(0xFF3B82F6),
                        Color(0xFF8B5CF6),
                        Color(0xFFEF4444),
                      ],
                    )
                  : null,
            ),
            child: selected
                ? const Center(
                    child: Icon(
                      Icons.check_rounded,
                      size: 16,
                      color: Colors.white,
                      shadows: [
                        Shadow(color: Colors.black54, blurRadius: 4),
                      ],
                    ),
                  )
                : null,
          ),
        ),
      ),
    );
  }
}

enum _ReadingPreviewType { ltr, rtl, webtoon, dual }

class _ReadingModeCard extends StatelessWidget {
  const _ReadingModeCard({
    required this.title,
    required this.subtitle,
    required this.type,
    required this.selected,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final _ReadingPreviewType type;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: selected
                ? scheme.primaryContainer.withValues(alpha: isDark ? 0.42 : 0.65)
                : isDark
                    ? scheme.surfaceContainer.withValues(alpha: 0.6)
                    : scheme.surfaceContainerLowest,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: selected
                  ? scheme.primary
                  : scheme.outlineVariant
                      .withValues(alpha: isDark ? 0.36 : 0.55),
              width: selected ? 1.8 : 1,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Center(
                  child: _ReadingModeDiagram(
                    type: type,
                    color: selected ? scheme.primary : scheme.onSurfaceVariant,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: selected ? scheme.primary : scheme.onSurface,
                      ),
                    ),
                  ),
                  if (selected)
                    Icon(
                      Icons.check_circle_rounded,
                      size: 16,
                      color: scheme.primary,
                    ),
                ],
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ReadingModeDiagram extends StatelessWidget {
  const _ReadingModeDiagram({
    required this.type,
    required this.color,
  });

  final _ReadingPreviewType type;
  final Color color;

  @override
  Widget build(BuildContext context) {
    Widget pageBox({double width = 26, double height = 38}) {
      return Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.16),
          borderRadius: BorderRadius.circular(5),
          border: Border.all(color: color.withValues(alpha: 0.7), width: 1.2),
        ),
      );
    }

    switch (type) {
      case _ReadingPreviewType.ltr:
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            pageBox(),
            const SizedBox(width: 4),
            Icon(Icons.arrow_forward_rounded, size: 16, color: color),
            const SizedBox(width: 4),
            pageBox(),
          ],
        );
      case _ReadingPreviewType.rtl:
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            pageBox(),
            const SizedBox(width: 4),
            Icon(Icons.arrow_back_rounded, size: 16, color: color),
            const SizedBox(width: 4),
            pageBox(),
          ],
        );
      case _ReadingPreviewType.webtoon:
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            pageBox(width: 44, height: 18),
            const SizedBox(height: 3),
            Icon(Icons.arrow_downward_rounded, size: 14, color: color),
            const SizedBox(height: 3),
            pageBox(width: 44, height: 18),
          ],
        );
      case _ReadingPreviewType.dual:
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            pageBox(width: 28, height: 42),
            const SizedBox(width: 2),
            pageBox(width: 28, height: 42),
          ],
        );
    }
  }
}

class _SummaryChip extends StatelessWidget {
  const _SummaryChip({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16, color: scheme.primary),
          const SizedBox(width: 8),
          Text(
            '$label：',
            style: TextStyle(
              fontSize: 12.5,
              color: scheme.onSurfaceVariant,
            ),
          ),
          Text(
            value,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: scheme.onSurface,
            ),
          ),
        ],
      ),
    );
  }
}

class _InlineBanner extends StatelessWidget {
  const _InlineBanner({
    required this.text,
    required this.isError,
  });

  final String text;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tint = isError ? scheme.error : scheme.primary;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: tint.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: tint.withValues(alpha: 0.28)),
      ),
      child: Row(
        children: [
          Icon(
            isError ? Icons.error_outline_rounded : Icons.info_outline_rounded,
            size: 16,
            color: tint,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(fontSize: 12.5, color: scheme.onSurface),
            ),
          ),
        ],
      ),
    );
  }
}

class _TinySpinner extends StatelessWidget {
  const _TinySpinner();

  @override
  Widget build(BuildContext context) {
    return const SizedBox(
      width: 15,
      height: 15,
      child: CircularProgressIndicator(strokeWidth: 2),
    );
  }
}
