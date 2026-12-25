import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/suwayomi/suwayomi_models.dart';
import 'package:pica_comic/suwayomi/suwayomi_page.dart';

SuwayomiChapter _chapter({
  required int id,
  required int sourceOrder,
  int lastPageRead = 0,
  int pageCount = 20,
  bool isRead = false,
}) {
  return SuwayomiChapter(
    id: id,
    mangaId: 100,
    name: 'Chapter $id',
    chapterNumber: sourceOrder.toDouble(),
    scanlator: null,
    uploadDateMs: 0,
    fetchedAtSec: 0,
    lastReadAtSec: 0,
    lastPageRead: lastPageRead,
    pageCount: pageCount,
    isRead: isRead,
    isBookmarked: false,
    isDownloaded: false,
    sourceOrder: sourceOrder,
  );
}

void main() {
  group('resolveHistoryChapterTarget (M-07)', () {
    test('opens exact ep without refreshing when chapter exists initially',
        () async {
      final ch1 = _chapter(id: 1, sourceOrder: 1, lastPageRead: 0);
      final ch2 = _chapter(id: 2, sourceOrder: 2, lastPageRead: 4, pageCount: 15);
      final ch3 = _chapter(id: 3, sourceOrder: 3, lastPageRead: 2);
      final initial = [ch3, ch1, ch2]; // intentionally unsorted
      var refreshCalls = 0;

      final res = await resolveHistoryChapterTarget(
        targetChapterId: 2,
        initialChapters: initial,
        refreshChapters: () async {
          refreshCalls++;
          return const [];
        },
      );

      expect(res.found, isTrue);
      expect(res.refreshed, isFalse);
      expect(refreshCalls, 0);
      expect(res.chapter?.id, 2);
      expect(res.ep, 2);
      expect(res.initialPage, 5);
      expect(res.chapters.map((c) => c.id).toList(), [1, 2, 3]);
      // Caller's input list must not be mutated.
      expect(initial.map((c) => c.id).toList(), [3, 1, 2]);
    });

    test('refreshes exactly once and opens exact ep when missing initially',
        () async {
      final ch1 = _chapter(id: 1, sourceOrder: 1, lastPageRead: 10, isRead: true);
      final ch2 = _chapter(id: 2, sourceOrder: 2, lastPageRead: 3);
      final ch3 = _chapter(id: 3, sourceOrder: 3, lastPageRead: 7, pageCount: 12);
      var refreshCalls = 0;

      final res = await resolveHistoryChapterTarget(
        targetChapterId: 3,
        initialChapters: [ch1, ch2],
        refreshChapters: () async {
          refreshCalls++;
          return [ch3, ch1, ch2]; // intentionally unsorted
        },
      );

      expect(res.found, isTrue);
      expect(res.refreshed, isTrue);
      expect(refreshCalls, 1);
      expect(res.chapter?.id, 3);
      expect(res.ep, 3);
      expect(res.initialPage, 8);
      expect(res.chapters.map((c) => c.id).toList(), [1, 2, 3]);
    });

    test('returns not-found and does not fall back to chapter 1 when deleted',
        () async {
      final ch1 = _chapter(id: 1, sourceOrder: 1, lastPageRead: 9, isRead: true);
      final ch2 = _chapter(id: 2, sourceOrder: 2, lastPageRead: 4);
      var refreshCalls = 0;

      final res = await resolveHistoryChapterTarget(
        targetChapterId: 999,
        initialChapters: [ch1, ch2],
        refreshChapters: () async {
          refreshCalls++;
          return [ch2, ch1];
        },
      );

      expect(res.found, isFalse);
      expect(res.refreshed, isTrue);
      expect(refreshCalls, 1);
      expect(res.chapter, isNull);
      expect(res.ep, isNull);
      expect(res.initialPage, isNull);
      expect(res.chapters.map((c) => c.id).toList(), [1, 2]);
      // Chapter 1 progress must remain untouched.
      expect(res.chapters.first.lastPageRead, 9);
      expect(res.chapters.first.isRead, isTrue);
    });

    test('returns not-found without throwing when chapter list is empty',
        () async {
      var refreshCalls = 0;

      final res = await resolveHistoryChapterTarget(
        targetChapterId: 42,
        initialChapters: const [],
        refreshChapters: () async {
          refreshCalls++;
          return const [];
        },
      );

      expect(res.found, isFalse);
      expect(res.refreshed, isTrue);
      expect(refreshCalls, 1);
      expect(res.chapter, isNull);
      expect(res.ep, isNull);
      expect(res.initialPage, isNull);
      expect(res.chapters, isEmpty);
    });

    test('clamps initialPage to valid bounds when resolving chapter', () async {
      final negativePage = _chapter(id: 1, sourceOrder: 1, lastPageRead: -5);
      final beyondEnd =
          _chapter(id: 2, sourceOrder: 2, lastPageRead: 99, pageCount: 18);
      final unknownCount =
          _chapter(id: 3, sourceOrder: 3, lastPageRead: 6, pageCount: -1);
      final chapters = [negativePage, beyondEnd, unknownCount];

      final r1 = await resolveHistoryChapterTarget(
        targetChapterId: 1,
        initialChapters: chapters,
        refreshChapters: () async => chapters,
      );
      final r2 = await resolveHistoryChapterTarget(
        targetChapterId: 2,
        initialChapters: chapters,
        refreshChapters: () async => chapters,
      );
      final r3 = await resolveHistoryChapterTarget(
        targetChapterId: 3,
        initialChapters: chapters,
        refreshChapters: () async => chapters,
      );

      expect(r1.initialPage, 1);
      expect(r2.initialPage, 18);
      expect(r3.initialPage, 7);
    });
  });
}
