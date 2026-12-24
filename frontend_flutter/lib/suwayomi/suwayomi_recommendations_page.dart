import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'suwayomi_client.dart';
import 'suwayomi_context_menu.dart';
import 'suwayomi_models.dart';
import 'suwayomi_service.dart';

final _words = RegExp(r'[\p{L}\p{M}\p{N}]+', unicode: true);
final _titleNotes = RegExp(
  r'\([^)]*\)|（[^）]*）|\[[^\]]*\]|【[^】]*】|《|》',
);
final _volumeSuffix = RegExp(
  r'\s+(?:vol(?:ume)?\.?|ch(?:apter)?\.?|season|part)\s*\d+.*$'
  r'|\s*第\s*\d+\s*[卷话話季集部].*$',
  caseSensitive: false,
);
final _creators = RegExp(r'[,，、;；/&＆]+');
const _commonWords = {'a', 'an', 'the', 'of', 'and', 'in', 'to', 'for'};

Iterable<String> _titleWords(String title) => _words
    .allMatches(
        title.replaceAll(_titleNotes, ' ').replaceFirst(_volumeSuffix, ''))
    .map((match) => match.group(0)!)
    .where((word) => !_commonWords.contains(word.toLowerCase()));

Set<String> _normalized(Iterable<String> values) => values
    .map((value) => value.trim().toLowerCase())
    .where((value) => value.isNotEmpty)
    .toSet();

class _Recommendation {
  const _Recommendation(this.manga, this.source, this.score, this.reason);

  final SuwayomiManga manga;
  final SuwayomiSource source;
  final int score;
  final String reason;

  int compareTo(_Recommendation other) {
    final byScore = other.score.compareTo(score);
    if (byScore != 0) return byScore;
    if (manga.inLibrary != other.manga.inLibrary) {
      return manga.inLibrary ? -1 : 1;
    }
    final byTitle = manga.title.compareTo(other.manga.title);
    return byTitle != 0 ? byTitle : manga.id.compareTo(other.manga.id);
  }
}

class _Similarity {
  _Similarity(this.original)
      : title = _normalized(_titleWords(original.title)),
        authors = _normalized((original.author ?? '').split(_creators)),
        genres = _normalized(original.genres);

  final SuwayomiManga original;
  final Set<String> title;
  final Set<String> authors;
  final Set<String> genres;

  Iterable<String> get queries {
    final candidates = [
      (original.author ?? '').split(_creators).firstWhere(
            (value) => value.trim().isNotEmpty,
            orElse: () => '',
          ),
      _titleWords(original.title).take(3).join(' '),
      original.genres.firstWhere(
        (value) => value.trim().isNotEmpty,
        orElse: () => '',
      ),
    ];
    final seen = <String>{};
    return candidates
        .map((query) => query.trim())
        .where((query) => query.isNotEmpty && seen.add(query.toLowerCase()))
        .toList();
  }

  _Recommendation rate(SuwayomiManga manga, SuwayomiSource source) {
    final otherTitle = _normalized(_titleWords(manga.title));
    final authorMatch = authors
        .intersection(_normalized((manga.author ?? '').split(_creators)));
    final genreMatches = genres.intersection(_normalized(manga.genres)).length;
    final titleMatches = title.intersection(otherTitle).length;
    // Titles in scripts without spaces can arrive as one token per phrase.
    final titlePhrase = title.join(' ');
    final otherPhrase = otherTitle.join(' ');
    final phraseMatch = titlePhrase.length >= 3 &&
        otherPhrase.length >= 3 &&
        (titlePhrase.contains(otherPhrase) ||
            otherPhrase.contains(titlePhrase));
    final sameSource = original.sourceId == source.id;
    final score = (authorMatch.isNotEmpty ? 12 : 0) +
        titleMatches * 4 +
        (phraseMatch ? 4 : 0) +
        genreMatches * 2 +
        (sameSource ? 1 : 0);
    final reason = switch ((
      authorMatch.isNotEmpty,
      titleMatches > 0 || phraseMatch,
      genreMatches > 0
    )) {
      (true, _, _) => '同作者',
      (_, true, _) => '相似标题',
      (_, _, true) => '相关题材',
      _ => '搜索相关',
    };
    return _Recommendation(manga, source, score, reason);
  }
}

class SuwayomiRecommendationsPage extends StatefulWidget {
  const SuwayomiRecommendationsPage({
    super.key,
    required this.sourceManga,
    required this.onOpenManga,
  });

  final SuwayomiManga sourceManga;
  final void Function(SuwayomiManga manga) onOpenManga;

  @override
  State<SuwayomiRecommendationsPage> createState() =>
      _SuwayomiRecommendationsPageState();
}

enum _RecommendationMenuAction {
  open,
  toggleLibrary,
  copyTitle,
  openInBrowser,
}

class _SuwayomiRecommendationsPageState
    extends State<SuwayomiRecommendationsPage> {
  final _service = SuwayomiService.instance;
  List<_Recommendation> _results = const [];
  bool _loading = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void didUpdateWidget(covariant SuwayomiRecommendationsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sourceManga.id != widget.sourceManga.id) {
      _results = const [];
      _refresh();
    }
  }

  Future<void> _refresh() async {
    if (_loading) return;
    final original = widget.sourceManga;
    final client = _service.client;
    bool isCurrent() =>
        mounted &&
        widget.sourceManga.id == original.id &&
        identical(client, _service.client);

    setState(() {
      _loading = true;
      _message = null;
    });
    try {
      final similarity = _Similarity(original);
      final queries = similarity.queries;
      final installed = _service.sources.isEmpty
          ? await client.getSources()
          : _service.sources;
      if (!isCurrent()) return;
      final sources = installed.where(_service.isSourceVisible).toList();
      final libraryIds =
          _service.libraryMangas.map((manga) => manga.id).toSet();
      final searches = [
        for (final query in queries)
          for (final source in sources) (source, query),
      ].iterator;
      final results = <int, _Recommendation>{};
      var finished = 0;
      var failed = 0;

      Future<void> search() async {
        while (isCurrent() && searches.moveNext()) {
          final (source, query) = searches.current;
          try {
            final (mangas, _) = await client.fetchSourceManga(
              sourceId: source.id,
              type: 'SEARCH',
              query: query,
            );
            if (!isCurrent()) return;
            finished++;
            for (final manga in mangas) {
              if (manga.id == original.id) continue;
              final candidate =
                  libraryIds.contains(manga.id) && !manga.inLibrary
                      ? manga.copyWith(inLibrary: true)
                      : manga;
              final match = similarity.rate(candidate, source);
              final previous = results[manga.id];
              if (previous == null || match.compareTo(previous) < 0) {
                results[manga.id] = match;
              }
            }
          } catch (_) {
            failed++;
          }
        }
      }

      await Future.wait(List.generate(4, (_) => search()));
      if (!isCurrent()) return;
      final ranked = results.values.toList()..sort((a, b) => a.compareTo(b));
      setState(() {
        _results = ranked;
        _message = switch ((sources.isEmpty, failed > 0, finished > 0)) {
          (true, _, _) => '没有可搜索的图源',
          (_, true, false) => '搜索失败，请刷新重试',
          (_, true, true) => '部分图源搜索失败',
          _ => null,
        };
      });
    } catch (_) {
      if (isCurrent()) {
        setState(() => _message = '无法读取图源，请刷新重试');
      }
    } finally {
      if (mounted) {
        setState(() => _loading = false);
        if (widget.sourceManga.id != original.id) _refresh();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('相关推荐'),
        actions: [
          IconButton(
            tooltip: '刷新',
            onPressed: _loading ? null : _refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: _results.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_loading)
                      const CircularProgressIndicator()
                    else
                      const Icon(Icons.library_books_outlined, size: 40),
                    const SizedBox(height: 16),
                    Text(
                      _loading ? '正在搜索相似作品…' : '暂无相似作品',
                      style: theme.textTheme.titleMedium,
                      textAlign: TextAlign.center,
                    ),
                    if (_message case final message? when !_loading)
                      Text(message, textAlign: TextAlign.center),
                  ],
                ),
              ),
            )
          : Column(
              children: [
                if (_loading) const LinearProgressIndicator(),
                if (_message case final message?)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                    child: Text(message, style: theme.textTheme.bodySmall),
                  ),
                Expanded(
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1200),
                      child: _grid(context),
                    ),
                  ),
                ),
              ],
            ),
    );
  }

  void _showSnack(String message) {
    if (!mounted || Scaffold.maybeOf(context) == null) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(message),
        duration: const Duration(seconds: 2),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _toggleLibrary(SuwayomiManga manga) async {
    if (_service.isMangaHiddenLocked(manga.id, manga)) return;
    final client = _service.client;
    final adding = !manga.inLibrary;
    try {
      await client.setMangaInLibrary(manga.id, adding);
      if (adding) {
        await _service.applyPostAddToLibraryAutomation(manga.id);
      }
      await _service.refreshLibrary();
      if (!mounted || !identical(client, _service.client)) return;
      setState(() {
        _results = [
          for (final item in _results)
            if (item.manga.id == manga.id)
              _Recommendation(
                item.manga.copyWith(inLibrary: adding),
                item.source,
                item.score,
                item.reason,
              )
            else
              item,
        ];
      });
      _showSnack(
        adding ? '已将「${manga.title}」加入书架' : '已将「${manga.title}」移出书架',
      );
    } catch (e) {
      if (!mounted || !identical(client, _service.client)) return;
      _showSnack(adding ? '加入书架失败：$e' : '移出书架失败：$e');
    }
  }

  Future<void> _showCardContextMenu(
    SuwayomiManga manga,
    Offset globalPosition,
  ) async {
    if (_service.isMangaHiddenLocked(manga.id, manga)) return;
    final rawUrl = manga.realUrl?.trim() ?? '';
    final webUri = rawUrl.isNotEmpty ? Uri.tryParse(rawUrl) : null;
    final canOpenInBrowser =
        webUri != null && (webUri.isScheme('http') || webUri.isScheme('https'));

    final action = await showSuwayomiContextMenu<_RecommendationMenuAction>(
      context: context,
      globalPosition: globalPosition,
      items: [
        const SuwayomiMenuItem(
          value: _RecommendationMenuAction.open,
          label: '打开详情',
          icon: Icons.open_in_new_rounded,
        ),
        SuwayomiMenuItem(
          value: _RecommendationMenuAction.toggleLibrary,
          label: manga.inLibrary ? '移出书架' : '加入书架',
          icon: manga.inLibrary
              ? Icons.bookmark_remove_outlined
              : Icons.bookmark_add_outlined,
          destructive: manga.inLibrary,
        ),
        const SuwayomiMenuItem(
          value: _RecommendationMenuAction.copyTitle,
          label: '复制标题',
          icon: Icons.copy_rounded,
          dividerBefore: true,
        ),
        if (canOpenInBrowser)
          const SuwayomiMenuItem(
            value: _RecommendationMenuAction.openInBrowser,
            label: '在浏览器打开',
            icon: Icons.public_rounded,
          ),
      ],
    );
    if (!mounted || action == null) return;
    switch (action) {
      case _RecommendationMenuAction.open:
        if (_service.isMangaHiddenLocked(manga.id, manga)) return;
        widget.onOpenManga(manga);
      case _RecommendationMenuAction.toggleLibrary:
        await _toggleLibrary(manga);
      case _RecommendationMenuAction.copyTitle:
        await copyMangaTitle(context, manga.title);
      case _RecommendationMenuAction.openInBrowser:
        if (webUri == null) return;
        try {
          await launchUrl(webUri, mode: LaunchMode.externalApplication);
        } catch (e) {
          _showSnack('无法打开浏览器：$e');
        }
    }
  }

  Widget _grid(BuildContext context) => LayoutBuilder(
        builder: (context, constraints) {
          const gap = 12.0;
          final width = constraints.maxWidth - 32;
          final columns = math.max(1, ((width + gap) / 160).floor());
          final tileWidth = (width - gap * (columns - 1)) / columns;
          final labelHeight = MediaQuery.textScalerOf(context).scale(72);
          return GridView.builder(
            scrollCacheExtent: const ScrollCacheExtent.pixels(600),
            addRepaintBoundaries: true,
            padding: const EdgeInsets.all(16),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              crossAxisSpacing: gap,
              mainAxisSpacing: gap,
              mainAxisExtent:
                  math.min(tileWidth * 1.35, 280) + labelHeight + 24,
            ),
            itemCount: _results.length,
            itemBuilder: (context, index) {
              final result = _results[index];
              return _RecommendationCard(
                tileWidth: tileWidth,
                result: result,
                client: _service.client,
                onTap: () => widget.onOpenManga(result.manga),
                onSecondaryTapUp: (pos) =>
                    _showCardContextMenu(result.manga, pos),
              );
            },
          );
        },
      );
}

class _RecommendationCard extends StatelessWidget {
  const _RecommendationCard({
    required this.tileWidth,
    required this.result,
    required this.client,
    required this.onTap,
    this.onSecondaryTapUp,
  });

  final double tileWidth;
  final _Recommendation result;
  final SuwayomiClient client;
  final VoidCallback onTap;
  final void Function(Offset globalPosition)? onSecondaryTapUp;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final manga = result.manga;
    final name = manga.sourceName.isNotEmpty
        ? manga.sourceName
        : result.source.displayName.isNotEmpty
            ? result.source.displayName
            : result.source.name;
    final url = Uri.tryParse(client.resolveUrl(manga.thumbnailUrl));
    final server = Uri.tryParse(client.baseUrl);
    final placeholder = ColoredBox(
      color: colors.surfaceContainerHighest,
      child: Center(
        child: Icon(Icons.menu_book_outlined, color: colors.onSurfaceVariant),
      ),
    );
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: GestureDetector(
        onSecondaryTapUp: onSecondaryTapUp == null
            ? null
            : (details) => onSecondaryTapUp!(details.globalPosition),
        child: InkWell(
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (url != null &&
                      (url.isScheme('http') || url.isScheme('https')) &&
                      url.host.isNotEmpty)
                    Image.network(
                      url.toString(),
                      key: ValueKey(url.toString()),
                      cacheWidth: (tileWidth * MediaQuery.devicePixelRatioOf(context))
                          .round().clamp(120, 720),
                      gaplessPlayback: true,
                      filterQuality: FilterQuality.medium,
                      headers: server != null &&
                              (server.isScheme('http') ||
                                  server.isScheme('https')) &&
                              url.origin == server.origin
                          ? client.authHeaders()
                          : null,
                      fit: BoxFit.cover,
                      errorBuilder: (context, error, stackTrace) => placeholder,
                    )
                  else
                    placeholder,
                  if (manga.inLibrary)
                    Positioned(
                      top: 8,
                      right: 8,
                      left: 8,
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: _pill(context, '已在书架',
                            colors.surfaceContainerHigh, colors.onSurface),
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    manga.title,
                    style: theme.textTheme.titleSmall,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 6),
                  _pill(context, name, colors.surfaceContainerHighest,
                      colors.onSurfaceVariant),
                  const SizedBox(height: 4),
                  _pill(context, result.reason, colors.secondaryContainer,
                      colors.onSecondaryContainer),
                ],
              ),
            ),
          ],
        ),
      ),
      ),
    );
  }

  Widget _pill(
    BuildContext context,
    String label,
    Color background,
    Color foreground,
  ) =>
      DecoratedBox(
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
          child: Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: foreground,
                ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      );
}
