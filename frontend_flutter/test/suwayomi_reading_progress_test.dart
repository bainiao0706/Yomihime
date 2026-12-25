import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';
import 'package:pica_comic/suwayomi/suwayomi_client.dart';
import 'package:pica_comic/suwayomi/suwayomi_models.dart';
import 'package:pica_comic/suwayomi/suwayomi_reading_data.dart';
import 'package:pica_comic/suwayomi/suwayomi_service.dart';

final chapter = SuwayomiChapter.fromJson({
  'id': 42,
  'mangaId': 7,
  'chapterNumber': 1,
  'isDownloaded': true,
}, (path) => path ?? '');

class _Client extends SuwayomiClient {
  _Client() : super(baseUrl: 'http://localhost');
  int completions = 0;
  int tracks = 0;
  final deleted = <int>[];
  Completer<SuwayomiChapter>? response;
  bool fail = false;
  final writes = <int>[];
  Completer<void>? holdFirst;
  int? stored;
  bool failPage = false;
  int serverPage = 29;
  bool conflict = false;
  String pagesQuery = '';
  bool skippedSync = false;
  Completer<void>? holdPages;

  @override
  Future<SuwayomiChapter> updateChapter({
    required int chapterId,
    bool? isRead,
    bool? isBookmarked,
    int? lastPageRead,
  }) async {
    writes.add(lastPageRead!);
    if (writes.length == 1 && holdFirst != null) await holdFirst!.future;
    if (failPage) throw StateError('offline');
    stored = lastPageRead;
    serverPage = lastPageRead;
    if (isRead == true) {
      completions++;
      if (fail) throw StateError('offline');
      if (response != null) return response!.future;
    }
    return chapter.copyWith(isRead: isRead, lastPageRead: lastPageRead);
  }

  @override
  Future<void> deleteDownloadedChapters(List<int> chapterIds) async {
    deleted.addAll(chapterIds);
  }

  @override
  Future<List<SuwayomiChapter>> getDownloadedChapters({
    int first = 200,
    int maxTotal = 2000,
  }) async =>
      [];

  @override
  Future<Map<String, dynamic>> execute(
    String query, {
    Map<String, dynamic>? variables,
    bool allowRefresh = true,
  }) async {
    if (query.contains('fetchChapterPages')) {
      pagesQuery = query;
      skippedSync = (variables?['input'] as Map)['skipProgressSync'] == true;
      final snapshotPage = serverPage;
      final snapshotConflict = conflict;
      if (holdPages != null) await holdPages!.future;
      return {
        'fetchChapterPages': {
          'pages': List.generate(40, (i) => '/page/$i'),
          'chapter': {
            'id': 42, 'mangaId': 7, 'chapterNumber': 1,
            'user': {'lastPageRead': snapshotPage},
          },
          'syncConflict': snapshotConflict ? {'remotePage': 29, 'deviceName': 'KOReader'} : null,
        }
      };
    }
    if (query.contains('MangaTrackProgress')) {
      return {
        'manga': {
          'trackRecords': {
            'nodes': [
              {'id': 1, 'lastChapterRead': 0}
            ],
          },
        },
      };
    }
    if (query.contains('mutation UpdateTrack')) tracks++;
    return {
      'categories': <String, dynamic>{'nodes': []},
      'chapters': <String, dynamic>{'nodes': []},
      'mangas': <String, dynamic>{'nodes': []},
    };
  }
}

void main() {
  final service = SuwayomiService.instance;
  late _Client client;
  late SuwayomiReadingData data;
  setUp(() {
    client = _Client();
    service
      ..client = client
      ..status = const SuwayomiServerInfo(
        name: 'test',
        version: 'test',
        buildType: '',
        username: '',
        connected: true,
      )
      ..lastError = null
      ..incognitoMode = false
      ..downloadedChapters = [chapter]
      ..downloadAutoDeleteMode = 1
      ..downloadAllowDeleteBookmarked = false
      ..trackAutoSyncAfterRead = true;
    data = SuwayomiReadingData(
      manga: SuwayomiManga.fromJson({'id': 7}, (path) => path ?? ''),
      chapters: [chapter],
    );
  });

  testWidgets('private chapter skips sync and remains private through exit', (tester) async {
    service.incognitoMode = true;
    expect((await data.loadEpNetwork(1)).success, isTrue);
    expect(client.skippedSync, isTrue);
    data.onReadingProgress(1, 12, 40);
    service.incognitoMode = false;
    data.onReadingProgress(1, 40, 40, immediate: true);
    data.dispose();
    await tester.pump(const Duration(seconds: 2));
    expect(client.writes, isEmpty);
    expect(client.tracks, 0);
    expect(client.deleted, isEmpty);
  });

  testWidgets('entering private mode cancels pending progress', (tester) async {
    data.onReadingProgress(1, 12, 40);
    service.incognitoMode = true;
    await tester.pump(const Duration(seconds: 2));
    data.dispose();
    expect(client.writes, isEmpty);
  });

  testWidgets('opening a synced chapter never writes stale page zero', (tester) async {
    expect((await data.loadEpNetwork(1)).success, isTrue);
    await tester.pump();
    expect(client.writes, isEmpty);
    expect(client.serverPage, 29);
    expect(data.resumePage(1), 30);
    expect(client.pagesQuery, contains('syncConflict'));
    expect(client.pagesQuery, contains('lastPageRead'));
    appdata.settings[9] = '5';
    appdata.implicitData[1] = '0';
    final logic = ComicReadingPageLogic(1, data, 1, () {})
      ..urls = List.filled(40, '')
      ..applyResumePage(data.resumePage(1)!);
    addTearDown(logic.disposeResources);
    expect(logic.pageController.initialPage, 15);
    logic.index = 29;
    logic.reportReadingProgress(immediate: true);
    await tester.pump();
    expect(client.serverPage, 29);
  });

  for (final useRemote in [true, false, null]) {
    testWidgets('KOReader prompt decision $useRemote', (tester) async {
      client.serverPage = 0;
      client.conflict = true;
      final decision = Completer<bool?>();
      (int, int, String)? prompt;
      data.chooseRemotePage = (local, remote, device) {
        prompt = (local, remote, device);
        return decision.future;
      };
      final open = data.loadEpNetwork(1);
      await tester.pump();
      expect(prompt, (1, 30, 'KOReader'));
      data.onReadingProgress(1, 1, 40, immediate: true);
      expect(client.writes, isEmpty);
      decision.complete(useRemote);
      final result = await open;
      expect(result.error, useRemote == null, reason: result.errorMessage);
      if (useRemote == null) {
        data.onReadingProgress(1, 1, 40, immediate: true);
        expect(client.writes, isEmpty);
      } else {
        expect(client.writes, [useRemote ? 29 : 0]);
        client.conflict = false;
        await data.loadEpNetwork(1);
        expect(data.resumePage(1), useRemote ? 30 : 1);
      }
    });
  }

  testWidgets('a late conflict cannot use the replacement load dialog', (tester) async {
    final logic = ComicReadingPageLogic(1, data, 1, () {});
    addTearDown(logic.disposeResources);
    final gate = Completer<void>();
    client
      ..serverPage = 0
      ..conflict = true
      ..holdPages = gate;
    logic.beginEpisodeLoad(1);
    data.chooseRemotePage = (local, remote, device) async => null;
    final old = data.loadEp(1);
    await tester.pump();
    logic.reload();
    logic.beginEpisodeLoad(1);
    client
      ..holdPages = null
      ..conflict = false
      ..serverPage = 9;
    var prompts = 0;
    data.chooseRemotePage = (local, remote, device) async {
      prompts++;
      return true;
    };
    expect((await data.loadEp(1)).success, isTrue);
    gate.complete();
    await old;
    expect(client.writes, isEmpty);
    expect(prompts, 0);
    expect(data.resumePage(1), 10);
  });

  testWidgets('invalidation stops a pending choice before the next build', (tester) async {
    final logic = ComicReadingPageLogic(1, data, 1, () {});
    addTearDown(logic.disposeResources);
    final decision = Completer<bool?>();
    client.conflict = true;
    logic.beginEpisodeLoad(1);
    data.chooseRemotePage = (local, remote, device) => decision.future;
    final pending = data.loadEp(1);
    await tester.pump();
    logic.reload();
    decision.complete(true);
    expect((await pending).error, isTrue);
    expect(client.writes, isEmpty);
  });

  testWidgets('exit while awaiting a decision prevents a late write', (tester) async {
    final decision = Completer<bool?>();
    client.conflict = true;
    data.chooseRemotePage = (local, remote, device) => decision.future;
    final pending = data.loadEp(1);
    await tester.pump();
    data.dispose();
    decision.complete(true);
    await pending;
    expect(client.writes, isEmpty);
  });

  testWidgets('keep local and bound stale out-of-range positions', (tester) async {
    client.serverPage = 0;
    await data.loadEpNetwork(1);
    expect(data.resumePage(1), 1);
    client.serverPage = 100;
    await data.loadEpNetwork(1);
    expect(data.resumePage(1), 40);
    expect(client.writes, isEmpty);
  });

  testWidgets('late page 15 cannot overwrite page 20 on exit', (tester) async {
    client.holdFirst = Completer();
    data.onReadingProgress(1, 15, 30);
    await tester.pump(const Duration(seconds: 2));
    data.onReadingProgress(1, 17, 30, immediate: true);
    data.onReadingProgress(1, 20, 30);
    data.dispose();
    final reopen = client.waitForReadingProgress(42).then((_) => client.stored);
    await tester.pump();
    expect(client.writes, [14]);
    client.holdFirst!.complete();
    await tester.pump();
    expect(client.writes, [14, 19]);
    expect(await reopen, 19);
    expect(client.stored, 19);
  });

  testWidgets('backward progress after completion remains valid', (tester) async {
    client.holdFirst = Completer();
    data.onReadingProgress(1, 20, 20);
    data.onReadingProgress(1, 5, 20, immediate: true);
    await tester.pump();
    expect(client.writes, [19]);
    client.holdFirst!.complete();
    await tester.pump();
    expect(client.stored, 4);
    expect(client.completions, 1);
  });

  testWidgets('ordinary write failure is visible and permits retry', (tester) async {
    client.failPage = true;
    data.onReadingProgress(1, 8, 30, immediate: true);
    await tester.pump();
    expect(service.lastError, contains('进度'));
    client.failPage = false;
    data.onReadingProgress(1, 8, 30, immediate: true);
    await tester.pump();
    expect(client.stored, 7);
  });

  testWidgets('no effects before acknowledgment, even on exit', (tester) async {
    client.response = Completer();
    data.onReadingProgress(1, 20, 20);
    data.onReadingProgress(1, 20, 20, immediate: true);
    data.dispose();
    await tester.pump();
    expect(client.deleted, isEmpty);
    expect(client.tracks, 0);
    expect(client.completions, 1);
    expect(data.isEpRead(1), isFalse);
    client.response!.complete(chapter.copyWith(isRead: true));
    await tester.pump();
    expect(client.deleted, [42]);
    expect(client.tracks, 1);
    expect(data.isEpRead(1), isTrue);
  });

  testWidgets('failed completion can retry and only commits once',
      (tester) async {
    client.fail = true;
    data.onReadingProgress(1, 20, 20);
    await tester.pump();
    expect(client.deleted, isEmpty);
    expect(client.tracks, 0);
    expect(data.isEpRead(1), isFalse);
    expect(service.lastError, contains('已保留下载'));
    client.fail = false;
    data.onReadingProgress(1, 20, 20);
    await tester.pump();
    data.onReadingProgress(1, 20, 20, immediate: true);
    await tester.pump();
    expect(client.completions, 2);
    expect(client.deleted, [42]);
    expect(client.tracks, 1);
    expect(data.isEpRead(1), isTrue);
  });

  testWidgets('unconfirmed read state never deletes or syncs', (tester) async {
    client.response = Completer()..complete(chapter);
    data.onReadingProgress(1, 20, 20);
    await tester.pump();
    expect(client.deleted, isEmpty);
    expect(client.tracks, 0);
    expect(data.isEpRead(1), isFalse);
  });

  testWidgets('bookmark added on server protects download', (tester) async {
    client.response = Completer()
      ..complete(chapter.copyWith(isRead: true, isBookmarked: true));
    data.onReadingProgress(1, 20, 20);
    await tester.pump();
    expect(client.deleted, isEmpty);
    expect(client.tracks, 1);
    expect(data.isEpRead(1), isTrue);
  });

  testWidgets('ignore completion from a disconnected client', (tester) async {
    client.response = Completer();
    data.onReadingProgress(1, 20, 20);
    final replacement = _Client();
    service.client = replacement;
    client.response!.complete(chapter.copyWith(isRead: true));
    await tester.pump();
    expect(client.deleted, isEmpty);
    expect(replacement.deleted, isEmpty);
    expect(replacement.tracks, 0);
  });

  for (final mode in [0, 2, 3]) {
    testWidgets('auto-delete mode $mode uses the intended chapter',
        (tester) async {
      final previous = [
        for (final id in [40, 41])
          SuwayomiChapter.fromJson({
            'id': id,
            'mangaId': 7,
            'sourceOrder': id - 42,
            'isDownloaded': true,
            'isRead': true,
          }, (path) => path ?? ''),
      ];
      final chapters = [...previous, chapter];
      service
        ..downloadAutoDeleteMode = mode
        ..downloadedChapters = chapters;
      final reader = SuwayomiReadingData(manga: data.manga, chapters: chapters);
      reader.onReadingProgress(3, 20, 20);
      await tester.pump();
      expect(client.deleted, mode == 0 ? <int>[] : [43 - mode]);
      expect(client.tracks, 1);
    });
  }

  for (final mode in ['5', '6']) {
    for (final cover in [false, true]) {
      for (final count in [1, 2, 3, 19, 20]) {
        testWidgets('mode $mode cover $cover pages $count', (tester) async {
          appdata.settings[9] = mode;
          appdata.implicitData[1] = cover ? '1' : '0';
          final logic = ComicReadingPageLogic(1, data, 1, () {})
            ..urls = List.filled(count, '');
          addTearDown(logic.disposeResources);
          expect(logic.updatePortraitAdaptation(500, 900), isTrue);
          logic.index = count == 1 ? 1 : count - 1;
          logic.reportReadingProgress(immediate: true);
          await tester.pump();
          if (count > 1) {
            expect(client.completions, 0);
            expect(client.deleted, isEmpty);
            expect(client.tracks, 0);
            expect(data.isEpRead(1), isFalse);
          }
          expect(logic.updatePortraitAdaptation(1200, 800), isTrue);
          logic.reportReadingProgress(immediate: false);
          await tester.pump();
          final lastVisible =
              count == 1 || (cover ? count.isOdd : count.isEven);
          expect(client.completions, lastVisible ? 1 : 0);
          expect(client.deleted.length, lastVisible ? 1 : 0);
          expect(client.tracks, lastVisible ? 1 : 0);
          if (!lastVisible) {
            logic.index = count;
            logic.reportReadingProgress(immediate: false);
            await tester.pump();
            expect(client.completions, 1);
            expect(client.deleted, [42]);
            expect(client.tracks, 1);
          }
        });
      }
    }
  }
}
