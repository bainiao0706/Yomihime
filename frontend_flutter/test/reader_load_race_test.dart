import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/image_manager.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';

class _FakeReadingData extends ReadingData {
  _FakeReadingData({Map<String, String>? chapters})
      : eps = chapters ??
            const {
              '1': 'Chapter 1',
              '2': 'Chapter 2',
              '3': 'Chapter 3',
            };

  @override
  final Map<String, String> eps;

  @override
  bool get downloaded => false;

  @override
  String get downloadId => 'fake-download';

  @override
  FavoriteType get favoriteType => FavoriteType.picacg;

  @override
  bool get hasEp => true;

  @override
  String get id => 'fake-comic';

  @override
  Future<Res<List<String>>> loadEpNetwork(int ep) async =>
      Res<List<String>>(['ep$ep-p1', 'ep$ep-p2']);

  @override
  Stream<DownloadProgress> loadImageNetwork(int ep, int page, String url) =>
      const Stream.empty();

  @override
  String get sourceKey => 'fake';

  @override
  String get title => 'Fake Comic';

  @override
  ComicType get type => ComicType.picacg;
}

class _SpyLogic extends ComicReadingPageLogic {
  _SpyLogic(super.order, super.data, super.initialPage, super.updateHistory);

  int updateCount = 0;
  final jumpedPages = <int>[];

  @override
  void update([List<Object>? ids]) {
    updateCount++;
    super.update(ids);
  }

  @override
  void jumpToPage(int i, [bool updateWidget = false]) {
    jumpedPages.add(i);
    index = i;
  }
}

void main() {
  late _FakeReadingData data;
  late _SpyLogic logic;

  setUp(() {
    appdata.settings[9] = '1'; // left-to-right single page
    data = _FakeReadingData();
    logic = _SpyLogic(1, data, 1, () {});
  });

  tearDown(() {
    logic.disposeResources();
  });

  testWidgets('slow chapter A returning after fast chapter B is ignored',
      (tester) async {
    final reqA = logic.beginEpisodeLoad(1)!;
    expect(reqA, isPositive);

    logic.jumpToChapter(2);
    expect(logic.order, 2);
    expect(logic.isCurrentEpisodeLoad(reqA, 1), isFalse);

    final reqB = logic.beginEpisodeLoad(2)!;
    expect(reqB, greaterThan(reqA));

    // B finishes first with resume page 2.
    final appliedB = logic.finishEpisodeLoad(
      reqB,
      2,
      const Res<List<String>>(['b1', 'b2', 'b3']),
      resumePage: 2,
    );
    expect(appliedB, isTrue);
    expect(logic.urls, ['b1', 'b2', 'b3']);
    expect(logic.index, 2);
    expect(logic.isLoading, isFalse);
    expect(logic.errorMessage, isNull);

    final updatesAfterB = logic.updateCount;

    // Slow A returns late (both error and success must be ignored).
    expect(
      logic.finishEpisodeLoad(
        reqA,
        1,
        const Res<List<String>>(['a1']),
        resumePage: 1,
      ),
      isFalse,
    );
    final appliedA = logic.finishEpisodeLoad(
      reqA,
      1,
      const Res<List<String>>(null, errorMessage: 'stale A error'),
      resumePage: 1,
    );
    expect(appliedA, isFalse);
    expect(logic.urls, ['b1', 'b2', 'b3']);
    expect(logic.index, 2);
    expect(logic.isLoading, isFalse);
    expect(logic.errorMessage, isNull);
    expect(logic.updateCount, updatesAfterB);
  });

  testWidgets('ABA race rejects stale A #1 after switching A -> B -> A #2',
      (tester) async {
    final reqA1 = logic.beginEpisodeLoad(1)!;

    // Switch A -> B -> A.
    logic.jumpToChapter(2);
    logic.beginEpisodeLoad(2);
    logic.jumpToChapter(1);
    final reqA2 = logic.beginEpisodeLoad(1)!;

    expect(reqA2, greaterThan(reqA1));
    expect(logic.isCurrentEpisodeLoad(reqA1, 1), isFalse);
    expect(logic.isCurrentEpisodeLoad(reqA2, 1), isTrue);

    // Late A #1 arrives while A #2 is still in flight.
    final appliedA1 = logic.finishEpisodeLoad(
      reqA1,
      1,
      const Res<List<String>>(['stale-a1']),
    );
    expect(appliedA1, isFalse);
    expect(logic.isLoading, isTrue);
    expect(logic.urls, isEmpty);

    // A #2 completes normally.
    final appliedA2 = logic.finishEpisodeLoad(
      reqA2,
      1,
      const Res<List<String>>(['fresh-a2-1', 'fresh-a2-2']),
    );
    expect(appliedA2, isTrue);
    expect(logic.isLoading, isFalse);
    expect(logic.urls, ['fresh-a2-1', 'fresh-a2-2']);
  });

  testWidgets('repeated beginEpisodeLoad calls for same in-flight ep deduplicate',
      (tester) async {
    final first = logic.beginEpisodeLoad(1);
    expect(first, isNotNull);

    // Simulate repeated build() calls during resize/theme/drawer updates.
    expect(logic.beginEpisodeLoad(1), isNull);
    expect(logic.beginEpisodeLoad(1), isNull);
    expect(logic.isCurrentEpisodeLoad(first!, 1), isTrue);
  });

  testWidgets('reload while A #1 is in flight invalidates A #1 and starts A #2',
      (tester) async {
    final reqA1 = logic.beginEpisodeLoad(1)!;
    logic.errorMessage = 'old error';

    logic.reload();
    expect(logic.isLoading, isTrue);
    expect(logic.errorMessage, isNull);
    expect(logic.isCurrentEpisodeLoad(reqA1, 1), isFalse);

    final reqA2 = logic.beginEpisodeLoad(1);
    expect(reqA2, isNotNull);
    expect(reqA2, greaterThan(reqA1));

    expect(
      logic.finishEpisodeLoad(
        reqA1,
        1,
        const Res<List<String>>(['stale']),
      ),
      isFalse,
    );
    expect(logic.isLoading, isTrue);
    expect(
      logic.finishEpisodeLoad(
        reqA2!,
        1,
        const Res<List<String>>(['reloaded-1']),
      ),
      isTrue,
    );
    expect(logic.urls, ['reloaded-1']);
    expect(logic.isLoading, isFalse);
  });

  testWidgets('refresh_ while A #1 is in flight invalidates A #1 and starts A #2',
      (tester) async {
    final reqA1 = logic.beginEpisodeLoad(1)!;
    logic.errorMessage = 'old error';

    logic.refresh_();
    expect(logic.isLoading, isTrue);
    expect(logic.errorMessage, isNull);
    expect(logic.isCurrentEpisodeLoad(reqA1, 1), isFalse);

    final reqA2 = logic.beginEpisodeLoad(1);
    expect(reqA2, isNotNull);
    expect(reqA2, greaterThan(reqA1));
  });

  testWidgets('change invalidates in-flight load and clears stale errorMessage',
      (tester) async {
    final req = logic.beginEpisodeLoad(1)!;
    logic.errorMessage = 'network error';
    logic.jumpToLastPageOnChapterLoad = true;

    logic.change();
    expect(logic.isLoading, isFalse);
    expect(logic.errorMessage, isNull);
    expect(logic.jumpToLastPageOnChapterLoad, isFalse);
    expect(logic.isCurrentEpisodeLoad(req, 1), isFalse);
  });

  testWidgets('disposing while A is in flight blocks completion and post-frame',
      (tester) async {
    logic.order = 2;
    logic.jumpToLastChapter(jumpToLast: true);
    final req = logic.beginEpisodeLoad(1)!;

    final pendingCallbacks = <void Function()>[];
    expect(
      logic.finishEpisodeLoad(
        req,
        1,
        const Res<List<String>>(['p1', 'p2', 'p3']),
        schedulePostFrame: pendingCallbacks.add,
      ),
      isTrue,
    );
    expect(pendingCallbacks, hasLength(1));

    // Dispose before the scheduled frame fires.
    logic.disposeResources();
    pendingCallbacks.single();
    expect(logic.jumpedPages, isEmpty);

    // Also verify a fresh in-flight load cannot commit after dispose.
    final logic2 = _SpyLogic(1, data, 1, () {});
    final req2 = logic2.beginEpisodeLoad(1)!;
    final updatesBeforeDispose = logic2.updateCount;
    logic2.disposeResources();
    final applied = logic2.finishEpisodeLoad(
      req2,
      1,
      const Res<List<String>>(['x1', 'x2']),
    );
    expect(applied, isFalse);
    expect(logic2.urls, isEmpty);
    expect(logic2.errorMessage, isNull);
    expect(logic2.isLoading, isTrue);
    expect(logic2.updateCount, updatesBeforeDispose);
    expect(logic2.beginEpisodeLoad(1), isNull);
  });

  testWidgets('post-frame jumpToLast is skipped if chapter changes before frame',
      (tester) async {
    logic.order = 2;
    logic.jumpToLastChapter(jumpToLast: true);
    final req = logic.beginEpisodeLoad(1)!;

    final pendingCallbacks = <void Function()>[];
    logic.finishEpisodeLoad(
      req,
      1,
      const Res<List<String>>(['p1', 'p2', 'p3']),
      schedulePostFrame: pendingCallbacks.add,
    );
    expect(pendingCallbacks, hasLength(1));

    // User switches chapter before the frame callback fires.
    logic.jumpToNextChapter();
    pendingCallbacks.single();
    expect(logic.jumpedPages, isEmpty);
  });

  testWidgets('post-frame jumpToLast runs when chapter is still current',
      (tester) async {
    logic.order = 2;
    logic.jumpToLastChapter(jumpToLast: true);
    expect(logic.jumpToLastPageOnChapterLoad, isTrue);

    final req = logic.beginEpisodeLoad(1)!;
    final pendingCallbacks = <void Function()>[];
    logic.finishEpisodeLoad(
      req,
      1,
      const Res<List<String>>(['p1', 'p2', 'p3']),
      schedulePostFrame: pendingCallbacks.add,
    );
    expect(logic.jumpToLastPageOnChapterLoad, isFalse);
    expect(pendingCallbacks, hasLength(1));

    pendingCallbacks.single();
    expect(logic.jumpedPages, [3]);
  });

  testWidgets('switching chapters clears stale errorMessage and jumpToLast flag',
      (tester) async {
    logic.order = 2;
    logic.jumpToLastChapter(jumpToLast: true);
    logic.errorMessage = 'boom';
    expect(logic.jumpToLastPageOnChapterLoad, isTrue);

    logic.jumpToChapter(3);
    expect(logic.errorMessage, isNull);
    expect(logic.jumpToLastPageOnChapterLoad, isFalse);

    logic.errorMessage = 'boom2';
    logic.jumpToLastPageOnChapterLoad = true;
    logic.order = 1;
    logic.jumpToNextChapter();
    expect(logic.order, 2);
    expect(logic.errorMessage, isNull);
    expect(logic.jumpToLastPageOnChapterLoad, isFalse);
  });

  testWidgets('switching to chapter with no prev/next keeps current load valid',
      (tester) async {
    final req = logic.beginEpisodeLoad(1)!;
    // Order is 1: jumpToLastChapter returns early without invalidating.
    logic.jumpToLastChapter(jumpToLast: true);
    expect(logic.isCurrentEpisodeLoad(req, 1), isTrue);

    logic.order = 3;
    final req3 = logic.beginEpisodeLoad(3)!;
    // Order is 3 (last): jumpToNextChapter returns early without invalidating.
    logic.jumpToNextChapter();
    expect(logic.isCurrentEpisodeLoad(req3, 3), isTrue);
  });
}
