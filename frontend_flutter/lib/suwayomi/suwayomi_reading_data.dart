import 'dart:async';

import 'package:pica_comic/foundation/def.dart';
import 'package:pica_comic/foundation/image_manager.dart';
import 'package:pica_comic/foundation/local_favorites.dart';
import 'package:pica_comic/foundation/image_translation/translation_store.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';
import 'package:pica_comic/suwayomi/suwayomi_client.dart';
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

  // Bind reader actions and cache keys to the session that opened this reader.
  final int _sessionEpoch = SuwayomiService.instance.connectionEpoch;
  final SuwayomiClient _sessionClient = SuwayomiService.instance.client;

  bool get _isSessionCurrent =>
      _sessionEpoch == SuwayomiService.instance.connectionEpoch &&
      identical(_sessionClient, SuwayomiService.instance.client);

  // A private reader must not publish its position if the setting is turned off.
  bool _privateSession = SuwayomiService.instance.incognitoMode;

  @override
  bool get recordHistory {
    if (SuwayomiService.instance.incognitoMode) _privateSession = true;
    return !_privateSession;
  }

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

  final _resolving = <int>{};
  int _loadGeneration = 0;

  @override
  void invalidateEpisodeLoad() {
    _loadGeneration++;
  }

  @override
  int? resumePage(int ep) {
    final chapter = _chapters.elementAtOrNull(ep - 1);
    return chapter == null ? null : chapter.lastPageRead + 1;
  }

  @override
  Future<Res<List<String>>> loadEpNetwork(int ep) async {
    final chapter = _chapters.elementAtOrNull(ep - 1);
    if (chapter == null) {
      return const Res.error('章节不存在');
    }
    if (!_isSessionCurrent) {
      return const Res.error('阅读会话已失效，请重新打开');
    }
    final service = SuwayomiService.instance;
    final generation = ++_loadGeneration;
    final choosePage = chooseRemotePage;
    bool isCurrent() => generation == _loadGeneration && _isSessionCurrent;
    _resolving.add(chapter.id);
    try {
      final result = await _sessionClient.fetchReaderChapter(chapter.id,
          skipProgressSync: !recordHistory);
      if (!isCurrent()) return const Res.error('阅读会话已变化，请重试');
      final pages = result.pages;
      if (pages.isEmpty) {
        return const Res.error('该章节未返回图片');
      }
      var page = result.chapter.lastPageRead.clamp(0, pages.length - 1);
      final conflict = result.conflict;
      if (conflict != null && recordHistory) {
        final remote = conflict.remotePage.clamp(0, pages.length - 1);
        final chooseRemote = await choosePage?.call(
            page + 1, remote + 1, conflict.device);
        if (chooseRemote == null) return const Res.error('尚未选择阅读进度，请重试');
        if (!isCurrent() || !recordHistory) {
          return const Res.error('阅读会话已变化，请重试');
        }
        if (chooseRemote) page = remote;
        await _sessionClient.saveReadingProgress(
            chapterId: chapter.id, lastPageRead: page);
        if (!isCurrent()) return const Res.error('阅读会话已变化，请重试');
      }
      _chapters[ep - 1] = result.chapter.copyWith(lastPageRead: page);
      _resolving.remove(chapter.id);
      if (recordHistory && isCurrent()) {
        TranslationStore().recordChapterPageCount(
            sourceKey, id, chapter.id.toString(), pages.length);
        unawaited(
          service.triggerReadAheadDownloads(_chapters, ep - 1),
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
  // An exit callback can request a refresh while the same completion is saving.
  final _finishing = <int, bool>{};

  void _clearPendingProgress() {
    _progressTimer?.cancel();
    _progressTimer = null;
    _pendingChapterId = null;
    _pendingLastPageRead = null;
  }

  @override
  void dispose() {
    invalidateEpisodeLoad();
    _progressTimer?.cancel();
    _progressTimer = null;
    if (!recordHistory || !_isSessionCurrent) {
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
    if (!recordHistory || !_isSessionCurrent) {
      _clearPendingProgress();
      return;
    }
    final chapter = _chapters.elementAtOrNull(ep - 1);
    if (chapter == null || totalPages <= 0 || _resolving.contains(chapter.id)) return;
    if (_pendingChapterId != null && _pendingChapterId != chapter.id) {
      _progressTimer?.cancel();
      _progressTimer = null;
      _flushPendingProgress(refreshAfter: false);
    }
    final zeroBasedPage = (page - 1).clamp(0, totalPages - 1);
    final reachedEnd = page >= (isTwoPage ? totalPages - 1 : totalPages);
    if (reachedEnd && !chapter.isRead) {
      _clearPendingProgress();
      if (_finishing.containsKey(chapter.id)) {
        if (immediate) _finishing[chapter.id] = true;
        return;
      }
      _finishing[chapter.id] = immediate;
      unawaited(_finishChapter(ep, chapter, zeroBasedPage));
      return;
    }
    _pendingChapterId = chapter.id;
    _pendingLastPageRead = zeroBasedPage;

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

  Future<void> _finishChapter(
      int ep, SuwayomiChapter chapter, int zeroBasedPage) async {
    if (!_isSessionCurrent || !recordHistory) {
      _finishing.remove(chapter.id);
      return;
    }
    final service = SuwayomiService.instance;
    final mode = service.downloadAutoDeleteMode;
    final SuwayomiChapter saved;
    final bool refresh;
    try {
      saved = await _sessionClient.saveReadingProgress(
        chapterId: chapter.id,
        lastPageRead: zeroBasedPage,
        isRead: true,
      );
      if (saved.id != chapter.id ||
          saved.mangaId != chapter.mangaId ||
          !saved.isRead) {
        throw StateError('后端未确认章节已读');
      }
    } catch (error) {
      if (_isSessionCurrent && recordHistory) {
        service.reportChapterSaveFailure(error);
      }
      return;
    } finally {
      refresh = _finishing.remove(chapter.id) ?? false;
    }
    if (!_isSessionCurrent || !recordHistory) return;
    _chapters[ep - 1] = saved;
    final targets = <SuwayomiChapter>[];
    // Modes 1..3 target this chapter, the previous one or two chapters back.
    if (mode == service.downloadAutoDeleteMode &&
        mode >= 1 && mode <= 3 && mode <= ep) {
      final target = _chapters[ep - mode];
      final downloaded = service.downloadedChapters
          .where((item) => item.id == target.id)
          .firstOrNull;
      if (target.isRead && downloaded != null) {
        targets.add(target.copyWith(
          isDownloaded: true,
          isBookmarked: target.isBookmarked ||
              downloaded.isBookmarked ||
              (mode == 1 && chapter.isBookmarked),
        ));
      }
    }
    if (refresh) {
      unawaited(service.refreshHistory());
      unawaited(service.refreshLibrary());
    }
    await service.handleChaptersMarkedRead(
      [saved],
      manual: false,
      deleteTargetsOverride: targets,
    );
  }

  void _flushPendingProgress({required bool refreshAfter}) {
    if (!recordHistory || !_isSessionCurrent) {
      _clearPendingProgress();
      return;
    }
    final chapterId = _pendingChapterId;
    final lastPageRead = _pendingLastPageRead;
    if (chapterId == null || lastPageRead == null) return;
    _pendingChapterId = null;
    _pendingLastPageRead = null;
    final service = SuwayomiService.instance;
    _sessionClient
        .saveReadingProgress(
          chapterId: chapterId,
          lastPageRead: lastPageRead,
        )
        .then((_) {
          if (refreshAfter && _isSessionCurrent) {
            service.refreshHistory();
            service.refreshLibrary();
          }
        })
        .catchError((Object error) {
          if (_isSessionCurrent && recordHistory) {
            service.reportProgressSaveFailure(error);
          }
        });
  }

  String _pageRevision(SuwayomiChapter chapter) =>
      '${chapter.fetchedAtSec}:${chapter.pageCount}';

  @override
  String buildImageKey(int ep, int page, String url) {
    final chapter = _chapters.elementAtOrNull(ep - 1);
    if (chapter == null) {
      return _sessionClient.buildDefaultImageCacheKey(
        url,
        includeGeneration: true,
      );
    }
    return _sessionClient.buildPageCacheKey(
      mangaId: manga.id,
      chapterId: chapter.id,
      page: page,
      url: url,
      revision: _pageRevision(chapter),
      includeGeneration: true,
    );
  }

  @override
  Stream<DownloadProgress> loadImageNetwork(int ep, int page, String url) {
    if (!_isSessionCurrent) {
      return Stream<DownloadProgress>.error(
        StateError('阅读会话已失效，请重新打开'),
      );
    }
    final chapter = _chapters.elementAtOrNull(ep - 1);
    final cacheKey = chapter == null
        ? null
        : _sessionClient.buildPageCacheKey(
            mangaId: manga.id,
            chapterId: chapter.id,
            page: page,
            url: url,
            revision: _pageRevision(chapter),
          );
    return _sessionClient.loadAuthenticatedImage(url, cacheKey: cacheKey);
  }
}
