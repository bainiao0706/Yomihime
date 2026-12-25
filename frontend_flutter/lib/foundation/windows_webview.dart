import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';

/// Validates and normalizes a proxy string for Chromium/WebView2 `--proxy-server`.
///
/// Only accepts `host:port` or `[ipv6]:port` with a port in `1..65535`.
/// Returns `null` for null, empty, scheme-prefixed, or malformed values.
String? sanitizeWebViewProxy(String? proxy) {
  const hostLabel = r'[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?';
  const host = '$hostLabel(?:\\.$hostLabel)*\\.?';
  const ipv6 = r'\[[0-9a-fA-F:.]+\]';
  final value = proxy?.trim();
  if (value == null || !RegExp('^(?:$host|$ipv6):[0-9]+\$').hasMatch(value)) {
    return null;
  }
  final uri = Uri.tryParse('http://$value');
  if (uri == null || uri.port < 1 || uri.port > 65535) return null;
  return value;
}

/// Ensures the WebView2 user-data directory exists before launching WebView2.
void ensureWebViewDataFolder(String path) {
  final dir = Directory(path);
  if (!dir.existsSync()) {
    dir.createSync(recursive: true);
  }
}

/// Checks whether the Microsoft Edge WebView2 runtime is installed.
Future<bool> isWindowsWebViewAvailable() async {
  try {
    final version = await WebViewEnvironment.getAvailableVersion();
    return version != null && version.trim().isNotEmpty;
  } catch (_) {
    return false;
  }
}

class _EnvEntry {
  _EnvEntry(this.environment, this.proxy);

  final WebViewEnvironment environment;
  final String? proxy;
  int activeWindows = 0;
}

class _WindowsWebViewEnvironmentPool {
  static final Map<String, _EnvEntry> _entries = {};

  static String _key(String folder) => folder.toLowerCase();

  static Future<WebViewEnvironment> acquire(
    String userDataFolder, {
    String? proxy,
  }) async {
    ensureWebViewDataFolder(userDataFolder);
    final cleanProxy = sanitizeWebViewProxy(proxy);
    final key = _key(userDataFolder);
    final existing = _entries[key];

    if (existing != null) {
      if (existing.proxy == cleanProxy || existing.activeWindows > 0) {
        existing.activeWindows++;
        return existing.environment;
      }
      _entries.remove(key);
      try {
        await existing.environment.dispose();
      } catch (_) {}
    }

    final env = await WebViewEnvironment.create(
      settings: WebViewEnvironmentSettings(
        userDataFolder: userDataFolder,
        additionalBrowserArguments:
            cleanProxy == null ? null : '--proxy-server=$cleanProxy',
      ),
    );
    final entry = _EnvEntry(env, cleanProxy)..activeWindows = 1;
    _entries[key] = entry;
    return env;
  }

  static void release(String userDataFolder) {
    final entry = _entries[_key(userDataFolder)];
    if (entry != null && entry.activeWindows > 0) {
      entry.activeWindows--;
    }
  }
}

/// Standalone native Win32 WebView2 browser window backed by
/// `flutter_inappwebview`'s `InAppBrowser` (`WindowType.WINDOW`).
///
/// Unlike `desktop_webview_window` (whose `webview_window.cc` unconditionally
/// creates a second `flutter::FlutterViewController(0, 0, project)` causing
/// `flutter_windows.dll` Access Violation `0xc0000005` on Windows), this runs
/// WebView2 directly inside a pure Win32 window with no secondary Flutter engine.
class WindowsWebViewWindow extends InAppBrowser {
  WindowsWebViewWindow._({
    required this.userDataFolder,
    required WebViewEnvironment environment,
    this.onUrlChanged,
    this.onTitleChangedCallback,
  })  : _environment = environment,
        super(webViewEnvironment: environment);

  final String userDataFolder;
  final WebViewEnvironment _environment;

  void Function(String url)? onUrlChanged;
  void Function(String title)? onTitleChangedCallback;

  final Completer<void> _closeCompleter = Completer<void>();
  bool _closed = false;
  bool _closing = false;
  bool _released = false;

  /// Completes when the native browser window finishes closing.
  Future<void> get onClose => _closeCompleter.future;

  bool get isClosed => _closed;

  void _markClosed() {
    if (!_released) {
      _released = true;
      _WindowsWebViewEnvironmentPool.release(userDataFolder);
    }
    _closed = true;
    if (!_closeCompleter.isCompleted) {
      _closeCompleter.complete();
    }
  }

  /// Opens a standalone native Win32 WebView2 window for [url].
  static Future<WindowsWebViewWindow> open({
    required String url,
    required String userDataFolder,
    String title = '',
    String? proxy,
    String? userAgent,
    void Function(String url)? onUrlChanged,
    void Function(String title)? onTitleChanged,
  }) async {
    if (!await isWindowsWebViewAvailable()) {
      throw UnsupportedError('Windows Edge WebView2 runtime is not available');
    }
    final cleanUa = userAgent?.trim();
    final env = await _WindowsWebViewEnvironmentPool.acquire(
      userDataFolder,
      proxy: proxy,
    );
    final window = WindowsWebViewWindow._(
      userDataFolder: userDataFolder,
      environment: env,
      onUrlChanged: onUrlChanged,
      onTitleChangedCallback: onTitleChanged,
    );
    try {
      await window.openUrlRequest(
        urlRequest: URLRequest(url: WebUri(url)),
        settings: InAppBrowserClassSettings(
          browserSettings: InAppBrowserSettings(
            windowType: WindowType.WINDOW,
            toolbarTopFixedTitle: title,
          ),
          webViewSettings: InAppWebViewSettings(
            javaScriptEnabled: true,
            isInspectable: false,
            userAgent:
                (cleanUa != null && cleanUa.isNotEmpty) ? cleanUa : null,
          ),
        ),
      );
      return window;
    } catch (_) {
      window._markClosed();
      rethrow;
    }
  }

  @override
  void onLoadStart(WebUri? url) {
    final value = url?.toString();
    if (value != null && value.isNotEmpty) {
      onUrlChanged?.call(value);
    }
  }

  @override
  void onUpdateVisitedHistory(WebUri? url, bool? isReload) {
    final value = url?.toString();
    if (value != null && value.isNotEmpty) {
      onUrlChanged?.call(value);
    }
  }

  @override
  void onLoadStop(WebUri? url) {
    final value = url?.toString();
    if (value != null && value.isNotEmpty) {
      onUrlChanged?.call(value);
    }
  }

  @override
  void onTitleChanged(String? title) {
    if (title != null && title.isNotEmpty) {
      onTitleChangedCallback?.call(title);
    }
  }

  @override
  void onExit() {
    _markClosed();
  }

  /// Evaluates JavaScript in the open browser window and returns a string value.
  Future<String?> evaluateJavaScript(String source) async {
    if (_closed || _closing) return null;
    final controller = webViewController;
    if (controller == null) return null;
    final result = await controller.evaluateJavascript(source: source);
    if (result == null) return null;
    if (result is String) return result;
    return jsonEncode(result);
  }

  /// Reads cookies applicable to [url] using the window's WebView2 environment.
  Future<List<Cookie>> getCookies(String url) async {
    if (_closed || _closing) return const [];
    final controller = webViewController;
    if (controller == null) return const [];
    try {
      final manager = CookieManager.instance(webViewEnvironment: _environment);
      return await manager.getCookies(
        url: WebUri(url),
        webViewController: controller,
      );
    } catch (_) {
      return const [];
    }
  }

  /// Requests closing the native browser window safely.
  Future<void> closeWindow() async {
    if (_closed || _closing) return;
    _closing = true;
    onUrlChanged = null;
    onTitleChangedCallback = null;
    try {
      await close();
    } catch (_) {
      _markClosed();
    }
  }
}
