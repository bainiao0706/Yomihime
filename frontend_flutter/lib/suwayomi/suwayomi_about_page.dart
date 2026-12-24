import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/suwayomi/suwayomi_service.dart';
import 'package:pica_comic/utils/show_blurred_dialog.dart';
import 'package:url_launcher/url_launcher.dart';

const String kYomihimeVersion = '1.0.0';
const String kDefaultYomihimeGithubUrl =
    'https://github.com/bainiao0706/Yomihime';
const String _kLegacyPlaceholderGithubUrl =
    'https://github.com/Yomihime/Yomihime';
const String _kKomikkuUrl = 'https://github.com/komikku-app/komikku';
const String _kSuwayomiUrl = 'https://github.com/Suwayomi/Suwayomi-Server';

class SuwayomiAboutPage extends StatefulWidget {
  const SuwayomiAboutPage({
    super.key,
    this.embedded = false,
  });

  final bool embedded;

  @override
  State<SuwayomiAboutPage> createState() => _SuwayomiAboutPageState();
}

class _SuwayomiAboutPageState extends State<SuwayomiAboutPage> {
  String _githubUrl = kDefaultYomihimeGithubUrl;
  bool _checkingUpdate = false;
  String? _lastCheckSummary;

  File get _configFile => File('${App.dataPath}/about_config.json');

  @override
  void initState() {
    super.initState();
    _loadConfig();
  }

  Future<void> _loadConfig() async {
    try {
      final file = _configFile;
      if (!await file.exists()) return;
      final raw = await file.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        final saved = (decoded['githubUrl'] as String?)?.trim() ?? '';
        final normalized = _normalizeGithubUrl(saved);
        if (normalized.isNotEmpty &&
            normalized.toLowerCase() !=
                _kLegacyPlaceholderGithubUrl.toLowerCase() &&
            _parseGithubRepo(normalized) != null &&
            mounted) {
          setState(() => _githubUrl = normalized);
        }
      }
    } catch (_) {}
  }

  Future<void> _saveGithubUrl(String url) async {
    final normalized = _normalizeGithubUrl(url);
    try {
      final file = _configFile;
      await file.parent.create(recursive: true);
      await file.writeAsString(jsonEncode({'githubUrl': normalized}));
    } catch (_) {}
    if (mounted) {
      setState(() => _githubUrl = normalized);
    }
  }

  static String _normalizeGithubUrl(String url) {
    var trimmed = url.trim();
    while (trimmed.endsWith('/')) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    if (trimmed.endsWith('.git')) {
      trimmed = trimmed.substring(0, trimmed.length - 4);
    }
    return trimmed;
  }

  static ({String owner, String repo})? _parseGithubRepo(String url) {
    final normalized = _normalizeGithubUrl(url);
    final uri = Uri.tryParse(normalized);
    if (uri == null ||
        (uri.scheme != 'https' && uri.scheme != 'http') ||
        uri.host.toLowerCase() != 'github.com') {
      return null;
    }
    final segs = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segs.length < 2) return null;
    return (owner: segs[0], repo: segs[1]);
  }

  static List<int> _parseSemver(String raw) {
    var clean = raw.trim();
    if (clean.startsWith('v') || clean.startsWith('V')) {
      clean = clean.substring(1);
    }
    final core = clean.split(RegExp(r'[-+]')).first;
    final parts = core.split('.');
    final nums = <int>[];
    for (final p in parts) {
      final match = RegExp(r'^\d+').firstMatch(p.trim());
      nums.add(match != null ? int.parse(match.group(0)!) : 0);
    }
    while (nums.length < 3) {
      nums.add(0);
    }
    return nums;
  }

  static bool _isRemoteNewer(String remoteTag, String currentVersion) {
    final r = _parseSemver(remoteTag);
    final c = _parseSemver(currentVersion);
    final len = r.length > c.length ? r.length : c.length;
    for (var i = 0; i < len; i++) {
      final rv = i < r.length ? r[i] : 0;
      final cv = i < c.length ? c[i] : 0;
      if (rv > cv) return true;
      if (rv < cv) return false;
    }
    return false;
  }

  void _showSnack(String message) {
    if (!mounted) return;
    if (Scaffold.maybeOf(context) != null) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(message),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 3),
        ),
      );
    }
  }

  Future<void> _openExternalUrl(String rawUrl) async {
    final uri = Uri.tryParse(rawUrl);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      _showSnack('无效的链接地址');
      return;
    }
    try {
      final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!ok) {
        _showSnack('无法打开浏览器');
      }
    } catch (_) {
      _showSnack('无法打开浏览器');
    }
  }

  Future<void> _copyVersionInfo() async {
    final service = SuwayomiService.instance;
    final backend = service.status.connected
        ? 'Suwayomi ${service.status.version.isNotEmpty ? service.status.version : "已连接"}'
        : 'Suwayomi 未连接';
    final text = [
      'Yomihime v$kYomihimeVersion',
      '系统：${Platform.operatingSystem} (${Platform.operatingSystemVersion})',
      '后端：$backend',
      'GitHub：$_githubUrl',
    ].join('\n');
    await Clipboard.setData(ClipboardData(text: text));
    _showSnack('已复制版本信息');
  }

  Future<void> _checkForUpdates() async {
    if (_checkingUpdate) return;
    final parsed = _parseGithubRepo(_githubUrl);
    if (parsed == null) {
      _showSnack('GitHub 仓库地址无效，请先修改');
      return;
    }
    setState(() {
      _checkingUpdate = true;
      _lastCheckSummary = null;
    });
    final apiUrl =
        'https://api.github.com/repos/${parsed.owner}/${parsed.repo}/releases/latest';
    try {
      final dio = Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 10),
          headers: const {
            'Accept': 'application/vnd.github+json',
            'User-Agent': 'Yomihime/$kYomihimeVersion',
          },
        ),
      );
      final resp = await dio.get<Map<String, dynamic>>(apiUrl);
      final data = resp.data;
      if (!mounted) return;
      if (data == null) {
        setState(() => _lastCheckSummary = '未获取到版本信息');
        _showSnack('检查更新失败，未获取到响应数据');
        return;
      }
      final tagName = (data['tag_name'] as String?)?.trim() ?? '';
      final htmlUrl =
          (data['html_url'] as String?)?.trim() ?? '$_githubUrl/releases';
      final body = (data['body'] as String?)?.trim() ?? '';
      final publishedAt = (data['published_at'] as String?)?.trim() ?? '';
      if (tagName.isEmpty) {
        setState(() => _lastCheckSummary = '仓库暂无有效版本标签');
        _showSnack('该仓库暂未发布有效 Release');
        return;
      }
      if (_isRemoteNewer(tagName, kYomihimeVersion)) {
        setState(() => _lastCheckSummary = '发现新版本 $tagName');
        await _showUpdateDialog(
          tagName: tagName,
          htmlUrl: htmlUrl,
          body: body,
          publishedAt: publishedAt,
        );
      } else {
        setState(() => _lastCheckSummary = '当前已是最新版本');
        _showSnack('当前已是最新版本 (v$kYomihimeVersion)');
      }
    } on DioException catch (e) {
      if (!mounted) return;
      if (e.response?.statusCode == 404) {
        setState(() => _lastCheckSummary = '该仓库暂未发布 Release');
        _showSnack('该仓库暂未发布 Release');
      } else {
        setState(() => _lastCheckSummary = '检查更新失败');
        _showSnack('检查更新失败，请检查网络或仓库地址');
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _lastCheckSummary = '检查更新失败');
      _showSnack('检查更新失败，请检查网络或仓库地址');
    } finally {
      if (mounted) {
        setState(() => _checkingUpdate = false);
      }
    }
  }

  Future<void> _showUpdateDialog({
    required String tagName,
    required String htmlUrl,
    required String body,
    required String publishedAt,
  }) async {
    final dateText =
        publishedAt.length >= 10 ? publishedAt.substring(0, 10) : publishedAt;
    await showBlurredDialog<void>(
      context: context,
      builder: (dialogCtx) {
        final colors = Theme.of(dialogCtx).colorScheme;
        return AlertDialog(
          title: Row(
            children: [
              Icon(Icons.new_releases_rounded, color: colors.primary),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  '发现新版本 $tagName',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          content: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: 460,
              maxHeight: MediaQuery.sizeOf(dialogCtx).height * 0.55,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    dateText.isNotEmpty
                        ? '当前版本 v$kYomihimeVersion · 发布于 $dateText'
                        : '当前版本 v$kYomihimeVersion',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: colors.surfaceContainerHighest.withValues(alpha: .5),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      body.isNotEmpty ? body : '暂无更新说明。',
                      style: const TextStyle(fontSize: 13, height: 1.5),
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogCtx).pop(),
              child: const Text('稍后'),
            ),
            FilledButton.icon(
              onPressed: () {
                Navigator.of(dialogCtx).pop();
                _openExternalUrl(htmlUrl);
              },
              icon: const Icon(Icons.open_in_new_rounded, size: 16),
              label: const Text('前往下载'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _showEditGithubDialog() async {
    final controller = TextEditingController(text: _githubUrl);
    String? errorText;
    final result = await showBlurredDialog<String>(
      context: context,
      builder: (dialogCtx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            return AlertDialog(
              title: const Text('修改 GitHub 仓库地址'),
              content: SizedBox(
                width: math.min(420.0, MediaQuery.sizeOf(ctx).width - 64.0),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextField(
                      controller: controller,
                      autofocus: true,
                      decoration: InputDecoration(
                        labelText: '仓库 URL',
                        hintText: kDefaultYomihimeGithubUrl,
                        errorText: errorText,
                        border: const OutlineInputBorder(),
                      ),
                      onChanged: (_) {
                        if (errorText != null) {
                          setDialogState(() => errorText = null);
                        }
                      },
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '支持标准 GitHub 仓库地址，用于检查 Releases 更新。',
                      style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () =>
                      Navigator.of(dialogCtx).pop(kDefaultYomihimeGithubUrl),
                  child: const Text('恢复默认'),
                ),
                TextButton(
                  onPressed: () => Navigator.of(dialogCtx).pop(),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () {
                    final input = controller.text.trim();
                    if (_parseGithubRepo(input) == null) {
                      setDialogState(() => errorText = '请输入有效的 GitHub 仓库地址');
                      return;
                    }
                    Navigator.of(dialogCtx).pop(input);
                  },
                  child: const Text('保存'),
                ),
              ],
            );
          },
        );
      },
    );
    controller.dispose();
    if (result != null && mounted) {
      await _saveGithubUrl(result);
      _showSnack('已更新仓库地址');
    }
  }

  Widget _buildSectionHeader(String title, ColorScheme colors) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
          color: colors.primary,
          letterSpacing: 0.3,
        ),
      ),
    );
  }

  Widget _buildCard(List<Widget> children) {
    final colors = Theme.of(context).colorScheme;
    final isAmoled = colors.surface == Colors.black;
    final dividerColor =
        colors.outlineVariant.withValues(alpha: isAmoled ? .42 : .30);
    return Material(
      color: isAmoled ? const Color(0xFF0E0E12) : colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: colors.outlineVariant.withValues(alpha: isAmoled ? .58 : .38),
          width: 0.8,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0)
              Divider(
                height: 1,
                thickness: 0.6,
                indent: 56,
                color: dividerColor,
              ),
            children[i],
          ],
        ],
      ),
    );
  }

  List<Widget> _buildSections() {
    final colors = Theme.of(context).colorScheme;
    final isAmoled = colors.surface == Colors.black;
    final service = SuwayomiService.instance;
    final versionSubtitle = service.status.connected &&
            service.status.version.isNotEmpty
        ? 'v$kYomihimeVersion · Windows x64 · Suwayomi ${service.status.version}'
        : 'v$kYomihimeVersion · Windows x64';

    return [
      Center(
        child: Column(
          children: [
            Container(
              width: 84,
              height: 84,
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: isAmoled
                    ? const Color(0xFF14141A)
                    : colors.surfaceContainer,
                borderRadius: BorderRadius.circular(22),
                border: Border.all(
                  color: colors.outlineVariant
                      .withValues(alpha: isAmoled ? .55 : .35),
                  width: 0.8,
                ),
                boxShadow: [
                  BoxShadow(
                    color:
                        colors.primary.withValues(alpha: isAmoled ? .18 : .10),
                    blurRadius: 20,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: const Image(
                  image: AssetImage('images/app_icon_no_bg.png'),
                  filterQuality: FilterQuality.medium,
                  fit: BoxFit.contain,
                ),
              ),
            ),
            const SizedBox(height: 14),
            const Text(
              'Yomihime',
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.2,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Windows 桌面漫画阅读器',
              style: TextStyle(
                fontSize: 13,
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: 10),
      _buildSectionHeader('版本与更新', colors),
      _buildCard([
        ListTile(
          leading: const Icon(Icons.info_outline_rounded),
          title: const Text('版本'),
          subtitle: Text(versionSubtitle),
          trailing: const Icon(Icons.copy_rounded, size: 18),
          onTap: _copyVersionInfo,
        ),
        ListTile(
          leading: const Icon(Icons.system_update_alt_rounded),
          title: const Text('检查更新'),
          subtitle: Text(
            _checkingUpdate
                ? '正在联系 GitHub Releases…'
                : (_lastCheckSummary ?? '通过 GitHub Releases 检查新版本'),
          ),
          trailing: _checkingUpdate
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.chevron_right_rounded),
          onTap: _checkingUpdate ? null : _checkForUpdates,
        ),
        ListTile(
          leading: const Icon(Icons.history_rounded),
          title: const Text('更新日志'),
          subtitle: const Text('查看版本发布记录'),
          trailing: const Icon(Icons.open_in_new_rounded, size: 18),
          onTap: () => _openExternalUrl('$_githubUrl/releases'),
        ),
      ]),
      _buildSectionHeader('项目与开源', colors),
      _buildCard([
        ListTile(
          leading: const Icon(Icons.code_rounded),
          title: const Text('GitHub 仓库'),
          subtitle: Text(
            _githubUrl,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: IconButton(
            tooltip: '修改仓库地址',
            icon: const Icon(Icons.edit_outlined, size: 18),
            onPressed: _showEditGithubDialog,
          ),
          onTap: () => _openExternalUrl(_githubUrl),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.favorite_outline_rounded,
                    size: 20,
                    color: colors.onSurfaceVariant,
                  ),
                  const SizedBox(width: 16),
                  const Text(
                    '上游致谢',
                    style: TextStyle(fontSize: 15),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Padding(
                padding: const EdgeInsets.only(left: 36),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    ActionChip(
                      avatar: const Icon(Icons.open_in_new_rounded, size: 15),
                      label: const Text('Komikku'),
                      onPressed: () => _openExternalUrl(_kKomikkuUrl),
                    ),
                    ActionChip(
                      avatar: const Icon(Icons.open_in_new_rounded, size: 15),
                      label: const Text('Suwayomi-Server'),
                      onPressed: () => _openExternalUrl(_kSuwayomiUrl),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        ListTile(
          leading: const Icon(Icons.description_outlined),
          title: const Text('开源许可'),
          subtitle: const Text('查看第三方组件许可证'),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () {
            showLicensePage(
              context: context,
              applicationName: 'Yomihime',
              applicationVersion: 'v$kYomihimeVersion',
              applicationIcon: const Padding(
                padding: EdgeInsets.all(8),
                child: Image(
                  width: 48,
                  height: 48,
                  image: AssetImage('images/app_icon_no_bg.png'),
                  filterQuality: FilterQuality.medium,
                ),
              ),
            );
          },
        ),
      ]),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final sections = _buildSections();
    if (widget.embedded) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(0, 12, 0, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: sections,
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(title: const Text('关于')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 20, 16, 32),
            children: sections,
          ),
        ),
      ),
    );
  }
}
