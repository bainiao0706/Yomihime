import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/suwayomi/suwayomi_client.dart';
import 'package:pica_comic/suwayomi/suwayomi_models.dart';
import 'package:pica_comic/suwayomi/suwayomi_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _ExtensionRefreshFakeClient extends SuwayomiClient {
  _ExtensionRefreshFakeClient({required super.baseUrl});

  bool failGetSources = false;
  bool failChangeExtension = false;
  int getSourcesCalls = 0;
  int changeExtensionCalls = 0;
  int installJarCalls = 0;
  int convertApkCalls = 0;
  int batchUpdateCalls = 0;

  SuwayomiExtension sampleExt({bool hasUpdate = true}) =>
      SuwayomiExtension.fromJson(
        {
          'pkgName': 'eu.kanade.tachiyomi.extension.zh.demo',
          'name': 'Demo Ext',
          'lang': 'zh',
          'versionName': '1.0.0',
          'isInstalled': true,
          'hasUpdate': hasUpdate,
        },
        (p) => p ?? '',
      );

  @override
  Future<SuwayomiServerInfo> bootstrap() async => const SuwayomiServerInfo(
        name: 'Test',
        version: 'v2.5.0',
        buildType: 'test',
        username: '',
        connected: true,
      );

  @override
  Future<List<SuwayomiCategory>> getCategories() async => const [];

  @override
  Future<List<SuwayomiManga>> getLibraryMangas() async => const [];

  @override
  Future<List<SuwayomiChapter>> getRecentUpdates({int first = 80}) async =>
      const [];

  @override
  Future<List<SuwayomiUpdateError>> getLibraryUpdateErrors() async => const [];

  @override
  Future<List<SuwayomiChapter>> getHistory({int first = 200}) async => const [];

  @override
  Future<List<SuwayomiSource>> getSources() async {
    getSourcesCalls++;
    if (failGetSources) {
      throw TimeoutException('getSources timed out');
    }
    return [
      SuwayomiSource.fromJson(
        {'id': '101', 'name': 'Demo Source', 'lang': 'zh', 'isNsfw': false},
        (p) => p ?? '',
      ),
    ];
  }

  @override
  Future<List<SuwayomiExtension>> getExtensions({bool refresh = false}) async =>
      [sampleExt()];

  @override
  Future<List<SuwayomiExtensionStore>> getExtensionStores() async => const [];

  @override
  Future<(bool, List<SuwayomiDownloadItem>)> getDownloadStatus() async =>
      (false, const <SuwayomiDownloadItem>[]);

  @override
  Future<List<SuwayomiChapter>> getDownloadedChapters({
    int first = 200,
    int maxTotal = 2000,
  }) async =>
      const [];

  @override
  Future<(String, bool)> getDownloadSettings() async => ('', false);

  @override
  Stream<(bool, List<SuwayomiDownloadItem>)> observeDownloads({
    void Function(List<int> finishedChapterIds)? onFinished,
  }) =>
      const Stream.empty();

  @override
  Future<SuwayomiExtension?> changeExtension(
    String pkgName,
    String action,
  ) async {
    changeExtensionCalls++;
    if (failChangeExtension) {
      throw StateError('install failed on server');
    }
    return sampleExt(hasUpdate: false);
  }

  @override
  Future<String> installExternalJar(String jarPath) async {
    installJarCalls++;
    return 'demo-ext.jar';
  }

  @override
  Future<JarInstallResult> convertAndInstallApkAsJar(String apkPath) async {
    convertApkCalls++;
    return const JarInstallResult(
      pkgName: 'eu.kanade.tachiyomi.extension.zh.demo',
      extensionName: 'Demo Ext',
      jarFileName: 'converted-demo.jar',
      jarPath: r'C:\fake\converted-demo.jar',
      sourceCount: 2,
      sha256: 'abcdef1234567890',
      diagnostics: [],
    );
  }

  @override
  Future<void> updateExtensionsBatch(List<String> pkgNames) async {
    batchUpdateCalls++;
  }
}

void main() {
  final service = SuwayomiService.instance;
  late _ExtensionRefreshFakeClient client;
  var testSeq = 0;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final url = 'https://test-${++testSeq}.example.com';
    client = _ExtensionRefreshFakeClient(baseUrl: url);
    service.debugClientFactory = ({
      required String baseUrl,
      required SuwayomiAuthMode authMode,
      required String username,
      required String password,
      required String customUserAgent,
    }) =>
        client;
    await service.saveConnection(
      url: url,
      mode: SuwayomiAuthMode.none,
      user: '',
      pass: '',
    );
    client.getSourcesCalls = 0;
  });

  tearDown(() async {
    await service.stopManagedServer();
    service.debugClientFactory = null;
  });

  test(
      'changeExtension install succeeds but getSources times out -> separated result and retry refresh does not reinstall',
      () async {
    client.failGetSources = true;

    final result = await service.changeExtensionResult(
      'eu.kanade.tachiyomi.extension.zh.demo',
      'install',
    );

    expect(result.installed, isTrue);
    expect(result.refreshed, isFalse);
    expect(result.needsRefreshRetry, isTrue);
    expect(result.message, contains('已安装'));
    expect(result.message, contains('刷新失败'));
    expect(result.refreshError, contains('timed out'));
    expect(client.changeExtensionCalls, 1);
    expect(client.getSourcesCalls, 1);

    // Retrying refresh ONLY calls list query and does NOT reinstall.
    client.failGetSources = false;
    final refreshed = await service.refreshBrowse();
    expect(refreshed, isTrue);
    expect(service.browseRefreshError, isNull);
    expect(client.getSourcesCalls, 2);
    expect(client.changeExtensionCalls, 1);
  });

  test(
      'installJarFile succeeds but getSources times out -> separated result and retry refresh does not reinstall',
      () async {
    client.failGetSources = true;

    final result = await service.installJarFileResult(r'C:\fake\demo-ext.jar');

    expect(result.installed, isTrue);
    expect(result.refreshed, isFalse);
    expect(result.needsRefreshRetry, isTrue);
    expect(result.message, contains('已安装 demo-ext.jar'));
    expect(result.message, contains('刷新失败'));
    expect(client.installJarCalls, 1);
    expect(client.getSourcesCalls, 1);

    client.failGetSources = false;
    final refreshed = await service.refreshBrowse();
    expect(refreshed, isTrue);
    expect(client.getSourcesCalls, 2);
    expect(client.installJarCalls, 1);
  });

  test(
      'convertAndInstallApk succeeds but getSources times out -> separated result and retry refresh does not reconvert',
      () async {
    client.failGetSources = true;

    final result =
        await service.convertAndInstallApkResult(r'C:\fake\demo-ext.apk');

    expect(result.installed, isTrue);
    expect(result.refreshed, isFalse);
    expect(result.needsRefreshRetry, isTrue);
    expect(result.message, contains('已安装 converted-demo.jar'));
    expect(result.message, contains('刷新失败'));
    expect(client.convertApkCalls, 1);
    expect(client.getSourcesCalls, 1);

    client.failGetSources = false;
    final refreshed = await service.refreshBrowse();
    expect(refreshed, isTrue);
    expect(client.getSourcesCalls, 2);
    expect(client.convertApkCalls, 1);
  });

  test(
      'updateAllExtensions succeeds but getSources times out -> separated result and retry refresh does not re-update',
      () async {
    service.extensions = [client.sampleExt(hasUpdate: true)];
    client.failGetSources = true;

    final result = await service.updateAllExtensionsResult();

    expect(result.installed, isTrue);
    expect(result.refreshed, isFalse);
    expect(result.needsRefreshRetry, isTrue);
    expect(result.message, contains('已安装 1 个扩展更新'));
    expect(result.message, contains('刷新失败'));
    expect(client.batchUpdateCalls, 1);
    expect(client.getSourcesCalls, 1);

    client.failGetSources = false;
    final refreshed = await service.refreshBrowse();
    expect(refreshed, isTrue);
    expect(client.getSourcesCalls, 2);
    expect(client.batchUpdateCalls, 1);
  });

  test('changeExtension mutation failure reports installed=false', () async {
    client.failChangeExtension = true;

    final result = await service.changeExtensionResult(
      'eu.kanade.tachiyomi.extension.zh.demo',
      'install',
    );

    expect(result.installed, isFalse);
    expect(result.refreshed, isFalse);
    expect(result.needsRefreshRetry, isFalse);
    expect(result.message, contains('操作失败'));
  });
}
