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

  Future<void> start({
    required String jarPath,
    int port = 4567,
    String? rootDir,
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
      final proc = await Process.start(
        javaExe,
        [
          '-Djava.awt.headless=true',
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
