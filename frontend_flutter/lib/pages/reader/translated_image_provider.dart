part of 'comic_reading_page.dart';

/// Loads a page through PicaComic's original image stream, then resolves its
/// translated variant. The original bytes are shown while translation runs.
class TranslatedImageProvider
    extends BaseImageProvider<TranslatedImageProvider> {
  const TranslatedImageProvider(
    this.streamBuilder,
    this.imageKey,
    this.sourceKey,
    this.cid,
    this.eid,
    this.page,
    this.translationKey,
    this.legacyTranslationKey,
    this.translationConfig,
    this.translated, {
    this.ready = true,
    this.generation = 0,
    this.translationRevision = 0,
    this.comicTitle = '',
    this.comicCover = '',
    this.chapterTitle = '',
  });

  final Stream<DownloadProgress> Function() streamBuilder;
  final String imageKey;
  final String sourceKey;
  final String cid;
  final String eid;
  final int page;
  final String translationKey;
  final String legacyTranslationKey;
  final TranslationConfig translationConfig;
  final bool translated;
  final bool ready;
  final int generation;
  final int translationRevision;
  final String comicTitle;
  final String comicCover;
  final String chapterTitle;

  Future<Uint8List> loadOriginal({
    void Function(ImageChunkEvent)? onChunk,
  }) async {
    DownloadProgress? finishProgress;
    await for (var progress in streamBuilder()) {
      if (progress.currentBytes == progress.expectedBytes) {
        finishProgress = progress;
      }
      onChunk?.call(ImageChunkEvent(
        cumulativeBytesLoaded: progress.currentBytes,
        expectedTotalBytes: progress.expectedBytes,
      ));
    }
    if (finishProgress == null) {
      throw StateError('Empty image response');
    }
    return finishProgress.data ?? await finishProgress.getFile().readAsBytes();
  }

  @override
  Future<Uint8List> load(StreamController<ImageChunkEvent> chunkEvents) async {
    var service = ImageTranslationService.instance;
    Future<Uint8List>? original;
    Future<Uint8List> read() =>
        original ??= loadOriginal(onChunk: chunkEvents.add);
    var chapter = ImageTranslationService.chapterIdentity(
      cid: cid,
      sourceKey: sourceKey,
      eid: eid,
      config: translationConfig,
      comicTitle: comicTitle,
      comicCover: comicCover,
      chapterTitle: chapterTitle,
    );
    try {
      final rendered = await service.renderStoredPage(
        translationKey, read, translationConfig.mode,
        chapter: chapter, legacyCacheKey: legacyTranslationKey,
      );
      if (rendered != null) return rendered;
    } catch (e) {
      final bytes = await read();
      service.reportRenderFailure(translationKey, translationConfig.mode, e);
      return bytes;
    }

    final imageBytes = await read();
    if (ImageTranslationService.isReadyForLang(translationConfig.sourceLang)) {
      service.schedule(
        translationKey,
        cid,
        sourceKey,
        imageBytes,
        translationConfig,
        () => ImageTranslationService.evictImage(this),
        chapter: chapter,
        legacyCacheKey: legacyTranslationKey,
      );
    }
    return imageBytes;
  }

  @override
  Future<TranslatedImageProvider> obtainKey(ImageConfiguration configuration) {
    return Future.value(this);
  }

  @override
  String get key => '$imageKey@$translationKey#${translationConfig.mode.token}'
      '@tr:$translated:$translationRevision:$ready:$generation';
}
