import 'dart:async';
import 'dart:convert';

import 'package:desktop_webview_window/desktop_webview_window.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/windows_webview.dart';
import 'package:pica_comic/network/http_client.dart';
import 'package:pica_comic/utils/show_blurred_dialog.dart';
import 'package:url_launcher/url_launcher.dart';

import 'suwayomi_service.dart';
import 'suwayomi_tracker_models.dart';

const _trackerNodes = '''
  trackers {
    nodes {
      id name icon isLoggedIn authUrl
      supportsTrackDeletion supportsReadingDates supportsPrivateTracking
      statuses { value name }
      scores
    }
  }
''';

const _mangaTracksQuery = '''
  query MangaTracks(\$id: Int!) {
    manga(id: \$id) {
      thumbnailUrl
      trackRecords {
        nodes {
          id mangaId trackerId remoteId libraryId title lastChapterRead
          totalChapters status score displayScore remoteUrl startDate
          finishDate private
        }
      }
    }
    $_trackerNodes
  }
''';

List<Map<String, dynamic>> _nodes(Object? connection) {
  final json = connection as Map<String, dynamic>;
  return (json['nodes'] as List).cast<Map<String, dynamic>>();
}

List<SuwayomiTracker> _readTrackers(Map<String, dynamic> data) =>
    _nodes(data['trackers']).map(SuwayomiTracker.fromJson).toList();

Future<Map<String, dynamic>> _mutate(
  String operation,
  String inputType,
  Map<String, dynamic> input,
  String selection,
) async {
  final data = await SuwayomiService.instance.client.execute(
    'mutation (\$input: $inputType!) { '
    '$operation(input: \$input) { $selection } }',
    variables: {'input': input},
  );
  final payload = data[operation] as Map<String, dynamic>?;
  if (payload == null) throw StateError('服务器未返回操作结果');
  return payload;
}

void _notify(BuildContext context, String message) {
  ScaffoldMessenger.maybeOf(context)
      ?.showSnackBar(SnackBar(content: Text(message)));
}

bool _isWebUrl(Uri uri) =>
    (uri.scheme == 'http' || uri.scheme == 'https') && uri.host.isNotEmpty;

bool _isOAuthCallback(String url, Uri? redirect) {
  final uri = Uri.tryParse(url);
  if (uri == null || !uri.hasScheme) return false;
  if (redirect != null &&
      uri.scheme == redirect.scheme &&
      uri.host == redirect.host &&
      uri.port == redirect.port &&
      uri.path == redirect.path &&
      redirect.queryParametersAll.entries.every(
        (entry) => entry.value.every(
          (value) =>
              uri.queryParametersAll[entry.key]?.contains(value) ?? false,
        ),
      )) {
    return true;
  }
  if (const {'tachiyomi', 'suwayomi', 'komikku', 'yomihime'}
      .contains(uri.scheme)) {
    return true;
  }
  final oauthResult = RegExp(r'(?:^|&)(?:code|access_token)=[^&]+');
  return _isWebUrl(uri) &&
      (uri.host == 'localhost' || uri.host == '127.0.0.1') &&
      (oauthResult.hasMatch(uri.query) || oauthResult.hasMatch(uri.fragment));
}

Future<void> _openExternal(String url) async {
  final raw = Uri.tryParse(url);
  if (raw == null || url.trim().isEmpty) throw const FormatException();
  final uri = raw.hasScheme || raw.hasAuthority
      ? raw
      : Uri.parse(SuwayomiService.instance.client.resolveUrl(url));
  if (!_isWebUrl(uri) ||
      !await launchUrl(uri, mode: LaunchMode.externalApplication)) {
    throw StateError('无法打开链接');
  }
}

String _number(double value) =>
    value == value.truncateToDouble() ? value.toStringAsFixed(0) : '$value';

class _TrackerImage extends StatelessWidget {
  const _TrackerImage(this.path, {this.cover = false});

  final String? path;
  final bool cover;

  @override
  Widget build(BuildContext context) {
    final client = SuwayomiService.instance.client;
    final raw = Uri.tryParse(path ?? '');
    final url = raw != null && raw.hasAuthority && !raw.hasScheme
        ? Uri.parse(client.baseUrl).resolveUri(raw).toString()
        : client.resolveUrl(path);
    final uri = Uri.tryParse(url);
    final server = Uri.tryParse(client.baseUrl);
    final colors = Theme.of(context).colorScheme;
    final placeholder = ColoredBox(
      color: colors.surfaceContainerHighest,
      child: Icon(
        cover ? Icons.menu_book_outlined : Icons.insights_outlined,
        color: colors.onSurfaceVariant,
      ),
    );
    final customUa = SuwayomiService.instance.customUserAgent.trim();
    final imageHeaders = <String, String>{
      if (server != null && _isWebUrl(server) && uri != null && uri.origin == server.origin)
        ...client.authHeaders(),
      if (customUa.isNotEmpty) 'User-Agent': customUa,
    };
    return SizedBox(
      width: cover ? 48 : 36,
      height: cover ? 64 : 36,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: uri == null || !_isWebUrl(uri)
            ? placeholder
            : Image.network(
                url,
                headers: imageHeaders.isEmpty ? null : imageHeaders,
                fit: cover ? BoxFit.cover : BoxFit.contain,
                errorBuilder: (context, error, stackTrace) => placeholder,
              ),
      ),
    );
  }
}

abstract class _TrackerPageState<T extends StatefulWidget> extends State<T> {
  bool _busy = false;
  bool _loaded = false;

  Future<void> _fetch();

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _run(
    String label,
    Future<void> Function() action, {
    String? failure,
  }) async {
    if (_busy || !mounted) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (error) {
      if (mounted) _notify(context, failure ?? '$label失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _reload() => _run('加载追踪数据', () async {
        await _fetch();
        _loaded = true;
      });

  Future<void> _refreshAfterChange(String label) async {
    try {
      await _fetch();
      if (mounted) _notify(context, '$label成功');
    } catch (error) {
      _loaded = false;
      if (mounted) _notify(context, '$label已完成，重新加载失败：$error');
    }
  }

  Widget _scaffold({
    required String title,
    required List<Widget> children,
  }) {
    return Scaffold(
      appBar: AppBar(
        title: Text(title),
        actions: [
          IconButton(
            onPressed: _busy ? null : _reload,
            icon: const Icon(Icons.refresh),
            tooltip: '重新加载',
          ),
        ],
      ),
      body: !_loaded
          ? Center(
              child: _busy
                  ? const CircularProgressIndicator()
                  : FilledButton.tonal(
                      onPressed: _reload,
                      child: const Text('重试'),
                    ),
            )
          : Column(
              children: [
                if (_busy) const LinearProgressIndicator(),
                Expanded(
                  child: RefreshIndicator(
                    onRefresh: _reload,
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final inset = ((constraints.maxWidth - 760) / 2)
                            .clamp(16.0, double.infinity);
                        return ListView(
                          physics: const AlwaysScrollableScrollPhysics(),
                          padding: EdgeInsets.fromLTRB(inset, 14, inset, 24),
                          children: children,
                        );
                      },
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}

class SuwayomiTrackersSettingsPage extends StatefulWidget {
  const SuwayomiTrackersSettingsPage({super.key});

  @override
  State<SuwayomiTrackersSettingsPage> createState() =>
      _SuwayomiTrackersSettingsPageState();
}

class _SuwayomiTrackersSettingsPageState
    extends _TrackerPageState<SuwayomiTrackersSettingsPage> {
  List<SuwayomiTracker> _trackers = const [];
  Webview? _oauthWindow;
  WindowsWebViewWindow? _windowsOAuthWindow;
  bool _oauthWindowClosed = true;
  bool _oauthWindowClosing = false;
  bool _authorizing = false;

  void _closeOAuthWindow() {
    final winWindow = _windowsOAuthWindow;
    if (winWindow != null && !_oauthWindowClosed && !_oauthWindowClosing) {
      _oauthWindowClosing = true;
      unawaited(winWindow.closeWindow().catchError((_) {
        _oauthWindowClosing = false;
      }));
      return;
    }
    final window = _oauthWindow;
    if (window == null || _oauthWindowClosed || _oauthWindowClosing) return;
    _oauthWindowClosing = true;
    try {
      // Stop the plugin's deferred navigation checks before requesting close.
      window.setOnNavigation(null);
      window.close();
    } catch (_) {
      _oauthWindowClosing = false;
    }
  }

  @override
  void dispose() {
    _closeOAuthWindow();
    super.dispose();
  }

  @override
  Future<void> _fetch() async {
    final data = await SuwayomiService.instance.client.execute(
      'query TrackerSettings { $_trackerNodes }',
    );
    _trackers = _readTrackers(data);
  }

  Future<String?> _captureOAuth(
    SuwayomiTracker tracker,
    String authUrl,
    Uri? redirect,
  ) async {
    final uri = Uri.tryParse(authUrl);
    if (uri == null || !_isWebUrl(uri)) throw const FormatException();
    final title = '登录 ${tracker.name}';
    switch (defaultTargetPlatform) {
      case TargetPlatform.windows:
        if (kIsWeb || !await isWindowsWebViewAvailable()) {
          throw UnsupportedError('WebView');
        }
        if (!mounted) return null;
        final proxy = sanitizeWebViewProxy(await getProxy());
        if (!mounted) return null;
        final userDataFolder = '${App.dataPath}\\webview_oauth';
        ensureWebViewDataFolder(userDataFolder);
        var handled = false;
        var windowClosed = false;
        String? callback;
        final result = Completer<String?>();
        Timer? poll;
        var polling = false;

        Future<void> capture(String? url) async {
          if (url == null || handled || windowClosed || _oauthWindowClosing) {
            return;
          }
          if (url.startsWith('"') && url.endsWith('"')) {
            try {
              url = jsonDecode(url) as String;
            } on FormatException {
              return;
            }
          }
          if (url == authUrl || !_isOAuthCallback(url, redirect)) return;
          handled = true;
          callback = url;
          poll?.cancel();
          await Future<void>.delayed(const Duration(milliseconds: 200));
          if (!windowClosed) _closeOAuthWindow();
        }

        final customUa = SuwayomiService.instance.customUserAgent.trim();
        final window = await WindowsWebViewWindow.open(
          url: authUrl,
          userDataFolder: userDataFolder,
          title: title,
          proxy: proxy,
          userAgent: customUa.isNotEmpty ? customUa : null,
          onUrlChanged: (url) => unawaited(capture(url)),
        );
        _windowsOAuthWindow = window;
        _oauthWindowClosed = false;
        _oauthWindowClosing = false;
        unawaited(window.onClose.then((_) {
          windowClosed = true;
          _oauthWindowClosed = true;
          poll?.cancel();
          if (!result.isCompleted) {
            result.complete(callback);
          }
        }));

        try {
          if (!mounted) {
            _closeOAuthWindow();
            return await result.future;
          }
          poll = Timer.periodic(const Duration(milliseconds: 500), (_) async {
            if (handled || windowClosed || _oauthWindowClosing || polling) {
              return;
            }
            polling = true;
            try {
              final url = await window.evaluateJavaScript('location.href');
              unawaited(capture(url));
            } catch (_) {
              // Navigation or window shutdown can interrupt script evaluation.
            } finally {
              polling = false;
            }
          });
          return await result.future;
        } finally {
          poll?.cancel();
          _windowsOAuthWindow = null;
        }
      case TargetPlatform.macOS:
      case TargetPlatform.linux:
        if (kIsWeb || !await WebviewWindow.isWebviewAvailable()) {
          throw UnsupportedError('WebView');
        }
        if (!mounted) return null;
        final proxy = sanitizeWebViewProxy(await getProxy());
        if (!mounted) return null;
        final window = await WebviewWindow.create(
          configuration: CreateConfiguration(
            title: title,
            userDataFolderWindows: '${App.dataPath}\\webview_oauth',
            proxy: proxy,
          ),
        );
        _oauthWindow = window;
        _oauthWindowClosed = false;
        _oauthWindowClosing = false;
        var handled = false;
        var windowClosed = false;
        String? callback;
        final result = Completer<String?>();
        Timer? poll;
        var polling = false;
        unawaited(window.onClose.then((_) {
          windowClosed = true;
          _oauthWindowClosed = true;
          poll?.cancel();
          result.complete(callback);
        }));

        Future<void> capture(String? url) async {
          if (url == null || handled || windowClosed || _oauthWindowClosing) {
            return;
          }
          if (url.startsWith('"') && url.endsWith('"')) {
            try {
              url = jsonDecode(url) as String;
            } on FormatException {
              return;
            }
          }
          if (url == authUrl || !_isOAuthCallback(url, redirect)) return;
          handled = true;
          callback = url;
          poll?.cancel();
          await Future<void>.delayed(const Duration(milliseconds: 200));
          if (!windowClosed) _closeOAuthWindow();
        }

        try {
          if (!mounted) {
            _closeOAuthWindow();
            return await result.future;
          }
          window.setOnNavigation((url) => unawaited(capture(url)));
          window.launch(authUrl, triggerOnUrlRequestEvent: false);
          poll = Timer.periodic(const Duration(milliseconds: 500), (_) async {
            if (handled || windowClosed || _oauthWindowClosing || polling) {
              return;
            }
            polling = true;
            try {
              final url = await window.evaluateJavaScript('location.href');
              unawaited(capture(url));
            } catch (_) {
              // Navigation or window shutdown can interrupt script evaluation.
            } finally {
              polling = false;
            }
          });
          return await result.future;
        } finally {
          poll?.cancel();
          _oauthWindow = null;
        }
      case TargetPlatform.android:
      case TargetPlatform.iOS:
        if (kIsWeb) throw UnsupportedError('WebView');
        var captured = false;
        return Navigator.of(context).push<String>(
          MaterialPageRoute(
            builder: (webContext) {
              bool capture(WebUri? url) {
                final value = url?.toString();
                if (value == null ||
                    value == authUrl ||
                    !_isOAuthCallback(value, redirect)) {
                  return false;
                }
                if (!captured &&
                    webContext.mounted &&
                    ModalRoute.of(webContext)?.isCurrent == true) {
                  captured = true;
                  Navigator.of(webContext).pop(value);
                }
                return true;
              }

              return Scaffold(
                appBar: AppBar(title: Text(title)),
                body: InAppWebView(
                  initialUrlRequest: URLRequest(url: WebUri(authUrl)),
                  initialSettings: InAppWebViewSettings(
                    useShouldOverrideUrlLoading: true,
                  ),
                  shouldOverrideUrlLoading: (_, action) async =>
                      action.isForMainFrame && capture(action.request.url)
                          ? NavigationActionPolicy.CANCEL
                          : NavigationActionPolicy.ALLOW,
                  onUpdateVisitedHistory: (_, url, isReload) => capture(url),
                ),
              );
            },
          ),
        );
      case TargetPlatform.fuchsia:
        throw UnsupportedError('WebView');
    }
  }

  Future<void> _login(SuwayomiTracker tracker) async {
    if (_authorizing || _busy) return;
    final client = SuwayomiService.instance.client;
    final authUrl = tracker.authUrl?.trim();
    setState(() => _authorizing = true);
    try {
      if (authUrl == null || authUrl.isEmpty) {
        await _loginForm(tracker);
        return;
      }
      final redirectUrl =
          Uri.tryParse(authUrl)?.queryParameters['redirect_uri'];
      final redirect = redirectUrl == null ? null : Uri.tryParse(redirectUrl);
      String? feedback;
      while (identical(client, SuwayomiService.instance.client)) {
        if (!mounted) return;
        final automatic = await showBlurredDialog<bool>(
          context: context,
          barrierAlpha: 0.25,
          builder: (dialogContext) => AlertDialog(
            title: Text('登录 ${tracker.name}'),
            content: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (feedback != null) Text(feedback),
                if (redirectUrl != null) SelectableText('回调地址：$redirectUrl'),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('手动粘贴回调地址 / 系统浏览器'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('应用内登录'),
              ),
            ],
          ),
        );
        if (!mounted ||
            automatic == null ||
            !identical(client, SuwayomiService.instance.client)) {
          return;
        }
        if (!automatic) {
          await _loginForm(tracker, authUrl: authUrl, redirectUrl: redirectUrl);
          return;
        }
        String? callback;
        try {
          callback = await _captureOAuth(tracker, authUrl, redirect);
        } catch (_) {
          feedback = '无法打开应用内 WebView，请使用系统浏览器。';
          continue;
        }
        if (callback != null) {
          if (!mounted || !identical(client, SuwayomiService.instance.client)) {
            return;
          }
          await _changeLogin(
            tracker,
            'loginTrackerOAuth',
            'LoginTrackerOAuthInput',
            {'callbackUrl': callback},
            loggedIn: true,
          );
          return;
        }
        feedback = '授权窗口已关闭，未捕获到回调地址。';
      }
    } finally {
      if (mounted) setState(() => _authorizing = false);
    }
  }

  Future<void> _loginForm(
    SuwayomiTracker tracker, {
    String? authUrl,
    String? redirectUrl,
  }) async {
    final client = SuwayomiService.instance.client;
    final usesOAuth = authUrl != null;
    final formKey = GlobalKey<FormState>();
    var username = '';
    var password = '';
    var callbackUrl = '';
    String? feedback;

    final confirmed = await showBlurredDialog<bool>(
      context: context,
      barrierAlpha: 0.25,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text('登录 ${tracker.name}'),
          content: SizedBox(
            width: 420,
            child: Form(
              key: formKey,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (usesOAuth) ...[
                      const Text('在浏览器中授权后，将完整的回调地址粘贴到下方。'),
                      const SizedBox(height: 12),
                      if (redirectUrl != null)
                        SelectableText('回调地址：$redirectUrl'),
                      Wrap(
                        spacing: 8,
                        children: [
                          TextButton.icon(
                            icon: const Icon(Icons.open_in_new),
                            label: const Text('在系统浏览器中打开'),
                            onPressed: () async {
                              try {
                                await _openExternal(authUrl);
                              } catch (_) {
                                if (context.mounted) {
                                  setDialogState(() => feedback = '无法打开授权链接');
                                }
                              }
                            },
                          ),
                          TextButton.icon(
                            icon: const Icon(Icons.copy_outlined),
                            label: const Text('复制链接'),
                            onPressed: () async {
                              String message;
                              try {
                                await Clipboard.setData(
                                    ClipboardData(text: authUrl));
                                message = '已复制授权链接';
                              } catch (_) {
                                message = '无法复制授权链接';
                              }
                              if (context.mounted) {
                                setDialogState(() => feedback = message);
                              }
                            },
                          ),
                        ],
                      ),
                      if (feedback != null) Text(feedback!),
                      const SizedBox(height: 12),
                      TextFormField(
                        decoration: const InputDecoration(labelText: '回调地址'),
                        keyboardType: TextInputType.url,
                        autocorrect: false,
                        enableSuggestions: false,
                        validator: (value) =>
                            (value ?? '').trim().isEmpty ? '请粘贴回调地址' : null,
                        onSaved: (value) => callbackUrl = value!.trim(),
                      ),
                    ] else ...[
                      TextFormField(
                        autofocus: true,
                        decoration: const InputDecoration(labelText: '账号'),
                        textInputAction: TextInputAction.next,
                        autocorrect: false,
                        validator: (value) =>
                            (value ?? '').trim().isEmpty ? '请输入账号' : null,
                        onSaved: (value) => username = value!.trim(),
                      ),
                      const SizedBox(height: 12),
                      TextFormField(
                        decoration: const InputDecoration(labelText: '密码'),
                        obscureText: true,
                        autocorrect: false,
                        enableSuggestions: false,
                        validator: (value) =>
                            (value ?? '').isEmpty ? '请输入密码' : null,
                        onSaved: (value) => password = value!,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () {
                final form = formKey.currentState!;
                if (!form.validate()) return;
                form.save();
                Navigator.pop(dialogContext, true);
              },
              child: const Text('登录'),
            ),
          ],
        ),
      ),
    );
    if (!mounted ||
        confirmed != true ||
        !identical(client, SuwayomiService.instance.client)) {
      return;
    }
    await _changeLogin(
      tracker,
      usesOAuth ? 'loginTrackerOAuth' : 'loginTrackerCredentials',
      usesOAuth ? 'LoginTrackerOAuthInput' : 'LoginTrackerCredentialsInput',
      usesOAuth
          ? {'callbackUrl': callbackUrl}
          : {'username': username, 'password': password},
      loggedIn: true,
    );
  }

  Future<void> _changeLogin(
    SuwayomiTracker tracker,
    String operation,
    String inputType,
    Map<String, dynamic> fields, {
    required bool loggedIn,
  }) async {
    final label = loggedIn ? '登录' : '退出登录';
    await _run(label, () async {
      final payload = await _mutate(
        operation,
        inputType,
        {'trackerId': tracker.id, ...fields},
        'isLoggedIn',
      );
      if (payload['isLoggedIn'] != loggedIn) {
        throw StateError('服务器返回的登录状态与操作不符');
      }
      await _refreshAfterChange(label);
    }, failure: loggedIn ? '登录失败，请检查登录信息后重试' : null);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final isAmoled = colors.surface == Colors.black;
    final isDark = colors.brightness == Brightness.dark;
    return _scaffold(
      title: '追踪服务',
      children: [
        if (_trackers.isEmpty)
          const Card(
            elevation: 0,
            child: ListTile(title: Text('暂无追踪服务')),
          ),
        for (final tracker in _trackers)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Card(
              margin: EdgeInsets.zero,
              elevation: 0,
              color: isAmoled
                  ? const Color(0xFF0B0B0E)
                  : colors.surfaceContainerLow,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: BorderSide(
                  color: tracker.isLoggedIn
                      ? colors.primary.withValues(alpha: isAmoled ? .42 : .28)
                      : colors.outlineVariant
                          .withValues(alpha: isAmoled ? .60 : .40),
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: ListTile(
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                leading: Container(
                  width: 44,
                  height: 44,
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: isAmoled
                        ? const Color(0xFF141418)
                        : colors.surfaceContainer,
                    borderRadius: BorderRadius.circular(11),
                    border: Border.all(
                      color: colors.outlineVariant
                          .withValues(alpha: isAmoled ? .45 : .28),
                    ),
                  ),
                  child: _TrackerImage(tracker.icon),
                ),
                title: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      tracker.name,
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                    ),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        color: tracker.isLoggedIn
                            ? (isDark
                                ? const Color(0xFF103C29)
                                : const Color(0xFFD0F8DE))
                            : colors.surfaceContainerHighest,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 6,
                              height: 6,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: tracker.isLoggedIn
                                    ? (isDark
                                        ? const Color(0xFFA4F4C3)
                                        : const Color(0xFF075631))
                                    : colors.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(width: 5),
                            Text(
                              tracker.isLoggedIn ? '已登录' : '未登录',
                              style: Theme.of(context)
                                  .textTheme
                                  .labelSmall
                                  ?.copyWith(
                                    fontWeight: FontWeight.w600,
                                    color: tracker.isLoggedIn
                                        ? (isDark
                                            ? const Color(0xFFA4F4C3)
                                            : const Color(0xFF075631))
                                        : colors.onSurfaceVariant,
                                  ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                trailing: tracker.isLoggedIn
                    ? OutlinedButton(
                        onPressed: _busy || _authorizing
                            ? null
                            : () => _changeLogin(
                                  tracker,
                                  'logoutTracker',
                                  'LogoutTrackerInput',
                                  const {},
                                  loggedIn: false,
                                ),
                        child: const Text('退出登录'),
                      )
                    : FilledButton.tonal(
                        onPressed:
                            _busy || _authorizing ? null : () => _login(tracker),
                        child: const Text('登录'),
                      ),
              ),
            ),
          ),
      ],
    );
  }
}

class SuwayomiMangaTrackPage extends StatefulWidget {
  const SuwayomiMangaTrackPage({
    super.key,
    required this.mangaId,
    required this.mangaTitle,
  });

  final int mangaId;
  final String mangaTitle;

  @override
  State<SuwayomiMangaTrackPage> createState() => _SuwayomiMangaTrackPageState();
}

enum _TrackAction { refresh, edit, open, unbind }

class _SuwayomiMangaTrackPageState
    extends _TrackerPageState<SuwayomiMangaTrackPage> {
  List<SuwayomiTrackRecord> _records = const [];
  Map<int, SuwayomiTracker> _trackers = const {};
  String? _thumbnailUrl;

  @override
  Future<void> _fetch() async {
    final data = await SuwayomiService.instance.client.execute(
      _mangaTracksQuery,
      variables: {'id': widget.mangaId},
    );
    final manga = data['manga'] as Map<String, dynamic>?;
    if (manga == null) throw StateError('找不到漫画');
    final records = _nodes(manga['trackRecords'])
        .map(SuwayomiTrackRecord.fromJson)
        .toList();
    final trackers = _readTrackers(data);
    _records = records;
    _trackers = {for (final tracker in trackers) tracker.id: tracker};
    _thumbnailUrl = manga['thumbnailUrl'] as String?;
  }

  Future<void> _changeTrack(
    String label,
    String operation,
    String inputType,
    Map<String, dynamic> input, {
    String selection = 'trackRecord { id }',
  }) =>
      _run(label, () async {
        await _mutate(operation, inputType, input, selection);
        await _refreshAfterChange(label);
      });

  String _statusLabel(int status, SuwayomiTracker? tracker) {
    for (final option in tracker?.statuses ?? const <SuwayomiTrackerStatus>[]) {
      if (option.value == status) return option.label;
    }
    return '未知状态（$status）';
  }

  Future<void> _edit(
    SuwayomiTrackRecord record,
    SuwayomiTracker tracker,
  ) async {
    final formKey = GlobalKey<FormState>();
    final statuses = {
      for (final status in tracker.statuses) status.value: status.label
    };
    final scores = tracker.scores.toSet();
    var status = statuses.containsKey(record.status) ? record.status : null;
    var score =
        scores.contains(record.displayScore) ? record.displayScore : null;
    var chapter = record.lastChapterRead;
    var isPrivate = record.isPrivate;
    final confirmed = await showBlurredDialog<bool>(
      context: context,
      barrierAlpha: 0.25,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text('编辑 ${tracker.name} 追踪'),
          content: SizedBox(
            width: 360,
            child: Form(
              key: formKey,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    DropdownButtonFormField<int>(
                      initialValue: status,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: '阅读状态'),
                      hint: Text(_statusLabel(record.status, tracker)),
                      items: [
                        for (final option in statuses.entries)
                          DropdownMenuItem(
                              value: option.key, child: Text(option.value)),
                      ],
                      onChanged:
                          statuses.isEmpty ? null : (value) => status = value,
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      initialValue: _number(record.lastChapterRead),
                      decoration: const InputDecoration(labelText: '已读至第几话'),
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      validator: (value) {
                        final number = double.tryParse(value?.trim() ?? '');
                        return number == null || !number.isFinite || number < 0
                            ? '请输入大于或等于 0 的数字'
                            : null;
                      },
                      onSaved: (value) => chapter = double.parse(value!.trim()),
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String>(
                      initialValue: score,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: '评分'),
                      hint: Text(record.displayScore.isEmpty
                          ? '未评分'
                          : record.displayScore),
                      items: [
                        for (final option in scores)
                          DropdownMenuItem(
                            value: option,
                            child: Text(option.isEmpty ? '未评分' : option),
                          ),
                      ],
                      onChanged:
                          scores.isEmpty ? null : (value) => score = value,
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('私人追踪'),
                      subtitle: tracker.supportsPrivateTracking
                          ? null
                          : const Text('此服务不支持修改可见性'),
                      value: isPrivate,
                      onChanged: tracker.supportsPrivateTracking
                          ? (value) => setDialogState(() => isPrivate = value)
                          : null,
                    ),
                  ],
                ),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () {
                final form = formKey.currentState!;
                if (!form.validate()) return;
                form.save();
                Navigator.pop(dialogContext, true);
              },
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || confirmed != true) return;
    final input = <String, dynamic>{
      'recordId': record.id,
      if (status != null && status != record.status) 'status': status,
      if (chapter != record.lastChapterRead) 'lastChapterRead': chapter,
      if (score != null && score != record.displayScore) 'scoreString': score,
      if (tracker.supportsPrivateTracking && isPrivate != record.isPrivate)
        'private': isPrivate,
    };
    if (input.length == 1) return;
    await _changeTrack('保存追踪', 'updateTrack', 'UpdateTrackInput', input);
  }

  Future<void> _unbind(
    SuwayomiTrackRecord record,
    SuwayomiTracker? tracker,
  ) async {
    final canDeleteRemote =
        tracker?.supportsTrackDeletion == true && tracker?.isLoggedIn == true;
    var deleteRemote = false;
    final confirmed = await showBlurredDialog<bool>(
      context: context,
      barrierAlpha: 0.25,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('解绑追踪'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('确定解绑《${record.title}》的追踪记录？'),
              if (canDeleteRemote)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('同时删除远程追踪记录'),
                  value: deleteRemote,
                  onChanged: (value) =>
                      setDialogState(() => deleteRemote = value ?? false),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('解绑'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || confirmed != true) return;
    await _changeTrack('解绑', 'unbindTrack', 'UnbindTrackInput', {
      'recordId': record.id,
      'deleteRemoteTrack': deleteRemote,
    });
  }

  Future<void> _bind(SuwayomiTracker tracker) async {
    final result = await showBlurredDialog<SuwayomiTrackSearch>(
      context: context,
      barrierAlpha: 0.25,
      builder: (_) => _TrackerSearchDialog(
        tracker: tracker,
        initialQuery: widget.mangaTitle,
      ),
    );
    if (!mounted || result == null) return;
    await _changeTrack('绑定追踪', 'bindTrack', 'BindTrackInput', {
      'mangaId': widget.mangaId,
      'trackerId': tracker.id,
      'remoteId': result.remoteId,
    });
  }

  Future<void> _recordAction(
    _TrackAction action,
    SuwayomiTrackRecord record,
    SuwayomiTracker? tracker,
  ) async {
    switch (action) {
      case _TrackAction.refresh:
        await _changeTrack('刷新远程', 'fetchTrack', 'FetchTrackInput', {
          'recordId': record.id,
        });
      case _TrackAction.edit:
        if (tracker != null) await _edit(record, tracker);
      case _TrackAction.open:
        await _run(
          '打开链接',
          () => _openExternal(record.remoteUrl),
          failure: '无法在浏览器中打开链接',
        );
      case _TrackAction.unbind:
        await _unbind(record, tracker);
    }
  }

  Widget _recordTile(SuwayomiTrackRecord record) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isAmoled = colors.surface == Colors.black;
    final tracker = _trackers[record.trackerId];
    final loggedIn = tracker?.isLoggedIn == true;
    final lastChapter = _number(record.lastChapterRead);
    final progress = record.totalChapters > 0
        ? '$lastChapter / ${record.totalChapters} 话'
        : '$lastChapter 话';
    final score = record.displayScore.isEmpty ? '未评分' : record.displayScore;
    Widget chip(String text, {bool highlight = false}) => DecoratedBox(
          decoration: BoxDecoration(
            color: highlight
                ? colors.primaryContainer.withValues(alpha: .75)
                : isAmoled
                    ? const Color(0xFF16161C)
                    : colors.surfaceContainerHighest.withValues(alpha: .8),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            child: Text(
              text,
              style: theme.textTheme.labelSmall?.copyWith(
                color: highlight
                    ? colors.onPrimaryContainer
                    : colors.onSurfaceVariant,
                fontWeight: highlight ? FontWeight.w600 : FontWeight.w500,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        );
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      elevation: 0,
      color: isAmoled ? const Color(0xFF0B0B0E) : colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: colors.outlineVariant.withValues(alpha: isAmoled ? .60 : .40),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        leading: _TrackerImage(_thumbnailUrl, cover: true),
        title: Text(
          record.title.isEmpty ? widget.mangaTitle : record.title,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              chip(tracker?.name ?? '追踪服务 ${record.trackerId}', highlight: true),
              chip(_statusLabel(record.status, tracker)),
              chip('进度 $progress'),
              chip('评分 $score'),
              chip(record.isPrivate ? '私人' : '公开'),
            ],
          ),
        ),
        trailing: PopupMenuButton<_TrackAction>(
          enabled: !_busy,
          tooltip: '追踪操作',
          onSelected: (action) => _recordAction(action, record, tracker),
          itemBuilder: (_) => [
            PopupMenuItem(
              value: _TrackAction.refresh,
              enabled: loggedIn,
              child: const Text('刷新远程'),
            ),
            PopupMenuItem(
              value: _TrackAction.edit,
              enabled: loggedIn,
              child: const Text('编辑'),
            ),
            PopupMenuItem(
              value: _TrackAction.open,
              enabled: record.remoteUrl.isNotEmpty,
              child: const Text('打开链接'),
            ),
            const PopupMenuItem(value: _TrackAction.unbind, child: Text('解绑')),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final isAmoled = colors.surface == Colors.black;
    final bound = _records.map((record) => record.trackerId).toSet();
    final available = _trackers.values
        .where((tracker) => tracker.isLoggedIn && !bound.contains(tracker.id))
        .toList();
    return _scaffold(
      title: '漫画追踪',
      children: [
        Card(
          margin: const EdgeInsets.only(bottom: 12),
          elevation: 0,
          color: isAmoled ? const Color(0xFF0B0B0E) : colors.surfaceContainerLow,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(
              color:
                  colors.outlineVariant.withValues(alpha: isAmoled ? .60 : .40),
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Wrap(
              spacing: 12,
              runSpacing: 10,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  widget.mangaTitle,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                ),
                FilledButton.tonalIcon(
                  onPressed: _busy || _records.isEmpty
                      ? null
                      : () => _changeTrack(
                            '同步本地进度',
                            'trackProgress',
                            'TrackProgressInput',
                            {'mangaId': widget.mangaId},
                            selection: 'trackRecords { id }',
                          ),
                  icon: const Icon(Icons.sync, size: 18),
                  label: const Text('同步本地进度'),
                ),
              ],
            ),
          ),
        ),
        if (_records.isEmpty)
          Card(
            margin: const EdgeInsets.only(bottom: 10),
            elevation: 0,
            color:
                isAmoled ? const Color(0xFF0B0B0E) : colors.surfaceContainerLow,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(
                color: colors.outlineVariant
                    .withValues(alpha: isAmoled ? .50 : .32),
              ),
            ),
            child: const ListTile(
              leading: Icon(Icons.link_off_outlined),
              title: Text('尚未绑定追踪'),
            ),
          ),
        for (final record in _records) _recordTile(record),
        for (final tracker in available)
          Card(
            margin: const EdgeInsets.only(bottom: 10),
            elevation: 0,
            color:
                isAmoled ? const Color(0xFF0B0B0E) : colors.surfaceContainerLow,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(
                color: colors.outlineVariant
                    .withValues(alpha: isAmoled ? .60 : .40),
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: ListTile(
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
              leading: _TrackerImage(tracker.icon),
              title: Text(
                tracker.name,
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
              ),
              trailing: FilledButton.tonal(
                onPressed: _busy ? null : () => _bind(tracker),
                child: const Text('绑定追踪'),
              ),
            ),
          ),
        if (!_trackers.values.any((tracker) => tracker.isLoggedIn))
          Card(
            margin: EdgeInsets.zero,
            elevation: 0,
            color:
                isAmoled ? const Color(0xFF0B0B0E) : colors.surfaceContainerLow,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(
                color: colors.outlineVariant
                    .withValues(alpha: isAmoled ? .60 : .40),
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: ListTile(
              leading: const Icon(Icons.track_changes_outlined),
              title: const Text('请先登录追踪服务'),
              trailing: const Icon(Icons.chevron_right),
              onTap: _busy
                  ? null
                  : () async {
                      await Navigator.of(context).push<void>(
                        MaterialPageRoute(
                          builder: (_) => const SuwayomiTrackersSettingsPage(),
                        ),
                      );
                      if (mounted) await _reload();
                    },
            ),
          ),
      ],
    );
  }
}

class _TrackerSearchDialog extends StatefulWidget {
  const _TrackerSearchDialog({
    required this.tracker,
    required this.initialQuery,
  });

  final SuwayomiTracker tracker;
  final String initialQuery;

  @override
  State<_TrackerSearchDialog> createState() => _TrackerSearchDialogState();
}

class _TrackerSearchDialogState extends State<_TrackerSearchDialog> {
  late final TextEditingController _query = TextEditingController(
    text: widget.initialQuery,
  );
  List<SuwayomiTrackSearch>? _results;
  bool _searching = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.initialQuery.trim().isNotEmpty) _search();
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final query = _query.text.trim();
    if (_searching || query.isEmpty) return;
    setState(() {
      _searching = true;
      _results = null;
      _error = null;
    });
    try {
      final data = await SuwayomiService.instance.client.execute(
        r'''
        query SearchTracker($input: SearchTrackerInput!) {
          searchTracker(input: $input) {
            trackSearches {
              id trackerId remoteId title coverUrl trackingUrl totalChapters summary
            }
          }
        }
        ''',
        variables: {
          'input': {'trackerId': widget.tracker.id, 'query': query},
        },
      );
      final payload = data['searchTracker'] as Map<String, dynamic>;
      _results = (payload['trackSearches'] as List)
          .cast<Map<String, dynamic>>()
          .map(SuwayomiTrackSearch.fromJson)
          .toList();
    } catch (error) {
      _error = '搜索失败：$error';
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final results = _results;
    return AlertDialog(
      title: Text('搜索 ${widget.tracker.name}'),
      content: SizedBox(
        width: 480,
        height: MediaQuery.sizeOf(context).height * 0.42,
        child: Column(
          children: [
            TextField(
              controller: _query,
              readOnly: _searching,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _search(),
              decoration: InputDecoration(
                labelText: '漫画名称',
                suffixIcon: IconButton(
                  onPressed: _searching ? null : _search,
                  icon: const Icon(Icons.search),
                  tooltip: '搜索',
                ),
              ),
            ),
            const SizedBox(height: 12),
            Expanded(
              child: _searching
                  ? const Center(child: CircularProgressIndicator())
                  : _error != null
                      ? SingleChildScrollView(child: Text(_error!))
                      : results == null || results.isEmpty
                          ? Center(
                              child:
                                  Text(results == null ? '输入名称后搜索' : '未找到结果'),
                            )
                          : ListView.builder(
                              itemCount: results.length,
                              itemBuilder: (context, index) {
                                final result = results[index];
                                return ListTile(
                                  contentPadding: EdgeInsets.zero,
                                  leading: _TrackerImage(result.coverUrl,
                                      cover: true),
                                  title: Text(result.title),
                                  subtitle: result.summary.isEmpty
                                      ? (result.totalChapters > 0
                                          ? Text('共 ${result.totalChapters} 话')
                                          : null)
                                      : Text(result.summary,
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis),
                                  trailing: const Icon(Icons.link,
                                      semanticLabel: '绑定追踪'),
                                  onTap: () => Navigator.pop(context, result),
                                );
                              },
                            ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
      ],
    );
  }
}
