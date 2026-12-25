import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;

enum SuwayomiJarSource {
  custom,
  bundled,
  devFallback,
  none,
}

class SuwayomiJarResolution {
  const SuwayomiJarResolution({
    required this.path,
    required this.source,
  });

  final String path;
  final SuwayomiJarSource source;

  bool get found => path.isNotEmpty;
}

class SuwayomiJarValidationResult {
  const SuwayomiJarValidationResult({
    required this.ok,
    required this.readable,
    this.error,
  });

  final bool ok;
  final bool readable;
  final String? error;
}

class SuwayomiJavaCheckResult {
  const SuwayomiJavaCheckResult({
    required this.ok,
    this.executable,
    this.majorVersion,
    this.rawVersion,
    this.error,
  });

  final bool ok;
  final String? executable;
  final int? majorVersion;
  final String? rawVersion;
  final String? error;
}

class SuwayomiPreflightResult {
  const SuwayomiPreflightResult({
    required this.jar,
    required this.java,
  });

  final SuwayomiJarValidationResult jar;
  final SuwayomiJavaCheckResult java;

  bool get ok => jar.ok && java.ok;
  String? get error => !jar.ok ? jar.error : (!java.ok ? java.error : null);
}

/// Manages an optional Windows loopback Suwayomi-Server child process.
/// Resolves real JDK java.exe directly instead of Oracle's javapath shim.
class SuwayomiProcessManager {
  static const int _maxLogBytes = 5 * 1024 * 1024;
  static const int minimumJavaMajorVersion = 21;
  static final RegExp _jarNamePattern = RegExp(
    r'^suwayomi-server(?:[-_]?v?(\d+(?:\.\d+)*)(?:[-_.]r?(\d+))?)?.*\.jar$',
    caseSensitive: false,
  );
  static final RegExp _javaVersionPattern = RegExp(
    r'version\s+"(\d+)(?:\.(\d+))?[^"]*"',
    caseSensitive: false,
  );
  static final RegExp _javaBareVersionPattern = RegExp(
    r'\b(?:java|openjdk)\s+(\d+)(?:\.(\d+))?\b',
    caseSensitive: false,
  );

  @visibleForTesting
  static String? debugExeDirOverride;

  @visibleForTesting
  static String? debugDevBuildDirOverride;

  @visibleForTesting
  static String? debugJavaExecutableOverride;

  @visibleForTesting
  static Future<ProcessResult> Function(String executable, List<String> args)?
      debugVersionRunner;

  Process? _process;
  bool _starting = false;

  bool get isRunning => _process != null;

  static bool isLoopbackServerUrl(String url) {
    final host = Uri.tryParse(url.trim())?.host.toLowerCase() ?? '';
    return host == 'localhost' ||
        host == '127.0.0.1' ||
        host == '::1' ||
        host == '[::1]';
  }

  static String get _defaultExeDir =>
      debugExeDirOverride ?? File(Platform.resolvedExecutable).parent.path;

  static String get _defaultDevBuildDir {
    if (debugDevBuildDirOverride != null) return debugDevBuildDirOverride!;
    final home = Platform.environment['USERPROFILE'] ??
        Platform.environment['HOME'] ??
        '';
    return p.join(home, 'Desktop', 'Suwayomi-Server', 'server', 'build');
  }

  static ({List<int> parts, int rev, String name}) _jarSortKey(String name) {
    final match = _jarNamePattern.firstMatch(name);
    final rawParts = match?.group(1);
    final parts = rawParts == null
        ? const <int>[]
        : rawParts
            .split('.')
            .map((s) => int.tryParse(s) ?? 0)
            .toList(growable: false);
    final rev = int.tryParse(match?.group(2) ?? '') ?? 0;
    return (parts: parts, rev: rev, name: name.toLowerCase());
  }

  static int _compareJarNames(String a, String b) {
    final ka = _jarSortKey(a);
    final kb = _jarSortKey(b);
    final maxLen = ka.parts.length > kb.parts.length
        ? ka.parts.length
        : kb.parts.length;
    for (var i = 0; i < maxLen; i++) {
      final pa = i < ka.parts.length ? ka.parts[i] : 0;
      final pb = i < kb.parts.length ? kb.parts[i] : 0;
      if (pa != pb) return pb.compareTo(pa);
    }
    if (ka.rev != kb.rev) return kb.rev.compareTo(ka.rev);
    return kb.name.compareTo(ka.name);
  }

  static String? _pickHighestVersionJar(Directory dir) {
    try {
      if (!dir.existsSync()) return null;
      final files = dir
          .listSync()
          .whereType<File>()
          .where((f) => _jarNamePattern.hasMatch(p.basename(f.path)))
          .toList();
      if (files.isEmpty) return null;
      files.sort(
        (a, b) => _compareJarNames(p.basename(a.path), p.basename(b.path)),
      );
      return files.first.path;
    } catch (_) {
      return null;
    }
  }

  /// Resolves the Suwayomi-Server JAR with explicit priority:
  /// 1. User-selected custom path (always preserved verbatim when non-empty).
  /// 2. Bundled JAR next to the executable (`<exeDir>/backend` or `<exeDir>`).
  /// 3. Development directory fallback (`<home>/Desktop/Suwayomi-Server/server/build`).
  static SuwayomiJarResolution resolveJar({
    String? customJarPath,
    String? exeDir,
    String? devBuildDir,
  }) {
    final custom = customJarPath?.trim() ?? '';
    if (custom.isNotEmpty) {
      return SuwayomiJarResolution(path: custom, source: SuwayomiJarSource.custom);
    }
    final resolvedExeDir = exeDir ?? _defaultExeDir;
    if (resolvedExeDir.isNotEmpty) {
      final bundledCandidates = [
        Directory(p.join(resolvedExeDir, 'backend')),
        Directory(resolvedExeDir),
      ];
      for (final dir in bundledCandidates) {
        final found = _pickHighestVersionJar(dir);
        if (found != null) {
          return SuwayomiJarResolution(
            path: found,
            source: SuwayomiJarSource.bundled,
          );
        }
      }
    }
    final resolvedDevDir = devBuildDir ?? _defaultDevBuildDir;
    if (resolvedDevDir.isNotEmpty) {
      final found = _pickHighestVersionJar(Directory(resolvedDevDir));
      if (found != null) {
        return SuwayomiJarResolution(
          path: found,
          source: SuwayomiJarSource.devFallback,
        );
      }
    }
    return const SuwayomiJarResolution(path: '', source: SuwayomiJarSource.none);
  }

  static String resolveJarPath({
    String? customJarPath,
    String? exeDir,
    String? devBuildDir,
  }) =>
      resolveJar(
        customJarPath: customJarPath,
        exeDir: exeDir,
        devBuildDir: devBuildDir,
      ).path;

  static String get defaultJarPath => resolveJar().path;

  static String get defaultRootDir {
    final localAppData = Platform.environment['LOCALAPPDATA'] ??
        Platform.environment['USERPROFILE'] ??
        Directory.systemTemp.path;
    return '$localAppData\\Yomihime\\Suwayomi';
  }

  static SuwayomiJarValidationResult validateJarFile(String jarPath) {
    final trimmed = jarPath.trim();
    if (trimmed.isEmpty) {
      return const SuwayomiJarValidationResult(
        ok: false,
        readable: false,
        error: '未找到本地 Suwayomi-Server JAR，请在设置中选择 JAR 文件',
      );
    }
    final file = File(trimmed);
    try {
      if (!file.existsSync()) {
        return SuwayomiJarValidationResult(
          ok: false,
          readable: false,
          error: '找不到 Suwayomi-Server JAR: $trimmed',
        );
      }
      final length = file.lengthSync();
      if (length <= 0) {
        return SuwayomiJarValidationResult(
          ok: false,
          readable: false,
          error: 'Suwayomi-Server JAR 文件为空: $trimmed',
        );
      }
      final raf = file.openSync(mode: FileMode.read);
      try {
        raf.readByteSync();
      } finally {
        raf.closeSync();
      }
      return const SuwayomiJarValidationResult(ok: true, readable: true);
    } catch (e) {
      return SuwayomiJarValidationResult(
        ok: false,
        readable: false,
        error: '无法读取 Suwayomi-Server JAR: $trimmed ($e)',
      );
    }
  }

  static int? parseJavaMajorVersion(String versionOutput) {
    final match = _javaVersionPattern.firstMatch(versionOutput) ??
        _javaBareVersionPattern.firstMatch(versionOutput);
    if (match == null) return null;
    final major = int.tryParse(match.group(1) ?? '');
    if (major == null) return null;
    if (major == 1) {
      return int.tryParse(match.group(2) ?? '') ?? major;
    }
    return major;
  }

  static Future<SuwayomiJavaCheckResult> checkJavaVersion({
    String? javaExecutable,
  }) async {
    final exe =
        javaExecutable ?? debugJavaExecutableOverride ?? resolveJavaExecutable();
    final runner = debugVersionRunner ?? Process.run;
    ProcessResult res;
    try {
      res = await runner(exe, const ['-version'])
          .timeout(const Duration(seconds: 5));
    } catch (e) {
      return SuwayomiJavaCheckResult(
        ok: false,
        executable: exe,
        error: '未检测到可用的 Java 运行环境（需要 JDK $minimumJavaMajorVersion+）：$exe ($e)',
      );
    }
    final stderrText = res.stderr.toString().trim();
    final stdoutText = res.stdout.toString().trim();
    final combined = [stderrText, stdoutText]
        .where((s) => s.isNotEmpty)
        .join('\n');
    if (res.exitCode != 0 && combined.isEmpty) {
      return SuwayomiJavaCheckResult(
        ok: false,
        executable: exe,
        error: 'Java 探测失败（退出码 ${res.exitCode}，需要 JDK $minimumJavaMajorVersion+）：$exe',
      );
    }
    final major = parseJavaMajorVersion(combined);
    if (major == null) {
      return SuwayomiJavaCheckResult(
        ok: false,
        executable: exe,
        rawVersion: combined,
        error: '无法识别 Java 版本（需要 JDK $minimumJavaMajorVersion+）：${combined.isEmpty ? exe : combined}',
      );
    }
    if (major < minimumJavaMajorVersion) {
      return SuwayomiJavaCheckResult(
        ok: false,
        executable: exe,
        majorVersion: major,
        rawVersion: combined,
        error:
            '当前 Java 版本过低（检测到 Java $major），Suwayomi-Server 需要 JDK $minimumJavaMajorVersion 或更高版本',
      );
    }
    return SuwayomiJavaCheckResult(
      ok: true,
      executable: exe,
      majorVersion: major,
      rawVersion: combined,
    );
  }

  static Future<SuwayomiPreflightResult> validateLaunch({
    required String jarPath,
    String? javaExecutable,
  }) async {
    final jarCheck = validateJarFile(jarPath);
    if (!jarCheck.ok) {
      return SuwayomiPreflightResult(
        jar: jarCheck,
        java: const SuwayomiJavaCheckResult(ok: true),
      );
    }
    final javaCheck = await checkJavaVersion(javaExecutable: javaExecutable);
    return SuwayomiPreflightResult(jar: jarCheck, java: javaCheck);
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
      final jarCheck = validateJarFile(jarPath);
      if (!jarCheck.ok) {
        throw Exception(jarCheck.error ?? '找不到 Suwayomi-Server JAR: $jarPath');
      }
      final javaCheck = await checkJavaVersion();
      if (!javaCheck.ok) {
        throw Exception(javaCheck.error ?? '未检测到可用的 JDK 21+ 运行环境');
      }
      final jarFile = File(jarPath.trim());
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
      final javaExe = javaCheck.executable ?? resolveJavaExecutable();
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

  @visibleForTesting
  bool? debugIsWindowsOverride;

  @visibleForTesting
  Duration debugTaskkillTimeout = const Duration(seconds: 5);

  @visibleForTesting
  Duration debugExitWaitTimeout = const Duration(seconds: 4);

  @visibleForTesting
  Duration debugPosixSigtermTimeout = const Duration(seconds: 6);

  @visibleForTesting
  Future<ProcessResult> Function(int pid)? debugTaskkillRunner;

  @visibleForTesting
  void debugAttachProcess(Process? process) {
    _process = process;
    if (process == null) return;
    process.exitCode.then((_) {
      if (identical(_process, process)) {
        _process = null;
      }
    });
  }

  Future<int?> _waitForExitCode(Process proc, Duration timeout) async {
    try {
      final code = await proc.exitCode.timeout(timeout);
      if (identical(_process, proc)) {
        _process = null;
      }
      return code;
    } on TimeoutException {
      return null;
    }
  }

  Future<SuwayomiStopResult> stop() async {
    final proc = _process;
    if (proc == null) {
      return const SuwayomiStopResult(
        outcome: SuwayomiStopOutcome.alreadyStopped,
        isRunning: false,
      );
    }
    final isWindows = debugIsWindowsOverride ?? Platform.isWindows;
    if (isWindows) {
      final runner = debugTaskkillRunner ??
          (int pid) => Process.run(
                'taskkill',
                ['/PID', pid.toString(), '/T', '/F'],
              );
      int? taskkillExitCode;
      String? taskkillFailure;
      var taskkillFailed = false;
      var taskkillTimedOut = false;

      try {
        final res = await runner(proc.pid).timeout(debugTaskkillTimeout);
        taskkillExitCode = res.exitCode;
        // 128 means the target process was not found (may have already exited).
        if (res.exitCode != 0 && res.exitCode != 128) {
          taskkillFailed = true;
          final stderrText = res.stderr.toString().trim();
          final stdoutText = res.stdout.toString().trim();
          final detail = stderrText.isNotEmpty
              ? stderrText
              : (stdoutText.isNotEmpty ? stdoutText : '无错误输出');
          taskkillFailure =
              'taskkill 退出码 ${res.exitCode} (PID ${proc.pid}): $detail';
        }
      } on TimeoutException {
        taskkillFailed = true;
        taskkillTimedOut = true;
        taskkillFailure = 'taskkill 超时 (PID ${proc.pid})';
      } catch (e) {
        taskkillFailed = true;
        taskkillFailure = 'taskkill 执行异常 (PID ${proc.pid}): $e';
      }

      if (taskkillFailed) {
        try {
          proc.kill(ProcessSignal.sigkill);
        } catch (_) {}
      }

      final exitedCode = await _waitForExitCode(proc, debugExitWaitTimeout);
      if (exitedCode != null) {
        return SuwayomiStopResult(
          outcome: SuwayomiStopOutcome.stopped,
          exitCode: exitedCode,
          isRunning: isRunning,
        );
      }

      if (taskkillFailed && !taskkillTimedOut) {
        return SuwayomiStopResult(
          outcome: SuwayomiStopOutcome.commandFailed,
          exitCode: taskkillExitCode,
          message: '$taskkillFailure，进程可能仍在运行，请重试停止',
          isRunning: isRunning,
        );
      }

      return SuwayomiStopResult(
        outcome: SuwayomiStopOutcome.timedOut,
        message: taskkillTimedOut
            ? '$taskkillFailure，进程可能仍在运行，请重试停止'
            : '停止本地后端超时，进程可能仍在运行 (PID ${proc.pid})，请重试停止',
        isRunning: isRunning,
      );
    }

    try {
      proc.kill(ProcessSignal.sigterm);
    } catch (_) {}
    final exitedAfterTerm =
        await _waitForExitCode(proc, debugPosixSigtermTimeout);
    if (exitedAfterTerm != null) {
      return SuwayomiStopResult(
        outcome: SuwayomiStopOutcome.stopped,
        exitCode: exitedAfterTerm,
        isRunning: isRunning,
      );
    }

    try {
      proc.kill(ProcessSignal.sigkill);
    } catch (_) {}
    final exitedAfterKill = await _waitForExitCode(proc, debugExitWaitTimeout);
    if (exitedAfterKill != null) {
      return SuwayomiStopResult(
        outcome: SuwayomiStopOutcome.stopped,
        exitCode: exitedAfterKill,
        isRunning: isRunning,
      );
    }

    return SuwayomiStopResult(
      outcome: SuwayomiStopOutcome.timedOut,
      message: '停止本地后端超时，进程可能仍在运行 (PID ${proc.pid})，请重试停止',
      isRunning: isRunning,
    );
  }
}

enum SuwayomiStopOutcome {
  alreadyStopped,
  stopped,
  commandFailed,
  timedOut,
}

class SuwayomiStopResult {
  final SuwayomiStopOutcome outcome;
  final int? exitCode;
  final String? message;
  final bool isRunning;

  const SuwayomiStopResult({
    required this.outcome,
    this.exitCode,
    this.message,
    required this.isRunning,
  });

  bool get succeeded =>
      outcome == SuwayomiStopOutcome.alreadyStopped ||
      outcome == SuwayomiStopOutcome.stopped;
}
