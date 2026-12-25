import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/suwayomi/suwayomi_client.dart';
import 'package:pica_comic/suwayomi/suwayomi_models.dart';
import 'package:pica_comic/suwayomi/suwayomi_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

SuwayomiManga _manga(int id, String title) => SuwayomiManga.fromJson(
      {'id': id, 'title': title, 'sourceId': '100', 'inLibrary': true},
      (p) => p ?? '',
    );

SuwayomiCategory _category(int id, String name) => SuwayomiCategory.fromJson(
      {'id': id, 'name': name, 'order': 0, 'isDefaultCategory': false},
    );

SuwayomiChapter _chapter(int id, int mangaId, String name, String mangaTitle) =>
    SuwayomiChapter.fromJson(
      {
        'id': id,
        'mangaId': mangaId,
        'name': name,
        'chapterNumber': 1,
        'isDownloaded': true,
        'manga': {'id': mangaId, 'title': mangaTitle, 'sourceId': '100'},
      },
      (p) => p ?? '',
    );

SuwayomiSource _source(String id, String name) => SuwayomiSource.fromJson(
      {'id': id, 'name': name, 'lang': 'zh', 'isNsfw': false},
      (p) => p ?? '',
    );

SuwayomiExtension _extension(String pkg, String name, {bool hasUpdate = true}) =>
    SuwayomiExtension.fromJson(
      {
        'pkgName': pkg,
        'name': name,
        'lang': 'zh',
        'versionName': '1.0',
        'isInstalled': true,
        'hasUpdate': hasUpdate,
      },
      (p) => p ?? '',
    );

SuwayomiDownloadItem _downloadItem(int chapterId, int mangaId, String title) =>
    SuwayomiDownloadItem(
      chapterId: chapterId,
      mangaId: mangaId,
      mangaTitle: title,
      chapterName: 'Ch 1',
      state: 'DOWNLOADING',
      progress: 0.5,
      position: 0,
    );

class _FakeServerClient extends SuwayomiClient {
  _FakeServerClient({
    required super.baseUrl,
    super.authMode,
    super.username,
    super.password,
    super.customUserAgent,
    required this.label,
  });

  final String label;
  bool offline = false;
  int writeCalls = 0;
  int downloadStatusCalls = 0;
  int wsSubscriptions = 0;
  bool wsCancelled = false;

  Completer<SuwayomiServerInfo>? bootstrapGate;
  Completer<List<SuwayomiCategory>>? categoriesGate;
  Completer<List<SuwayomiManga>>? libraryGate;
  Completer<List<SuwayomiChapter>>? updatesGate;
  Completer<List<SuwayomiUpdateError>>? updateErrorsGate;
  Completer<List<SuwayomiChapter>>? historyGate;
  Completer<List<SuwayomiSource>>? sourcesGate;
  Completer<List<SuwayomiExtension>>? extensionsGate;
  Completer<List<SuwayomiExtensionStore>>? storesGate;
  Completer<(bool, List<SuwayomiDownloadItem>)>? downloadStatusGate;
  Completer<List<SuwayomiChapter>>? downloadedChaptersGate;
  Completer<(String, bool)>? downloadSettingsGate;
  Completer<(bool, int, int)>? updateProgressGate;

  StreamController<(bool, List<SuwayomiDownloadItem>)>? wsController;
  void Function(List<int> finishedChapterIds)? wsOnFinished;

  SuwayomiManga get defaultManga => _manga(1, '$label Manga');
  SuwayomiCategory get defaultCategory => _category(1, '$label Category');
  SuwayomiChapter get defaultChapter => _chapter(10, 1, '$label Ch 1', '$label Manga');
  SuwayomiSource get defaultSource => _source('100', '$label Source');
  SuwayomiExtension get defaultExtension => _extension('pkg.test', '$label Ext');
  SuwayomiExtensionStore get defaultStore => SuwayomiExtensionStore(
        name: '$label Store',
        indexUrl: 'https://example.com/$label/index.json',
        isLegacy: false,
      );
  SuwayomiStoreError get defaultStoreError => SuwayomiStoreError(
        indexUrl: 'https://example.com/$label/index.json',
        stage: 'FETCH',
        message: '$label store error',
      );
  SuwayomiUpdateError get defaultUpdateError => SuwayomiUpdateError(
        id: 1,
        manga: defaultManga,
        message: '$label update error',
        occurredAtMs: 1,
      );
  SuwayomiDownloadItem get defaultDownload =>
      _downloadItem(10, 1, '$label Manga');

  @override
  Future<SuwayomiServerInfo> bootstrap() async {
    if (bootstrapGate != null) return bootstrapGate!.future;
    if (offline) throw StateError('$label offline');
    return SuwayomiServerInfo(
      name: label,
      version: '$label-v1',
      buildType: 'test',
      username: username,
      connected: true,
    );
  }

  @override
  Future<List<SuwayomiCategory>> getCategories() async {
    if (categoriesGate != null) return categoriesGate!.future;
    if (offline) throw StateError('$label offline');
    return [defaultCategory];
  }

  @override
  Future<List<SuwayomiManga>> getLibraryMangas() async {
    if (libraryGate != null) return libraryGate!.future;
    if (offline) throw StateError('$label offline');
    return [defaultManga];
  }

  @override
  Future<List<SuwayomiChapter>> getRecentUpdates({int first = 80}) async {
    if (updatesGate != null) return updatesGate!.future;
    if (offline) throw StateError('$label offline');
    return [defaultChapter];
  }

  @override
  Future<List<SuwayomiUpdateError>> getLibraryUpdateErrors() async {
    if (updateErrorsGate != null) return updateErrorsGate!.future;
    if (offline) throw StateError('$label offline');
    return [defaultUpdateError];
  }

  @override
  Future<List<SuwayomiChapter>> getHistory({int first = 200}) async {
    if (historyGate != null) return historyGate!.future;
    if (offline) throw StateError('$label offline');
    return [defaultChapter];
  }

  @override
  Future<List<SuwayomiSource>> getSources() async {
    if (sourcesGate != null) return sourcesGate!.future;
    if (offline) throw StateError('$label offline');
    return [defaultSource];
  }

  @override
  Future<List<SuwayomiExtension>> getExtensions({bool refresh = false}) async {
    if (extensionsGate != null) return extensionsGate!.future;
    if (offline) throw StateError('$label offline');
    return [defaultExtension];
  }

  @override
  Future<(List<SuwayomiExtension>, List<SuwayomiStoreError>)>
      fetchExtensionsWithErrors() async {
    if (offline) throw StateError('$label offline');
    return ([defaultExtension], [defaultStoreError]);
  }

  @override
  Future<List<SuwayomiExtensionStore>> getExtensionStores() async {
    if (storesGate != null) return storesGate!.future;
    if (offline) throw StateError('$label offline');
    return [defaultStore];
  }

  @override
  Future<(bool, List<SuwayomiDownloadItem>)> getDownloadStatus() async {
    downloadStatusCalls++;
    if (downloadStatusGate != null) return downloadStatusGate!.future;
    if (offline) throw StateError('$label offline');
    return (true, [defaultDownload]);
  }

  @override
  Future<List<SuwayomiChapter>> getDownloadedChapters({
    int first = 200,
    int maxTotal = 2000,
  }) async {
    if (downloadedChaptersGate != null) return downloadedChaptersGate!.future;
    if (offline) throw StateError('$label offline');
    return [defaultChapter];
  }

  @override
  Future<(String, bool)> getDownloadSettings() async {
    if (downloadSettingsGate != null) return downloadSettingsGate!.future;
    if (offline) throw StateError('$label offline');
    return ('/downloads/$label', true);
  }

  @override
  Future<(bool, int, int)> getLibraryUpdateProgress() async {
    if (updateProgressGate != null) return updateProgressGate!.future;
    return (true, 1, 5);
  }

  @override
  Stream<(bool, List<SuwayomiDownloadItem>)> observeDownloads({
    void Function(List<int> finishedChapterIds)? onFinished,
  }) {
    wsSubscriptions++;
    wsOnFinished = onFinished;
    wsController = StreamController<(bool, List<SuwayomiDownloadItem>)>.broadcast(
      onCancel: () {
        wsCancelled = true;
      },
    );
    return wsController!.stream;
  }

  // Write methods track invocations to prove disconnected guards block them.
  @override
  Future<int> clearLibraryUpdateErrors({List<int>? mangaIds}) async {
    writeCalls++;
    return 0;
  }

  @override
  Future<void> triggerLibraryUpdate() async {
    writeCalls++;
  }

  @override
  Future<void> updateCategoryManga(int categoryId) async {
    writeCalls++;
  }

  @override
  Future<void> stopLibraryUpdate() async {
    writeCalls++;
  }

  @override
  Future<int> clearHistory({List<int>? chapterIds, int? mangaId}) async {
    writeCalls++;
    return 0;
  }

  @override
  Future<void> setSourcePinned(String sourceId, bool pinned) async {
    writeCalls++;
  }

  @override
  Future<void> updateExtensionsBatch(List<String> pkgNames) async {
    writeCalls++;
  }

  @override
  Future<(List<SuwayomiExtension>, List<SuwayomiStoreError>)>
      addExtensionStoreAndFetch(String indexUrl) async {
    writeCalls++;
    return (const <SuwayomiExtension>[], const <SuwayomiStoreError>[]);
  }

  @override
  Future<void> removeExtensionStore(String indexUrl) async {
    writeCalls++;
  }

  @override
  Future<SuwayomiExtension?> changeExtension(
    String pkgName,
    String action,
  ) async {
    writeCalls++;
    return null;
  }

  @override
  Future<JarInstallResult> convertAndInstallApkAsJar(String apkPath) async {
    writeCalls++;
    throw StateError('should not be called');
  }

  @override
  Future<String> installExternalJar(String jarPath) async {
    writeCalls++;
    return '';
  }

  @override
  Future<JarExportResult> exportExtensionJar(String pkgName) async {
    writeCalls++;
    throw StateError('should not be called');
  }

  @override
  Future<(String, bool)> updateDownloadSettings({
    String? downloadsPath,
    bool? downloadAsCbz,
  }) async {
    writeCalls++;
    return ('', false);
  }

  @override
  Future<(bool, List<SuwayomiDownloadItem>)> enqueueDownloads(
    List<int> chapterIds,
  ) async {
    writeCalls++;
    return (false, const <SuwayomiDownloadItem>[]);
  }

  @override
  Future<(bool, List<SuwayomiDownloadItem>)> dequeueDownload(
    int chapterId,
  ) async {
    writeCalls++;
    return (false, const <SuwayomiDownloadItem>[]);
  }

  @override
  Future<(bool, List<SuwayomiDownloadItem>)> reorderChapterDownload(
    int chapterId,
    int to,
  ) async {
    writeCalls++;
    return (false, const <SuwayomiDownloadItem>[]);
  }

  @override
  Future<void> deleteDownloadedChapters(List<int> chapterIds) async {
    writeCalls++;
  }

  @override
  Future<(bool, List<SuwayomiDownloadItem>)> startDownloader() async {
    writeCalls++;
    return (false, const <SuwayomiDownloadItem>[]);
  }

  @override
  Future<(bool, List<SuwayomiDownloadItem>)> stopDownloader() async {
    writeCalls++;
    return (false, const <SuwayomiDownloadItem>[]);
  }

  @override
  Future<(bool, List<SuwayomiDownloadItem>)> clearDownloader() async {
    writeCalls++;
    return (false, const <SuwayomiDownloadItem>[]);
  }

  @override
  Future<Map<String, dynamic>> execute(
    String query, {
    Map<String, dynamic>? variables,
    bool allowRefresh = true,
  }) async {
    writeCalls++;
    return const {};
  }

  @override
  Future<void> updateMangaCategories(int mangaId, List<int> categoryIds) async {
    writeCalls++;
  }

  @override
  Future<(SuwayomiManga, List<SuwayomiChapter>)> getMangaDetail(
    int mangaId, {
    bool refreshFromSource = false,
  }) async {
    writeCalls++;
    return (defaultManga, [defaultChapter]);
  }

  @override
  Future<String> createBackupUrl() async {
    writeCalls++;
    return '';
  }
}

void main() {
  final service = SuwayomiService.instance;
  late Map<String, _FakeServerClient> clients;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    clients = {};
    service.debugClientFactory = ({
      required String baseUrl,
      required SuwayomiAuthMode authMode,
      required String username,
      required String password,
      required String customUserAgent,
    }) {
      final key = '$baseUrl|$username|${authMode.wireName}|$password';
      return clients.putIfAbsent(
        key,
        () => _FakeServerClient(
          baseUrl: baseUrl,
          authMode: authMode,
          username: username,
          password: password,
          customUserAgent: customUserAgent,
          label: baseUrl.contains('server-b') ? 'B' : 'A',
        ),
      );
    };
    await service.stopManagedServer();
  });

  tearDown(() async {
    await service.stopManagedServer();
    service.debugClientFactory = null;
  });

  void expectSessionEmpty() {
    expect(service.categories, isEmpty);
    expect(service.libraryMangas, isEmpty);
    expect(service.updates, isEmpty);
    expect(service.updateErrors, isEmpty);
    expect(service.history, isEmpty);
    expect(service.sources, isEmpty);
    expect(service.extensions, isEmpty);
    expect(service.stores, isEmpty);
    expect(service.storeErrors, isEmpty);
    expect(service.busyExtensionPkgs, isEmpty);
    expect(service.downloaderRunning, isFalse);
    expect(service.downloadQueue, isEmpty);
    expect(service.downloadedChapters, isEmpty);
    expect(service.backendDownloadsPath, isEmpty);
    expect(service.backendDownloadAsCbz, isFalse);
    expect(service.libraryUpdating, isFalse);
    expect(service.status.connected, isFalse);
  }

  testWidgets(
      'switching A -> offline B clears A caches immediately and cancels WS',
      (tester) async {
    final serverA = _FakeServerClient(baseUrl: 'http://server-a', label: 'A');
    final serverB = _FakeServerClient(baseUrl: 'http://server-b', label: 'B')
      ..offline = true;
    clients['http://server-a||NONE|'] = serverA;
    clients['http://server-b||NONE|'] = serverB;

    await service.saveConnection(
      url: 'http://server-a',
      mode: SuwayomiAuthMode.none,
      user: '',
      pass: '',
    );
    expect(service.status.connected, isTrue);
    expect(service.libraryMangas.single.id, 1);
    expect(service.libraryMangas.single.title, 'A Manga');
    expect(service.categories, hasLength(1));
    expect(service.updates, hasLength(1));
    expect(service.updateErrors, hasLength(1));
    expect(service.history, hasLength(1));
    expect(service.sources, hasLength(1));
    expect(service.extensions, hasLength(1));
    expect(service.stores, hasLength(1));
    expect(service.downloadQueue, hasLength(1));
    expect(service.downloadedChapters, hasLength(1));
    expect(service.backendDownloadsPath, '/downloads/A');
    expect(serverA.wsSubscriptions, 1);

    final epochBefore = service.connectionEpoch;
    var notified = 0;
    void listener() => notified++;
    service.addListener(listener);
    addTearDown(() => service.removeListener(listener));

    serverB.bootstrapGate = Completer<SuwayomiServerInfo>();
    final switchFuture = service.saveConnection(
      url: 'http://server-b',
      mode: SuwayomiAuthMode.none,
      user: '',
      pass: '',
    );

    // Cleared synchronously before B finishes connecting.
    expect(service.connectionEpoch, greaterThan(epochBefore));
    expect(notified, greaterThan(0));
    expect(serverA.wsCancelled, isTrue);
    expectSessionEmpty();

    // Let saveConnection advance past SharedPreferences so checkConnection
    // attaches its catch handler to bootstrapGate.future.
    await tester.pump();
    serverB.bootstrapGate!.completeError(StateError('B offline'));
    await switchFuture;
    await tester.pump();

    expectSessionEmpty();
    expect(service.status.error, contains('B offline'));
  });

  testWidgets('delayed HTTP responses from A cannot overwrite B session',
      (tester) async {
    final serverA = _FakeServerClient(baseUrl: 'http://server-a', label: 'A');
    final serverB = _FakeServerClient(baseUrl: 'http://server-b', label: 'B');
    clients['http://server-a||NONE|'] = serverA;
    clients['http://server-b||NONE|'] = serverB;

    await service.saveConnection(
      url: 'http://server-a',
      mode: SuwayomiAuthMode.none,
      user: '',
      pass: '',
    );

    // Start in-flight HTTP calls against A that resolve AFTER switching to B.
    serverA
      ..bootstrapGate = Completer<SuwayomiServerInfo>()
      ..categoriesGate = Completer<List<SuwayomiCategory>>()
      ..libraryGate = Completer<List<SuwayomiManga>>()
      ..updatesGate = Completer<List<SuwayomiChapter>>()
      ..historyGate = Completer<List<SuwayomiChapter>>()
      ..sourcesGate = Completer<List<SuwayomiSource>>()
      ..extensionsGate = Completer<List<SuwayomiExtension>>()
      ..storesGate = Completer<List<SuwayomiExtensionStore>>()
      ..downloadStatusGate = Completer<(bool, List<SuwayomiDownloadItem>)>()
      ..downloadedChaptersGate = Completer<List<SuwayomiChapter>>()
      ..downloadSettingsGate = Completer<(String, bool)>();

    final lateBootstrap = service.checkConnection();
    final lateLib = service.refreshLibrary();
    final lateUpdates = service.refreshUpdates();
    final lateHistory = service.refreshHistory();
    final lateBrowse = service.refreshBrowse();
    final lateDownloads = service.refreshDownloads();
    final lateDownloaded = service.refreshDownloadedChapters();
    final lateSettings = service.refreshDownloadSettings();

    // Switch to online B (shares manga id = 1 with A).
    await service.saveConnection(
      url: 'http://server-b',
      mode: SuwayomiAuthMode.none,
      user: '',
      pass: '',
    );
    expect(service.status.connected, isTrue);
    expect(service.status.version, 'B-v1');
    expect(service.libraryMangas.single.id, 1);
    expect(service.libraryMangas.single.title, 'B Manga');

    // Now resolve every delayed response from A.
    serverA.bootstrapGate!.complete(const SuwayomiServerInfo(
      name: 'A',
      version: 'A-late',
      buildType: 'test',
      username: '',
      connected: true,
    ));
    serverA.categoriesGate!.complete([_category(1, 'A Category Late')]);
    serverA.libraryGate!.complete([_manga(1, 'A Manga Late')]);
    serverA.updatesGate!
        .complete([_chapter(99, 1, 'A Ch Late', 'A Manga Late')]);
    serverA.historyGate!
        .complete([_chapter(98, 1, 'A Hist Late', 'A Manga Late')]);
    serverA.sourcesGate!.complete([_source('999', 'A Source Late')]);
    serverA.extensionsGate!.complete([_extension('pkg.a', 'A Ext Late')]);
    serverA.storesGate!.complete([serverA.defaultStore]);
    serverA.downloadStatusGate!
        .complete((false, [_downloadItem(99, 1, 'A Download Late')]));
    serverA.downloadedChaptersGate!
        .complete([_chapter(97, 1, 'A Downloaded Late', 'A Manga Late')]);
    serverA.downloadSettingsGate!.complete(('/downloads/A-late', false));

    await Future.wait([
      lateBootstrap,
      lateLib,
      lateUpdates,
      lateHistory,
      lateBrowse,
      lateDownloads,
      lateDownloaded,
      lateSettings,
    ]);
    await tester.pump();

    expect(service.status.version, 'B-v1');
    expect(service.categories.single.name, 'B Category');
    expect(service.libraryMangas.single.id, 1);
    expect(service.libraryMangas.single.title, 'B Manga');
    expect(service.updates.single.name, 'B Ch 1');
    expect(service.history.single.name, 'B Ch 1');
    expect(service.sources.single.name, 'B Source');
    expect(service.extensions.single.name, 'B Ext');
    expect(service.stores.single.name, 'B Store');
    expect(service.downloadQueue.single.mangaTitle, 'B Manga');
    expect(service.downloadedChapters.single.name, 'B Ch 1');
    expect(service.backendDownloadsPath, '/downloads/B');
    expect(service.backendDownloadAsCbz, isTrue);
    await service.stopManagedServer();
  });

  testWidgets('stale WS push and reconnect/poll timers from A are cancelled',
      (tester) async {
    final serverA = _FakeServerClient(baseUrl: 'http://server-a', label: 'A');
    final serverB = _FakeServerClient(baseUrl: 'http://server-b', label: 'B')
      ..offline = true;
    clients['http://server-a||NONE|'] = serverA;
    clients['http://server-b||NONE|'] = serverB;

    await service.saveConnection(
      url: 'http://server-a',
      mode: SuwayomiAuthMode.none,
      user: '',
      pass: '',
    );
    // Trigger WS error so reconnect timer is scheduled on A.
    serverA.wsController!.addError(StateError('ws drop'));
    await tester.pump();

    // Also start library update poll timer on A.
    await service.triggerLibraryUpdate();
    expect(service.libraryUpdating, isTrue);

    final aStatusCallsBefore = serverA.downloadStatusCalls;
    final aWsSubsBefore = serverA.wsSubscriptions;

    // Switch to offline B: cancels WS, reconnect timer, download poll timer, update poll timer.
    await service.saveConnection(
      url: 'http://server-b',
      mode: SuwayomiAuthMode.none,
      user: '',
      pass: '',
    );
    expect(serverA.wsCancelled, isTrue);
    expectSessionEmpty();

    // Stale WS events arriving after switch are ignored.
    serverA.wsController!.add((true, [_downloadItem(77, 1, 'Stale WS A')]));
    serverA.wsOnFinished?.call([77]);
    serverA.wsController!.addError(StateError('late ws error'));
    await tester.pump(const Duration(seconds: 10));

    expectSessionEmpty();
    expect(serverA.downloadStatusCalls, aStatusCallsBefore);
    expect(serverA.wsSubscriptions, aWsSubsBefore);
    expect(serverB.downloadStatusCalls, 0);
    expect(serverB.wsSubscriptions, 0);
  });

  test('auth change on same URL resets session and increments epoch', () async {
    final serverA1 = _FakeServerClient(baseUrl: 'http://server-a', label: 'A');
    final serverA2 = _FakeServerClient(
      baseUrl: 'http://server-a',
      authMode: SuwayomiAuthMode.basicAuth,
      username: 'alice',
      password: 'secret',
      label: 'A',
    )..offline = true;
    clients['http://server-a||NONE|'] = serverA1;
    clients['http://server-a|alice|BASIC_AUTH|secret'] = serverA2;

    await service.saveConnection(
      url: 'http://server-a',
      mode: SuwayomiAuthMode.none,
      user: '',
      pass: '',
    );
    expect(service.status.connected, isTrue);
    final epochBefore = service.connectionEpoch;

    await service.saveConnection(
      url: 'http://server-a',
      mode: SuwayomiAuthMode.basicAuth,
      user: 'alice',
      pass: 'secret',
    );
    expect(service.connectionEpoch, greaterThan(epochBefore));
    expect(serverA1.wsCancelled, isTrue);
    expectSessionEmpty();
  });

  test('write operations are rejected when disconnected', () async {
    final client = _FakeServerClient(baseUrl: 'http://server-a', label: 'A')
      ..offline = true;
    clients['http://server-a||NONE|'] = client;
    await service.saveConnection(
      url: 'http://server-a',
      mode: SuwayomiAuthMode.none,
      user: '',
      pass: '',
    );
    expect(service.status.connected, isFalse);

    // Seed an extension with update to ensure updateAllExtensions guards before calling client.
    service.extensions = [_extension('pkg.test', 'Test', hasUpdate: true)];
    service.downloadReadAheadCount = 2;
    service.downloadAutoDeleteMode = 1;
    service.libraryDefaultCategoryId = 1;
    service.categories = [_category(1, 'Default')];

    await expectLater(service.triggerLibraryUpdate(), throwsStateError);
    await expectLater(service.triggerCategoryUpdate(1), throwsStateError);
    await expectLater(service.stopLibraryUpdate(), throwsStateError);
    await expectLater(service.clearHistory(), throwsStateError);
    await expectLater(
      service.toggleSourcePinned(_source('1', 'S')),
      throwsStateError,
    );
    await expectLater(service.removeRepo('https://r'), throwsStateError);
    await expectLater(
      service.exportExtensionToJar('pkg.test'),
      throwsStateError,
    );
    await expectLater(
      service.updateDownloadSettings(downloadAsCbz: true),
      throwsStateError,
    );
    await expectLater(service.enqueueDownloads([1]), throwsStateError);
    await expectLater(service.dequeueDownload(1), throwsStateError);
    await expectLater(service.reorderDownload(1, 0), throwsStateError);
    await expectLater(service.deleteDownloadedChapters([1]), throwsStateError);
    await expectLater(service.startDownloader(), throwsStateError);
    await expectLater(service.stopDownloader(), throwsStateError);
    await expectLater(service.clearDownloader(), throwsStateError);
    await expectLater(service.runLocalAutoBackup(force: true), throwsStateError);

    // Soft-error methods return failure status and set lastError without hitting client.
    await service.clearUpdateErrors();
    expect(service.lastError, contains('未连接到服务器'));
    await service.updateAllExtensions();
    expect(service.lastError, contains('未连接到服务器'));
    expect(await service.addRepoAndFetch('https://example.com/repo.json'),
        contains('未连接到服务器'));
    expect(await service.changeExtension('pkg.test', 'update'), isNull);
    expect(await service.convertAndInstallApk('a.apk'), contains('未连接到服务器'));
    expect(await service.installJarFile('a.jar'), contains('未连接到服务器'));

    // Internal automation hooks no-op when disconnected.
    await service.syncMangaTrackersProgress(1, 2);
    await service.handleChaptersMarkedRead(
      [_chapter(1, 1, 'Ch 1', 'M')],
      manual: false,
    );
    await service.triggerReadAheadDownloads(
      [_chapter(1, 1, 'Ch 1', 'M'), _chapter(2, 1, 'Ch 2', 'M')],
      0,
    );
    await service.applyPostAddToLibraryAutomation(1);

    expect(client.writeCalls, 0);
  });
}
