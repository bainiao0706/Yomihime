import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/windows_webview.dart';
import 'package:pica_comic/network/http_client.dart';
import 'package:pica_comic/utils/show_blurred_dialog.dart';

import 'suwayomi_models.dart';
import 'suwayomi_service.dart';

const _kCfIntervalOptions = <(int, String)>[
  (0, '不限速 (0 ms)'),
  (300, '300 ms'),
  (500, '500 ms'),
  (800, '800 ms (推荐)'),
  (1200, '1200 ms'),
  (2000, '2000 ms'),
  (3000, '3000 ms'),
];

const _kDohOptions = <(String, String)>[
  ('none', '关闭'),
  ('cloudflare', 'Cloudflare'),
  ('google', 'Google'),
  ('adguard', 'AdGuard'),
  ('quad9', 'Quad9'),
];

const _kLogLevelOptions = <(int, String)>[
  (0, '最小'),
  (1, '信息'),
  (2, '详细'),
];

class _SectionCard extends StatelessWidget {
  const _SectionCard({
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

class SuwayomiAppLockOverlay extends StatefulWidget {
  const SuwayomiAppLockOverlay({super.key});

  @override
  State<SuwayomiAppLockOverlay> createState() => _SuwayomiAppLockOverlayState();
}

class _SuwayomiAppLockOverlayState extends State<SuwayomiAppLockOverlay> {
  final _pinController = TextEditingController();
  final _pinFocus = FocusNode();
  bool _obscure = true;
  String? _error;

  @override
  void dispose() {
    _pinFocus.dispose();
    _pinController.dispose();
    super.dispose();
  }

  void _unlock() {
    final pin = _pinController.text;
    if (pin.isEmpty) {
      setState(() => _error = '请输入应用锁密码');
      _pinFocus.requestFocus();
      return;
    }
    final ok = SuwayomiService.instance.unlockAppWithPin(pin);
    if (!ok) {
      setState(() => _error = '密码错误，请重试');
      _pinController.clear();
      _pinFocus.requestFocus();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isAmoled = colors.surface == Colors.black;
    final isDark = colors.brightness == Brightness.dark;
    return ClipRect(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
        child: Material(
          color: isAmoled
              ? Colors.black.withValues(alpha: .94)
              : colors.surface.withValues(alpha: .86),
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 380),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: isAmoled
                        ? const Color(0xFF0E0E12).withValues(alpha: .94)
                        : colors.surfaceContainerLow.withValues(alpha: .92),
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(
                      color: colors.primary.withValues(
                        alpha: isAmoled ? .38 : .24,
                      ),
                    ),
                    boxShadow: [
                      if (!isAmoled)
                        BoxShadow(
                          color: colors.primary.withValues(
                            alpha: isDark ? .14 : .08,
                          ),
                          blurRadius: 36,
                          spreadRadius: 2,
                          offset: const Offset(0, 12),
                        ),
                    ],
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(28, 30, 28, 26),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Center(
                          child: Container(
                            width: 76,
                            height: 76,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: colors.primary.withValues(
                                alpha: isDark ? .12 : .08,
                              ),
                              border: Border.all(
                                color: colors.primary.withValues(alpha: .20),
                              ),
                            ),
                            alignment: Alignment.center,
                            child: Container(
                              width: 54,
                              height: 54,
                              decoration: BoxDecoration(
                                color: colors.primaryContainer,
                                shape: BoxShape.circle,
                              ),
                              child: Icon(
                                Icons.lock_outline,
                                size: 26,
                                color: colors.onPrimaryContainer,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 18),
                        Text(
                          'Yomihime 已锁定',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.titleLarge?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '请输入应用锁密码以继续',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 22),
                        TextField(
                          controller: _pinController,
                          autofocus: true,
                          focusNode: _pinFocus,
                          obscureText: _obscure,
                          textInputAction: TextInputAction.done,
                          onSubmitted: (_) => _unlock(),
                          onChanged: (_) {
                            if (_error != null) setState(() => _error = null);
                          },
                          decoration: InputDecoration(
                            labelText: '应用锁密码',
                            prefixIcon: const Icon(Icons.password_outlined),
                            suffixIcon: IconButton(
                              tooltip: _obscure ? '显示密码' : '隐藏密码',
                              icon: Icon(
                                _obscure
                                    ? Icons.visibility_outlined
                                    : Icons.visibility_off_outlined,
                              ),
                              onPressed: () =>
                                  setState(() => _obscure = !_obscure),
                            ),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                            errorText: _error,
                          ),
                        ),
                        const SizedBox(height: 18),
                        SizedBox(
                          height: 44,
                          child: FilledButton(
                            onPressed: _unlock,
                            child: const Text('解锁'),
                          ),
                        ),
                      ],
                    ),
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

class SuwayomiPrivacySettingsPage extends StatefulWidget {
  const SuwayomiPrivacySettingsPage({super.key, this.embedded = false});

  final bool embedded;

  @override
  State<SuwayomiPrivacySettingsPage> createState() =>
      _SuwayomiPrivacySettingsPageState();
}

class _SuwayomiPrivacySettingsPageState
    extends State<SuwayomiPrivacySettingsPage> {
  final _service = SuwayomiService.instance;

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

  void _notify(String message) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final scaffold = Scaffold.maybeOf(context);
    if (messenger != null &&
        scaffold != null &&
        ScaffoldMessenger.maybeOf(scaffold.context) == messenger) {
      messenger.showSnackBar(SnackBar(content: Text(message)));
    } else {
      showBlurredDialog<void>(
          context: context,
          builder: (context) => AlertDialog(content: Text(message), actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('知道了'))
              ]));
    }
  }

  Future<void> _toggleAppLock(bool enable) async {
    if (enable) {
      final pin = await showBlurredDialog<String>(
        context: context,
        builder: (_) => const _PinSetupDialog(
          title: '启用应用锁',
          confirmLabel: '启用',
          requireCurrentPin: false,
        ),
      );
      if (pin == null || pin.isEmpty) return;
      await _service.enableAppLock(pin);
      _notify('已启用应用锁');
    } else {
      final verified = await showBlurredDialog<bool>(
        context: context,
        builder: (_) => _PinVerifyDialog(
          title: '关闭应用锁',
          subtitle: '请输入当前应用锁密码以确认关闭',
          verify: _service.verifyAppLockPin,
        ),
      );
      if (verified != true) return;
      await _service.disableAppLock();
      _notify('已关闭应用锁');
    }
  }

  Future<void> _changeAppLockPin() async {
    final pin = await showBlurredDialog<String>(
      context: context,
      builder: (_) => _PinSetupDialog(
        title: '修改应用锁密码',
        confirmLabel: '保存',
        requireCurrentPin: true,
        verifyCurrentPin: _service.verifyAppLockPin,
      ),
    );
    if (pin == null || pin.isEmpty) return;
    await _service.enableAppLock(pin);
    _notify('应用锁密码已更新');
  }

  @override
  Widget build(BuildContext context) {
    final children = [
      _SectionCard(
        title: '安全',
        icon: Icons.shield_outlined,
        children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('应用锁'),
            subtitle: const Text('启动应用、从后台返回或手动锁定后需输入密码'),
            value: _service.appLockEnabled,
            onChanged: _toggleAppLock,
          ),
          if (_service.appLockEnabled) ...[
            const SizedBox(height: 4),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  icon: const Icon(Icons.password_outlined, size: 18),
                  label: const Text('修改应用锁密码'),
                  onPressed: _changeAppLockPin,
                ),
                FilledButton.tonalIcon(
                  icon: const Icon(Icons.lock_outline, size: 18),
                  label: const Text('立即锁定'),
                  onPressed: _service.lockAppNow,
                ),
              ],
            ),
            const SizedBox(height: 4),
          ],
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('隐藏通知内容'),
            subtitle: const Text('开启后 Windows 更新通知不显示具体漫画标题'),
            value: _service.hideNotificationContent,
            onChanged: _service.setHideNotificationContent,
          ),
        ],
      ),
      const SizedBox(height: 12),
      _SectionCard(
        title: '隐私界面',
        icon: Icons.visibility_off_outlined,
        children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('无痕模式'),
            subtitle: const Text('阅读时暂停历史记录与预下载等痕迹写入'),
            value: _service.incognitoMode,
            onChanged: _service.setIncognitoMode,
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.visibility_off_outlined),
            title: const Text('立即重新锁定隐藏分类'),
            subtitle: Text(
              _service.showHiddenLocked ? '当前已临时解锁隐藏分类' : '隐藏分类当前处于锁定状态',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              _service.setShowHiddenLocked(false);
              _notify('已重新锁定隐藏分类');
            },
          ),
        ],
      ),
      const SizedBox(height: 12),
      _SectionCard(
        title: '诊断与日志',
        icon: Icons.analytics_outlined,
        children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('发送匿名崩溃日志'),
            subtitle: const Text('仅保存本机开关偏好，当前版本不自动上传数据'),
            value: _service.privacySendCrashLogs,
            onChanged: _service.setPrivacySendCrashLogs,
          ),
        ],
      ),
    ];

    if (widget.embedded) {
      return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch, children: children);
    }

    return Scaffold(
      appBar: AppBar(title: const Text('隐私与安全')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: children,
          ),
        ),
      ),
    );
  }
}

class SuwayomiAdvancedSettingsPage extends StatefulWidget {
  const SuwayomiAdvancedSettingsPage({super.key, this.embedded = false});

  final bool embedded;

  @override
  State<SuwayomiAdvancedSettingsPage> createState() =>
      _SuwayomiAdvancedSettingsPageState();
}

class _SuwayomiAdvancedSettingsPageState
    extends State<SuwayomiAdvancedSettingsPage> {
  final _service = SuwayomiService.instance;
  bool _busy = false;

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

  void _notify(String message) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final scaffold = Scaffold.maybeOf(context);
    if (messenger != null &&
        scaffold != null &&
        ScaffoldMessenger.maybeOf(scaffold.context) == messenger) {
      messenger.showSnackBar(SnackBar(content: Text(message)));
    } else {
      showBlurredDialog<void>(
          context: context,
          builder: (context) => AlertDialog(content: Text(message), actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('知道了'))
              ]));
    }
  }

  Future<bool> _confirm(
    String title,
    String message,
    String action, {
    bool destructive = false,
  }) async {
    final result = await showBlurredDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final colors = Theme.of(dialogContext).colorScheme;
        return AlertDialog(
          title: Text(title),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('取消'),
            ),
            FilledButton(
              style: destructive
                  ? FilledButton.styleFrom(
                      backgroundColor: colors.error,
                      foregroundColor: colors.onError,
                    )
                  : null,
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(action),
            ),
          ],
        );
      },
    );
    return result == true;
  }

  Future<void> _run(String failureLabel, Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (error) {
      _notify('$failureLabel：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _clearCookiesAndCache() async {
    if (!_service.status.connected) {
      _notify('当前未连接后端，无法清除全局 Cookie 与缓存');
      return;
    }
    final ok = await _confirm(
      '清除全局 Cookie 与 WebView 缓存',
      '将清除服务器保存的全局 Cookie 和 WebView 缓存，部分图源可能需要重新登录。',
      '确认清除',
      destructive: true,
    );
    if (!ok) return;
    await _run('清除全局 Cookie 与缓存失败', () async {
      await _service.client.execute(
        'mutation { clearCookiesAndCache(input: {}) { clientMutationId } }',
      );
      _notify('已清除全局 Cookie 与 WebView 缓存');
    });
  }

  Future<void> _clearLocalWebViewData() async {
    final ok = await _confirm(
      '清除本地 WebView 数据',
      '将删除本地 OAuth WebView 数据目录。此操作不会影响书架与下载文件。',
      '确认清除',
      destructive: true,
    );
    if (!ok) return;
    await _run('清除本地 WebView 数据失败', () async {
      final sep = Platform.pathSeparator;
      final candidates = <String>{
        if ((Platform.environment['LOCALAPPDATA'] ?? '').isNotEmpty)
          '${Platform.environment['LOCALAPPDATA']}${sep}Yomihime${sep}webview_oauth',
        if (App.dataPath.isNotEmpty) '${App.dataPath}${sep}webview_oauth',
      };
      var deletedCount = 0;
      for (final path in candidates) {
        final dir = Directory(path);
        if (await dir.exists()) {
          await dir.delete(recursive: true);
          deletedCount++;
        }
      }
      _notify(
        deletedCount > 0
            ? '已清除本地 WebView 数据（$deletedCount 个目录）'
            : '未发现本地 WebView 数据目录',
      );
    });
  }

  Future<void> _editUserAgent() async {
    final result = await showBlurredDialog<String>(
      context: context,
      builder: (_) => _UserAgentDialog(initialValue: _service.customUserAgent),
    );
    if (result == null) return;
    await _service.setCustomUserAgent(result);
    if (!mounted) return;
    final base = result.trim().isEmpty
        ? '已恢复系统默认 User-Agent'
        : '已更新默认 User-Agent';
    if (!_service.status.connected) {
      _notify('$base（已本地保存，连接后端后自动同步）');
    } else if (_service.lastUserAgentSyncError != null) {
      _notify('$base（后端同步失败：${_service.lastUserAgentSyncError}）');
    } else {
      _notify('$base（已同步到后端）');
    }
  }

  String _userAgentSubtitle() {
    final ua = _service.customUserAgent.isEmpty
        ? '系统默认'
        : _service.customUserAgent;
    final syncStatus = !_service.status.connected
        ? '已全局生效（本地请求与 WebView）；后端未连接，连接后将自动同步'
        : _service.lastUserAgentSyncError != null
            ? '已全局生效（本地请求与 WebView）；后端同步失败：${_service.lastUserAgentSyncError}'
            : '已全局生效（本地请求、WebView 与 Suwayomi 后端）';
    return '$syncStatus\n$ua';
  }

  String _cloudflarePolicyStatus() {
    if (!_service.cloudflareConservativeMode) {
      return '当前关闭；开启后将补全一致的浏览器请求头并按站点执行温和间隔（不绕过任何验证）';
    }
    final modeText =
        '已开启（间隔 ${_service.cloudflareMinIntervalMs} ms${_service.cloudflareThrottleImages ? '，含图片' : '，仅文档/API'}）';
    if (!_service.status.connected) {
      return '$modeText · 后端未连接，连接后自动同步';
    }
    if (_service.lastCloudflarePolicySyncError != null) {
      return '$modeText · 后端同步失败：${_service.lastCloudflarePolicySyncError}';
    }
    return '$modeText · 已同步到后端';
  }

  Future<void> _openManualCloudflareVerify() async {
    if (!Platform.isWindows || !(await isWindowsWebViewAvailable())) {
      if (!mounted) return;
      _notify('未检测到 Windows Edge WebView2 运行时，请在图源设置中手动配置 Cookie');
      return;
    }
    final sources = _service.sources
        .where((s) => (s.loginUrl ?? '').startsWith('http'))
        .toList();
    if (!mounted) return;
    final picked =
        await showBlurredDialog<({String? sourceId, String url, String title})>(
      context: context,
      builder: (_) => _ManualCloudflareVerifyDialog(sources: sources),
    );
    if (picked == null || !mounted) return;
    final url = picked.url.trim();
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      _notify('无效的站点地址：$url');
      return;
    }

    setState(() => _busy = true);
    Timer? pollTimer;
    try {
      final host = uri.host.toLowerCase();
      final proxy = sanitizeWebViewProxy(await getProxy());
      final userDataFolder = '${App.dataPath}\\webview';
      ensureWebViewDataFolder(userDataFolder);
      final customUa = _service.customUserAgent.trim();
      var lastUrl = url;
      final wv = await WindowsWebViewWindow.open(
        url: url,
        userDataFolder: userDataFolder,
        title: '${picked.title} - 请手动完成认证后直接关闭此窗口以同步 Cookie',
        proxy: proxy,
        userAgent: customUa.isNotEmpty ? customUa : null,
        onUrlChanged: (u) {
          if (u.startsWith('http://') || u.startsWith('https://')) {
            lastUrl = u;
          }
        },
      );

      var latestCookies = <Map<String, dynamic>>[];
      var polling = false;
      Future<void> pollCookies() async {
        if (polling || wv.isClosed) return;
        polling = true;
        try {
          final seen = <String>{};
          final collected = <Map<String, dynamic>>[];
          for (final targetUrl in <String>{url, lastUrl}) {
            final targetHost = Uri.tryParse(targetUrl)?.host ?? host;
            final list = await wv.getCookies(targetUrl);
            for (final c in list) {
              final domain = (c.domain ?? targetHost).replaceAll('\x00', '');
              final name = c.name.replaceAll('\x00', '');
              final value = (c.value?.toString() ?? '').replaceAll('\x00', '');
              final path = (c.path ?? '/').replaceAll('\x00', '');
              if (name.isEmpty) continue;
              final cleanDomain =
                  domain.toLowerCase().replaceFirst(RegExp(r'^\.'), '');
              if (cleanDomain.isEmpty ||
                  (host != cleanDomain && !host.endsWith('.$cleanDomain'))) {
                continue;
              }
              final normalizedPath = path.isEmpty ? '/' : path;
              final key = '$domain\x00$normalizedPath\x00$name';
              if (!seen.add(key)) continue;
              collected.add({
                'name': name,
                'value': value,
                'domain': domain,
                'path': normalizedPath,
              });
            }
          }
          if (collected.isNotEmpty) {
            latestCookies = collected;
          }
        } catch (_) {
        } finally {
          polling = false;
        }
      }

      pollTimer = Timer.periodic(
        const Duration(milliseconds: 1200),
        (_) => pollCookies(),
      );
      await wv.onClose;
      pollTimer.cancel();

      if (picked.sourceId != null &&
          _service.status.connected &&
          latestCookies.isNotEmpty) {
        await _service.client.setSourceCookies(
          sourceId: picked.sourceId!,
          url: url,
          cookies: latestCookies,
          userAgent: customUa.isNotEmpty ? customUa : null,
        );
        if (mounted) {
          _notify('已从内置 WebView 同步 ${latestCookies.length} 条 Cookie 到后端');
        }
      } else if (mounted) {
        if (picked.sourceId == null) {
          _notify('验证窗口已关闭（未绑定具体图源，仅保留本地 WebView Cookie）');
        } else if (latestCookies.isEmpty) {
          _notify('未采集到匹配站点的 Cookie，请确认页面完成加载后再关闭窗口');
        } else {
          _notify('后端未连接，Cookie 仅保留在本地 WebView 中');
        }
      }
    } catch (e) {
      if (mounted) _notify('打开手动验证窗口失败：$e');
    } finally {
      pollTimer?.cancel();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _refreshLibraryCovers() async {
    await _run('刷新书架封面失败', () async {
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
      if (_service.status.connected) {
        await _service.refreshLibrary();
      }
      _notify('已清理图片缓存并刷新书架封面');
    });
  }

  Future<void> _resetPerComicReaderSettings() async {
    final ok = await _confirm(
      '重置各作品阅读器独立设置',
      '将清除已保存的单作品阅读器独立覆盖配置，恢复使用全局阅读器设置。',
      '确认重置',
      destructive: true,
    );
    if (!ok) return;
    await _run('重置失败', () async {
      final raw = appdata.translationSettings['readerSettings'];
      if (raw is Map && raw.isNotEmpty) {
        final count = raw.length;
        appdata.translationSettings.remove('readerSettings');
        await appdata.saveData();
        _notify('已重置 $count 个作品的阅读器独立设置');
      } else {
        _notify('当前没有保存的作品独立阅读器设置');
      }
    });
  }

  Future<void> _openDebugMenu() async {
    await showBlurredDialog<void>(
      context: context,
      builder: (_) => const _DebugDiagnosticsDialog(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final currentDoh = _kDohOptions.any((e) => e.$1 == _service.dohProvider)
        ? _service.dohProvider
        : 'none';

    final children = [
      _SectionCard(
        title: '网络',
        icon: Icons.public_outlined,
        children: [
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.cookie_outlined),
            title: const Text('清除全局 Cookie 与 WebView 缓存'),
            subtitle: const Text('向 Suwayomi-Server 发送清理请求'),
            trailing: const Icon(Icons.chevron_right),
            onTap: _busy || !_service.status.connected
                ? null
                : _clearCookiesAndCache,
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.cleaning_services_outlined),
            title: const Text('清除本地 WebView 数据'),
            subtitle: const Text(
              '安全删除本地 webview_oauth 缓存目录',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: _busy ? null : _clearLocalWebViewData,
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.dns_outlined),
            title: const Text('DNS over HTTPS'),
            subtitle: const Text('仅保存本机偏好，当前不会更改 DNS 解析方式'),
            trailing: DropdownButton<String>(
              value: currentDoh,
              underline: const SizedBox.shrink(),
              items: [
                for (final (value, label) in _kDohOptions)
                  DropdownMenuItem<String>(
                    value: value,
                    child: Text(label),
                  ),
              ],
              onChanged: (value) {
                if (value != null) _service.setDohProvider(value);
              },
            ),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.web_asset_outlined),
            title: const Text('默认 User-Agent 字符串'),
            subtitle: Text(
              _userAgentSubtitle(),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: const Icon(Icons.edit_outlined),
            onTap: _editUserAgent,
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('强制覆盖插件自带 User-Agent'),
            subtitle: const Text('开启后，插件硬编码的 User-Agent 请求头也会被全局设置替换'),
            value: _service.forceOverrideUserAgent,
            onChanged: _service.setForceOverrideUserAgent,
          ),
        ],
      ),
      const SizedBox(height: 12),
      _SectionCard(
        title: 'Cloudflare 保护与手动验证',
        icon: Icons.verified_user_outlined,
        children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('降低 Cloudflare 触发（保守请求模式）'),
            subtitle: Text(_cloudflarePolicyStatus()),
            value: _service.cloudflareConservativeMode,
            onChanged: (value) => _service.setCloudflarePolicy(
              conservativeMode: value,
            ),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.speed_outlined),
            title: const Text('同站点请求间隔'),
            subtitle: const Text('按域名温和限速，减少连续请求触发限流（默认 800 ms）'),
            trailing: DropdownButton<int>(
              value: _kCfIntervalOptions
                      .any((e) => e.$1 == _service.cloudflareMinIntervalMs)
                  ? _service.cloudflareMinIntervalMs
                  : 800,
              underline: const SizedBox.shrink(),
              items: [
                for (final (ms, label) in _kCfIntervalOptions)
                  DropdownMenuItem<int>(
                    value: ms,
                    child: Text(label),
                  ),
              ],
              onChanged: _service.cloudflareConservativeMode
                  ? (value) {
                      if (value != null) {
                        _service.setCloudflarePolicy(minIntervalMs: value);
                      }
                    }
                  : null,
            ),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('同时限制图片请求间隔'),
            subtitle: const Text('默认关闭；开启后翻页与下载速度会更慢，但对限流站点更保守'),
            value: _service.cloudflareThrottleImages,
            onChanged: _service.cloudflareConservativeMode
                ? (value) => _service.setCloudflarePolicy(
                      throttleImages: value,
                    )
                : null,
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.open_in_browser_outlined),
            title: const Text('打开内置 WebView 手动验证'),
            subtitle: const Text(
              '在可见窗口中自行点击完成 Cloudflare / 人机验证，关闭后自动同步 Cookie 到后端（不自动绕过）',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: _busy ? null : _openManualCloudflareVerify,
          ),
        ],
      ),
      const SizedBox(height: 12),
      _SectionCard(
        title: '书架与阅读',
        icon: Icons.auto_stories_outlined,
        children: [
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.refresh_outlined),
            title: const Text('刷新书架封面'),
            subtitle: const Text('清理内存图片缓存并重新拉取书架'),
            trailing: const Icon(Icons.chevron_right),
            onTap: _busy ? null : _refreshLibraryCovers,
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('预加载书架封面颜色'),
            subtitle: const Text('仅保存偏好，当前不会自动预加载颜色'),
            value: _service.preloadCoverColors,
            onChanged: _service.setPreloadCoverColors,
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.restore_page_outlined),
            title: const Text('重置各作品阅读器独立设置'),
            subtitle: const Text('移除针对单部作品保存的阅读器覆盖项'),
            trailing: const Icon(Icons.chevron_right),
            onTap: _busy ? null : _resetPerComicReaderSettings,
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('更新书架漫画标题以匹配图源'),
            subtitle: const Text('仅保存偏好，当前不会自动修改标题'),
            value: _service.updateTitlesFromSource,
            onChanged: _service.setUpdateTitlesFromSource,
          ),
        ],
      ),
      const SizedBox(height: 12),
      _SectionCard(
        title: '下载与开发者工具',
        icon: Icons.build_outlined,
        children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('禁用非 ASCII 文件名'),
            subtitle: const Text('仅保存偏好，当前不会更改下载文件名'),
            value: _service.disableNonAsciiFilenames,
            onChanged: _service.setDisableNonAsciiFilenames,
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('包含章节 URL 哈希值'),
            subtitle: const Text('仅保存偏好，当前不会将哈希值写入文件名'),
            value: _service.includeChapterUrlHash,
            onChanged: _service.setIncludeChapterUrlHash,
          ),
          const SizedBox(height: 8),
          Text('日志级别',
              style: Theme.of(context).textTheme.bodyMedium),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final (value, label) in _kLogLevelOptions)
                ChoiceChip(
                  label: Text(label),
                  selected: _service.logLevel == value,
                  onSelected: (_) => _service.setLogLevel(value),
                ),
            ],
          ),
          const SizedBox(height: 10),
          Divider(
            height: 1,
            color: colors.outlineVariant.withValues(alpha: .35),
          ),
          const SizedBox(height: 10),
          Material(
            color: colors.errorContainer.withValues(
              alpha: colors.surface == Colors.black ? .28 : .22,
            ),
            borderRadius: BorderRadius.circular(12),
            clipBehavior: Clip.antiAlias,
            child: ListTile(
              leading: Icon(Icons.bug_report_outlined, color: colors.error),
              title: const Text('打开 Debug 诊断菜单'),
              subtitle: Text(
                '仅用于排查连接与数据状态',
                style: TextStyle(color: colors.error),
              ),
              trailing: Icon(Icons.chevron_right, color: colors.error),
              onTap: _openDebugMenu,
            ),
          ),
        ],
      ),
    ];

    if (widget.embedded) {
      return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch, children: children);
    }

    return Scaffold(
      appBar: AppBar(title: const Text('高级设置')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: children,
          ),
        ),
      ),
    );
  }
}

class _PinSetupDialog extends StatefulWidget {
  const _PinSetupDialog({
    required this.title,
    required this.confirmLabel,
    required this.requireCurrentPin,
    this.verifyCurrentPin,
  });

  final String title;
  final String confirmLabel;
  final bool requireCurrentPin;
  final bool Function(String pin)? verifyCurrentPin;

  @override
  State<_PinSetupDialog> createState() => _PinSetupDialogState();
}

class _PinSetupDialogState extends State<_PinSetupDialog> {
  final _currentController = TextEditingController();
  final _pinController = TextEditingController();
  final _confirmController = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _currentController.dispose();
    _pinController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  void _submit() {
    if (widget.requireCurrentPin) {
      final verify = widget.verifyCurrentPin;
      if (verify == null || !verify(_currentController.text)) {
        setState(() => _error = '当前密码错误');
        return;
      }
    }
    final pin = _pinController.text;
    final confirm = _confirmController.text;
    if (pin.length < 4) {
      setState(() => _error = '密码长度至少为 4 个字符');
      return;
    }
    if (pin != confirm) {
      setState(() => _error = '两次输入的密码不一致');
      return;
    }
    Navigator.pop(context, pin);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 320,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.requireCurrentPin) ...[
              TextField(
                controller: _currentController,
                obscureText: true,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: '当前密码',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                onChanged: (_) {
                  if (_error != null) setState(() => _error = null);
                },
              ),
              const SizedBox(height: 12),
            ],
            TextField(
              controller: _pinController,
              obscureText: true,
              autofocus: !widget.requireCurrentPin,
              decoration: const InputDecoration(
                labelText: '新密码',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _confirmController,
              obscureText: true,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _submit(),
              decoration: const InputDecoration(
                labelText: '确认新密码',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
            ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(
                _error!,
                style: Theme.of(context)
                    .textTheme
                    .bodySmall
                    ?.copyWith(color: colors.error),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _submit,
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}

class _PinVerifyDialog extends StatefulWidget {
  const _PinVerifyDialog({
    required this.title,
    required this.subtitle,
    required this.verify,
  });

  final String title;
  final String subtitle;
  final bool Function(String pin) verify;

  @override
  State<_PinVerifyDialog> createState() => _PinVerifyDialogState();
}

class _PinVerifyDialogState extends State<_PinVerifyDialog> {
  final _pinController = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _pinController.dispose();
    super.dispose();
  }

  void _submit() {
    if (!widget.verify(_pinController.text)) {
      setState(() => _error = '密码错误，请重试');
      _pinController.clear();
      return;
    }
    Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 320,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(widget.subtitle),
            const SizedBox(height: 12),
            TextField(
              controller: _pinController,
              obscureText: true,
              autofocus: true,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _submit(),
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
              decoration: InputDecoration(
                labelText: '当前密码',
                border: const OutlineInputBorder(),
                isDense: true,
                errorText: _error,
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _submit,
          child: const Text('确认'),
        ),
      ],
    );
  }
}

class _UserAgentDialog extends StatefulWidget {
  const _UserAgentDialog({required this.initialValue});

  final String initialValue;

  @override
  State<_UserAgentDialog> createState() => _UserAgentDialogState();
}

class _UserAgentDialogState extends State<_UserAgentDialog> {
  late final _controller = TextEditingController(text: widget.initialValue);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('默认 User-Agent 字符串'),
      content: SizedBox(
        width: 420,
        child: TextField(
          controller: _controller,
          autofocus: true,
          minLines: 2,
          maxLines: 4,
          decoration: const InputDecoration(
            hintText: '留空使用系统默认 User-Agent',
            border: OutlineInputBorder(),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, ''),
          child: const Text('恢复默认'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _controller.text.trim()),
          child: const Text('保存'),
        ),
      ],
    );
  }
}

class _ManualCloudflareVerifyDialog extends StatefulWidget {
  const _ManualCloudflareVerifyDialog({required this.sources});

  final List<SuwayomiSource> sources;

  @override
  State<_ManualCloudflareVerifyDialog> createState() =>
      _ManualCloudflareVerifyDialogState();
}

class _ManualCloudflareVerifyDialogState
    extends State<_ManualCloudflareVerifyDialog> {
  String? _selectedSourceId;
  late final TextEditingController _urlCtrl;

  @override
  void initState() {
    super.initState();
    final initial = widget.sources.isNotEmpty ? widget.sources.first : null;
    _selectedSourceId = initial?.id;
    _urlCtrl = TextEditingController(text: initial?.loginUrl ?? 'https://');
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final selected =
        widget.sources.where((s) => s.id == _selectedSourceId).firstOrNull;
    return AlertDialog(
      title: const Text('手动验证站点（内置 WebView）'),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '选择需要手动点击认证的图源，或直接输入站点地址。认证完成后直接关闭浏览器窗口即可同步 Cookie。',
              style: TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 12),
            if (widget.sources.isNotEmpty) ...[
              DropdownButtonFormField<String?>(
                initialValue: _selectedSourceId,
                decoration: const InputDecoration(
                  labelText: '绑定图源（用于同步 Cookie）',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                items: [
                  const DropdownMenuItem<String?>(
                    value: null,
                    child: Text('仅打开网址（不绑定图源）'),
                  ),
                  for (final s in widget.sources)
                    DropdownMenuItem<String?>(
                      value: s.id,
                      child: Text(
                        s.displayName.isNotEmpty ? s.displayName : s.name,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (value) {
                  setState(() {
                    _selectedSourceId = value;
                    final match = widget.sources
                        .where((s) => s.id == value)
                        .firstOrNull;
                    if (match?.loginUrl != null) {
                      _urlCtrl.text = match!.loginUrl!;
                    }
                  });
                },
              ),
              const SizedBox(height: 12),
            ],
            TextField(
              controller: _urlCtrl,
              decoration: const InputDecoration(
                labelText: '验证页面 URL',
                hintText: 'https://www.example.com/',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton.icon(
          icon: const Icon(Icons.open_in_new, size: 16),
          label: const Text('打开验证窗口'),
          onPressed: () => Navigator.of(context).pop((
            sourceId: _selectedSourceId,
            url: _urlCtrl.text.trim(),
            title: selected == null
                ? '手动验证'
                : (selected.displayName.isNotEmpty
                    ? selected.displayName
                    : selected.name),
          )),
        ),
      ],
    );
  }
}

class _DebugDiagnosticsDialog extends StatefulWidget {
  const _DebugDiagnosticsDialog();

  @override
  State<_DebugDiagnosticsDialog> createState() =>
      _DebugDiagnosticsDialogState();
}

class _DebugDiagnosticsDialogState extends State<_DebugDiagnosticsDialog> {
  final _service = SuwayomiService.instance;
  bool _refreshing = false;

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

  Future<void> _refresh() async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    try {
      await _service.checkConnection();
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  Widget _row(BuildContext context, String label, String value) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 112,
            child: Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(
            child: SelectableText(
              value,
              style: theme.textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final status = _service.status;
    final downloadsPath = _service.effectiveDownloadsPath;
    return AlertDialog(
      title: const Text('Debug 诊断信息'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _row(context, '服务器地址', _service.serverUrl),
              _row(
                context,
                '连接状态 / 版本',
                status.connected
                    ? '已连接 (${status.version.isEmpty ? '未知版本' : status.version})'
                    : '未连接${status.error != null ? '：${status.error}' : ''}',
              ),
              _row(
                context,
                '有效下载目录',
                downloadsPath.isEmpty ? '未配置' : downloadsPath,
              ),
              const Divider(height: 16),
              _row(context, '书架漫画数', '${_service.libraryMangas.length}'),
              _row(context, '分类数', '${_service.categories.length}'),
              _row(context, '图源数', '${_service.sources.length}'),
              _row(context, '扩展数', '${_service.extensions.length}'),
              _row(context, '更新错误数', '${_service.updateErrors.length}'),
              const Divider(height: 16),
              _row(context, '最近错误', _service.lastError ?? '无'),
            ],
          ),
        ),
      ),
      actions: [
        TextButton.icon(
          icon: _refreshing
              ? const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.refresh, size: 18),
          label: const Text('刷新连接'),
          onPressed: _refreshing ? null : _refresh,
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}
