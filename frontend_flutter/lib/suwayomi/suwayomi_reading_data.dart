import 'dart:async';

import 'package:pica_comic/foundation/def.dart';
import 'package:pica_comic/foundation/image_manager.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/image_translation/translation_store.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';
import 'package:pica_comic/suwayomi/suwayomi_models.dart';
import 'package:pica_comic/suwayomi/suwayomi_service.dart';

/// Adapts a Suwayomi-Server manga + chapter list into PicaComic's native ComicReadingPage.
/// This gives Suwayomi extensions PicaComic's full desktop reader, photo_view, shaders,
/// keyboard shortcuts, and optional ONNX translation for free.
class SuwayomiReadingData extends ReadingData {
  SuwayomiReadingData({
    required this.manga,
    required List<SuwayomiChapter> chapters,
  })  : _chapters = List<SuwayomiChapter>.from(chapters)
          ..sort((a, b) => a.sourceOrder.compareTo(b.sourceOrder)),
        _eps = {
          for (final ch in (List<SuwayomiChapter>.from(chapters)
            ..sort((a, b) => a.sourceOrder.compareTo(b.sourceOrder))))
            ch.id.toString(): ch.name,
        };

  final SuwayomiManga manga;
  final List<SuwayomiChapter> _chapters;
  final Map<String, String> _eps;

  @override
  String get title => manga.title;

  @override
  String get id => manga.id.toString();

  @override
  String get downloadId => 'suwayomi_${manga.id}';

  @override
  ComicType get type => ComicType.other;

  @override
  String get sourceKey => 'suwayomi_${manga.sourceId}';

  @override
  bool get hasEp => true;

  @override
  Map<String, String> get eps => _eps;

  @override
  String get historyCover => manga.thumbnailUrl ?? '';

  @override
  String get historySubTitle => manga.sourceName;

  @override
  FavoriteType get favoriteType => FavoriteType(sourceKey.hashCode);

  @override
  bool get downloaded => false;

  @override
  bool isEpRead(int ep) => _chapters.elementAtOrNull(ep - 1)?.isRead ?? false;

  @override
  bool isEpFiltered(int ep) => false;

  @override
  bool isEpDuplicate(int ep) {
    final idx = ep - 1;
    final chapter = _chapters.elementAtOrNull(idx);
    if (chapter == null || chapter.chapterNumber <= 0) return false;
    for (var i = 0; i < idx; i++) {
      if (_chapters[i].chapterNumber == chapter.chapterNumber) return true;
    }
    return false;
  }

  @override
  Future<Res<List<String>>> loadEpNetwork(int ep) async {
    final chapter = _chapters.elementAtOrNull(ep - 1);
    if (chapter == null) {
      return const Res.error('章节不存在');
    }
    try {
      final pages =
          await SuwayomiService.instance.client.fetchChapterPages(chapter.id);
      if (pages.isEmpty) {
        return const Res.error('该章节未返回图片');
      }
      TranslationStore().recordChapterPageCount(
          sourceKey, id, chapter.id.toString(), pages.length);
      // Best-effort mark reading progress timestamp on backend (skip in incognito mode)
      if (!SuwayomiService.instance.incognitoMode) {
        if (chapter.lastPageRead == 0) {
          SuwayomiService.instance.client
              .updateChapter(chapterId: chapter.id, lastPageRead: 0)
              .catchError((_) => chapter);
        }
        unawaited(
          SuwayomiService.instance.triggerReadAheadDownloads(_chapters, ep - 1),
        );
      }
      return Res(pages);
    } catch (e) {
      return Res.error(e.toString());
    }
  }

  Timer? _progressTimer;
  int? _pendingChapterId;
  int? _pendingLastPageRead;
  bool? _pendingIsRead;

  void _clearPendingProgress() {
    _progressTimer?.cancel();
    _progressTimer = null;
    _pendingChapterId = null;
    _pendingLastPageRead = null;
    _pendingIsRead = null;
  }

  @override
  void dispose() {
    _progressTimer?.cancel();
    _progressTimer = null;
    if (SuwayomiService.instance.incognitoMode) {
      _clearPendingProgress();
      return;
    }
    _flushPendingProgress(refreshAfter: true);
  }

  @override
  void onReadingProgress(
    int ep,
    int page,
    int totalPages, {
    bool immediate = false,
    bool isTwoPage = false,
  }) {
    if (SuwayomiService.instance.incognitoMode) {
      _clearPendingProgress();
      return;
    }
    final chapter = _chapters.elementAtOrNull(ep - 1);
    if (chapter == null || totalPages <= 0) return;
    if (_pendingChapterId != null && _pendingChapterId != chapter.id) {
      _progressTimer?.cancel();
      _progressTimer = null;
      _flushPendingProgress(refreshAfter: false);
    }
    final zeroBasedPage = (page - 1).clamp(0, totalPages - 1);
    final reachedEnd = page >= (isTwoPage ? totalPages - 1 : totalPages);
    if (reachedEnd && !chapter.isRead) {
      _chapters[ep - 1] = chapter.copyWith(isRead: true);
      final downloadedIds = SuwayomiService.instance.downloadedChapters
          .map((c) => c.id)
          .toSet();
      final mode = SuwayomiService.instance.downloadAutoDeleteMode;
      final rawTargets = switch (mode) {
        1 => [chapter],
        2 => ep - 2 >= 0 ? [_chapters[ep - 2]] : const <SuwayomiChapter>[],
        3 => ep - 3 >= 0 ? [_chapters[ep - 3]] : const <SuwayomiChapter>[],
        _ => const <SuwayomiChapter>[],
      };
      final deleteTargets = rawTargets
          .where((target) =>
              (mode == 1 || target.isRead) && downloadedIds.contains(target.id))
          .map((target) =>
              target.isDownloaded ? target : target.copyWith(isDownloaded: true))
          .toList();
      unawaited(
        SuwayomiService.instance.handleChaptersMarkedRead(
          [chapter],
          manual: false,
          deleteTargetsOverride: deleteTargets,
        ),
      );
    }
    _pendingChapterId = chapter.id;
    _pendingLastPageRead = zeroBasedPage;
    _pendingIsRead = reachedEnd ? true : null;

    if (immediate || reachedEnd) {
      _progressTimer?.cancel();
      _progressTimer = null;
      _flushPendingProgress(refreshAfter: immediate);
      return;
    }
    _progressTimer?.cancel();
    _progressTimer = Timer(const Duration(milliseconds: 1200), () {
      _flushPendingProgress(refreshAfter: false);
    });
  }

  void _flushPendingProgress({required bool refreshAfter}) {
    final chapterId = _pendingChapterId;
    final lastPageRead = _pendingLastPageRead;
    final isRead = _pendingIsRead;
    if (chapterId == null || lastPageRead == null) return;
    _pendingChapterId = null;
    _pendingLastPageRead = null;
    _pendingIsRead = null;
    SuwayomiService.instance.client
        .updateChapter(
          chapterId: chapterId,
          lastPageRead: lastPageRead,
          isRead: isRead,
        )
        .then((_) {
          if (refreshAfter) {
            SuwayomiService.instance.refreshHistory();
            SuwayomiService.instance.refreshLibrary();
          }
        })
        .catchError((_) {});
  }

  @override
  Stream<DownloadProgress> loadImageNetwork(int ep, int page, String url) {
    return SuwayomiService.instance.client.loadAuthenticatedImage(url);
  }
}
