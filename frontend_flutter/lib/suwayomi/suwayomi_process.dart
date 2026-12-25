import 'dart:async';
import 'dart:io';

/// Manages an optional Windows loopback Suwayomi-Server child process.
/// Resolves real JDK java.exe directly instead of Oracle's javapath shim.
class SuwayomiProcessManager {
  static const int _maxLogBytes = 5 * 1024 * 1024;
  Process? _process;
  bool _starting = false;

  bool get isRunning => _process != null;

  static String get defaultJarPath {
    final home = Platform.environment['USERPROFILE'] ??
        Platform.environment['HOME'] ??
        '';
    return '$home\\Desktop\\Suwayomi-Server\\server\\build\\Suwayomi-Server-v2.4.1.jar';
  }

  static String get defaultRootDir {
    final localAppData = Platform.environment['LOCALAPPDATA'] ??
        Platform.environment['USERPROFILE'] ??
        Directory.systemTemp.path;
    return '$localAppData\\Yomihime\\Suwayomi';
  }

  static String resolveJavaExecutable() {
    if (!Platform.isWindows) return 'java';
    final candidates = <String>[];
    final javaHome = Platform.environment['JAVA_HOME'];
    if (javaHome != null && javaHome.isNotEmpty) {
      candidates.add('$javaHome\\bin\\java.exe');
    }
    final jdkBase = Directory(r'C:\Program Files\Java');
    if (jdkBase.existsSync()) {
      final dirs = jdkBase
          .listSync()
          .whereType<Directory>()
          .map((d) => '${d.path}\\bin\\java.exe')
          .toList()
        ..sort((a, b) => b.compareTo(a));
      candidates.addAll(dirs);
    }
    for (final c in candidates) {
      if (File(c).existsSync()) return c;
    }
    return 'java';
  }

  Future<bool> _isPortInUse(int port) async {
    try {
      final socket = await Socket.connect(
        '127.0.0.1',
        port,
        timeout: const Duration(milliseconds: 500),
      );
      socket.destroy();
      return true;
    } catch (_) {
      return false;
    }
  }

  static ({String host, int port})? _parseProxySpec(String? raw) {
    if (raw == null) return null;
    var text = raw.trim();
    if (text.isEmpty || text == '0' || text.toLowerCase() == 'no proxy') {
      return null;
    }
    // Windows ProxyServer may look like "http=127.0.0.1:7897;https=127.0.0.1:7897"
    if (text.contains('=')) {
      String? pick;
      for (final part in text.split(';')) {
        final item = part.trim();
        if (item.toLowerCase().startsWith('https=')) {
          pick = item.substring(6).trim();
          break;
        }
        if (pick == null && item.toLowerCase().startsWith('http=')) {
          pick = item.substring(5).trim();
        }
      }
      if (pick == null) return null;
      text = pick;
    }
    // Strip optional URL scheme and trailing path.
    text = text.replaceFirst(RegExp(r'^https?://', caseSensitive: false), '');
    final slash = text.indexOf('/');
    if (slash >= 0) text = text.substring(0, slash);
    final at = text.lastIndexOf('@');
    if (at >= 0) text = text.substring(at + 1);
    final colon = text.lastIndexOf(':');
    if (colon <= 0 || colon >= text.length - 1) return null;
    final host = text.substring(0, colon).trim().replaceAll('[', '').replaceAll(']', '');
    final port = int.tryParse(text.substring(colon + 1).trim());
    if (host.isEmpty || port == null || port <= 0 || port > 65535) return null;
    return (host: host, port: port);
  }

  static Future<({String host, int port})?> _detectSystemHttpProxy() async {
    if (Platform.isWindows) {
      try {
        final en = await Process.run('reg', [
          'query',
          r'HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings',
          '/v',
          'ProxyEnable',
        ]).timeout(const Duration(seconds: 2));
        final enOut = en.stdout.toString();
        if (en.exitCode == 0 && RegExp(r'ProxyEnable\s+REG_DWORD\s+0x0*1\b', caseSensitive: false).hasMatch(enOut)) {
          final srv = await Process.run('reg', [
            'query',
            r'HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings',
            '/v',
            'ProxyServer',
          ]).timeout(const Duration(seconds: 2));
          final match = RegExp(r'ProxyServer\s+REG_SZ\s+(.+)').firstMatch(srv.stdout.toString());
          final parsed = _parseProxySpec(match?.group(1));
          if (parsed != null) return parsed;
        }
      } catch (_) {}
    }
    for (final key in const ['HTTPS_PROXY', 'https_proxy', 'HTTP_PROXY', 'http_proxy']) {
      final parsed = _parseProxySpec(Platform.environment[key]);
      if (parsed != null) return parsed;
    }
    return null;
  }

  static Future<bool> _isTcpReachable(String host, int port) async {
    try {
      final socket = await Socket.connect(
        host,
        port,
        timeout: const Duration(milliseconds: 400),
      );
      socket.destroy();
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<List<String>> resolveJvmProxyArgs({String? httpProxy}) async {
    final target = _parseProxySpec(httpProxy) ?? await _detectSystemHttpProxy();
    if (target != null && await _isTcpReachable(target.host, target.port)) {
      // Do NOT combine -Djava.net.useSystemProxies=true with explicit proxy
      // properties on JDK 21/Windows: DefaultProxySelector conflicts with
      // local HTTP proxies (e.g. Clash 127.0.0.1:7897) and can trigger fast
      // 502 Bad Gateway / SSLHandshakeException inside OkHttp.
      return [
        '-Dhttp.proxyHost=${target.host}',
        '-Dhttp.proxyPort=${target.port}',
        '-Dhttps.proxyHost=${target.host}',
        '-Dhttps.proxyPort=${target.port}',
        '-Dhttp.nonProxyHosts=localhost|127.*|[::1]',
      ];
    }
    if (Platform.isWindows) {
      return const [];
    }
    return const ['-Djava.net.useSystemProxies=true'];
  }

  Future<void> start({
    required String jarPath,
    int port = 4567,
    String? rootDir,
    String? httpProxy,
  }) async {
    if (isRunning || _starting) return;
    _starting = true;
    try {
      final jarFile = File(jarPath);
      if (!jarFile.existsSync()) {
        throw Exception('找不到 Suwayomi-Server JAR: $jarPath');
      }
      if (await _isPortInUse(port)) {
        throw Exception('端口 $port 已被其他程序占用，请先关闭冲突进程或更换端口');
      }
      final dataDir = Directory(rootDir ?? defaultRootDir);
      if (!dataDir.existsSync()) {
        dataDir.createSync(recursive: true);
      }
      final logFile = File('${dataDir.path}\\yomihime-managed-server.log');
      if (logFile.existsSync() && logFile.lengthSync() > _maxLogBytes) {
        final rotated = File('${dataDir.path}\\yomihime-managed-server.log.old');
        try {
          if (rotated.existsSync()) rotated.deleteSync();
          logFile.renameSync(rotated.path);
        } catch (_) {}
      }
      final javaExe = resolveJavaExecutable();
      final proxyArgs = await resolveJvmProxyArgs(httpProxy: httpProxy);
      final proc = await Process.start(
        javaExe,
        [
          '-Djava.awt.headless=true',
          ...proxyArgs,
          '-Dsuwayomi.tachidesk.config.server.rootDir=${dataDir.path}',
          '-Dsuwayomi.tachidesk.config.server.ip=127.0.0.1',
          '-Dsuwayomi.tachidesk.config.server.port=$port',
          '-Dsuwayomi.tachidesk.config.server.webUIEnabled=false',
          '-Dsuwayomi.tachidesk.config.server.initialOpenInBrowserEnabled=false',
          '-Dsuwayomi.tachidesk.config.server.systemTrayEnabled=false',
          '-jar',
          jarFile.absolute.path,
        ],
      );
      _process = proc;
      final sink = logFile.openWrite(mode: FileMode.append);
      final stdoutDone = Completer<void>();
      final stderrDone = Completer<void>();
      proc.stdout.listen(
        sink.add,
        onError: (_) {},
        onDone: () {
          if (!stdoutDone.isCompleted) stdoutDone.complete();
        },
      );
      proc.stderr.listen(
        sink.add,
        onError: (_) {},
        onDone: () {
          if (!stderrDone.isCompleted) stderrDone.complete();
        },
      );
      proc.exitCode.then((_) async {
        if (identical(_process, proc)) {
          _process = null;
        }
        await Future.wait([stdoutDone.future, stderrDone.future])
            .timeout(const Duration(seconds: 3), onTimeout: () => const []);
        try {
          await sink.flush();
        } catch (_) {}
        try {
          await sink.close();
        } catch (_) {}
      });
    } finally {
      _starting = false;
    }
  }

  Future<void> stop() async {
    final proc = _process;
    _process = null;
    if (proc == null) return;
    if (Platform.isWindows) {
      try {
        await Process.run(
          'taskkill',
          ['/PID', proc.pid.toString(), '/T', '/F'],
        ).timeout(const Duration(seconds: 5));
      } catch (_) {
        proc.kill(ProcessSignal.sigkill);
      }
      await proc.exitCode.timeout(
        const Duration(seconds: 4),
        onTimeout: () => -1,
      );
      return;
    }
    proc.kill(ProcessSignal.sigterm);
    await proc.exitCode.timeout(
      const Duration(seconds: 6),
      onTimeout: () {
        proc.kill(ProcessSignal.sigkill);
        return -1;
      },
    );
  }
}
