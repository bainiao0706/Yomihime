import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pica_comic/suwayomi/suwayomi_process.dart';
import 'package:pica_comic/suwayomi/suwayomi_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeProcess implements Process {
  _FakeProcess({required this.pid});

  @override
  final int pid;

  final Completer<int> _exitCompleter = Completer<int>();
  final List<ProcessSignal> killedSignals = [];
  bool Function(ProcessSignal signal)? onKill;

  @override
  Future<int> get exitCode => _exitCompleter.future;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killedSignals.add(signal);
    if (onKill != null) return onKill!(signal);
    return false;
  }

  void completeExit([int code = 0]) {
    if (!_exitCompleter.isCompleted) {
      _exitCompleter.complete(code);
    }
  }

  @override
  IOSink get stdin => throw UnimplementedError();

  @override
  Stream<List<int>> get stderr => const Stream.empty();

  @override
  Stream<List<int>> get stdout => const Stream.empty();
}

void main() {
  final service = SuwayomiService.instance;
  final pm = service.processManager;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    pm.debugIsWindowsOverride = true;
    pm.debugTaskkillTimeout = const Duration(milliseconds: 120);
    pm.debugExitWaitTimeout = const Duration(milliseconds: 120);
    pm.debugPosixSigtermTimeout = const Duration(milliseconds: 120);
    pm.debugTaskkillRunner = null;
    pm.debugAttachProcess(null);
    service.managedNotice = null;
    service.lastError = null;
  });

  tearDown(() {
    pm.debugAttachProcess(null);
    pm.debugTaskkillRunner = null;
    pm.debugIsWindowsOverride = null;
    pm.debugTaskkillTimeout = const Duration(seconds: 5);
    pm.debugExitWaitTimeout = const Duration(seconds: 4);
    pm.debugPosixSigtermTimeout = const Duration(seconds: 6);
  });

  test('calling stop when already stopped returns alreadyStopped', () async {
    expect(pm.isRunning, isFalse);

    final result = await pm.stop();

    expect(result.outcome, SuwayomiStopOutcome.alreadyStopped);
    expect(result.succeeded, isTrue);
    expect(result.isRunning, isFalse);
  });

  test('taskkill exit 0 and process exits returns stopped and allows restart',
      () async {
    final proc = _FakeProcess(pid: 1001);
    pm.debugAttachProcess(proc);
    pm.debugTaskkillRunner = (pid) async {
      expect(pid, 1001);
      proc.completeExit(1);
      return ProcessResult(pid, 0, 'SUCCESS', '');
    };

    final result = await pm.stop();

    expect(result.outcome, SuwayomiStopOutcome.stopped);
    expect(result.succeeded, isTrue);
    expect(result.exitCode, 1);
    expect(result.isRunning, isFalse);
    expect(pm.isRunning, isFalse);
    expect(proc.killedSignals, isEmpty);

    // Proves start() is no longer blocked by stale isRunning state.
    await expectLater(
      pm.start(jarPath: r'C:\nonexistent\suwayomi-m05-check.jar'),
      throwsA(
        predicate<Object>((e) => e.toString().contains('找不到 Suwayomi-Server JAR')),
      ),
    );
  });

  test(
      'taskkill non-zero exit while process stays alive returns commandFailed, retains handle, and retries cleanly',
      () async {
    final proc = _FakeProcess(pid: 2002);
    pm.debugAttachProcess(proc);
    pm.debugTaskkillRunner = (pid) async {
      return ProcessResult(pid, 5, '', 'ERROR: Access is denied.');
    };

    await service.stopManagedServer();

    expect(pm.isRunning, isTrue);
    expect(service.managedNotice, isNot('已停止本地后端'));
    expect(service.managedNotice, contains('5'));
    expect(service.managedNotice, contains('Access is denied'));
    expect(service.lastError, contains('Access is denied'));
    expect(proc.killedSignals, [ProcessSignal.sigkill]);

    // While retained as running, start() refuses to spawn a duplicate server.
    await pm.start(jarPath: r'C:\nonexistent\suwayomi-m05-check.jar');

    // Direct stop() retry still sees commandFailed while alive.
    final failedRetry = await pm.stop();
    expect(failedRetry.outcome, SuwayomiStopOutcome.commandFailed);
    expect(failedRetry.succeeded, isFalse);
    expect(failedRetry.exitCode, 5);
    expect(failedRetry.isRunning, isTrue);
    expect(failedRetry.message, contains('Access is denied'));
    expect(pm.isRunning, isTrue);

    // Retry succeeds once the process actually exits.
    pm.debugTaskkillRunner = (pid) async {
      proc.completeExit(0);
      return ProcessResult(pid, 0, 'SUCCESS', '');
    };
    final okRetry = await pm.stop();
    expect(okRetry.outcome, SuwayomiStopOutcome.stopped);
    expect(okRetry.succeeded, isTrue);
    expect(okRetry.exitCode, 0);
    expect(okRetry.isRunning, isFalse);
    expect(pm.isRunning, isFalse);
  });

  test(
      'taskkill exit 0 with exitCode timeout returns timedOut and service does not report stopped',
      () async {
    final proc = _FakeProcess(pid: 3003);
    pm.debugAttachProcess(proc);
    pm.debugTaskkillRunner = (pid) async {
      return ProcessResult(pid, 0, 'SUCCESS', '');
    };

    await service.stopManagedServer();

    expect(pm.isRunning, isTrue);
    expect(service.managedNotice, isNot('已停止本地后端'));
    expect(service.managedNotice, contains('超时'));
    expect(service.lastError, contains('超时'));

    final result = await pm.stop();
    expect(result.outcome, SuwayomiStopOutcome.timedOut);
    expect(result.succeeded, isFalse);
    expect(result.exitCode, isNull);
    expect(result.isRunning, isTrue);
    expect(pm.isRunning, isTrue);
  });

  test('taskkill exit 128 followed by immediate exit returns stopped', () async {
    final proc = _FakeProcess(pid: 4004);
    pm.debugAttachProcess(proc);
    pm.debugTaskkillRunner = (pid) async {
      proc.completeExit(0);
      return ProcessResult(pid, 128, '', 'ERROR: The process "4004" not found.');
    };

    final result = await pm.stop();

    expect(result.outcome, SuwayomiStopOutcome.stopped);
    expect(result.succeeded, isTrue);
    expect(result.exitCode, 0);
    expect(result.isRunning, isFalse);
    expect(pm.isRunning, isFalse);
    expect(proc.killedSignals, isEmpty);
  });

  test(
    'real child process holding loopback port stops cleanly via taskkill and releases exact port',
    () async {
      // Locate real dart.exe because Platform.resolvedExecutable in flutter test
      // is flutter_tester.exe rather than the Dart VM CLI.
      String? dartExe;
      final resolved = File(Platform.resolvedExecutable);
      if (p.basenameWithoutExtension(resolved.path).toLowerCase() == 'dart') {
        dartExe = resolved.path;
      } else {
        var dir = resolved.parent;
        for (var i = 0; i < 6; i++) {
          final candidate = File(
            p.join(dir.path, 'dart-sdk', 'bin', 'dart.exe'),
          );
          if (candidate.existsSync()) {
            dartExe = candidate.path;
            break;
          }
          final parent = dir.parent;
          if (parent.path == dir.path) break;
          dir = parent;
        }
      }
      dartExe ??= 'dart.exe';

      final tempDir = Directory.systemTemp.createTempSync('yomihime_m05_real_');
      final scriptFile = File(p.join(tempDir.path, 'hold_port.dart'));
      scriptFile.writeAsStringSync('''
import 'dart:async';
import 'dart:io';

Future<void> main() async {
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  stdout.writeln('PORT=\${server.port}');
  await stdout.flush();
  server.listen((socket) => socket.destroy());
  await Completer<void>().future;
}
''');

      final proc = await Process.start(dartExe, [scriptFile.path]);
      addTearDown(() async {
        try {
          proc.kill(ProcessSignal.sigkill);
        } catch (_) {}
        try {
          await proc.exitCode.timeout(const Duration(seconds: 2));
        } catch (_) {}
        pm.debugAttachProcess(null);
        if (tempDir.existsSync()) {
          try {
            tempDir.deleteSync(recursive: true);
          } catch (_) {}
        }
      });

      final portCompleter = Completer<int>();
      proc.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) {
        if (line.startsWith('PORT=') && !portCompleter.isCompleted) {
          final parsed = int.tryParse(line.substring(5).trim());
          if (parsed != null) portCompleter.complete(parsed);
        }
      });
      final port =
          await portCompleter.future.timeout(const Duration(seconds: 10));

      // Confirm the port is truly listening before attaching and stopping.
      final probe = await Socket.connect(
        '127.0.0.1',
        port,
        timeout: const Duration(seconds: 2),
      );
      probe.destroy();

      // Use real Windows taskkill and generous timeouts.
      pm.debugIsWindowsOverride = true;
      pm.debugTaskkillRunner = null;
      pm.debugTaskkillTimeout = const Duration(seconds: 5);
      pm.debugExitWaitTimeout = const Duration(seconds: 5);
      pm.debugAttachProcess(proc);
      expect(pm.isRunning, isTrue);

      final result = await pm.stop();
      expect(result.outcome, SuwayomiStopOutcome.stopped);
      expect(result.succeeded, isTrue);
      expect(result.isRunning, isFalse);
      expect(pm.isRunning, isFalse);

      // Immediately bind the exact same port to prove it was released.
      final rebound = await ServerSocket.bind(InternetAddress.loopbackIPv4, port);
      expect(rebound.port, port);
      await rebound.close();
    },
    skip: !Platform.isWindows ? 'Windows taskkill path only' : false,
  );
}
