import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pica_comic/suwayomi/suwayomi_client.dart';
import 'package:pica_comic/suwayomi/suwayomi_models.dart';
import 'package:pica_comic/suwayomi/suwayomi_process.dart';
import 'package:pica_comic/suwayomi/suwayomi_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _OfflineFakeClient extends SuwayomiClient {
  _OfflineFakeClient({required super.baseUrl});

  @override
  Future<SuwayomiServerInfo> bootstrap() async => const SuwayomiServerInfo(
        name: '',
        version: '',
        buildType: '',
        username: '',
        connected: false,
        error: 'offline',
      );
}

File _createDummyJar(String dirPath, String fileName) {
  final dir = Directory(dirPath)..createSync(recursive: true);
  final file = File(p.join(dir.path, fileName));
  file.writeAsBytesSync(const [0x50, 0x4B, 0x03, 0x04]); // minimal ZIP magic
  return file;
}

void main() {
  late Directory tempRoot;
  late Directory exeDir;
  late Directory devDir;

  setUp(() {
    tempRoot = Directory.systemTemp.createTempSync('yomihime_l01_test_');
    exeDir = Directory(p.join(tempRoot.path, 'app'))..createSync();
    devDir = Directory(p.join(tempRoot.path, 'dev_build'))..createSync();
    SuwayomiProcessManager.debugExeDirOverride = exeDir.path;
    SuwayomiProcessManager.debugDevBuildDirOverride = devDir.path;
    SuwayomiProcessManager.debugJavaExecutableOverride = null;
    SuwayomiProcessManager.debugVersionRunner = null;
  });

  tearDown(() async {
    await SuwayomiService.instance.stopManagedServer();
    SuwayomiService.instance.debugClientFactory = null;
    SuwayomiService.instance.initialized = false;
    SuwayomiProcessManager.debugExeDirOverride = null;
    SuwayomiProcessManager.debugDevBuildDirOverride = null;
    SuwayomiProcessManager.debugJavaExecutableOverride = null;
    SuwayomiProcessManager.debugVersionRunner = null;
    if (tempRoot.existsSync()) {
      tempRoot.deleteSync(recursive: true);
    }
  });

  test('bundled JAR next to exe takes priority over dev fallback', () {
    final devJar = _createDummyJar(devDir.path, 'Suwayomi-Server-v2.9.0.jar');
    // Without bundled JAR, dev fallback is picked dynamically (no hardcoded v2.4.1).
    final fallbackRes = SuwayomiProcessManager.resolveJar();
    expect(fallbackRes.source, SuwayomiJarSource.devFallback);
    expect(fallbackRes.path, devJar.path);

    // Adding bundled JAR under <exeDir>/backend wins over dev fallback.
    final bundledJar = _createDummyJar(
      p.join(exeDir.path, 'backend'),
      'Suwayomi-Server-v2.4.1.jar',
    );
    final bundledRes = SuwayomiProcessManager.resolveJar();
    expect(bundledRes.source, SuwayomiJarSource.bundled);
    expect(bundledRes.path, bundledJar.path);
  });

  test('selects highest semantic version JAR (v2.5.0 over v2.4.1, v2.10.0 over v2.9.0)',
      () {
    final backendDir = p.join(exeDir.path, 'backend');
    _createDummyJar(backendDir, 'Suwayomi-Server-v2.4.1.jar');
    final v250 = _createDummyJar(backendDir, 'Suwayomi-Server-v2.5.0.jar');
    expect(SuwayomiProcessManager.resolveJarPath(), v250.path);

    _createDummyJar(backendDir, 'Suwayomi-Server-v2.9.0.jar');
    final v210 = _createDummyJar(backendDir, 'Suwayomi-Server-v2.10.0.jar');
    expect(SuwayomiProcessManager.resolveJarPath(), v210.path);
  });

  test('custom user path is preserved verbatim even when bundled JAR exists',
      () {
    _createDummyJar(
      p.join(exeDir.path, 'backend'),
      'Suwayomi-Server-v2.5.0.jar',
    );
    const customPath = r'D:\Custom\My-Custom-Server.jar';
    final res = SuwayomiProcessManager.resolveJar(customJarPath: customPath);
    expect(res.source, SuwayomiJarSource.custom);
    expect(res.path, customPath);
  });

  test('Chinese / non-ASCII JAR path is readable and accepted', () {
    final cnDir = p.join(tempRoot.path, '中文目录', '后端程序');
    final cnJar = _createDummyJar(cnDir, 'Suwayomi-Server-v2.5.0-中文.jar');
    final check = SuwayomiProcessManager.validateJarFile(cnJar.path);
    expect(check.ok, isTrue);
    expect(check.readable, isTrue);
    expect(check.error, isNull);
  });

  test('parses Java major versions across vendors and enforces JDK >= 21',
      () async {
    expect(
      SuwayomiProcessManager.parseJavaMajorVersion(
        'java version "21.0.5" 2024-10-15 LTS',
      ),
      21,
    );
    expect(
      SuwayomiProcessManager.parseJavaMajorVersion(
        'openjdk version "17.0.10" 2024-01-16',
      ),
      17,
    );
    expect(
      SuwayomiProcessManager.parseJavaMajorVersion(
        'openjdk version "25" 2025-09-16',
      ),
      25,
    );
    expect(
      SuwayomiProcessManager.parseJavaMajorVersion(
        'openjdk version "25-ea" 2025-06-01',
      ),
      25,
    );
    expect(
      SuwayomiProcessManager.parseJavaMajorVersion(
        'java version "1.8.0_401"',
      ),
      8,
    );

    // Missing Java
    SuwayomiProcessManager.debugVersionRunner = (exe, args) async {
      throw ProcessException(exe, args, 'not found');
    };
    final missing = await SuwayomiProcessManager.checkJavaVersion(
      javaExecutable: r'C:\missing\java.exe',
    );
    expect(missing.ok, isFalse);
    expect(missing.error, contains('未检测到可用的 Java'));

    // Old JDK 17.0.10 rejected
    SuwayomiProcessManager.debugVersionRunner = (exe, args) async =>
        ProcessResult(1, 0, '', 'openjdk version "17.0.10" 2024-01-16');
    final oldJdk = await SuwayomiProcessManager.checkJavaVersion(
      javaExecutable: 'java',
    );
    expect(oldJdk.ok, isFalse);
    expect(oldJdk.majorVersion, 17);
    expect(oldJdk.error, contains('过低'));

    // Valid JDK 21.0.5 accepted
    SuwayomiProcessManager.debugVersionRunner = (exe, args) async =>
        ProcessResult(1, 0, '', 'openjdk version "21.0.5" 2024-10-15');
    final okJdk = await SuwayomiProcessManager.checkJavaVersion(
      javaExecutable: 'java',
    );
    expect(okJdk.ok, isTrue);
    expect(okJdk.majorVersion, 21);

    // Pre-flight in start() rejects old JDK cleanly before spawning process
    final jar = _createDummyJar(
      p.join(exeDir.path, 'backend'),
      'Suwayomi-Server-v2.5.0.jar',
    );
    SuwayomiProcessManager.debugVersionRunner = (exe, args) async =>
        ProcessResult(1, 0, '', 'openjdk version "17.0.10" 2024-01-16');
    final pm = SuwayomiProcessManager();
    await expectLater(
      pm.start(jarPath: jar.path),
      throwsA(
        predicate<Object>((e) => e.toString().contains('Java 版本过低')),
      ),
    );
    expect(pm.isRunning, isFalse);
  });

  test('remote server URL requires no local JAR and skips local auto-start',
      () async {
    expect(
      SuwayomiProcessManager.isLoopbackServerUrl('http://127.0.0.1:4567'),
      isTrue,
    );
    expect(
      SuwayomiProcessManager.isLoopbackServerUrl('http://localhost:4567'),
      isTrue,
    );
    expect(
      SuwayomiProcessManager.isLoopbackServerUrl('https://nas.example.com:4567'),
      isFalse,
    );

    final service = SuwayomiService.instance;
    service.initialized = false;
    service.managedNotice = null;
    service.debugClientFactory = ({
      required String baseUrl,
      required SuwayomiAuthMode authMode,
      required String username,
      required String password,
      required String customUserAgent,
    }) =>
        _OfflineFakeClient(baseUrl: baseUrl);
    SharedPreferences.setMockInitialValues({
      'suwayomi_url': 'https://nas.example.com:4567',
      'suwayomi_jar_path': '',
    });

    await service.init();

    expect(service.isLoopbackServer, isFalse);
    expect(service.processManager.isRunning, isFalse);
    expect(service.managedNotice, isNull);
  });
}
