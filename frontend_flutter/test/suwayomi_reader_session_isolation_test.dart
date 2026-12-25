import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/image_manager.dart';
import 'package:pica_comic/suwayomi/suwayomi_client.dart';
import 'package:pica_comic/suwayomi/suwayomi_models.dart';
import 'package:pica_comic/suwayomi/suwayomi_reading_data.dart';
import 'package:pica_comic/suwayomi/suwayomi_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _SessionClient extends SuwayomiClient {
  _SessionClient({
    required super.baseUrl,
    super.authMode = SuwayomiAuthMode.none,
    super.username = '',
    super.password = '',
  });

  final List<({int chapterId, int lastPageRead, bool? isRead})> progressWrites =
      [];
  final List<({String url, String? cacheKey})> imageRequests = [];
  int historyRefreshes = 0;

  @override
  Future<SuwayomiServerInfo> bootstrap() async => SuwayomiServerInfo(
        name: baseUrl,
        version: 'test',
        buildType: '',
        username: username,
        connected: true,
      );

  @override
  Future<SuwayomiChapter> saveReadingProgress({
    required int chapterId,
    int? lastPageRead,
    bool? isRead,
  }) async {
    progressWrites.add((
      chapterId: chapterId,
      lastPageRead: lastPageRead ?? -1,
      isRead: isRead,
    ));
    return SuwayomiChapter.fromJson({
      'id': chapterId,
      'mangaId': 7,
      'chapterNumber': 1,
      'lastPageRead': lastPageRead ?? 0,
      'isRead': isRead ?? false,
    }, (path) => path ?? '');
  }

  @override
  Stream<DownloadProgress> loadAuthenticatedImage(
    String url, {
    String? cacheKey,
    Directory? cacheDirOverride,
  }) {
    imageRequests.add((url: url, cacheKey: cacheKey));
    return Stream<DownloadProgress>.value(
      DownloadProgress(10, 10, resolveUrl(url), 'cache/$cacheKey'),
    );
  }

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
    if (query.contains('chapters')) historyRefreshes++;
    return {
      'categories': <String, dynamic>{'nodes': []},
      'chapters': <String, dynamic>{'nodes': []},
      'mangas': <String, dynamic>{'nodes': []},
      'sources': <String, dynamic>{'nodes': []},
      'extensions': <String, dynamic>{'nodes': []},
      'downloadStatus': <String, dynamic>{
        'state': 'STOPPED',
        'queue': <dynamic>[],
      },
      'settings': <String, dynamic>{},
    };
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final service = SuwayomiService.instance;
  late _SessionClient serverA;
  late _SessionClient serverB;
  late SuwayomiManga sharedManga;
  late SuwayomiChapter sharedChapter;

  SuwayomiServerInfo connectedInfo(String name) => SuwayomiServerInfo(
        name: name,
        version: 'test',
        buildType: '',
        username: '',
        connected: true,
      );

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    serverA = _SessionClient(
      baseUrl: 'http://server-a.local:4567',
      authMode: SuwayomiAuthMode.basicAuth,
      username: 'alice',
      password: 'pw-a',
    );
    serverB = _SessionClient(
      baseUrl: 'http://server-b.local:4567',
      authMode: SuwayomiAuthMode.basicAuth,
      username: 'bob',
      password: 'pw-b',
    );
    sharedManga = SuwayomiManga.fromJson({'id': 7, 'title': 'Same ID Manga'},
        (path) => path ?? '');
    sharedChapter = SuwayomiChapter.fromJson({
      'id': 42,
      'mangaId': 7,
      'chapterNumber': 1,
      'sourceOrder': 1,
      'lastPageRead': 0,
      'fetchedAt': 100,
      'pageCount': 20,
    }, (path) => path ?? '');

    service
      ..serverUrl = serverA.baseUrl
      ..authMode = serverA.authMode
      ..username = serverA.username
      ..password = serverA.password
      ..client = serverA
      ..status = connectedInfo('server-a')
      ..lastError = null
      ..incognitoMode = false
      ..downloadedChapters = const []
      ..downloadAutoDeleteMode = 0
      ..trackAutoSyncAfterRead = false
      ..debugClientFactory = ({
        required String baseUrl,
        required SuwayomiAuthMode authMode,
        required String username,
        required String password,
        required String customUserAgent,
      }) {
        if (baseUrl.contains('server-b')) return serverB;
        return serverA;
      };
  });

  tearDown(() {
    service.debugClientFactory = null;
  });

  Future<void> switchToServerB(WidgetTester tester) async {
    final epochBefore = service.connectionEpoch;
    final switching = service.saveConnection(
      url: serverB.baseUrl,
      mode: serverB.authMode,
      user: serverB.username,
      pass: serverB.password,
    );
    expect(service.connectionEpoch, greaterThan(epochBefore));
    expect(identical(service.client, serverB), isTrue);
    await switching;
    await tester.pump();
  }

  testWidgets('debounced progress from Server A never leaks into Server B',
      (tester) async {
    final readerA = SuwayomiReadingData(
      manga: sharedManga,
      chapters: [sharedChapter],
    );
    try {
      // Flip page on Server A (starts 1200ms debounce timer).
      readerA.onReadingProgress(1, 5, 20);
      expect(serverA.progressWrites, isEmpty);

      await switchToServerB(tester);

      // Let the debounce timer fire after switching to Server B.
      await tester.pump(const Duration(seconds: 2));

      expect(serverB.progressWrites, isEmpty);
      expect(serverA.progressWrites, isEmpty);
    } finally {
      readerA.dispose();
      await service.stopManagedServer();
    }
  });

  testWidgets('immediate flush and exit from Server A never write to Server B',
      (tester) async {
    final readerA = SuwayomiReadingData(
      manga: sharedManga,
      chapters: [sharedChapter],
    );
    try {
      // Flip page on Server A, then switch to Server B before exit flush.
      readerA.onReadingProgress(1, 6, 20);
      await switchToServerB(tester);

      // Immediate progress update / exit flush on stale reader A.
      readerA.onReadingProgress(1, 7, 20, immediate: true);
      readerA.onReadingProgress(1, 20, 20, immediate: true);
      readerA.dispose();
      await tester.pump(const Duration(seconds: 2));

      expect(serverB.progressWrites, isEmpty);
      expect(serverA.progressWrites, isEmpty);
    } finally {
      await service.stopManagedServer();
    }
  });

  testWidgets(
      'stale Server A image load errors without touching Server B and cache key keeps Server A scope',
      (tester) async {
    final readerA = SuwayomiReadingData(
      manga: sharedManga,
      chapters: [sharedChapter],
    );
    try {
      final keyBeforeSwitch = readerA.buildImageKey(
        1,
        0,
        '/api/v1/manga/7/chapter/42/page/0',
      );
      expect(keyBeforeSwitch, contains('origin=${serverA.normalizedOrigin}'));
      expect(keyBeforeSwitch, contains('acct=${serverA.accountScope}'));

      await switchToServerB(tester);

      await expectLater(
        readerA.loadImageNetwork(1, 0, '/api/v1/manga/7/chapter/42/page/0'),
        emitsError(isA<StateError>()),
      );
      expect(serverB.imageRequests, isEmpty);
      expect(serverA.imageRequests, isEmpty);

      final keyAfterSwitch = readerA.buildImageKey(
        1,
        0,
        '/api/v1/manga/7/chapter/42/page/0',
      );
      expect(keyAfterSwitch, equals(keyBeforeSwitch));
      expect(keyAfterSwitch, isNot(contains(serverB.normalizedOrigin)));
      expect(keyAfterSwitch, isNot(contains(serverB.accountScope)));
    } finally {
      readerA.dispose();
      await service.stopManagedServer();
    }
  });

  testWidgets('normal reconnect on the same Server A preserves progress & images',
      (tester) async {
    final readerA = SuwayomiReadingData(
      manga: sharedManga,
      chapters: [sharedChapter],
    );
    addTearDown(readerA.dispose);
    final epochBefore = service.connectionEpoch;

    // Simulate transient disconnect and reconnect on the same Server A.
    service.status = SuwayomiServerInfo.disconnected;
    await tester.pump();
    service.status = connectedInfo('server-a');
    await tester.pump();

    expect(service.connectionEpoch, equals(epochBefore));
    expect(identical(service.client, serverA), isTrue);

    readerA.onReadingProgress(1, 9, 20);
    await tester.pump(const Duration(seconds: 2));
    expect(serverA.progressWrites, hasLength(1));
    expect(serverA.progressWrites.single.chapterId, 42);
    expect(serverA.progressWrites.single.lastPageRead, 8);

    final events = await readerA
        .loadImageNetwork(1, 0, '/api/v1/manga/7/chapter/42/page/0')
        .toList();
    expect(events, hasLength(1));
    expect(serverA.imageRequests, hasLength(1));
    expect(
      serverA.imageRequests.single.cacheKey,
      contains('origin=${serverA.normalizedOrigin}'),
    );
  });
}
