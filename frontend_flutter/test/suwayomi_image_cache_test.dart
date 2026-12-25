import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/image_loader/stream_image_provider.dart';
import 'package:pica_comic/foundation/image_manager.dart';
import 'package:pica_comic/suwayomi/suwayomi_client.dart';
import 'package:pica_comic/suwayomi/suwayomi_data_storage_page.dart';
import 'package:pica_comic/suwayomi/suwayomi_models.dart';
import 'package:pica_comic/suwayomi/suwayomi_reading_data.dart';
import 'package:pica_comic/suwayomi/suwayomi_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

SuwayomiManga _manga(int id) => SuwayomiManga.fromJson(
      {'id': id, 'title': 'Manga $id', 'sourceId': '100', 'inLibrary': true},
      (p) => p ?? '',
    );

SuwayomiChapter _chapter({
  required int id,
  required int mangaId,
  required int sourceOrder,
  int fetchedAt = 1000,
  int pageCount = 3,
}) =>
    SuwayomiChapter.fromJson(
      {
        'id': id,
        'mangaId': mangaId,
        'name': 'Ch $id',
        'chapterNumber': sourceOrder.toDouble(),
        'sourceOrder': sourceOrder,
        'fetchedAt': fetchedAt.toString(),
        'pageCount': pageCount,
      },
      (p) => p ?? '',
    );

Future<List<int>> _readAllBytes(Stream<DownloadProgress> stream) async {
  DownloadProgress? last;
  await for (final progress in stream) {
    last = progress;
  }
  expect(last, isNotNull);
  return last!.data ?? await last.getFile().readAsBytes();
}

class _StartupTestClient extends SuwayomiClient {
  _StartupTestClient({
    required super.baseUrl,
    super.authMode,
    super.username,
    super.password,
    super.customUserAgent,
    required this.online,
  });

  final bool online;
  int clearCachedImagesCalls = 0;

  @override
  Future<SuwayomiServerInfo> bootstrap() async {
    if (!online) {
      throw const SocketException('offline');
    }
    return const SuwayomiServerInfo(
      name: 'Test Server',
      version: '1.0',
      buildType: 'test',
      username: 'tester',
      connected: true,
    );
  }

  @override
  Future<Map<String, dynamic>> execute(
    String query, {
    Map<String, dynamic>? variables,
    bool allowRefresh = true,
  }) async {
    if (query.contains('clearCachedImages')) {
      clearCachedImagesCalls++;
      return {
        'clearCachedImages': {'cachedPages': true},
      };
    }
    return const {};
  }
}

class _ManualClearTestClient extends SuwayomiClient {
  _ManualClearTestClient({
    required super.baseUrl,
    required this.response,
  });

  final Map<String, dynamic> response;
  int calls = 0;

  @override
  Future<Map<String, dynamic>> execute(
    String query, {
    Map<String, dynamic>? variables,
    bool allowRefresh = true,
  }) async {
    calls++;
    return response;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final previousHttpOverrides = HttpOverrides.current;
  setUpAll(() {
    HttpOverrides.global = null;
  });
  tearDownAll(() {
    HttpOverrides.global = previousHttpOverrides;
  });

  late Directory tempCacheDir;
  late HttpServer server;
  late String serverUrl;
  late List<String> requestedPaths;
  late List<int> Function(HttpRequest request) responseBytes;

  setUp(() async {
    tempCacheDir =
        await Directory.systemTemp.createTemp('yomihime_img_cache_test_');
    SuwayomiClient.debugImageCacheDirOverride = tempCacheDir;
    SuwayomiClient.resetImageCacheGenerationForTesting();
    SuwayomiService.instance.debugClientFactory = null;

    requestedPaths = [];
    responseBytes = (req) => utf8.encode('default:${req.uri}');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    serverUrl = 'http://127.0.0.1:${server.port}';
    server.listen((req) {
      requestedPaths.add(req.uri.toString());
      final bytes = responseBytes(req);
      req.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType('image', 'png')
        ..add(bytes)
        ..close();
    });
  });

  tearDown(() async {
    SuwayomiService.instance.debugClientFactory = null;
    SuwayomiClient.debugImageCacheDirOverride = null;
    await server.close(force: true);
    if (await tempCacheDir.exists()) {
      await tempCacheDir.delete(recursive: true);
    }
  });

  group('M-03 image cache identity isolation', () {
    test(
        'reordered chapter reusing same index path does not return stale cached bytes after client restart',
        () async {
      final manga = _manga(10);
      const sharedPath = '/api/v1/manga/10/chapter/1/page/0';

      var payload = 'CHAPTER_A_BYTES';
      responseBytes = (_) => utf8.encode(payload);

      // Session 1: Chapter A at sourceOrder=1
      final client1 = SuwayomiClient(baseUrl: serverUrl);
      SuwayomiService.instance.client = client1;
      final dataA = SuwayomiReadingData(
        manga: manga,
        chapters: [_chapter(id: 101, mangaId: 10, sourceOrder: 1)],
      );
      final bytesA1 = await _readAllBytes(
        dataA.loadImageNetwork(1, 0, '$serverUrl$sharedPath'),
      );
      expect(utf8.decode(bytesA1), 'CHAPTER_A_BYTES');
      expect(requestedPaths, hasLength(1));

      // Verify same chapter hits disk cache without re-requesting
      final bytesA2 = await _readAllBytes(
        dataA.loadImageNetwork(1, 0, '$serverUrl$sharedPath'),
      );
      expect(utf8.decode(bytesA2), 'CHAPTER_A_BYTES');
      expect(requestedPaths, hasLength(1));

      // Simulate restart + reorder: new client pointing to same temp cache dir, Chapter B now takes index 1
      payload = 'CHAPTER_B_BYTES';
      final client2 = SuwayomiClient(baseUrl: serverUrl);
      SuwayomiService.instance.client = client2;
      final dataB = SuwayomiReadingData(
        manga: manga,
        chapters: [_chapter(id: 202, mangaId: 10, sourceOrder: 1)],
      );
      final bytesB = await _readAllBytes(
        dataB.loadImageNetwork(1, 0, '$serverUrl$sharedPath'),
      );
      expect(utf8.decode(bytesB), 'CHAPTER_B_BYTES');
      expect(requestedPaths, hasLength(2));
    });

    test(
        'switching account (username, authMode, accessToken) on same server URL never shares cached images',
        () async {
      final manga = _manga(11);
      final chapter = _chapter(id: 301, mangaId: 11, sourceOrder: 1);
      final url = '$serverUrl/api/v1/manga/11/chapter/1/page/0';

      responseBytes = (req) {
        final auth = req.headers.value(HttpHeaders.authorizationHeader) ?? 'none';
        return utf8.encode('resp:$auth');
      };

      final basicAlice = SuwayomiClient(
        baseUrl: serverUrl,
        authMode: SuwayomiAuthMode.basicAuth,
        username: 'alice',
        password: 'pw1',
      );
      final basicBob = SuwayomiClient(
        baseUrl: serverUrl,
        authMode: SuwayomiAuthMode.basicAuth,
        username: 'bob',
        password: 'pw2',
      );
      final uiToken1 = SuwayomiClient(
        baseUrl: serverUrl,
        authMode: SuwayomiAuthMode.uiLogin,
        username: 'alice',
        accessToken: 'token-1',
      );
      final uiToken2 = SuwayomiClient(
        baseUrl: serverUrl,
        authMode: SuwayomiAuthMode.uiLogin,
        username: 'alice',
        accessToken: 'token-2',
      );

      SuwayomiService.instance.client = basicAlice;
      final aliceData = SuwayomiReadingData(manga: manga, chapters: [chapter]);
      final r1 =
          utf8.decode(await _readAllBytes(aliceData.loadImageNetwork(1, 0, url)));
      expect(r1, contains('Basic'));

      SuwayomiService.instance.client = basicBob;
      final bobData = SuwayomiReadingData(manga: manga, chapters: [chapter]);
      final r2 =
          utf8.decode(await _readAllBytes(bobData.loadImageNetwork(1, 0, url)));
      expect(r2, isNot(equals(r1)));

      SuwayomiService.instance.client = uiToken1;
      final token1Data = SuwayomiReadingData(manga: manga, chapters: [chapter]);
      final r3 = utf8
          .decode(await _readAllBytes(token1Data.loadImageNetwork(1, 0, url)));
      expect(r3, 'resp:Bearer token-1');

      SuwayomiService.instance.client = uiToken2;
      final token2Data = SuwayomiReadingData(manga: manga, chapters: [chapter]);
      final r4 = utf8
          .decode(await _readAllBytes(token2Data.loadImageNetwork(1, 0, url)));
      expect(r4, 'resp:Bearer token-2');

      expect(requestedPaths, hasLength(4));
    });

    test('chapter content version update misses previous disk cache entry',
        () async {
      final manga = _manga(12);
      final url = '$serverUrl/api/v1/manga/12/chapter/1/page/0';
      var payload = 'VERSION_1';
      responseBytes = (_) => utf8.encode(payload);

      SuwayomiService.instance.client = SuwayomiClient(baseUrl: serverUrl);
      final dataV1 = SuwayomiReadingData(
        manga: manga,
        chapters: [
          _chapter(id: 401, mangaId: 12, sourceOrder: 1, fetchedAt: 100, pageCount: 2),
        ],
      );
      final bytesV1 =
          await _readAllBytes(dataV1.loadImageNetwork(1, 0, url));
      expect(utf8.decode(bytesV1), 'VERSION_1');

      payload = 'VERSION_2';
      final dataV2 = SuwayomiReadingData(
        manga: manga,
        chapters: [
          _chapter(id: 401, mangaId: 12, sourceOrder: 1, fetchedAt: 200, pageCount: 3),
        ],
      );
      final bytesV2 =
          await _readAllBytes(dataV2.loadImageNetwork(1, 0, url));
      expect(utf8.decode(bytesV2), 'VERSION_2');
      expect(requestedPaths, hasLength(2));
    });

    test(
        'memory ImageProvider key distinguishes server, account, chapter id, page index, and cache-clear generation',
        () async {
      final manga = _manga(13);
      const url = '/api/v1/manga/13/chapter/1/page/0';

      SuwayomiService.instance.client = SuwayomiClient(
        baseUrl: 'http://server-a:4567',
        authMode: SuwayomiAuthMode.uiLogin,
        username: 'alice',
        accessToken: 't1',
      );
      final chA = SuwayomiReadingData(
        manga: manga,
        chapters: [_chapter(id: 1, mangaId: 13, sourceOrder: 1)],
      );
      final chB = SuwayomiReadingData(
        manga: manga,
        chapters: [_chapter(id: 2, mangaId: 13, sourceOrder: 1)],
      );

      final pA0 = chA.createImageProvider(1, 0, url) as StreamImageProvider;
      final pA0Same = chA.createImageProvider(1, 0, url) as StreamImageProvider;
      final pA1 = chA.createImageProvider(1, 1, url) as StreamImageProvider;
      final pB0 = chB.createImageProvider(1, 0, url) as StreamImageProvider;

      expect(pA0, equals(pA0Same));
      expect(pA0.hashCode, equals(pA0Same.hashCode));
      expect(await pA0.obtainKey(ImageConfiguration.empty), equals(pA0Same));
      expect(pA0, isNot(equals(pA1)));
      expect(pA0, isNot(equals(pB0)));

      // Different account on same server
      SuwayomiService.instance.client = SuwayomiClient(
        baseUrl: 'http://server-a:4567',
        authMode: SuwayomiAuthMode.uiLogin,
        username: 'bob',
        accessToken: 't2',
      );
      final chOtherAccount = SuwayomiReadingData(
        manga: manga,
        chapters: [_chapter(id: 1, mangaId: 13, sourceOrder: 1)],
      );
      final pOtherAccount =
          chOtherAccount.createImageProvider(1, 0, url) as StreamImageProvider;
      expect(pA0, isNot(equals(pOtherAccount)));

      // Different server origin
      SuwayomiService.instance.client = SuwayomiClient(
        baseUrl: 'http://server-b:4567',
        authMode: SuwayomiAuthMode.uiLogin,
        username: 'alice',
        accessToken: 't1',
      );
      final chOtherServer = SuwayomiReadingData(
        manga: manga,
        chapters: [_chapter(id: 1, mangaId: 13, sourceOrder: 1)],
      );
      final pOtherServer =
          chOtherServer.createImageProvider(1, 0, url) as StreamImageProvider;
      expect(pA0, isNot(equals(pOtherServer)));

      // Cache clear increments generation so memory key changes
      SuwayomiService.instance.client = SuwayomiClient(
        baseUrl: 'http://server-a:4567',
        authMode: SuwayomiAuthMode.uiLogin,
        username: 'alice',
        accessToken: 't1',
      );
      final chAfterClear = SuwayomiReadingData(
        manga: manga,
        chapters: [_chapter(id: 1, mangaId: 13, sourceOrder: 1)],
      );
      await SuwayomiClient.clearDiskImageCacheDetailed(
        cacheDirOverride: tempCacheDir,
      );
      final pAfterClear =
          chAfterClear.createImageProvider(1, 0, url) as StreamImageProvider;
      expect(pA0, isNot(equals(pAfterClear)));
    });
  });

  group('M-04 local image cache clearing', () {
    test('detailed clear deletes cached files and forces re-request from server',
        () async {
      final client = SuwayomiClient(baseUrl: serverUrl);
      final url = '$serverUrl/api/v1/manga/20/chapter/1/page/0';
      var payload = 'IMG_V1';
      responseBytes = (_) => utf8.encode(payload);

      final first =
          await _readAllBytes(client.loadAuthenticatedImage(url));
      expect(utf8.decode(first), 'IMG_V1');
      expect(requestedPaths, hasLength(1));

      final genBefore = SuwayomiClient.imageCacheGeneration;
      final result = await SuwayomiClient.clearDiskImageCacheDetailed(
        cacheDirOverride: tempCacheDir,
      );
      expect(result.removedCount, 1);
      expect(result.failedCount, 0);
      expect(result.skippedActiveTempCount, 0);
      expect(SuwayomiClient.imageCacheGeneration, greaterThan(genBefore));

      payload = 'IMG_V2';
      final second =
          await _readAllBytes(client.loadAuthenticatedImage(url));
      expect(utf8.decode(second), 'IMG_V2');
      expect(requestedPaths, hasLength(2));
    });

    test('skips active temp and staging files while deleting normal cache files',
        () async {
      final normal1 = File('${tempCacheDir.path}${Platform.pathSeparator}a.img')
        ..writeAsBytesSync([1, 2, 3]);
      final normal2 = File('${tempCacheDir.path}${Platform.pathSeparator}b.img')
        ..writeAsBytesSync([4, 5, 6]);
      final activeTmp = File(
        '${tempCacheDir.path}${Platform.pathSeparator}c.img.tmp.123.0',
      )..writeAsBytesSync([7, 8]);
      final activePart = File(
        '${tempCacheDir.path}${Platform.pathSeparator}d.img.part',
      )..writeAsBytesSync([9, 10]);

      final result = await SuwayomiClient.clearDiskImageCacheDetailed(
        cacheDirOverride: tempCacheDir,
      );
      expect(result.removedCount, 2);
      expect(result.failedCount, 0);
      expect(result.skippedActiveTempCount, 2);
      expect(normal1.existsSync(), isFalse);
      expect(normal2.existsSync(), isFalse);
      expect(activeTmp.existsSync(), isTrue);
      expect(activePart.existsSync(), isTrue);
    });

    test(
        'locked or unremovable file does not abort deletion of other files and increments failedCount',
        () async {
      final locked =
          File('${tempCacheDir.path}${Platform.pathSeparator}locked.img')
            ..writeAsBytesSync([1]);
      final removable =
          File('${tempCacheDir.path}${Platform.pathSeparator}removable.img')
            ..writeAsBytesSync([2]);

      final result = await SuwayomiClient.clearDiskImageCacheDetailed(
        cacheDirOverride: tempCacheDir,
        deleteFile: (file) async {
          if (file.path == locked.path) {
            throw FileSystemException('locked by another process', file.path);
          }
          await file.delete();
        },
      );
      expect(result.removedCount, 1);
      expect(result.failedCount, 1);
      expect(result.skippedActiveTempCount, 0);
      expect(locked.existsSync(), isTrue);
      expect(removable.existsSync(), isFalse);
    });

    test(
        'startup clear clears local disk cache even when disconnected, and clears backend too when connected',
        () async {
      final service = SuwayomiService.instance;
      SharedPreferences.setMockInitialValues({
        // Use non-loopback URL so init() does not try to spawn local java.exe
        'suwayomi_url': 'http://198.51.100.10:4567',
        'suwayomi_jar_path': '${tempCacheDir.path}${Platform.pathSeparator}missing.jar',
        'suwayomi_clear_cache_on_start': true,
      });

      // Disconnected startup
      final offlineCached =
          File('${tempCacheDir.path}${Platform.pathSeparator}offline.img')
            ..writeAsBytesSync([1, 2, 3]);
      late _StartupTestClient offlineClient;
      service.debugClientFactory = ({
        required String baseUrl,
        required SuwayomiAuthMode authMode,
        required String username,
        required String password,
        required String customUserAgent,
      }) {
        offlineClient = _StartupTestClient(
          baseUrl: baseUrl,
          authMode: authMode,
          username: username,
          password: password,
          customUserAgent: customUserAgent,
          online: false,
        );
        return offlineClient;
      };
      service.initialized = false;
      await service.init();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(service.status.connected, isFalse);
      expect(offlineCached.existsSync(), isFalse);
      expect(offlineClient.clearCachedImagesCalls, 0);

      // Connected startup
      final onlineCached =
          File('${tempCacheDir.path}${Platform.pathSeparator}online.img')
            ..writeAsBytesSync([4, 5, 6]);
      late _StartupTestClient onlineClient;
      service.debugClientFactory = ({
        required String baseUrl,
        required SuwayomiAuthMode authMode,
        required String username,
        required String password,
        required String customUserAgent,
      }) {
        onlineClient = _StartupTestClient(
          baseUrl: baseUrl,
          authMode: authMode,
          username: username,
          password: password,
          customUserAgent: customUserAgent,
          online: true,
        );
        return onlineClient;
      };
      service.initialized = false;
      await service.init();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(service.status.connected, isTrue);
      expect(onlineCached.existsSync(), isFalse);
      expect(onlineClient.clearCachedImagesCalls, 1);
    });

    test(
        'in-flight loadAuthenticatedImage finishing after clear does not write stale bytes back to disk cache',
        () async {
      final firstRequestStarted = Completer<void>();
      final releaseFirstResponse = Completer<void>();
      var requestCount = 0;

      final gatedServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => gatedServer.close(force: true));
      final gatedUrl = 'http://127.0.0.1:${gatedServer.port}';
      gatedServer.listen((req) async {
        requestCount++;
        final current = requestCount;
        if (current == 1) {
          if (!firstRequestStarted.isCompleted) {
            firstRequestStarted.complete();
          }
          await releaseFirstResponse.future;
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType('image', 'png')
            ..add(utf8.encode('STALE_INFLIGHT_V1'))
            ..close();
        } else {
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType('image', 'png')
            ..add(utf8.encode('FRESH_AFTER_CLEAR_V2'))
            ..close();
        }
      });

      final client = SuwayomiClient(baseUrl: gatedUrl);
      final imageUrl = '$gatedUrl/api/v1/manga/99/chapter/1/page/0';

      final firstFuture = () async {
        DownloadProgress? last;
        await for (final progress
            in client.loadAuthenticatedImage(imageUrl)) {
          last = progress;
        }
        return last!;
      }();

      await firstRequestStarted.future;
      final genBefore = SuwayomiClient.imageCacheGeneration;
      await SuwayomiClient.clearDiskImageCacheDetailed(
        cacheDirOverride: tempCacheDir,
      );
      expect(SuwayomiClient.imageCacheGeneration, greaterThan(genBefore));

      releaseFirstResponse.complete();
      final firstProgress = await firstFuture;
      expect(utf8.decode(firstProgress.data!), 'STALE_INFLIGHT_V1');
      expect(firstProgress.savePath, isEmpty);

      // No stale .img or .tmp files should exist on disk after the clear.
      final entriesAfterStale =
          tempCacheDir.listSync(followLinks: false).toList();
      expect(entriesAfterStale, isEmpty);

      // Subsequent request must hit the server and persist the fresh bytes.
      final freshBytes =
          await _readAllBytes(client.loadAuthenticatedImage(imageUrl));
      expect(utf8.decode(freshBytes), 'FRESH_AFTER_CLEAR_V2');
      expect(requestCount, 2);
      final entriesAfterFresh =
          tempCacheDir.listSync(followLinks: false).whereType<File>().toList();
      expect(entriesAfterFresh, hasLength(1));
      expect(
        utf8.decode(await entriesAfterFresh.single.readAsBytes()),
        'FRESH_AFTER_CLEAR_V2',
      );
    });

    test(
        'manual chapter page clear reports backend failure when cachedPages is not true while still clearing local cache',
        () async {
      final falseClient = _ManualClearTestClient(
        baseUrl: serverUrl,
        response: const {
          'clearCachedImages': {'cachedPages': false},
        },
      );
      var localClearCalls = 0;
      final falseSummary = await clearChapterPageCacheWithSummary(
        connected: true,
        client: falseClient,
        clearLocal: () async {
          localClearCalls++;
          return const LocalImageCacheClearResult(
            removedCount: 2,
            failedCount: 0,
            skippedActiveTempCount: 1,
          );
        },
      );
      expect(falseClient.calls, 1);
      expect(localClearCalls, 1);
      expect(falseSummary, contains('后端：清除失败'));
      expect(falseSummary, isNot(contains('后端：已清除')));
      expect(falseSummary, contains('本地：已清除 2 个文件'));
      expect(falseSummary, contains('跳过写入中临时文件 1 个'));

      final nullClient = _ManualClearTestClient(
        baseUrl: serverUrl,
        response: const {'clearCachedImages': null},
      );
      final nullSummary = await clearChapterPageCacheWithSummary(
        connected: true,
        client: nullClient,
        clearLocal: () async => const LocalImageCacheClearResult(
          removedCount: 1,
          failedCount: 0,
          skippedActiveTempCount: 0,
        ),
      );
      expect(nullSummary, contains('后端：清除失败'));
      expect(nullSummary, isNot(contains('后端：已清除')));
      expect(nullSummary, contains('本地：已清除 1 个文件'));

      final okClient = _ManualClearTestClient(
        baseUrl: serverUrl,
        response: const {
          'clearCachedImages': {'cachedPages': true},
        },
      );
      final okSummary = await clearChapterPageCacheWithSummary(
        connected: true,
        client: okClient,
        clearLocal: () async => const LocalImageCacheClearResult(
          removedCount: 3,
          failedCount: 0,
          skippedActiveTempCount: 0,
        ),
      );
      expect(okSummary, contains('后端：已清除'));
      expect(okSummary, contains('本地：已清除 3 个文件'));
    });
  });
}
