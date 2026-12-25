import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/suwayomi/suwayomi_client.dart';
import 'package:pica_comic/suwayomi/suwayomi_models.dart';
import 'package:pica_comic/suwayomi/suwayomi_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StartupClearFakeClient extends SuwayomiClient {
  _StartupClearFakeClient({
    required super.baseUrl,
    this.clearResponse,
    this.clearGate,
  });

  final Map<String, dynamic>? clearResponse;
  final Completer<Map<String, dynamic>>? clearGate;
  int clearCalls = 0;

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
  Future<List<SuwayomiSource>> getSources() async => const [];

  @override
  Future<List<SuwayomiExtension>> getExtensions({bool refresh = false}) async =>
      const [];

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
  Future<Map<String, dynamic>> execute(
    String query, {
    Map<String, dynamic>? variables,
    bool allowRefresh = true,
  }) async {
    if (query.contains('clearCachedImages')) {
      clearCalls++;
      if (clearGate != null) return clearGate!.future;
      return clearResponse ?? const {};
    }
    return const {};
  }
}

void main() {
  final service = SuwayomiService.instance;

  setUp(() async {
    LogManager.clear();
    LogManager.logLevelFilter = 1;
    SharedPreferences.setMockInitialValues({
      'suwayomi_url': 'https://remote.example.com:4567',
      'suwayomi_clear_cache_on_start': true,
    });
    service.initialized = false;
    service.debugLocalCacheClearer = null;
    service.debugClientFactory = null;
    service.lastStartupCacheClearWarning = null;
    service.lastStartupLocalCacheClearResult = null;
    service.lastError = null;
  });

  tearDown(() async {
    await service.stopManagedServer();
    service.debugLocalCacheClearer = null;
    service.debugClientFactory = null;
    service.initialized = false;
  });

  test(
      'cachedPages=false records backend warning and logs while local clear reports separately',
      () async {
    final fake = _StartupClearFakeClient(
      baseUrl: 'https://remote.example.com:4567',
      clearResponse: {
        'clearCachedImages': {'cachedPages': false},
      },
    );
    service.debugClientFactory = ({
      required String baseUrl,
      required SuwayomiAuthMode authMode,
      required String username,
      required String password,
      required String customUserAgent,
    }) =>
        fake;
    var localClearCalls = 0;
    service.debugLocalCacheClearer = () async {
      localClearCalls++;
      return const LocalImageCacheClearResult(
        removedCount: 7,
        failedCount: 0,
        skippedActiveTempCount: 0,
      );
    };

    await service.init();
    await pumpEventQueue();

    expect(localClearCalls, 1);
    expect(service.lastStartupLocalCacheClearResult?.removedCount, 7);
    expect(service.lastStartupLocalCacheClearResult?.failedCount, 0);
    expect(fake.clearCalls, 1);
    expect(service.lastStartupCacheClearWarning, contains('cachedPages=false'));
    expect(service.lastError, contains('cachedPages=false'));
    expect(
      LogManager.logs.any(
        (l) =>
            l.level == LogLevel.warning &&
            l.title == 'Suwayomi' &&
            l.content.contains('cachedPages=false'),
      ),
      isTrue,
    );
  });

  test('missing cachedPages confirmation is recorded as backend warning',
      () async {
    final fake = _StartupClearFakeClient(
      baseUrl: 'https://remote.example.com:4567',
      clearResponse: const {},
    );
    service.debugClientFactory = ({
      required String baseUrl,
      required SuwayomiAuthMode authMode,
      required String username,
      required String password,
      required String customUserAgent,
    }) =>
        fake;
    service.debugLocalCacheClearer = () async =>
        const LocalImageCacheClearResult(
          removedCount: 2,
          failedCount: 0,
          skippedActiveTempCount: 0,
        );

    await service.init();
    await pumpEventQueue();

    expect(service.lastStartupLocalCacheClearResult?.removedCount, 2);
    expect(service.lastStartupCacheClearWarning, contains('缺少 cachedPages'));
    expect(
      LogManager.logs.any(
        (l) =>
            l.level == LogLevel.warning &&
            l.content.contains('缺少 cachedPages'),
      ),
      isTrue,
    );
  });

  test('cachedPages=true produces no backend failure warning', () async {
    final fake = _StartupClearFakeClient(
      baseUrl: 'https://remote.example.com:4567',
      clearResponse: {
        'clearCachedImages': {'cachedPages': true},
      },
    );
    service.debugClientFactory = ({
      required String baseUrl,
      required SuwayomiAuthMode authMode,
      required String username,
      required String password,
      required String customUserAgent,
    }) =>
        fake;
    service.debugLocalCacheClearer = () async =>
        const LocalImageCacheClearResult(
          removedCount: 3,
          failedCount: 0,
          skippedActiveTempCount: 0,
        );

    await service.init();
    await pumpEventQueue();

    expect(fake.clearCalls, 1);
    expect(service.lastStartupLocalCacheClearResult?.removedCount, 3);
    expect(service.lastStartupCacheClearWarning, isNull);
    expect(service.lastError, isNull);
    expect(
      LogManager.logs.any(
        (l) => l.level == LogLevel.warning && l.content.contains('后端章节缓存'),
      ),
      isFalse,
    );
  });

  test('stale cachedPages=false response after server switch is ignored',
      () async {
    final gate = Completer<Map<String, dynamic>>();
    final serverA = _StartupClearFakeClient(
      baseUrl: 'https://server-a.example.com:4567',
      clearGate: gate,
    );
    final serverB = _StartupClearFakeClient(
      baseUrl: 'https://server-b.example.com:4567',
      clearResponse: {
        'clearCachedImages': {'cachedPages': true},
      },
    );
    SharedPreferences.setMockInitialValues({
      'suwayomi_url': 'https://server-a.example.com:4567',
      'suwayomi_clear_cache_on_start': true,
    });
    service.debugClientFactory = ({
      required String baseUrl,
      required SuwayomiAuthMode authMode,
      required String username,
      required String password,
      required String customUserAgent,
    }) =>
        baseUrl.contains('server-b') ? serverB : serverA;
    service.debugLocalCacheClearer = () async =>
        const LocalImageCacheClearResult(
          removedCount: 0,
          failedCount: 0,
          skippedActiveTempCount: 0,
        );

    await service.init();
    await service.saveConnection(
      url: 'https://server-b.example.com:4567',
      mode: SuwayomiAuthMode.none,
      user: '',
      pass: '',
    );

    gate.complete({
      'clearCachedImages': {'cachedPages': false},
    });
    await pumpEventQueue();

    expect(service.lastStartupCacheClearWarning, isNull);
    expect(service.lastError, isNull);
  });
}
